# --- Packaging: zip the single-file, zero-dependency handler ---
data "archive_file" "ingest_zip" {
  type        = "zip"
  source_file = "${path.module}/../lambdas/ingest.py"
  output_path = "${path.module}/build/ingest.zip"
}

# --- Least-privilege IAM: this role can write to ONE table and its own logs,
# nothing else. The read Lambda gets a separate role with Query only. ---
data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "ingest" {
  name               = "${var.project_name}-ingest-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

data "aws_iam_policy_document" "ingest_permissions" {
  statement {
    sid       = "WriteMoversTable"
    actions   = ["dynamodb:PutItem"]
    resources = [aws_dynamodb_table.movers.arn]
  }

  statement {
    sid       = "ReadApiKeySecret"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.massive_api_key.arn]
  }

  statement {
    sid = "WriteLogs"
    actions = [
      "logs:CreateLogGroup",
      "logs:CreateLogStream",
      "logs:PutLogEvents",
    ]
    resources = ["arn:aws:logs:*:*:*"]
  }
}

resource "aws_iam_role_policy" "ingest" {
  name   = "${var.project_name}-ingest-policy"
  role   = aws_iam_role.ingest.id
  policy = data.aws_iam_policy_document.ingest_permissions.json
}

# --- The function itself ---
resource "aws_lambda_function" "ingest" {
  function_name = "${var.project_name}-ingest"
  role          = aws_iam_role.ingest.arn

  filename         = data.archive_file.ingest_zip.output_path
  source_code_hash = data.archive_file.ingest_zip.output_base64sha256

  runtime = "python3.12"
  handler = "ingest.handler"
  timeout = 30

  environment {
    variables = {
      TABLE_NAME     = aws_dynamodb_table.movers.name
      WATCHLIST      = join(",", var.watchlist)
      API_KEY_SECRET = aws_secretsmanager_secret.massive_api_key.name
    }
  }
}
