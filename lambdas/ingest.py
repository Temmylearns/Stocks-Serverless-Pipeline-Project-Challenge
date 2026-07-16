"""Ingest Lambda: finds the daily top mover from the watchlist and stores it.

Triggered daily by EventBridge (after market close). Can also be invoked
manually with {"date": "YYYY-MM-DD"} to backfill a specific trading day.

Design notes:
- Uses the grouped-daily endpoint (one API call for the whole market)
  instead of one call per ticker, keeping us well under the free tier's
  5 requests/minute limit.
- Standard library only (urllib) + boto3, so the deployment package is
  a single file with zero dependencies.
"""

import json
import logging
import os
import time
import urllib.error
import urllib.request
from datetime import datetime, timedelta, timezone
from decimal import Decimal

import boto3

logger = logging.getLogger()
logger.setLevel(logging.INFO)

API_BASE = os.environ.get("MASSIVE_API_BASE", "https://api.massive.com")
TABLE_NAME = os.environ.get("TABLE_NAME", "stock-movers")
WATCHLIST = [
    t.strip().upper()
    for t in os.environ.get(
        "WATCHLIST", "AAPL,MSFT,GOOGL,AMZN,TSLA,NVDA"
    ).split(",")
    if t.strip()
]

MAX_RETRIES = 4
BACKOFF_BASE_SECONDS = 2

_api_key_cache = None


def get_api_key() -> str:
    """Fetch the API key from Secrets Manager, once per container.

    Lambda containers get reused between invocations, so this caches the
    value at module scope instead of fetching it on every run.
    """
    global _api_key_cache
    if _api_key_cache is None:
        client = boto3.client("secretsmanager")
        resp = client.get_secret_value(SecretId=os.environ["API_KEY_SECRET"])
        _api_key_cache = resp["SecretString"]
    return _api_key_cache


def _http_get_json(url: str) -> dict:
    """GET a URL and parse JSON, retrying on rate limits and server errors."""
    last_error = None
    for attempt in range(MAX_RETRIES):
        try:
            with urllib.request.urlopen(url, timeout=15) as resp:
                return json.loads(resp.read().decode("utf-8"))
        except urllib.error.HTTPError as e:
            # 429 = rate limited, 5xx = server trouble: both are retryable
            if e.code == 429 or e.code >= 500:
                wait = BACKOFF_BASE_SECONDS * (2 ** attempt)
                logger.warning(
                    "HTTP %s from API (attempt %s/%s), retrying in %ss",
                    e.code, attempt + 1, MAX_RETRIES, wait,
                )
                last_error = e
                time.sleep(wait)
                continue
            logger.error("Non-retryable HTTP %s from API: %s", e.code, e.read().decode("utf-8", "replace"))
            raise  # 4xx other than 429 won't fix itself; fail loudly
        except urllib.error.URLError as e:
            wait = BACKOFF_BASE_SECONDS * (2 ** attempt)
            logger.warning(
                "Network error (attempt %s/%s): %s, retrying in %ss",
                attempt + 1, MAX_RETRIES, e, wait,
            )
            last_error = e
            time.sleep(wait)
    raise RuntimeError(f"API unreachable after {MAX_RETRIES} attempts") from last_error


def fetch_grouped_daily(date_str: str) -> list[dict]:
    """Fetch daily OHLC bars for the entire US stock market for one date."""
    url = (
        f"{API_BASE}/v2/aggs/grouped/locale/us/market/stocks/{date_str}"
        f"?adjusted=true&apiKey={get_api_key()}"
    )
    data = _http_get_json(url)
    if data.get("status") not in ("OK", "DELAYED"):
        raise RuntimeError(f"Unexpected API status: {data.get('status')}")
    return data.get("results") or []


def find_top_mover(bars: list[dict], watchlist: list[str]) -> dict | None:
    """From all market bars, find the watchlist ticker with the largest
    absolute percent change between open and close.
    Returns None if no watchlist tickers are present (e.g. market holiday).
    """
    top = None
    for bar in bars:
        ticker = bar.get("T", "").upper()
        if ticker not in watchlist:
            continue
        open_price, close_price = bar.get("o"), bar.get("c")
        if not open_price or close_price is None:
            logger.warning("Skipping %s: missing open/close data", ticker)
            continue
        pct_change = ((close_price - open_price) / open_price) * 100
        if top is None or abs(pct_change) > abs(top["percent_change"]):
            top = {
                "ticker": ticker,
                "percent_change": round(pct_change, 2),
                "closing_price": round(close_price, 2),
            }
    return top


def store_result(date_str: str, mover: dict) -> None:
    """Write the day's winner to DynamoDB (idempotent: same date overwrites)."""
    table = boto3.resource("dynamodb").Table(TABLE_NAME)
    table.put_item(
        Item={
            "date": date_str,
            "ticker": mover["ticker"],
            "percent_change": Decimal(str(mover["percent_change"])),
            "closing_price": Decimal(str(mover["closing_price"])),
        }
    )


def resolve_date(event: dict) -> str:
    """Use an explicit date from the event (backfill), else yesterday UTC.

    The cron fires late evening US time; by then the just-closed session is
    'today' in ET but may be 'yesterday' in UTC, so an explicit date always
    wins when provided.
    """
    if event and event.get("date"):
        return event["date"]
    return (datetime.now(timezone.utc) - timedelta(days=1)).strftime("%Y-%m-%d")


def handler(event, context):
    date_str = resolve_date(event or {})
    logger.info("Finding top mover for %s in %s", date_str, WATCHLIST)

    bars = fetch_grouped_daily(date_str)
    mover = find_top_mover(bars, WATCHLIST)

    if mover is None:
        logger.info("No data for %s (likely weekend/holiday), nothing stored", date_str)
        return {"date": date_str, "stored": False, "reason": "no market data"}

    store_result(date_str, mover)
    logger.info("Stored winner for %s: %s", date_str, mover)
    return {"date": date_str, "stored": True, **mover}