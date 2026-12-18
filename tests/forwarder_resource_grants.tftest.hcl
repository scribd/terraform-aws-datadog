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

  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{}"
    }
  }

  mock_resource "aws_iam_policy" {
    defaults = {
      arn = "arn:aws:iam::123456789012:policy/example"
    }
  }

  mock_resource "aws_s3_bucket" {
    defaults = {
      arn = "arn:aws:s3:::example-bucket"
    }
  }
}

mock_provider "time" {}

mock_provider "datadog" {}

override_resource {
  target = aws_cloudformation_stack.datadog-forwarder
  values = {
    outputs = {
      DatadogForwarderArn = "arn:aws:lambda:us-east-2:123456789012:function:example-test-datadog-forwarder"
      ForwarderRoleName   = "example-ForwarderRole-ABC123"
    }
  }
}

variables {
  enable_datadog_aws_integration = false
  create_elb_logs_bucket         = false
  namespace                      = "example"
  env                            = "test"
  datadog_api_key                = "0123456789abcdef0123456789abcdef"
  dd_forwarder_template_version  = "5.4.21"
}

run "template_grants_unchanged_by_default" {
  command = apply

  assert {
    condition = length(setintersection(
      keys(aws_cloudformation_stack.datadog-forwarder.parameters),
      ["SqsQueueArnList", "S3BucketArnList", "KmsKeyList"],
    )) == 0
    error_message = "Without opting in, the template's grants must stay as they are."
  }
}

run "restricted_grants_nothing_beyond_module_buckets" {
  command = apply

  variables {
    forwarder_restrict_resource_access = true
    create_elb_logs_bucket             = true
    cloudtrail_bucket_id               = "example-cloudtrail"
    cloudtrail_bucket_arn              = "arn:aws:s3:::example-cloudtrail"
  }

  assert {
    condition     = aws_cloudformation_stack.datadog-forwarder.parameters["SqsQueueArnList"] == "arn:aws:sqs:us-east-2:123456789012:example-test-datadog-forwarder-no-queue"
    error_message = "A restricted role must be scoped to a queue that does not exist."
  }
  assert {
    condition     = aws_cloudformation_stack.datadog-forwarder.parameters["S3BucketArnList"] == "arn:aws:s3:::awsdd-example-test-elb-logs/*,arn:aws:s3:::example-cloudtrail/*"
    error_message = "A restricted role must read only the ELB and CloudTrail buckets the module wires to it."
  }
  assert {
    condition     = aws_cloudformation_stack.datadog-forwarder.parameters["KmsKeyList"] == "arn:aws:kms:us-east-2:123456789012:key/example-test-datadog-forwarder-no-key"
    error_message = "A restricted role must be scoped to a key that does not exist."
  }
}

run "restricted_without_module_buckets_reads_no_bucket" {
  command = apply

  variables {
    forwarder_restrict_resource_access = true
  }

  assert {
    condition     = aws_cloudformation_stack.datadog-forwarder.parameters["S3BucketArnList"] == "arn:aws:s3:::example-test-datadog-forwarder-no-bucket/*"
    error_message = "With no bucket to read, the S3 grant must name none."
  }
}

run "listed_resources_scope_only_their_grant" {
  command = apply

  variables {
    forwarder_sqs_queue_arns = ["arn:aws:sqs:us-east-2:123456789012:example-a", "arn:aws:sqs:us-east-2:123456789012:example-b"]
    forwarder_kms_key_arns   = ["arn:aws:kms:us-east-2:123456789012:key/example"]
  }

  assert {
    condition     = aws_cloudformation_stack.datadog-forwarder.parameters["SqsQueueArnList"] == "arn:aws:sqs:us-east-2:123456789012:example-a,arn:aws:sqs:us-east-2:123456789012:example-b"
    error_message = "Listed queues must reach the template."
  }
  assert {
    condition     = aws_cloudformation_stack.datadog-forwarder.parameters["KmsKeyList"] == "arn:aws:kms:us-east-2:123456789012:key/example"
    error_message = "Listed keys must reach the template."
  }
  assert {
    condition     = !contains(keys(aws_cloudformation_stack.datadog-forwarder.parameters), "S3BucketArnList")
    error_message = "A grant with nothing listed must stay as the template defaults it."
  }
}

run "listed_buckets_join_module_buckets" {
  command = apply

  variables {
    forwarder_s3_bucket_arns = ["arn:aws:s3:::example-logs"]
    cloudtrail_bucket_id     = "example-cloudtrail"
    cloudtrail_bucket_arn    = "arn:aws:s3:::example-cloudtrail"
  }

  assert {
    condition     = aws_cloudformation_stack.datadog-forwarder.parameters["S3BucketArnList"] == "arn:aws:s3:::example-logs/*,arn:aws:s3:::example-cloudtrail/*"
    error_message = "Listed buckets must join the module's own."
  }
}

run "scoping_needs_a_template_that_declares_the_lists" {
  command = plan

  variables {
    dd_forwarder_template_version      = "5.2.0"
    forwarder_restrict_resource_access = true
  }

  expect_failures = [aws_cloudformation_stack.datadog-forwarder]
}
