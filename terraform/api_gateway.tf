# Public front door: an API Gateway HTTP API with a single route,
# GET /movers, proxied to the read Lambda.
#
# HTTP API (v2) is used rather than the older REST API (v1): same
# RESTful endpoint for the client, but simpler configuration, lower
# latency, and a fraction of the cost.
resource "aws_apigatewayv2_api" "movers" {
  name          = "${var.project_name}-api"
  protocol_type = "HTTP"
}

resource "aws_apigatewayv2_integration" "read" {
  api_id                 = aws_apigatewayv2_api.movers.id
  integration_type       = "AWS_PROXY" # hand the raw request to the Lambda, return its response as-is
  integration_uri        = aws_lambda_function.read.invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "get_movers" {
  api_id    = aws_apigatewayv2_api.movers.id
  route_key = "GET /movers"
  target    = "integrations/${aws_apigatewayv2_integration.read.id}"
}

# A "stage" is a deployed snapshot of the API; $default with auto_deploy
# means changes go live immediately at the base URL.
resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.movers.id
  name        = "$default"
  auto_deploy = true
}

# Same consent pattern as EventBridge -> ingest: the Lambda must
# explicitly allow API Gateway to invoke it.
resource "aws_lambda_permission" "allow_apigw" {
  statement_id  = "AllowAPIGatewayInvoke"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.read.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.movers.execution_arn}/*/*"
}
