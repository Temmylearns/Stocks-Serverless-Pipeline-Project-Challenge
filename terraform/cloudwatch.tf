# --- Log retention: Lambda creates keep-forever log groups by default ---
resource "aws_cloudwatch_log_group" "ingest" {
  name              = "/aws/lambda/${aws_lambda_function.ingest.function_name}"
  retention_in_days = 30
}

resource "aws_cloudwatch_log_group" "read" {
  name              = "/aws/lambda/${aws_lambda_function.read.function_name}"
  retention_in_days = 30
}

# --- Alarm: the nightly ingest failing should not be silent ---
resource "aws_cloudwatch_metric_alarm" "ingest_errors" {
  alarm_name          = "${var.project_name}-ingest-errors"
  alarm_description   = "The nightly ingest Lambda reported an error"
  namespace           = "AWS/Lambda"
  metric_name         = "Errors"
  dimensions          = { FunctionName = aws_lambda_function.ingest.function_name }
  statistic           = "Sum"
  period              = 86400 # daily function → daily window
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
}
