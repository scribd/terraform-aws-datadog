mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
    }
  }

  mock_data "aws_region" {
    defaults = {
      name = "us-east-2"
    }
  }

  mock_data "aws_partition" {
    defaults = {
      partition = "aws"
    }
  }

  mock_resource "aws_iam_policy" {
    defaults = {
      arn = "arn:aws:iam::123456789012:policy/example"
    }
  }
}

mock_provider "time" {}

mock_provider "datadog" {
  mock_data "datadog_current_user" {
    defaults = {
      org_id = "00000000-0000-0000-0000-000000000000"
    }
  }
}

override_resource {
  target = aws_cloudformation_stack.datadog-forwarder
  values = {
    outputs = {
      DatadogForwarderArn = "arn:aws:lambda:us-east-2:123456789012:function:example-stack-output-decoy"
      ForwarderRoleName   = "example-ForwarderRole-ABC123"
    }
  }
}

variables {
  enable_datadog_aws_integration = false
  create_elb_logs_bucket         = false
  namespace                      = "example"
  env                            = "test"
  cloudwatch_log_groups          = ["/aws/lambda/example"]
}

run "keyless_only_stores_no_key" {
  command = apply

  variables {
    forwarder_keyless             = true
    dd_forwarder_template_version = "5.4.21"
    aws_region                    = "eu-west-1"
    aws_account_id                = "000000000000"
  }

  assert {
    condition     = length(aws_secretsmanager_secret.datadog_api_key) == 0 && length(aws_secretsmanager_secret_version.datadog_api_key) == 0
    error_message = "Keyless without a key must create no key secret."
  }
  assert {
    condition = (
      !contains(keys(aws_cloudformation_stack.datadog-forwarder.parameters), "DdApiKeySecretArn")
      && !contains(keys(aws_cloudformation_stack.datadog-forwarder.parameters), "DdApiKey")
    )
    error_message = "Keyless without a key must pass no key parameters, so the template creates no secret."
  }
  assert {
    condition     = aws_cloudformation_stack.datadog-forwarder.template_url == "https://datadog-cloudformation-template.s3.amazonaws.com/aws/forwarder/5.4.21.yaml"
    error_message = "Commercial stacks must load Datadog's commercial template."
  }
  assert {
    condition     = aws_cloudformation_stack.datadog-forwarder.parameters["DdOrgUuid"] == "00000000-0000-0000-0000-000000000000"
    error_message = "DdOrgUuid must come from the provider's organization."
  }
  assert {
    condition     = datadog_aws_wif_intake_mapping.forwarder[0].arn_pattern == "arn:aws:sts::123456789012:assumed-role/example-ForwarderRole-ABC123/*"
    error_message = "The intake mapping must cover the Forwarder role's sessions."
  }
  assert {
    condition     = output.datadog_forwarder_role_name == "example-ForwarderRole-ABC123"
    error_message = "The role name output must come from the stack."
  }
  assert {
    condition     = time_sleep.intake_mapping_propagation[0].create_duration == "10m"
    error_message = "The propagation wait must stay at ten minutes; tftest cannot assert the triggers' dependency on it."
  }
  assert {
    condition = (
      aws_cloudwatch_log_subscription_filter.test_lambdafunction_logfilter["/aws/lambda/example"].destination_arn == "arn:aws:lambda:us-east-2:123456789012:function:example-test-datadog-forwarder"
      && output.datadog_logs_monitoring_lambda_function_name == "arn:aws:lambda:us-east-2:123456789012:function:example-test-datadog-forwarder"
      && output.datadog_logs_monitoring_lambda_function_name != aws_cloudformation_stack.datadog-forwarder.outputs.DatadogForwarderArn
    )
    error_message = "Subscriptions and the output must use the plan-time Forwarder ARN, not the stack output."
  }
  assert {
    condition = (
      aws_lambda_permission.allow_cloudwatch_logs_to_call_dd_lambda_handler["/aws/lambda/example"].source_arn == "arn:aws:logs:us-east-2:123456789012:log-group:/aws/lambda/example:*"
      && aws_lambda_permission.allow_cloudwatch_logs_to_call_dd_lambda_handler["/aws/lambda/example"].principal == "logs.us-east-2.amazonaws.com"
    )
    error_message = "Log permissions must take region and account from the provider, not the aws_region and aws_account_id inputs."
  }
}

run "keyless_mapping_managed_elsewhere" {
  command = apply

  variables {
    forwarder_keyless               = true
    create_forwarder_intake_mapping = false
    dd_forwarder_template_version   = "5.4.21"
  }

  assert {
    condition     = length(datadog_aws_wif_intake_mapping.forwarder) == 0
    error_message = "create_forwarder_intake_mapping = false must leave the mapping to the caller."
  }
  assert {
    condition     = length(time_sleep.intake_mapping_propagation) == 0
    error_message = "Without a module-created mapping there is nothing to wait for."
  }
}

run "keyless_rejects_old_template" {
  command = plan

  variables {
    forwarder_keyless             = true
    dd_forwarder_template_version = "5.4.20"
  }

  expect_failures = [aws_cloudformation_stack.datadog-forwarder]
}

run "requires_key_or_keyless" {
  command = plan

  expect_failures = [aws_cloudformation_stack.datadog-forwarder]
}

run "keyless_rejects_non_numeric_template" {
  command = plan

  variables {
    forwarder_keyless             = true
    dd_forwarder_template_version = "latest"
  }

  expect_failures = [aws_cloudformation_stack.datadog-forwarder]
}

run "keyless_with_key_and_mapping_elsewhere" {
  command = apply

  variables {
    forwarder_keyless               = true
    create_forwarder_intake_mapping = false
    dd_forwarder_template_version   = "5.4.21"
    datadog_api_key                 = "0123456789abcdef0123456789abcdef"
  }

  assert {
    condition     = length(aws_secretsmanager_secret.datadog_api_key) == 1 && length(datadog_aws_wif_intake_mapping.forwarder) == 0
    error_message = "A fallback key with the mapping managed elsewhere keeps the secret and creates no mapping."
  }
  assert {
    condition = (
      aws_cloudformation_stack.datadog-forwarder.parameters["DdApiKeySecretArn"] == aws_secretsmanager_secret.datadog_api_key[0].arn
      && contains(keys(aws_cloudformation_stack.datadog-forwarder.parameters), "DdOrgUuid")
    )
    error_message = "The fallback key must reach the stack alongside DdOrgUuid."
  }
}

run "govcloud_arns_follow_partition" {
  command = apply

  variables {
    datadog_api_key = "0123456789abcdef0123456789abcdef"
  }

  override_data {
    target = data.aws_partition.current
    values = {
      partition = "aws-us-gov"
    }
  }

  override_data {
    target = data.aws_region.current
    values = {
      name = "us-gov-west-1"
    }
  }

  assert {
    condition = (
      output.datadog_logs_monitoring_lambda_function_name == "arn:aws-us-gov:lambda:us-gov-west-1:123456789012:function:example-test-datadog-forwarder"
      && aws_lambda_permission.allow_cloudwatch_logs_to_call_dd_lambda_handler["/aws/lambda/example"].source_arn == "arn:aws-us-gov:logs:us-gov-west-1:123456789012:log-group:/aws/lambda/example:*"
      && aws_lambda_permission.allow_cloudwatch_logs_to_call_dd_lambda_handler["/aws/lambda/example"].principal == "logs.us-gov-west-1.amazonaws.com"
      && alltrue([for r in data.aws_iam_policy_document.elb_logs.statement[0].resources : startswith(r, "arn:aws-us-gov:s3:::")])
    )
    error_message = "Every ARN the module builds must carry the provider's partition."
  }
  assert {
    condition     = aws_cloudformation_stack.datadog-forwarder.template_url == "https://datadog-cloudformation-template-us-gov.s3.us-gov-west-1.amazonaws.com/aws/forwarder/3.100.0.yaml"
    error_message = "GovCloud stacks must load Datadog's GovCloud template."
  }
}

run "govcloud_prefix_permissions_follow_partition" {
  command = plan

  variables {
    datadog_api_key    = "0123456789abcdef0123456789abcdef"
    log_group_prefixes = ["/aws/lambda/example"]
  }

  override_data {
    target = data.aws_partition.current
    values = {
      partition = "aws-us-gov"
    }
  }

  override_data {
    target = data.aws_region.current
    values = {
      name = "us-gov-west-1"
    }
  }

  assert {
    condition     = aws_lambda_permission.allow_cloudwatch_logs_to_call_dd_lambda_handler["/aws/lambda/example"].source_arn == "arn:aws-us-gov:logs:us-gov-west-1:123456789012:log-group:/aws/lambda/example*"
    error_message = "Prefix permissions must carry the provider's partition."
  }
}

run "integration_rejects_non_commercial_partition" {
  command = plan

  variables {
    enable_datadog_aws_integration = true
    datadog_api_key                = "0123456789abcdef0123456789abcdef"
  }

  override_data {
    target = data.aws_partition.current
    values = {
      partition = "aws-us-gov"
    }
  }

  expect_failures = [datadog_integration_aws_account.core]
}

run "keyless_rejects_non_commercial_partition" {
  command = plan

  variables {
    forwarder_keyless             = true
    dd_forwarder_template_version = "5.4.21"
  }

  override_data {
    target = data.aws_partition.current
    values = {
      partition = "aws-us-gov"
    }
  }

  expect_failures = [aws_cloudformation_stack.datadog-forwarder]
}

run "integration_uses_provider_account" {
  command = plan

  variables {
    enable_datadog_aws_integration = true
    datadog_api_key                = "0123456789abcdef0123456789abcdef"
    aws_account_id                 = "000000000000"
  }

  assert {
    condition     = datadog_integration_aws_account.core[0].aws_account_id == "123456789012"
    error_message = "The integration must use the provider's account, not the aws_account_id input."
  }
}
