# log group made explicitly (not auto-created) so we control retention + can
# scope the exec role's IAM to exactly this ARN
resource "aws_cloudwatch_log_group" "render" {
  name              = "/aws/lambda/${var.project}"
  retention_in_days = var.log_retention_days
}

# private artifacts bucket: the chromium zip (68MB) exceeds lambda's ~67MB
# direct-upload cap, so the layer publishes via S3 (limit 250MB that way)
resource "aws_s3_bucket" "artifacts" {
  bucket = "${var.project}-artifacts-${data.aws_caller_identity.current.account_id}" # names are global; account id dedups
}

resource "aws_s3_bucket_public_access_block" "artifacts" {
  bucket                  = aws_s3_bucket.artifacts.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_object" "chromium_layer" {
  bucket = aws_s3_bucket.artifacts.id
  key    = "layers/chromium-layer.zip"
  source = "${path.module}/../dist/chromium-layer.zip"
  etag   = filemd5("${path.module}/../dist/chromium-layer.zip")
}

# prebuilt @sparticuz/chromium layer (fetched by scripts/fetch-layer.sh)
resource "aws_lambda_layer_version" "chromium" {
  layer_name               = "${var.project}-chromium"
  s3_bucket                = aws_s3_bucket.artifacts.id
  s3_key                   = aws_s3_object.chromium_layer.key
  source_code_hash         = filebase64sha256("${path.module}/../dist/chromium-layer.zip")
  compatible_runtimes      = ["nodejs22.x"]
  compatible_architectures = ["x86_64"] # our chromium build is x86_64
}

resource "aws_lambda_function" "render" {
  function_name    = var.project
  role             = aws_iam_role.lambda_exec.arn
  runtime          = "nodejs22.x"
  architectures    = ["x86_64"]
  handler          = "index.handler"
  filename         = "${path.module}/../dist/function.zip"
  source_code_hash = filebase64sha256("${path.module}/../dist/function.zip")
  layers           = [aws_lambda_layer_version.chromium.arn]

  memory_size = 2048 # chromium wants headroom; more MB = more CPU on lambda
  timeout     = 30   # render time cap (SSRF/time-cap story, day 3 tightens further)

  # cost guard: caps parallel chromiums so a bug/abuse can't fan out the bill
  reserved_concurrent_executions = 5

  environment {
    variables = {
      RENDER_SECRET    = var.render_secret
      BLOCKLIST_BUCKET = aws_s3_bucket.artifacts.id   # reputation list loaded on cold start
      BLOCKLIST_KEY    = local.blocklist_key
    }
  }

  depends_on = [aws_cloudwatch_log_group.render]
}

# public HTTPS endpoint. authorization_type NONE because auth (internal phase)
# is the shared-secret header checked in-code — the CF worker can't sigv4-sign
# easily; phase 2 revisits with per-key auth
resource "aws_lambda_function_url" "render" {
  function_name      = aws_lambda_function.render.function_name
  authorization_type = "NONE"
}
