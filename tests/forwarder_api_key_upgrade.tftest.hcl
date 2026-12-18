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
}

mock_provider "time" {}

mock_provider "datadog" {
  mock_data "datadog_current_user" {
    defaults = {
      org_id = "00000000-0000-0000-0000-000000000000"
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

run "api_key_only" {
  command = apply

  variables {
    datadog_api_key = "0123456789abcdef0123456789abcdef"
  }

  override_resource {
    target = aws_cloudformation_stack.datadog-forwarder
    values = {
      outputs = {}
    }
  }

  assert {
    condition     = aws_cloudformation_stack.datadog-forwarder.parameters["DdApiKeySecretArn"] == aws_secretsmanager_secret.datadog_api_key[0].arn
    error_message = "The stack must read the key from the module's secret."
  }
  assert {
    condition     = aws_cloudformation_stack.datadog-forwarder.parameters["DdApiKey"] == "****"
    error_message = "DdApiKey must be the masked value CloudFormation reads back, so plans stay clean and old templates still get one."
  }
  assert {
    condition     = !contains(keys(aws_cloudformation_stack.datadog-forwarder.parameters), "DdOrgUuid") && length(datadog_aws_wif_intake_mapping.forwarder) == 0
    error_message = "Nothing keyless without forwarder_keyless."
  }
  assert {
    condition     = output.datadog_forwarder_role_name == null
    error_message = "Templates without a ForwarderRoleName output must give a null role name."
  }
  assert {
    condition     = length(time_sleep.intake_mapping_propagation) == 0
    error_message = "Key-based callers must not wait for an intake mapping."
  }
}

run "keyless_keeping_the_key" {
  command = apply

  variables {
    datadog_api_key               = "0123456789abcdef0123456789abcdef"
    forwarder_keyless             = true
    dd_forwarder_template_version = "5.4.21"
  }

  override_resource {
    target = aws_cloudformation_stack.datadog-forwarder
    values = {
      outputs = {
        ForwarderRoleName = "example-ForwarderRole-ABC123"
      }
    }
  }

  assert {
    condition     = aws_cloudformation_stack.datadog-forwarder.parameters["DdApiKeySecretArn"] == aws_secretsmanager_secret.datadog_api_key[0].arn
    error_message = "With forwarder_keyless, the key must still reach the stack as its fallback secret."
  }
  assert {
    condition     = aws_cloudformation_stack.datadog-forwarder.parameters["DdOrgUuid"] == "00000000-0000-0000-0000-000000000000"
    error_message = "DdOrgUuid must be passed alongside the fallback key."
  }
  assert {
    condition     = length(datadog_aws_wif_intake_mapping.forwarder) == 1
    error_message = "Keyless with a fallback key still needs the intake mapping."
  }
  assert {
    condition     = time_sleep.intake_mapping_propagation[0].create_duration == "0s"
    error_message = "With a fallback key, the apply must not wait for the mapping."
  }
}

run "keyless_after_dropping_the_key" {
  command = apply

  variables {
    forwarder_keyless             = true
    dd_forwarder_template_version = "5.4.21"
  }

  override_resource {
    target = aws_cloudformation_stack.datadog-forwarder
    values = {
      outputs = {
        ForwarderRoleName = "example-ForwarderRole-ABC123"
      }
    }
  }

  assert {
    condition     = length(aws_secretsmanager_secret.datadog_api_key) == 0 && !contains(keys(aws_cloudformation_stack.datadog-forwarder.parameters), "DdApiKeySecretArn")
    error_message = "Dropping the key must remove the module's secret and the stack's reference to it."
  }
  assert {
    condition     = !contains(keys(aws_cloudformation_stack.datadog-forwarder.parameters), "DdApiKey")
    error_message = "Dropping the key must remove DdApiKey too, or 5.4.21 stores it as a fallback key of its own."
  }
  assert {
    condition     = time_sleep.intake_mapping_propagation[0].create_duration == "10m"
    error_message = "Without a fallback key, the propagation wait must be ten minutes."
  }
}
