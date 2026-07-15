import sys
sys.path.insert(0, "../lambdas")

import ingest

bars = ingest.fetch_grouped_daily("2026-07-13")
print(f"Got {len(bars)} stocks")
for bar in bars:
    if bar.get("T") in ingest.WATCHLIST:
        print(bar["T"], "open:", bar["o"], "close:", bar["c"])

mover = ingest.find_top_mover(bars, ingest.WATCHLIST)
print(f"Top mover: {mover}")