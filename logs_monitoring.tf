locals {
  forwarder_function_name = "${local.stack_prefix}datadog-forwarder"
  # Known at plan, unlike stack outputs. Replacing the stack drops the function's
  # resource policy, so its users set replace_triggered_by on the stack. `name`
  # works on AWS provider 5.x and 6.x; 6.x deprecates it for `region`.
  forwarder_arn = "arn:${data.aws_partition.current.partition}:lambda:${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}:function:${local.forwarder_function_name}"

  # Datadog publishes GovCloud templates from a separate bucket.
  forwarder_template_base_url = data.aws_partition.current.partition == "aws-us-gov" ? "https://datadog-cloudformation-template-us-gov.s3.us-gov-west-1.amazonaws.com" : "https://datadog-cloudformation-template.s3.amazonaws.com"

  forwarder_api_key_set = nonsensitive(var.datadog_api_key != null && var.datadog_api_key != "")
  # Known at plan for key-based callers even when the key itself is not.
  create_forwarder_api_key_secret = var.forwarder_keyless ? local.forwarder_api_key_set : true

  forwarder_template_version = try([for part in split(".", var.dd_forwarder_template_version) : tonumber(part)], [0, 0, 0])
  # Workload Identity Federation (DdOrgUuid) first shipped in Forwarder 5.4.21.
  forwarder_template_version_number = length(local.forwarder_template_version) == 3 ? (
    local.forwarder_template_version[0] * 1000000 + local.forwarder_template_version[1] * 1000 + local.forwarder_template_version[2]
  ) : 0
  forwarder_supports_keyless = local.forwarder_template_version_number >= 5004021

  # An empty element would join to "", which the template reads as every resource.
  forwarder_sqs_queue_arns = distinct(compact(var.forwarder_sqs_queue_arns))
  forwarder_kms_key_arns   = distinct(compact(var.forwarder_kms_key_arns))
  forwarder_listed_buckets = distinct(compact([for arn in var.forwarder_s3_bucket_arns : trimsuffix(arn, "/*")]))

  scope_forwarder_sqs = var.forwarder_restrict_resource_access || length(local.forwarder_sqs_queue_arns) > 0
  scope_forwarder_s3  = var.forwarder_restrict_resource_access || length(local.forwarder_listed_buckets) > 0
  scope_forwarder_kms = var.forwarder_restrict_resource_access || length(local.forwarder_kms_key_arns) > 0

  # The template grants every resource for an empty list, so scoping to nothing
  # passes one ARN that names nothing.
  forwarder_arn_prefix    = "arn:${data.aws_partition.current.partition}"
  forwarder_account_scope = "${data.aws_region.current.name}:${data.aws_caller_identity.current.account_id}"
  forwarder_readable_buckets = distinct(concat(
    local.forwarder_listed_buckets,
    var.create_elb_logs_bucket ? ["${local.forwarder_arn_prefix}:s3:::${local.elb_logs_s3_bucket}"] : [],
    var.cloudtrail_bucket_id != "" ? ["${local.forwarder_arn_prefix}:s3:::${var.cloudtrail_bucket_id}"] : [],
  ))
  forwarder_resource_lists = merge(
    local.scope_forwarder_sqs ? {
      SqsQueueArnList = join(",", length(local.forwarder_sqs_queue_arns) > 0 ? local.forwarder_sqs_queue_arns : [
        "${local.forwarder_arn_prefix}:sqs:${local.forwarder_account_scope}:${local.forwarder_function_name}-no-queue",
      ])
    } : {},
    local.scope_forwarder_s3 ? {
      S3BucketArnList = join(",", length(local.forwarder_readable_buckets) > 0 ? [for arn in local.forwarder_readable_buckets : "${arn}/*"] : [
        "${local.forwarder_arn_prefix}:s3:::${local.forwarder_function_name}-no-bucket/*",
      ])
    } : {},
    local.scope_forwarder_kms ? {
      KmsKeyList = join(",", length(local.forwarder_kms_key_arns) > 0 ? local.forwarder_kms_key_arns : [
        "${local.forwarder_arn_prefix}:kms:${local.forwarder_account_scope}:key/${local.forwarder_function_name}-no-key",
      ])
    } : {},
  )
}

data "aws_region" "current" {}

data "aws_partition" "current" {}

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
      FunctionName   = local.forwarder_function_name
      MemorySize     = var.dd_forwarder_memory_size
    },
    # Templates before 3.31.0 require DdApiKey, and CloudFormation reads every
    # NoEcho value back as ****; sending that keeps plans clean without
    # ignore_changes, which would stop a dropped key from leaving the stack.
    local.create_forwarder_api_key_secret ? {
      DdApiKeySecretArn = aws_secretsmanager_secret.datadog_api_key[0].arn
      DdApiKey          = "****"
    } : {},
    var.forwarder_keyless ? {
      DdOrgUuid = data.datadog_current_user.forwarder_org[0].org_id
    } : {},
    local.forwarder_resource_lists,
  )
  template_url = "${local.forwarder_template_base_url}/aws/forwarder/${var.dd_forwarder_template_version}.yaml"
  tags         = merge(local.default_tags, var.tags)

  lifecycle {
    precondition {
      condition     = var.forwarder_keyless || local.forwarder_api_key_set
      error_message = "Set datadog_api_key, or set forwarder_keyless to true."
    }

    precondition {
      condition     = !var.forwarder_keyless || local.forwarder_supports_keyless
      error_message = "forwarder_keyless needs dd_forwarder_template_version 5.4.21 or later, as MAJOR.MINOR.PATCH."
    }

    # SqsQueueArnList and S3BucketArnList arrived in template 5.3.0, KmsKeyList in 5.1.0.
    precondition {
      condition     = !(local.scope_forwarder_sqs || local.scope_forwarder_s3) || local.forwarder_template_version_number >= 5003000
      error_message = "forwarder_restrict_resource_access, forwarder_sqs_queue_arns and forwarder_s3_bucket_arns need dd_forwarder_template_version 5.3.0 or later, as MAJOR.MINOR.PATCH."
    }

    precondition {
      condition     = !local.scope_forwarder_kms || local.forwarder_template_version_number >= 5001000
      error_message = "forwarder_kms_key_arns needs dd_forwarder_template_version 5.1.0 or later, as MAJOR.MINOR.PATCH."
    }

    precondition {
      condition     = !var.forwarder_keyless || data.aws_partition.current.partition == "aws"
      error_message = "forwarder_keyless supports only the aws partition: Datadog intake mappings accept only arn:aws: callers."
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

resource "datadog_aws_wif_intake_mapping" "forwarder" {
  count       = var.forwarder_keyless && var.create_forwarder_intake_mapping ? 1 : 0
  arn_pattern = "arn:${data.aws_partition.current.partition}:sts::${data.aws_caller_identity.current.account_id}:assumed-role/${aws_cloudformation_stack.datadog-forwarder.outputs.ForwarderRoleName}/*"

  # Datadog verifies the caller through the account's AWS integration.
  depends_on = [datadog_integration_aws_account.core]

  lifecycle {
    # Stack outputs go unknown on every stack update and arn_pattern forces
    # replacement; the role only changes when the stack is replaced.
    ignore_changes       = [arn_pattern]
    replace_triggered_by = [aws_cloudformation_stack.datadog-forwarder.id]
  }
}

# Only a Forwarder without a fallback key needs Datadog to honour the mapping before
# new triggers invoke it. create_duration updates in place without sleeping.
resource "time_sleep" "intake_mapping_propagation" {
  count           = length(datadog_aws_wif_intake_mapping.forwarder)
  create_duration = local.forwarder_api_key_set ? "0s" : "10m"

  triggers = {
    mapping_id = datadog_aws_wif_intake_mapping.forwarder[0].id
  }
}
