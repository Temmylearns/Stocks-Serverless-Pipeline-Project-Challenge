# --- Packaging ---
data "archive_file" "read_zip" {
  type        = "zip"
  source_file = "${path.module}/../lambdas/read.py"
  output_path = "${path.module}/build/read.zip"
}

# --- Least-privilege IAM: the mirror image of the ingest role.
# This function can Scan one table and write its own logs — it cannot
# write, modify, or delete data. Separation of concerns, enforced by IAM. ---
resource "aws_iam_role" "read" {
  name               = "${var.project_name}-read-role"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

data "aws_iam_policy_document" "read_permissions" {
  statement {
    sid       = "ReadMoversTable"
    actions   = ["dynamodb:Scan"]
    resources = [aws_dynamodb_table.movers.arn]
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

resource "aws_iam_role_policy" "read" {
  name   = "${var.project_name}-read-policy"
  role   = aws_iam_role.read.id
  policy = data.aws_iam_policy_document.read_permissions.json
}

# --- The function ---
resource "aws_lambda_function" "read" {
  function_name = "${var.project_name}-read"
  role          = aws_iam_role.read.arn

  filename         = data.archive_file.read_zip.output_path
  source_code_hash = data.archive_file.read_zip.output_base64sha256

  runtime = "python3.12"
  handler = "read.handler"
  timeout = 10

  environment {
    variables = {
      TABLE_NAME = aws_dynamodb_table.movers.name
    }
  }
}
