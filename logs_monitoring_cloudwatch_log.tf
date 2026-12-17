resource "aws_cloudwatch_log_subscription_filter" "test_lambdafunction_logfilter" {
  for_each        = { for lg in var.cloudwatch_log_groups : lg => lg }
  name            = "${each.value}-filter"
  log_group_name  = each.value
  filter_pattern  = ""
  destination_arn = local.forwarder_arn
  distribution    = "Random"

  depends_on = [aws_cloudformation_stack.datadog-forwarder, time_sleep.intake_mapping_propagation]

  lifecycle {
    replace_triggered_by = [aws_cloudformation_stack.datadog-forwarder.id]
  }
}

resource "aws_lambda_permission" "allow_cloudwatch_logs_to_call_dd_lambda_handler" {
  for_each      = { for lg in local.log_groups_to_use : lg => lg }
  statement_id  = "${substr(replace(replace(each.value, "/aws/lambda", ""), "/", "_"), 1, 67)}-CW"
  action        = "lambda:InvokeFunction"
  function_name = local.forwarder_arn
  principal     = "logs.${data.aws_region.current.name}.amazonaws.com"
  source_arn = (length(var.log_group_prefixes) > 0 ?
    "arn:${data.aws_partition.current.partition}:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:log-group:${each.value}*" :
  "arn:${data.aws_partition.current.partition}:logs:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:log-group:${each.value}:*")

  depends_on = [aws_cloudformation_stack.datadog-forwarder]

  lifecycle {
    replace_triggered_by = [aws_cloudformation_stack.datadog-forwarder.id]
  }
}
