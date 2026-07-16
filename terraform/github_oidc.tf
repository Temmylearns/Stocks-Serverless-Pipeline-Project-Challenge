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
          "token.actions.githubusercontent.com:sub" = "repo:Temmylearns@204224699/stocks-serverless-pipeline@1301931124:ref:refs/heads/main"
        }
      }
    }]
  })
}

# 3. Pipeline permissions.
#
# Deliberate tradeoff: authentication here is enterprise-grade (OIDC,
# short-lived tokens, no stored secrets, trust pinned to one repo + branch),
# but authorization uses AdministratorAccess for development velocity.
#
# A fully scoped least-privilege policy for this role was drafted (see git
# history) covering DynamoDB, Lambda, IAM, EventBridge, Secrets Manager,
# CloudWatch, API Gateway, and S3 with resource-level ARNs. It was shelved
# because the Terraform AWS provider's refresh phase performs undocumented
# read calls that surface one AccessDenied at a time; iterating to a complete
# policy is the documented next step for production hardening.
resource "aws_iam_role_policy_attachment" "github_actions_admin" {
  role       = aws_iam_role.github_actions.name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

output "github_actions_role_arn" {
  value = aws_iam_role.github_actions.arn
}