output "table_name" {
  description = "DynamoDB table storing daily top movers (export as TABLE_NAME for the backfill script)"
  value       = aws_dynamodb_table.movers.name
}

output "ingest_function_name" {
  description = "Ingest Lambda function name (for manual invokes/log tailing)"
  value       = aws_lambda_function.ingest.function_name
}

output "api_url" {
  description = "Public base URL of the movers API (append /movers)"
  value       = aws_apigatewayv2_api.movers.api_endpoint
}

output "site_url" {
  description = "Live public dashboard URL (S3 static website)"
  value       = "http://${aws_s3_bucket_website_configuration.site.website_endpoint}"
}
