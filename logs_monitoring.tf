locals {
  forwarder_api_key_set = nonsensitive(var.datadog_api_key != null && var.datadog_api_key != "")
  # Known at plan for key-based callers even when the key itself is not.
  create_forwarder_api_key_secret = var.forwarder_keyless ? local.forwarder_api_key_set : true

  forwarder_template_version = try([for part in split(".", var.dd_forwarder_template_version) : tonumber(part)], [0, 0, 0])
  # Workload Identity Federation (DdOrgUuid) first shipped in Forwarder 5.4.21.
  forwarder_supports_keyless = length(local.forwarder_template_version) == 3 && (
    local.forwarder_template_version[0] * 1000000 + local.forwarder_template_version[1] * 1000 + local.forwarder_template_version[2]
  ) >= 5004021
}

data "datadog_current_user" "forwarder_org" {
  count = var.forwarder_keyless ? 1 : 0
}

resource "aws_cloudformation_stack" "datadog-forwarder" {
  name         = "${local.stack_prefix}datadog-forwarder"
  capabilities = ["CAPABILITY_IAM", "CAPABILITY_NAMED_IAM", "CAPABILITY_AUTO_EXPAND"]
  parameters = merge(
    {
      DdTags         = "namespace:${var.namespace},env:${var.env}"
      DdSite         = var.dd_forwarder_dd_site
      ExcludeAtMatch = var.log_exclude_at_match
      FunctionName   = "${local.stack_prefix}datadog-forwarder"
      MemorySize     = var.dd_forwarder_memory_size
    },
    local.create_forwarder_api_key_secret ? {
      DdApiKeySecretArn = aws_secretsmanager_secret.datadog_api_key[0].arn
      DdApiKey          = "dummy-value"
    } : {},
    var.forwarder_keyless ? {
      DdOrgUuid = data.datadog_current_user.forwarder_org[0].org_id
    } : {},
  )
  template_url = "https://datadog-cloudformation-template.s3.amazonaws.com/aws/forwarder/${var.dd_forwarder_template_version}.yaml"
  tags         = merge(local.default_tags, var.tags)

  lifecycle {
    ignore_changes = [
      parameters["DdApiKey"]
    ]

    precondition {
      condition     = var.forwarder_keyless || local.forwarder_api_key_set
      error_message = "Set datadog_api_key, or set forwarder_keyless to true."
    }

    precondition {
      condition     = !var.forwarder_keyless || local.forwarder_supports_keyless
      error_message = "forwarder_keyless needs dd_forwarder_template_version 5.4.21 or later, as MAJOR.MINOR.PATCH."
    }
  }
}

# Keeps a dropped key's secret until the stack stops reading it. OpenTofu takes
# create_before_destroy for a removed instance from state, so an earlier 5.x
# apply must have recorded it.
resource "aws_secretsmanager_secret" "datadog_api_key" {
  count       = local.create_forwarder_api_key_secret ? 1 : 0
  name_prefix = "${local.stack_prefix}datadog-api-key"
  description = "Datadog API Key"
  tags        = merge(local.default_tags, var.tags)

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_secretsmanager_secret_version" "datadog_api_key" {
  count         = local.create_forwarder_api_key_secret ? 1 : 0
  secret_id     = aws_secretsmanager_secret.datadog_api_key[0].id
  secret_string = var.datadog_api_key
}

moved {
  from = aws_secretsmanager_secret.datadog_api_key
  to   = aws_secretsmanager_secret.datadog_api_key[0]
}

moved {
  from = aws_secretsmanager_secret_version.datadog_api_key
  to   = aws_secretsmanager_secret_version.datadog_api_key[0]
}

# Without a stored key the Forwarder cannot start until this mapping exists, so
# the module's triggers and its Forwarder ARN output depend on it.
resource "datadog_aws_wif_intake_mapping" "forwarder" {
  count       = var.forwarder_keyless && var.create_forwarder_intake_mapping ? 1 : 0
  arn_pattern = "arn:aws:sts::${data.aws_caller_identity.current.account_id}:assumed-role/${aws_cloudformation_stack.datadog-forwarder.outputs.ForwarderRoleName}/*"

  # Datadog verifies the caller through the account's AWS integration.
  depends_on = [datadog_integration_aws_account.core]

  lifecycle {
    # Stack outputs go unknown on every stack update and arn_pattern forces
    # replacement; the role only changes when the stack is replaced.
    ignore_changes       = [arn_pattern]
    replace_triggered_by = [aws_cloudformation_stack.datadog-forwarder.id]
  }
}
