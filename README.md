# terraform-aws-datadog

[![cicd](https://github.com/scribd/terraform-aws-datadog/workflows/CICD/badge.svg)](https://github.com/scribd/terraform-aws-datadog/actions)
[![terraformregistry](https://img.shields.io/badge/terraform-registry-blueviolet)](https://registry.terraform.io/modules/scribd/datadog/aws)

This module configures the AWS / Datadog integration.

There are two main components:

1. Datadog core integration, enabling [datadog's AWS integration](https://docs.datadoghq.com/integrations/amazon_web_services/)
2. Datadog logs_monitoring forwarder, enabling [logshipping watched S3 buckets](https://github.com/DataDog/datadog-serverless-functions/tree/master/aws/logs_monitoring)
  - Forward CloudWatch, ELB, S3, CloudTrail, VPC and CloudFront logs to Datadog
  - Forward S3 events to Datadog
  - Forward Kinesis data stream events to Datadog, only CloudWatch logs are supported
  - Forward custom metrics from AWS Lambda functions via CloudWatch logs
  - Forward traces from AWS Lambda functions via CloudWatch logs
  - Generate and submit enhanced Lambda metrics (`aws.lambda.enhanced.*`) parsed from the AWS REPORT log: duration, billed_duration, max_memory_used, and estimated_cost


## Usage

**Set up all supported AWS / Datadog integrations**

```
module "datadog" {
  source                = "scribd/datadog/aws"
  version               = "~> 5.0"
  datadog_api_key       = var.datadog_api_key
  env                   = "prod"
  namespace             = "team_foo"
  dd_forwarder_memory_size = 1024

  cloudtrail_bucket_id  = aws_s3_bucket.org-cloudtrail-bucket.id
  cloudtrail_bucket_arn = aws_s3_bucket.org-cloudtrail-bucket.arn

  cloudwatch_log_groups = ["cloudwatch_log_group_1", "cloudwatch_log_group_2"]

  # Restates Datadog's default exclusions. Omit both metrics_namespace_*
  # variables to track that default instead of pinning it. `include_only` is an
  # allowlist and drops everything you leave out — a 3.x
  # `account_specific_namespace_rules` map does not convert into it; see
  # MIGRATION.md for the conversion formula.
  metrics_namespace_exclude_only = [
    "AWS/SQS",
    "AWS/ElasticMapReduce",
    "AWS/Usage",
  ]
}
```

Note: The full integration setup should only be done within one terraform stack
per account since some of the resources it creates are global per account.
Creating this module in multiple terraform stacks will cause conflicts.


**Limit to only Cloudwatch log sync**

```
module "datadog" {
  source                         = "scribd/datadog/aws"
  version                        = "~> 5.0"
  datadog_api_key                = var.datadog_api_key
  create_elb_logs_bucket         = false
  enable_datadog_aws_integration = false
  env                            = "prod"
  namespace                      = "project_foo"
  dd_forwarder_memory_size       = 1024

  cloudwatch_log_groups = ["cloudwatch_log_group_1", "cloudwatch_log_group_2"]
}
```

Note: It is safe to create multiple Cloudwatch only modules across different
Terraform stacks within a single AWS account since all resouces used for
Cloudwatch log sync are namspaced by module.

**Be certain to use unique  `namespace`/`env` combinations, to avoid conflict with other instances of this module.

**Run the Forwarder without a stored API key**

```
module "datadog" {
  source                         = "scribd/datadog/aws"
  version                        = "~> 5.0"
  forwarder_keyless              = true
  dd_forwarder_template_version  = "5.4.21"
  create_elb_logs_bucket         = false
  enable_datadog_aws_integration = false
  env                            = "prod"
  namespace                      = "project_foo"

  cloudwatch_log_groups = ["cloudwatch_log_group_1", "cloudwatch_log_group_2"]
}
```

With `forwarder_keyless`, the Forwarder exchanges its execution role's AWS
credentials for a Datadog API key through
[Workload Identity Federation](https://docs.datadoghq.com/account_management/workload_identity_federation/).
The module reads the organization UUID from the Datadog provider and creates the
intake mapping for the Forwarder's role.

| `forwarder_keyless` | `datadog_api_key` | `create_forwarder_intake_mapping` | API key in Secrets Manager and state | Intake mapping | Datadog permissions for the provider's identity |
| --- | --- | --- | --- | --- | --- |
| `false` (default) | set | ignored | yes | none | none for the Forwarder |
| `false` | not set | ignored | plan fails | — | — |
| `true` | not set | `true` (default) | no | created by the module | `workload_identity_federation_read` and `workload_identity_federation_write` |
| `true` | set | `true` (default) | yes, as the cold-start fallback | created by the module | `workload_identity_federation_read` and `workload_identity_federation_write` |
| `true` | not set | `false` | no | created by you | none for the Forwarder |
| `true` | set | `false` | yes, as the cold-start fallback | created by you | none for the Forwarder |

- Every `true` row needs Forwarder template 5.4.21 or later, as a
  `MAJOR.MINOR.PATCH` version, and an AWS account integrated with Datadog.
  Datadog's intake-mapping API is in public beta, and Workload Identity
  Federation is not available on the Datadog for Government sites.
- Reading the organization UUID needs no Datadog permission, and the Forwarder's
  role needs no extra AWS permission: it signs its own identity request.
- A fallback key must be known at plan time.
- When you create the mapping yourself, whatever manages it needs the same two
  permissions, and it must cover
  `arn:aws:sts::<account-id>:assumed-role/<datadog_forwarder_role_name>/*`.
  Until it exists, a Forwarder without a fallback key cannot start.
- When the module creates the mapping and no fallback key is set, new log
  subscriptions and S3 triggers wait ten minutes after it, since Datadog can
  take several minutes to honour a new one; existing triggers keep invoking,
  and a container that starts in that window fails to start. With a fallback
  key nothing waits, and a container that starts before Datadog honours the
  mapping sends with the key until it is replaced.
- `enable_datadog_aws_integration` needs the same Datadog access as in 4.x; it
  is one way to meet the integration requirement above.

### Scoping the Forwarder's role

Datadog's template gives the Forwarder's execution role `sqs:ReceiveMessage`,
`sqs:DeleteMessage` and `sqs:GetQueueAttributes` (from template 5.3.0),
`s3:GetObject` and `kms:Decrypt` on every resource (`*`). The module leaves
those grants as they are unless you opt in:

| Input | SQS | S3 | KMS |
| --- | --- | --- | --- |
| nothing set (default) | every queue | every bucket | every key |
| `forwarder_restrict_resource_access = true` | none | the ELB and CloudTrail buckets the module wires to the Forwarder | none |
| `forwarder_sqs_queue_arns` | the listed queues | unchanged | unchanged |
| `forwarder_s3_bucket_arns` | unchanged | the listed buckets plus the module's ELB and CloudTrail buckets | unchanged |
| `forwarder_kms_key_arns` | unchanged | unchanged | the listed keys |

- With `forwarder_restrict_resource_access`, the lists add to what it allows.
  `forwarder_s3_bucket_arns` takes bucket ARNs, without `/*`.
- A Forwarder that reads only CloudWatch log subscriptions needs none of these
  grants. One that reads S3 log objects needs `s3:GetObject` on those buckets.
  `kms:Decrypt` is needed only for customer-managed keys, on S3 log objects
  (including an encrypted CloudTrail trail) or on encrypted SQS queues.
- Before restricting, list every bucket another configuration subscribes to the
  Forwarder, every bucket Datadog subscribes through `logs_sources`, and every
  queue it polls; an unlisted source fails with `AccessDenied` and its logs are
  not forwarded.
- Restricting, or listing queues or buckets, needs template 5.3.0 or later;
  listing keys needs 5.1.0 or later, as `MAJOR.MINOR.PATCH`. The template's
  grants on its own cache bucket are unaffected.

## Module Versions

| Module | tofu/terraform | AWS provider | Datadog provider |
| --- | --- | --- | --- |
| 5.x | `>= 1.2.0` | `>= 5.13` | `~> 4.30` |
| 4.x | `>= 1.1.5` | `>= 4.0` | `~> 4.0` |
| 3.5.x | `>= 1.10` | `>= 4.0` | `>= 3.75, < 4` |
| 3.0 to 3.4 | `>= 0.13`, capped below 1.3 in 3.0 and below 1.4 through 3.2.1 | `>= 4.0` | `>= 2.10, < 4` |
| 2.x | `>= 0.13`, cap raised from below 0.14 to below 1.3 | `< 4.0` (not pinned before 2.6.1, then `>= 3.0, < 4`) | `>= 2.10, < 3` (`< 4` from 2.7.0) |
| 1.x | 0.12 (`>= 0.12, < 0.14` from 1.3.3) | `< 4.0`, not pinned | `>= 2.10, < 3` (not pinned before 1.2.1) |

5.x also requires the `hashicorp/time` provider `>= 0.9`.

When using this module, please be sure to [pin to a compatible version](https://opentofu.org/docs/language/modules/sources/#selecting-a-revision).

## Upgrading from 4.x to 5.x

- Raise the providers with `tofu init -upgrade`: Datadog `~> 4.30`, AWS
  `>= 5.13` and Time `>= 0.9`, which apply to the whole root module (cap AWS
  below 6.0 in the root to stay on 5.x); tofu/terraform must be `>= 1.2.0`.
- A Forwarder that keeps its API key needs nothing else: `moved` blocks shift
  the key secret to new addresses.
- ARNs take their partition from the provider, and `aws-us-gov` stacks load
  Datadog's GovCloud template, so a key-based Forwarder and its log
  subscriptions plan there. That bucket serves `latest` publicly; pinned
  versions may be refused. `enable_datadog_aws_integration` and
  `forwarder_keyless` stay commercial-only and fail at plan elsewhere.
- `aws_region` and `aws_account_id` are ignored: region and account come from
  the provider. Log-group permissions are replaced once unless both inputs
  already matched it; a replaced one never matched a log group, so delivery is
  unaffected. Leaving `aws_account_id` unset with the integration enabled no
  longer fails the plan.
- Going keyless is opt-in through `forwarder_keyless`; see the table under
  [Usage](#usage) for what each combination needs.
- To move an existing Forwarder to keyless, follow
  [MIGRATION.md](MIGRATION.md#4x-to-5x): enable it with the key kept, confirm
  the Forwarder obtains its own key, then drop the key.

## Upgrading from 3.x to 4.x

- Datadog provider 4.0.0 removed `datadog_integration_aws`, and 4.x declares
  `datadog_integration_aws_account` instead, with no state upgrader. This only
  matters with `enable_datadog_aws_integration = true` (the default);
  log-shipping-only callers just bump the version.
- **Go through the bridge release 3.5.0 first.** From below 3.4, apply
  `~> 3.4.0` before it, so the bridge apply does nothing but drop the
  integration from state.
  Applying 3.5.0 drops the old
  `datadog_integration_aws` from state without touching the integration in
  Datadog, and the IAM trust policy reads the live external ID. It needs
  tofu/terraform `>= 1.10`, Datadog provider `>= 3.75, < 4` and an account
  that is already integrated, and is one-way: going back below 3.5.0 means
  re-importing the integration.
- Then bump to 4.x and import the integration as
  `datadog_integration_aws_account`, starting at step 3 of
  [MIGRATION.md](MIGRATION.md#3x-to-4x).
- Without the bridge, remove the old resource from state by hand before the
  first 4.x plan ([MIGRATION.md](MIGRATION.md#3x-to-4x), steps 1 and 2);
  otherwise the plan fails, because provider 4.x has no schema for it.
- `~> 3` resolves to 3.5.0. To keep managing the old integration on 3.x, pin
  `~> 3.4.0` before applying 3.5.0.

## Examples

- [Full AWS Datadog integration](https://github.com/scribd/terraform-aws-datadog/tree/master/examples/full_integration)
- [Cloudwatch log sync only](https://github.com/scribd/terraform-aws-datadog/tree/master/examples/cloudwatch_log_sync)


## Development

Releases are cut using [semantic-release](https://github.com/semantic-release/semantic-release).

Please write commit messages following [Angular commit guidelines](https://github.com/angular/angular.js/blob/master/DEVELOPERS.md#-git-commit-guidelines)


### Release flow

Semantic-release is configured with the [default branch workflow](https://semantic-release.gitbook.io/semantic-release/usage/configuration#branches)

For this project, releases will be cut from master as features and bugs are developed.

In commit message summary, use `feat:` to cut new minor version, use `fix:` to cut new patch version. `BREAKING CHANGE:` in body of the commit message for new major version.


### Maintainers
- [Jim](https://github.com/jim80net)
- [QP](https://github.com/houqp)

## Troubleshooting

If you should encounter `Datadog is not authorized to perform action sts:AssumeRole Accounts affected: 1234567890, 1234567891 Regions affected: every region Errors began reporting 18m ago, last seen 5m ago`
Then perhaps the external ID has changed. Execute `tofu apply -replace='module.datadog.datadog_integration_aws_account.core[0]'` in the root module of the account repo to force a refresh.

