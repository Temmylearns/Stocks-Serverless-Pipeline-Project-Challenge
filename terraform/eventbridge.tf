# Daily trigger: invokes the ingest Lambda with an empty event, so it
# defaults to the most recent trading day the API will actually authorize
# (yesterday UTC — see resolve_date() in ingest.py). Schedule time is set
# by var.ingest_schedule, in UTC.
resource "aws_cloudwatch_event_rule" "daily_ingest" {
  name                = "${var.project_name}-daily-ingest"
  description         = "Runs the stock mover ingest once per day"
  schedule_expression = var.ingest_schedule
}

resource "aws_cloudwatch_event_target" "daily_ingest" {
  rule = aws_cloudwatch_event_rule.daily_ingest.name
  arn  = aws_lambda_function.ingest.arn
}

resource "aws_lambda_permission" "allow_eventbridge" {
  statement_id  = "AllowEventBridgeInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.ingest.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.daily_ingest.arn
}
