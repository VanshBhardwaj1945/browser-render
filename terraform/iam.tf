# --- execution role: the identity the Lambda RUNS AS (≈ Azure managed identity) ---
# trust policy: only the Lambda service can assume it
resource "aws_iam_role" "lambda_exec" {
  name = "${var.project}-exec"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

# least privilege: this function can write its own logs and NOTHING else.
# no s3, no dynamo, no network APIs — a compromised renderer gets almost nothing.
resource "aws_iam_role_policy" "lambda_logs" {
  name = "logs-only"
  role = aws_iam_role.lambda_exec.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
      Resource = "${aws_cloudwatch_log_group.render.arn}:*"
    }]
  })
}
