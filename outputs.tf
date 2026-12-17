output "datadog_logs_monitoring_lambda_function_name" {
  value      = local.forwarder_arn
  depends_on = [aws_cloudformation_stack.datadog-forwarder, time_sleep.intake_mapping_propagation]
}
output "datadog_iam_role" {
  value = var.enable_datadog_aws_integration ? aws_iam_role.datadog-integration[0].name : ""
}
output "datadog_forwarder_role_name" {
  description = "Execution role of the Forwarder. An intake mapping for arn:aws:sts::<account-id>:assumed-role/<role-name>/* lets it run with forwarder_keyless. Null for Forwarder templates before 5.4.21."
  value       = try(aws_cloudformation_stack.datadog-forwarder.outputs.ForwarderRoleName, null)
}
