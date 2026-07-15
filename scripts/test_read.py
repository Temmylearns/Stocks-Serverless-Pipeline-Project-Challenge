"""Local tests for the read Lambda — no AWS needed.

Run: python test_read.py
"""

import json
import os
import sys
import unittest
from decimal import Decimal
from unittest.mock import MagicMock, patch

sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "lambdas"))

if "boto3" not in sys.modules:
    try:
        import boto3  # noqa: F401
    except ImportError:
        sys.modules["boto3"] = MagicMock()

import read  # noqa: E402

# What boto3's Table.scan returns: Python dicts with Decimal numbers.
FAKE_ROWS = [
    {"date": "2026-07-08", "ticker": "NVDA", "percent_change": Decimal("4.58"), "closing_price": Decimal("204.12")},
    {"date": "2026-07-14", "ticker": "GOOGL", "percent_change": Decimal("2.37"), "closing_price": Decimal("359.51")},
    {"date": "2026-07-06", "ticker": "TSLA", "percent_change": Decimal("5.6"), "closing_price": Decimal("419.77")},
    {"date": "2026-07-13", "ticker": "TSLA", "percent_change": Decimal("-2.43"), "closing_price": Decimal("394.76")},
    {"date": "2026-07-07", "ticker": "TSLA", "percent_change": Decimal("-3.37"), "closing_price": Decimal("402.9")},
    {"date": "2026-07-10", "ticker": "NVDA", "percent_change": Decimal("4.44"), "closing_price": Decimal("210.96")},
    {"date": "2026-07-09", "ticker": "TSLA", "percent_change": Decimal("3.19"), "closing_price": Decimal("406.55")},
]


def _mock_table(rows):
    table = MagicMock()
    table.scan.return_value = {"Items": list(rows)}  # single page, no LastEvaluatedKey
    return table


class TestReadHandler(unittest.TestCase):
    @patch("read.boto3")
    def test_returns_200_with_newest_first(self, mock_boto3):
        mock_boto3.resource.return_value.Table.return_value = _mock_table(FAKE_ROWS)

        resp = read.handler({}, None)

        self.assertEqual(resp["statusCode"], 200)
        body = json.loads(resp["body"])
        self.assertEqual(body["count"], 7)
        dates = [m["date"] for m in body["movers"]]
        self.assertEqual(dates, sorted(dates, reverse=True))  # newest first
        self.assertEqual(body["movers"][0]["date"], "2026-07-14")
        self.assertEqual(body["movers"][0]["ticker"], "GOOGL")

    @patch("read.boto3")
    def test_decimals_become_plain_numbers(self, mock_boto3):
        mock_boto3.resource.return_value.Table.return_value = _mock_table(FAKE_ROWS)

        resp = read.handler({}, None)

        # If Decimals leaked through, json.dumps inside the handler would have
        # raised; parse and check the value is a normal float.
        top = json.loads(resp["body"])["movers"][0]
        self.assertIsInstance(top["percent_change"], float)
        self.assertEqual(top["percent_change"], 2.37)

    @patch("read.boto3")
    def test_limit_query_param(self, mock_boto3):
        mock_boto3.resource.return_value.Table.return_value = _mock_table(FAKE_ROWS)

        resp = read.handler({"queryStringParameters": {"limit": "3"}}, None)

        body = json.loads(resp["body"])
        self.assertEqual(body["count"], 3)
        self.assertEqual([m["date"] for m in body["movers"]],
                         ["2026-07-14", "2026-07-13", "2026-07-10"])

    @patch("read.boto3")
    def test_bad_limit_falls_back_to_default(self, mock_boto3):
        mock_boto3.resource.return_value.Table.return_value = _mock_table(FAKE_ROWS)

        resp = read.handler({"queryStringParameters": {"limit": "banana"}}, None)

        self.assertEqual(json.loads(resp["body"])["count"], 7)

    @patch("read.boto3")
    def test_empty_table_returns_200_with_empty_list(self, mock_boto3):
        mock_boto3.resource.return_value.Table.return_value = _mock_table([])

        resp = read.handler({}, None)

        self.assertEqual(resp["statusCode"], 200)
        body = json.loads(resp["body"])
        self.assertEqual(body["count"], 0)
        self.assertEqual(body["movers"], [])

    @patch("read.boto3")
    def test_dynamodb_failure_returns_clean_500(self, mock_boto3):
        broken = MagicMock()
        broken.scan.side_effect = RuntimeError("connection lost")
        mock_boto3.resource.return_value.Table.return_value = broken

        resp = read.handler({}, None)

        self.assertEqual(resp["statusCode"], 500)
        body = json.loads(resp["body"])
        self.assertEqual(body, {"error": "Internal server error"})  # no internals leaked

    @patch("read.boto3")
    def test_cors_header_present(self, mock_boto3):
        mock_boto3.resource.return_value.Table.return_value = _mock_table(FAKE_ROWS)

        resp = read.handler({}, None)

        self.assertEqual(resp["headers"]["Access-Control-Allow-Origin"], "*")


if __name__ == "__main__":
    unittest.main(verbosity=2)