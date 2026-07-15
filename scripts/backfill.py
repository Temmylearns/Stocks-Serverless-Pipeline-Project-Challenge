"""Backfill the DynamoDB table with the last N trading days.

Run locally AFTER deploying the Terraform stack (the table must exist):

    export MASSIVE_API_KEY=your_key
    export TABLE_NAME=stock-movers          # match your Terraform output
    export AWS_PROFILE=your_profile         # or however you auth
    python3 backfill.py 7

Skips weekends automatically; the ingest handler itself skips market
holidays (the API returns no results, so nothing is stored).

Note: sleeps 15s between calls to respect the free tier's 5 req/min limit,
since backfill makes several calls in quick succession.
"""

import sys
import time
from datetime import datetime, timedelta, timezone

sys.path.insert(0, "../lambdas")
import ingest  # noqa: E402

#tracks the last N trading days (Mon-Fri) in YYYY-MM-DD format
def last_trading_days(n: int) -> list[str]:
    days, cursor = [], datetime.now(timezone.utc) - timedelta(days=1)
    while len(days) < n:
        if cursor.weekday() < 5:  # Mon-Fri only
            days.append(cursor.strftime("%Y-%m-%d"))
        cursor -= timedelta(days=1)
    return list(reversed(days))


if __name__ == "__main__":
    n = int(sys.argv[1]) if len(sys.argv) > 1 else 7
    dates = last_trading_days(n)
    print(f"Backfilling {n} trading days: {dates[0]} .. {dates[-1]}")

    for i, date_str in enumerate(dates):
        result = ingest.handler({"date": date_str}, None)
        print(f"  {date_str}: {result}")
        if i < len(dates) - 1:
            time.sleep(15)

    print("Done.")