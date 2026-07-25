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

# least privilege: logs + READ-ONLY on the single blocklist object. still no write
# anywhere, no other s3 keys — a compromised renderer can read one public-data file
# and write its own logs, nothing more.
resource "aws_iam_role_policy" "lambda_logs" {
  name = "logs-and-blocklist-read"
  role = aws_iam_role.lambda_exec.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.render.arn}:*"
      },
      {
        Effect   = "Allow"
        Action   = "s3:GetObject"
        Resource = "${aws_s3_bucket.artifacts.arn}/${local.blocklist_key}"
      }
    ]
  })
}
