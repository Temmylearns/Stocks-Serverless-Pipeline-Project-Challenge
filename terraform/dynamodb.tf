# One row per trading day: the watchlist stock with the largest
# absolute % change. Partition key is the date string (YYYY-MM-DD),
# so writes are idempotent — re-running a day overwrites cleanly.
resource "aws_dynamodb_table" "movers" {
  name         = "${var.project_name}-table"
  billing_mode = "PAY_PER_REQUEST" # free tier friendly; no capacity planning

  hash_key = "date"

  attribute {
    name = "date"
    type = "S"
  }
}
