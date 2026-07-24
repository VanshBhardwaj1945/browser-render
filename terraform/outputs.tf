output "function_url" {
  value = aws_lambda_function_url.render.function_url
}

output "github_deploy_role_arn" {
  description = "goes into the repo's AWS_DEPLOY_ROLE_ARN actions secret"
  value       = aws_iam_role.github_deploy.arn
}
