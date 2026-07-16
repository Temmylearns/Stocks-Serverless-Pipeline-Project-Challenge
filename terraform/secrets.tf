# --- API key storage: Secrets Manager instead of a plain env var.
# The secret's value is deliberately absent here — Terraform only manages
# its existence. The value is set out-of-band (aws secretsmanager
# put-secret-value) so it never touches source control or state. ---

resource "aws_secretsmanager_secret" "massive_api_key" {
  name        = "${var.project_name}/massive-api-key"
  description = "API key for the Massive market data API"
}
