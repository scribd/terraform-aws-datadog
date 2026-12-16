mock_provider "aws" {
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
    }
  }
}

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
      DatadogForwarderArn = "arn:aws:lambda:us-east-2:123456789012:function:example-datadog-forwarder"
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
