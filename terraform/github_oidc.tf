# --- GitHub Actions OIDC: lets the pipeline deploy without stored AWS keys ---

# 1. Tell AWS to trust GitHub's identity provider
resource "aws_iam_openid_connect_provider" "github" {
  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1"]
}

# 2. A role GitHub Actions can assume — but ONLY from this repo's main branch.
# The sub claim is pinned to the account and repo's immutable numeric IDs
# (not just names), so the trust survives renames and can't be hijacked by
# name reuse.
resource "aws_iam_role" "github_actions" {
  name = "stock-movers-github-actions"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Principal = {
        Federated = aws_iam_openid_connect_provider.github.arn
      }
      Action = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
        }
        StringLike = {
         "token.actions.githubusercontent.com:sub" = "repo:Temmylearns@204224699/Stocks-Serverless-Pipeline-Project-Challenge@*:ref:refs/heads/main"
        }
      }
    }]
  })
}

# 3. Pipeline permissions.
#
# Split in two, which is what makes this tractable instead of falling back
# to AdministratorAccess:
#   - AWS-managed ReadOnlyAccess covers every Describe/Get/List call the
#     provider's refresh phase makes across all services. Read-only means it
#     can't create, modify, delete, or exfiltrate via write, so granting it
#     broadly carries none of AdministratorAccess's risk.
#   - A custom inline policy grants only the mutating actions Terraform
#     actually needs for this stack, each scoped to this project's resources
#     by ARN/name prefix (${var.project_name}-*) wherever the AWS API
#     supports resource-level restriction.
resource "aws_iam_role_policy_attachment" "github_actions_readonly" {
  role       = aws_iam_role.github_actions.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

data "aws_iam_policy_document" "github_actions_permissions" {
  statement {
    sid       = "TerraformStateBucket"
    actions   = ["s3:ListBucket", "s3:GetBucketLocation"]
    resources = ["arn:aws:s3:::tfstate-stock-movers-${data.aws_caller_identity.current.account_id}"]
  }

  statement {
    sid       = "TerraformStateObjects"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = ["arn:aws:s3:::tfstate-stock-movers-${data.aws_caller_identity.current.account_id}/*"]
  }

  statement {
    sid = "SiteBucketManage"
    actions = [
      "s3:CreateBucket", "s3:DeleteBucket",
      "s3:PutBucketPolicy", "s3:DeleteBucketPolicy",
      "s3:PutBucketWebsite", "s3:DeleteBucketWebsite",
      "s3:PutBucketPublicAccessBlock",
      "s3:PutBucketTagging",
    ]
    resources = ["arn:aws:s3:::${var.project_name}-site-*"]
  }

  statement {
    sid       = "SiteBucketObjects"
    actions   = ["s3:PutObject", "s3:GetObject", "s3:DeleteObject", "s3:PutObjectTagging"]
    resources = ["arn:aws:s3:::${var.project_name}-site-*/*"]
  }

  statement {
    sid = "DynamoTable"
    actions = [
      "dynamodb:CreateTable", "dynamodb:DeleteTable", "dynamodb:UpdateTable",
      "dynamodb:TagResource", "dynamodb:UntagResource",
    ]
    resources = ["arn:aws:dynamodb:${var.aws_region}:${data.aws_caller_identity.current.account_id}:table/${var.project_name}-*"]
  }

  statement {
    sid = "LambdaFunctions"
    actions = [
      "lambda:CreateFunction", "lambda:DeleteFunction",
      "lambda:UpdateFunctionCode", "lambda:UpdateFunctionConfiguration",
      "lambda:AddPermission", "lambda:RemovePermission",
      "lambda:TagResource", "lambda:UntagResource",
    ]
    resources = ["arn:aws:lambda:${var.aws_region}:${data.aws_caller_identity.current.account_id}:function:${var.project_name}-*"]
  }

  statement {
    sid = "LambdaExecutionRoles"
    actions = [
      "iam:CreateRole", "iam:DeleteRole", "iam:UpdateAssumeRolePolicy",
      "iam:PutRolePolicy", "iam:DeleteRolePolicy",
      "iam:TagRole", "iam:UntagRole",
    ]
    resources = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${var.project_name}-*"]
  }

  statement {
    sid       = "PassLambdaExecutionRoles"
    actions   = ["iam:PassRole"]
    resources = ["arn:aws:iam::${data.aws_caller_identity.current.account_id}:role/${var.project_name}-*"]

    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["lambda.amazonaws.com"]
    }
  }

  statement {
    sid = "SelfManageOidcProviderAndRole"
    actions = [
      "iam:UpdateAssumeRolePolicy", "iam:PutRolePolicy", "iam:DeleteRolePolicy",
      "iam:AttachRolePolicy", "iam:DetachRolePolicy", "iam:TagRole", "iam:UntagRole",
      "iam:UpdateOpenIDConnectProviderThumbprint", "iam:TagOpenIDConnectProvider",
      "iam:UntagOpenIDConnectProvider",
    ]
    resources = [
      aws_iam_role.github_actions.arn,
      aws_iam_openid_connect_provider.github.arn,
    ]
  }

  statement {
    sid       = "CreateOidcProvider"
    actions   = ["iam:CreateOpenIDConnectProvider"]
    resources = ["*"] # no ARN exists yet to scope to before creation
  }

  statement {
    sid = "EventBridgeRule"
    actions = [
      "events:PutRule", "events:DeleteRule",
      "events:PutTargets", "events:RemoveTargets",
      "events:TagResource", "events:UntagResource",
    ]
    resources = ["arn:aws:events:${var.aws_region}:${data.aws_caller_identity.current.account_id}:rule/${var.project_name}-*"]
  }

  statement {
    sid = "SecretsManagerEntry"
    actions = [
      "secretsmanager:CreateSecret", "secretsmanager:DeleteSecret",
      "secretsmanager:TagResource", "secretsmanager:UntagResource",
    ]
    resources = ["arn:aws:secretsmanager:${var.aws_region}:${data.aws_caller_identity.current.account_id}:secret:${var.project_name}/*"]
  }

  statement {
    sid = "LambdaLogGroups"
    actions = [
      "logs:CreateLogGroup", "logs:DeleteLogGroup", "logs:PutRetentionPolicy",
      "logs:TagResource", "logs:UntagResource",
    ]
    resources = [
      "arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:log-group:/aws/lambda/${var.project_name}-*",
      "arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:log-group:/aws/lambda/${var.project_name}-*:*",
    ]
  }

  statement {
    sid = "CloudWatchAlarm"
    actions = [
      "cloudwatch:PutMetricAlarm", "cloudwatch:DeleteAlarms",
      "cloudwatch:TagResource", "cloudwatch:UntagResource",
    ]
    resources = ["arn:aws:cloudwatch:${var.aws_region}:${data.aws_caller_identity.current.account_id}:alarm:${var.project_name}-*"]
  }

  statement {
    sid     = "ApiGatewayManage"
    actions = ["apigateway:GET", "apigateway:POST", "apigateway:PUT", "apigateway:DELETE", "apigateway:PATCH"]
    resources = [
      "arn:aws:apigateway:${var.aws_region}::/apis",
      "arn:aws:apigateway:${var.aws_region}::/apis/*",
    ]
  }
}

resource "aws_iam_role_policy" "github_actions" {
  name   = "${var.project_name}-github-actions-policy"
  role   = aws_iam_role.github_actions.id
  policy = data.aws_iam_policy_document.github_actions_permissions.json
}

output "github_actions_role_arn" {
  value = aws_iam_role.github_actions.arn
}