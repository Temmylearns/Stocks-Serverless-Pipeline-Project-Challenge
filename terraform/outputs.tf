output "table_name" {
  description = "DynamoDB table storing daily top movers (export as TABLE_NAME for the backfill script)"
  value       = aws_dynamodb_table.movers.name
}

output "ingest_function_name" {
  description = "Ingest Lambda function name (for manual invokes/log tailing)"
  value       = aws_lambda_function.ingest.function_name
}
