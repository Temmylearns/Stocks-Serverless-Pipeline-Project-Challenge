"""Local tests for the ingest logic 
Run: python3 test_ingest.py
"""

import os
import sys
import unittest
from unittest.mock import MagicMock, patch

os.environ.setdefault("API_KEY_SECRET", "test-secret")
sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "lambdas"))

# boto3 is preinstalled in the Lambda runtime; stub it for local runs
if "boto3" not in sys.modules:
    try:
        import boto3  # noqa: F401
    except ImportError:
        sys.modules["boto3"] = MagicMock()

import ingest  # noqa: E402

# Realistic slice of a grouped-daily response: watchlist tickers mixed in
# with the rest of the market (which must be ignored).
SAMPLE_BARS = [
    {"T": "AAPL", "o": 210.00, "c": 213.15, "h": 214.0, "l": 209.5, "v": 51000000},
    {"T": "MSFT", "o": 445.00, "c": 441.20, "h": 446.1, "l": 440.0, "v": 22000000},
    {"T": "GOOGL", "o": 178.50, "c": 179.10, "h": 180.0, "l": 177.9, "v": 18000000},
    {"T": "AMZN", "o": 192.00, "c": 190.50, "h": 193.2, "l": 190.1, "v": 30000000},
    {"T": "TSLA", "o": 250.00, "c": 238.75, "h": 251.0, "l": 237.8, "v": 95000000},
    {"T": "NVDA", "o": 128.00, "c": 133.20, "h": 133.9, "l": 127.5, "v": 210000000},
    {"T": "GME", "o": 25.00, "c": 40.00, "h": 41.0, "l": 24.5, "v": 80000000},
    {"T": "XYZ", "o": 10.00, "c": 10.05, "h": 10.1, "l": 9.9, "v": 100000},
]


class TestFindTopMover(unittest.TestCase):
    
    def test_picks_largest_absolute_move_even_if_negative(self):
        # TSLA: (238.75-250)/250 = -4.50%; NVDA: +4.06%; AAPL +1.5%
        # GME moved +60% but is NOT in the watchlist and must be ignored.
        mover = ingest.find_top_mover(SAMPLE_BARS, ingest.WATCHLIST)
        self.assertEqual(mover["ticker"], "TSLA")
        self.assertEqual(mover["percent_change"], -4.5)
        self.assertEqual(mover["closing_price"], 238.75)

    def test_positive_winner_when_gain_is_largest(self):
        bars = [b for b in SAMPLE_BARS if b["T"] != "TSLA"]
        mover = ingest.find_top_mover(bars, ingest.WATCHLIST)
        self.assertEqual(mover["ticker"], "NVDA")
        self.assertEqual(mover["percent_change"], 4.06)

    def test_skips_bars_with_missing_prices(self):
        bars = [{"T": "AAPL", "o": None, "c": 213.15}, {"T": "MSFT", "o": 445.0, "c": 441.2}]
        mover = ingest.find_top_mover(bars, ingest.WATCHLIST)
        self.assertEqual(mover["ticker"], "MSFT")

    def test_returns_none_on_empty_market_day(self):
        self.assertIsNone(ingest.find_top_mover([], ingest.WATCHLIST))


class TestHandler(unittest.TestCase):
    def setUp(self):
        # The API key is cached at module scope between invocations (see
        # get_api_key); reset it so each test's mocked secret is used fresh.
        ingest._api_key_cache = None

    @patch("ingest.boto3")
    @patch("ingest._http_get_json")
    def test_end_to_end_with_explicit_date(self, mock_get, mock_boto3):
        mock_get.return_value = {"status": "OK", "results": SAMPLE_BARS}
        mock_table = MagicMock()
        mock_boto3.resource.return_value.Table.return_value = mock_table
        mock_boto3.client.return_value.get_secret_value.return_value = {
            "SecretString": "test-key"
        }

        result = ingest.handler({"date": "2026-07-13"}, None)

        self.assertTrue(result["stored"])
        self.assertEqual(result["ticker"], "TSLA")
        # Verify the exact item written to DynamoDB
        item = mock_table.put_item.call_args.kwargs["Item"]
        self.assertEqual(item["date"], "2026-07-13")
        self.assertEqual(item["ticker"], "TSLA")
        # Verify the URL hit the grouped endpoint for the right date
        url = mock_get.call_args.args[0]
        self.assertIn("/v2/aggs/grouped/locale/us/market/stocks/2026-07-13", url)

    @patch("ingest.boto3")
    @patch("ingest._http_get_json")
    def test_weekend_stores_nothing(self, mock_get, mock_boto3):
        mock_get.return_value = {"status": "OK", "results": []}
        mock_boto3.client.return_value.get_secret_value.return_value = {
            "SecretString": "test-key"
        }
        result = ingest.handler({"date": "2026-07-12"}, None)
        self.assertFalse(result["stored"])
        mock_boto3.resource.return_value.Table.return_value.put_item.assert_not_called()


class TestRetries(unittest.TestCase):
    @patch("ingest.time.sleep")  # don't actually wait in tests
    @patch("ingest.urllib.request.urlopen")
    def test_retries_on_rate_limit_then_succeeds(self, mock_open, _sleep):
        import io
        import urllib.error

        rate_limited = urllib.error.HTTPError("url", 429, "Too Many Requests", {}, io.BytesIO())
        ok_response = MagicMock()
        ok_response.read.return_value = b'{"status": "OK", "results": []}'
        ok_response.__enter__ = lambda s: ok_response
        ok_response.__exit__ = MagicMock(return_value=False)

        mock_open.side_effect = [rate_limited, rate_limited, ok_response]
        data = ingest._http_get_json("https://example.com/test")
        self.assertEqual(data["status"], "OK")
        self.assertEqual(mock_open.call_count, 3)


if __name__ == "__main__":
    unittest.main(verbosity=2)