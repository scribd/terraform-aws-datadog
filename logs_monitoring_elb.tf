# Make lambda function accept invokes from S3
resource "aws_lambda_permission" "allow-elblog-trigger" {
  count         = var.create_elb_logs_bucket ? 1 : 0
  statement_id  = "AllowExecutionFromELBLogBucket"
  action        = "lambda:InvokeFunction"
  function_name = local.forwarder_arn
  principal     = "s3.amazonaws.com"
  source_arn    = aws_s3_bucket.elb_logs[0].arn

  depends_on = [aws_cloudformation_stack.datadog-forwarder]

  lifecycle {
    replace_triggered_by = [aws_cloudformation_stack.datadog-forwarder.id]
  }
}

# Tell S3 bucket to invoke DD lambda once an object is created/modified
resource "aws_s3_bucket_notification" "elblog-notification-dd-log" {
  count  = var.create_elb_logs_bucket ? 1 : 0
  bucket = aws_s3_bucket.elb_logs[0].id

  lambda_function {
    lambda_function_arn = local.forwarder_arn
    events              = ["s3:ObjectCreated:*"]
  }

  depends_on = [aws_lambda_permission.allow-elblog-trigger, time_sleep.intake_mapping_propagation]

  lifecycle {
    replace_triggered_by = [aws_cloudformation_stack.datadog-forwarder.id]
  }
}

data "aws_caller_identity" "current" {}

locals {
  elb_logs_s3_bucket = "${var.elb_logs_bucket_prefix}-${var.namespace}-${var.env}-elb-logs"
}

# Grants the ELB log delivery service principal write access, replacing the
# legacy per-region ELB service account (aws_elb_service_account). Delivery is
# limited to this account's load balancers via the AWSLogs/<account-id>/ path,
# with or without a user-configured log prefix in front of it.
# https://docs.aws.amazon.com/elasticloadbalancing/latest/application/enable-access-logging.html
data "aws_iam_policy_document" "elb_logs" {
  statement {
    actions = [
      "s3:PutObject"
    ]
    resources = [
      "arn:${data.aws_partition.current.partition}:s3:::${local.elb_logs_s3_bucket}/AWSLogs/${data.aws_caller_identity.current.account_id}/*",
      "arn:${data.aws_partition.current.partition}:s3:::${local.elb_logs_s3_bucket}/*/AWSLogs/${data.aws_caller_identity.current.account_id}/*",
    ]
    principals {
      type        = "Service"
      identifiers = ["logdelivery.elasticloadbalancing.amazonaws.com"]
    }
    effect = "Allow"
  }
}

resource "aws_s3_bucket" "elb_logs" {
  count  = var.create_elb_logs_bucket ? 1 : 0
  bucket = local.elb_logs_s3_bucket
  tags   = merge(local.default_tags, var.tags)

}

resource "aws_s3_bucket_policy" "elb_logs" {
  count  = var.create_elb_logs_bucket ? 1 : 0
  bucket = aws_s3_bucket.elb_logs[0].id
  policy = data.aws_iam_policy_document.elb_logs.json
}

resource "aws_s3_bucket_lifecycle_configuration" "elb_logs" {
  count  = var.create_elb_logs_bucket ? 1 : 0
  bucket = aws_s3_bucket.elb_logs[0].id

  # Remove old versions of images after 15 days
  rule {
    id = "log"
    transition {
      days          = 30
      storage_class = "STANDARD_IA" # or "ONEZONE_IA"
    }

    transition {
      days          = 60
      storage_class = "GLACIER"
    }

    expiration {
      days = 365 # store logs for one year
    }
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "elb_logs" {
  count  = var.create_elb_logs_bucket ? 1 : 0
  bucket = aws_s3_bucket.elb_logs[0].id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}
