# --- keyless CI: GitHub Actions federates into AWS via OIDC (≈ Entra workload
# identity federation on the portfolio site). zero static AWS keys in GitHub. ---
resource "aws_iam_openid_connect_provider" "github" {
  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = [ # unused by AWS for github since 2023, but the field is required
    "6938fd4d98bab03faadb97b34396831e3780aea1",
    "1c58a3a8518e8759bf075b76b750d4f2df264fcd",
  ]
}

resource "aws_iam_role" "github_deploy" {
  name = "${var.project}-github-deploy"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.github.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = { "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com" }
        # only main branch of THIS repo can assume — no PRs, no forks.
        # the "*" after owner and repo tolerate GitHub's numeric-ID decoration in
        # the sub (repo:owner@<ownerid>/repo@<repoid>:...) while staying pinned to
        # this exact owner/repo prefix and the main branch. NOT a wildcard on refs.
        StringLike = { "token.actions.githubusercontent.com:sub" = "repo:${replace(var.github_repo, "/", "*/")}*:ref:refs/heads/main" }
      }
    }]
  })
}

# CI can update THIS function's code. nothing else — infra changes stay local via terraform
resource "aws_iam_role_policy" "github_deploy" {
  name = "update-function-code"
  role = aws_iam_role.github_deploy.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["lambda:UpdateFunctionCode", "lambda:GetFunction"]
      Resource = aws_lambda_function.render.arn
    }]
  })
}
