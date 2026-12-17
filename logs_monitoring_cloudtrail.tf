# Make lambda function accept invokes from S3
resource "aws_lambda_permission" "allow-ctbucket-trigger" {
  count         = var.cloudtrail_bucket_id != "" ? 1 : 0
  statement_id  = "AllowExecutionFromCTBucket"
  action        = "lambda:InvokeFunction"
  function_name = local.forwarder_arn
  principal     = "s3.amazonaws.com"
  source_arn    = var.cloudtrail_bucket_arn

  depends_on = [aws_cloudformation_stack.datadog-forwarder]

  lifecycle {
    replace_triggered_by = [aws_cloudformation_stack.datadog-forwarder.id]
  }
}

# Tell S3 bucket to invoke DD lambda once an object is created/modified
resource "aws_s3_bucket_notification" "ctbucket-notification-dd-log" {
  count  = var.cloudtrail_bucket_id != "" ? 1 : 0
  bucket = var.cloudtrail_bucket_id

  lambda_function {
    lambda_function_arn = local.forwarder_arn
    events              = ["s3:ObjectCreated:*"]
  }

  depends_on = [aws_lambda_permission.allow-ctbucket-trigger, time_sleep.intake_mapping_propagation]

  lifecycle {
    replace_triggered_by = [aws_cloudformation_stack.datadog-forwarder.id]
  }
}
