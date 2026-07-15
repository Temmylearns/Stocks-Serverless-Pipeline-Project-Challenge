# Daily trigger: fires at 10pm UTC (after US market close at 8/9pm UTC
# depending on DST), invoking the ingest Lambda with an empty event so
# it defaults to the just-closed trading day.
resource "aws_cloudwatch_event_rule" "daily_ingest" {
  name                = "${var.project_name}-daily-ingest"
  description         = "Runs the stock mover ingest once per day after market close"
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
