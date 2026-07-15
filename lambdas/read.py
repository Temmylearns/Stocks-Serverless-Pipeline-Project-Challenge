"""Read Lambda: serves GET /movers via API Gateway.

Returns the most recent top-mover records (default 7) from DynamoDB as
clean JSON, newest first.

Design notes:
- Retrieval is a full table Scan, sorted in code. At this table's scale
  (5 rows/week) a scan is simpler and effectively free; at large scale
  the table would use a composite key so recency queries are native.
- This function is read-only by design: its IAM role permits
  dynamodb:Scan on one table and nothing else (separation of concerns
  from the ingest function, which can only PutItem).
"""

import hashlib
import json
import logging
import os
from decimal import Decimal

import boto3

logger = logging.getLogger()
logger.setLevel(logging.INFO)

TABLE_NAME = os.environ.get("TABLE_NAME", "stock-movers-table")
DEFAULT_LIMIT = 7
MAX_LIMIT = 30

CORS_HEADERS = {
    "Content-Type": "application/json",
    "Access-Control-Allow-Origin": "*",  # public, read-only data
    "Access-Control-Allow-Methods": "GET, OPTIONS",
    "Cache-Control": "public, max-age=3600", #caches for 1 hour
}


class DecimalEncoder(json.JSONEncoder):
    """DynamoDB returns numbers as Decimal, which json can't serialize.
    Convert to int when whole, float otherwise."""

    def default(self, obj):
        if isinstance(obj, Decimal):
            return int(obj) if obj % 1 == 0 else float(obj)
        return super().default(obj)


def _response(status_code: int, body: dict) -> dict:
    """Shape a response the way API Gateway's Lambda proxy integration expects."""
    body_json = json.dumps(body, cls=DecimalEncoder)
    headers = dict(CORS_HEADERS)
    if status_code == 200: #add an ETag for caching if successful
        headers["ETag"] = hashlib.md5(body_json.encode()).hexdigest()
    return {
        "statusCode": status_code,
        "headers": headers,
        "body": json.dumps(body, cls=DecimalEncoder),
    }


def _parse_limit(event: dict) -> int:
    """Optional ?limit= query param, clamped to a sane range. (pagonation)"""
    params = event.get("queryStringParameters") or {}
    try:
        limit = int(params.get("limit", DEFAULT_LIMIT))
    except (TypeError, ValueError):
        return DEFAULT_LIMIT
    return max(1, min(limit, MAX_LIMIT))


def get_recent_movers(limit: int) -> list[dict]:
    """Fetch all rows, newest first, trimmed to `limit`."""
    table = boto3.resource("dynamodb").Table(TABLE_NAME)

    items = []
    scan_kwargs = {}
    while True:  # a Scan returns max 1MB per page; follow pagination to be safe
        page = table.scan(**scan_kwargs)
        items.extend(page.get("Items", []))
        if "LastEvaluatedKey" not in page:
            break
        scan_kwargs["ExclusiveStartKey"] = page["LastEvaluatedKey"]

    items.sort(key=lambda item: item["date"], reverse=True)
    return items[:limit]


def handler(event, context):
    try:
        limit = _parse_limit(event or {})
        movers = get_recent_movers(limit)
        logger.info("Returning %d movers (limit=%d)", len(movers), limit)
        return _response(200, {"count": len(movers), "movers": movers})
    except Exception:
        # Never leak internals to the public; log the details, return a clean 500.
        logger.exception("Failed to retrieve movers")
        return _response(500, {"error": "Internal server error"})