variable "aws_region" {
  description = "AWS region for all resources"
  type        = string
  default     = "us-east-2"
}

variable "project_name" {
  description = "Prefix used for naming and tagging all resources"
  type        = string
  default     = "stock-movers"
}

# The challenge PDF lists 6 tickers in the scenario and 5 in the requirements;
# we use the full scenario list. Parameterized so the watchlist can change
# without touching code.
variable "watchlist" {
  description = "Stock tickers to track"
  type        = list(string)
  default     = ["AAPL", "MSFT", "GOOGL", "AMZN", "TSLA", "NVDA"]
}

variable "ingest_schedule" {
  description = "EventBridge cron for the daily ingest, in UTC. Set to 6:00 UTC — before the US market opens"
  default     = "cron(0 6 * * ? *)"
}
