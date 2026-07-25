# --- reputation blocklist: a scheduled ("cron") lambda pulls a malware-domain
# feed and writes it to S3; the render lambda loads it on cold start and refuses
# to render listed hosts. This is an ABUSE filter, distinct from the SSRF guard.
# Storage choice: S3 blob loaded into memory (not DynamoDB) so the render hot path
# does zero network calls — the list is checked in-process. ---

locals {
  blocklist_key = "blocklist/malware-domains.json"
}

# the cron function's own role — write ONLY the blocklist object, plus its logs
resource "aws_iam_role" "blocklist_exec" {
  name = "${var.project}-blocklist-exec"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "lambda.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_cloudwatch_log_group" "blocklist" {
  name              = "/aws/lambda/${var.project}-blocklist-refresh"
  retention_in_days = var.log_retention_days
}

resource "aws_iam_role_policy" "blocklist_exec" {
  name = "write-blocklist-and-logs"
  role = aws_iam_role.blocklist_exec.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = "${aws_cloudwatch_log_group.blocklist.arn}:*"
      },
      {
        Effect   = "Allow"
        Action   = "s3:PutObject"
        Resource = "${aws_s3_bucket.artifacts.arn}/${local.blocklist_key}"
      }
    ]
  })
}

resource "aws_lambda_function" "blocklist_refresh" {
  function_name    = "${var.project}-blocklist-refresh"
  role             = aws_iam_role.blocklist_exec.arn
  runtime          = "nodejs22.x"
  architectures    = ["x86_64"]
  handler          = "blocklist-refresh.handler"
  filename         = "${path.module}/../dist/blocklist-refresh.zip"
  source_code_hash = filebase64sha256("${path.module}/../dist/blocklist-refresh.zip")
  timeout          = 60
  memory_size      = 256

  environment {
    variables = {
      BLOCKLIST_BUCKET = aws_s3_bucket.artifacts.id
      BLOCKLIST_KEY    = local.blocklist_key
    }
  }

  depends_on = [aws_cloudwatch_log_group.blocklist]
}

# schedule: refresh the list every 6 hours (≈ Cloudflare cron trigger)
resource "aws_cloudwatch_event_rule" "blocklist_refresh" {
  name                = "${var.project}-blocklist-refresh"
  schedule_expression = "rate(6 hours)"
}

resource "aws_cloudwatch_event_target" "blocklist_refresh" {
  rule = aws_cloudwatch_event_rule.blocklist_refresh.name
  arn  = aws_lambda_function.blocklist_refresh.arn
}

# EventBridge needs explicit permission to invoke the function
resource "aws_lambda_permission" "blocklist_refresh_events" {
  statement_id  = "AllowEventBridge"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.blocklist_refresh.function_name
  principal     = "events.amazonaws.com"
  source_arn    = aws_cloudwatch_event_rule.blocklist_refresh.arn
}
