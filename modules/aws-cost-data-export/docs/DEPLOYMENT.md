# Deployment tutorial

A step-by-step guide to deploying `aws-cost-data-export` in your AWS Organization so that SoftwareOne Cloud Cost Control ("CCC") can pick up your cost data. Hands-on time is about 30 minutes; the first data arrives within 24 hours.

For what gets deployed and why, see [README.md](README.md). For the full list of requirements, see [PREREQUISITES.md](PREREQUISITES.md). Moving from the previous CloudFormation setup? Start with [MIGRATION.md](MIGRATION.md).

> [!IMPORTANT]
> **One required step is manual.** Cost Explorer rightsizing recommendations must be switched on in the AWS console ([Step 2.1](#21-enable-cost-explorer-rightsizing-recommendations-required)). AWS offers no API or Terraform resource for it, so the module cannot do it for you.

## What you need before you start

| Item | Where it comes from |
|---|---|
| A signed CCC contract | SoftwareOne. CCC only reads data from accounts under contract |
| `customer_id` | SoftwareOne, issued at contract signing |
| `ingestion_role_name`, `external_principal_account_id`, `external_principal_role_name` | The same for every customer; already filled in at Step 3 ([PREREQUISITES.md](PREREQUISITES.md#ccc-connection-values)) |
| `external_id` (only when SoftwareOne asks you to enforce it) | SoftwareOne, delivered separately |
| Administrator access to your **management (payer) account** | You |
| Console access to the management account, to enable rightsizing recommendations | You (Step 2.1, required) |
| Terraform `>= 1.16` and the AWS CLI | Step 1 below |

Use the `customer_id` exactly as SoftwareOne gives it. CCC uses it to confirm that the account really belongs to you before the first data pull.

## Step 1 — Prepare your machine

1. **Install Terraform** (`>= 1.16`) from [HashiCorp's install page](https://developer.hashicorp.com/terraform/install) and the [AWS CLI v2](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html). Terraform is not preinstalled in AWS CloudShell; if you use CloudShell, install it there first.
2. **Sign in to the management account.** With IAM Identity Center (SSO):

   ```bash
   aws configure sso --profile mgmt      # one time; pick the management account and an admin role
   aws sso login --profile mgmt          # whenever the session expires
   export AWS_PROFILE=mgmt
   ```

3. **Check you are in the right account.** The `Account` must be your management account ID:

   ```bash
   aws sts get-caller-identity
   aws organizations describe-organization --query 'Organization.MasterAccountId' --output text
   ```

   Both commands must print the same account ID.

## Step 2 — One-time account settings

### 2.1 Enable Cost Explorer rightsizing recommendations (required)

> [!WARNING]
> **Required. Do not skip this step.** AWS has no API for this setting, so neither Terraform nor a script can make it. See also [PREREQUISITES.md](PREREQUISITES.md#cost-explorer-rightsizing-recommendations-manual-step-required).

1. Sign in to the AWS console with the **management account** (only a management or standalone account can enable it).
2. Open **Billing and Cost Management**. In the left menu, scroll to the bottom; under **Preferences and Settings**, choose **Cost Management Preferences** ([console home](https://console.aws.amazon.com/costmanagement/)).
3. On the **General** tab, under **Rightsizing - legacy**, select **Enable Rightsizing recommendations**. Leave the two options below it at their defaults.
4. Choose **Save preferences**.

AWS describes the same steps in [Getting started with rightsizing recommendations](https://docs.aws.amazon.com/cost-management/latest/userguide/rr-getting-started.html). The "legacy" label does not make it optional.

**Check it is on** (with the CLI session from Step 1):

```bash
aws ce get-rightsizing-recommendation --service AmazonEC2 --region us-east-1 --query Summary
```

| Result | Meaning |
|---|---|
| JSON with `TotalRecommendationCount` (a count of `"0"` is fine) | Enabled. Recommendations can take up to 24 hours to appear |
| `AccessDeniedException ... Rightsizing EC2 recommendation is an opt-in only feature` | Not enabled. Repeat steps 1–4 in the management account |

### 2.2 Create the Data Exports service-linked role

Needed for the Cost Optimization Hub export; harmless if it already exists:

```bash
aws iam create-service-linked-role --aws-service-name bcm-data-exports.amazonaws.com
```

You do not need to enable Cost Optimization Hub or Compute Optimizer yourself: the module enrolls the Organization (all accounts, all regions) and leaves it enrolled if you ever remove it. To opt out, set `enable_optimization_enrollment = false` and `enable_coh_export = false` in Step 3. This does not replace Step 2.1.

## Step 3 — Write the configuration

Create an empty folder (for example `ccc-onboarding/`) with one file, `main.tf`. Replace every `<…>` with your values. The module source is pinned to a release tag, so the code cannot change under you.

```hcl
terraform {
  required_version = ">= 1.16.0"
}

# Your region for the bucket and the IAM role.
provider "aws" {
  region              = "eu-west-1"
  allowed_account_ids = ["<management account ID>"]   # refuses to run against any other account
}

# AWS cost exports are only managed in us-east-1. Required, whatever your region is.
provider "aws" {
  alias               = "use1"
  region              = "us-east-1"
  allowed_account_ids = ["<management account ID>"]
}

module "cost_data_export" {
  source = "git::https://github.com/crayon/aws-cost-control.git//modules/aws-cost-data-export?ref=aws-cost-data-export-v1.0.0"

  providers = {
    aws           = aws
    aws.us_east_1 = aws.use1
  }

  # From SoftwareOne (issued at contract signing)
  customer_id = "<customer_id>"

  # CCC connection: the same for every customer. Do not change these values,
  # or CCC cannot fetch your data.
  ingestion_role_name           = "SoftwareOneFinOpsConnector"
  external_principal_account_id = "084528496314"
  external_principal_role_name  = "GetCostFromExternalAccount-role-l9sq95cg"
  require_external_id           = false   # true only if SoftwareOne gave you an external_id

  # Yours
  owner         = "<team or email that owns this>"
  environment   = "Production"
  bucket_region = "eu-west-1"            # same as the provider region above

  # Optional (defaults shown)
  # enable_legacy_cur_export = true      # needed by the current CCC pipelines
  # enable_optimization_enrollment = true  # Cost Optimization Hub + Compute Optimizer
  # enable_coh_export        = true      # needs the enrollment and Step 2.2
  # retention_days           = 730
  # enable_kms_encryption    = false
}

output "for_softwareone" {
  value = {
    management_account_id = module.cost_data_export.management_account_id
    ingestion_role_arn    = module.cost_data_export.ingestion_role_arn
    export_bucket_name    = module.cost_data_export.export_bucket_name
    export_bucket_region  = module.cost_data_export.export_bucket_region
    export_prefixes       = module.cost_data_export.export_prefixes
    legacy_cur_report     = module.cost_data_export.legacy_cur_report_name
    external_id_enforced  = module.cost_data_export.external_id_enforced
    template_version      = module.cost_data_export.template_version
  }
}
```

If SoftwareOne gave you an `external_id`, set `require_external_id = true`, add `external_id = var.external_id` to the module block, and add this to `main.tf`:

```hcl
variable "external_id" {
  type      = string
  sensitive = true
}
```

Pass the value from your shell with `export TF_VAR_external_id='<value>'`. Never write it into a file you commit.

## Step 4 — Initialize and validate

```bash
terraform init
terraform validate
```

`terraform validate` must print `Success!`. Invalid inputs fail here with a message naming the problem, for example a `retention_days` outside 30–730.

## Step 5 — Review the plan

```bash
terraform plan
```

Expect only **new** resources, all in the management account:

- the bucket `swo-ccc-<management account ID>` plus its settings (public-access block, ownership controls, encryption, versioning, lifecycle) and bucket policy;
- the CUR 2.0 export, the legacy CUR report, and (if enabled) the Cost Optimization Hub export;
- the read-only role for CCC and its inline policy.

Nothing is created in member accounts, and nothing is changed or deleted.

## Step 6 — Apply

```bash
terraform apply
```

Type `yes` to confirm. It takes about two minutes.

## Step 7 — Send the outputs to SoftwareOne

```bash
terraform output -json for_softwareone
```

Send the result to your SoftwareOne contact. It contains no secrets. In the same message, **confirm that rightsizing recommendations are enabled** (the Step 2.1 check passed); Terraform cannot report this setting, so SoftwareOne relies on your confirmation. CCC then:

1. checks that the account belongs to your contract: the CUR 2.0 export in the account must carry your `customer_id` in its `CustomerId` tag (see [README.md](README.md#onboarding-verification-softwareone-side));
2. starts pulling data once the first delivery has arrived.

## Step 8 — Check the first delivery (after up to 24 hours)

```bash
B=$(terraform output -json for_softwareone | python3 -c 'import json,sys; print(json.load(sys.stdin)["export_bucket_name"])')
aws s3 ls "s3://$B/cur2/" --recursive | head      # CUR 2.0
aws s3 ls "s3://$B/cur/"  --recursive | head      # legacy CUR
```

The legacy CUR has one folder per month (`<yyyymmdd>-<yyyymmdd>/`) with one timestamped subfolder per delivery; the month's manifest points to the latest one.

Re-run the rightsizing check from [Step 2.1](#21-enable-cost-explorer-rightsizing-recommendations-required). It must not return the opt-in error.

## Troubleshooting

| Symptom | Cause and fix |
|---|---|
| `ExpiredToken` / `InvalidClientTokenId` | The session ran out. Run `aws sso login --profile mgmt` again |
| `Rightsizing EC2 recommendation is an opt-in only feature` | Rightsizing recommendations are not enabled. Do [Step 2.1](#21-enable-cost-explorer-rightsizing-recommendations-required) in the management account; Terraform cannot fix this |
| `account ID not allowed` | Your credentials point at another account. Check Step 1.3 |
| `BucketAlreadyExists` / `BucketAlreadyOwnedByYou` | A `swo-ccc-<account ID>` bucket exists from an earlier deployment. Import it (`terraform import 'module.cost_data_export.aws_s3_bucket.export' swo-ccc-<account ID>`) or delete it |
| COH export: `unable to create an export against this Table` | The Organization is not enrolled in Cost Optimization Hub. Keep `enable_optimization_enrollment = true`, or set `enable_coh_export = false` |
| Compute Optimizer enrollment: `Enable service access ... failed` | Trusted access could not be enabled. Run `aws organizations enable-aws-service-access --service-principal compute-optimizer.amazonaws.com`, then `terraform apply` again |
| COH export fails on the service-linked role | Create it (Step 2.2) |
| A validation error | The message names the input; fix it and re-run `terraform plan` |

## Teardown

- `terraform destroy` removes the CCC role and the exports. The Cost Optimization Hub and Compute Optimizer enrollments stay on (Terraform only stops managing them).
- The bucket is **kept by default** (`enable_data_deletion = false`), so a destroy against a non-empty bucket fails rather than deleting data silently.
- To delete the bucket **and its data**: set `enable_data_deletion = true`, run `terraform apply`, then `terraform destroy`.
- Re-deploying into the same account after a teardown that kept the bucket needs the import from the Troubleshooting table.

## For contributors: validation and negative-path testing

From the **repository root**, the one-command offline gate:

```bash
./verify.sh              # runs all applicable offline gates; add --verbose to stream output
```

`verify.sh` runs `terraform fmt -check`, `terraform validate` (via the test harness and `examples/basic`), the negative-path fixtures, the provider alias/region gate and the offline assertion self-test, and adds the credentialed plan-JSON checks and `checkov` when available. It prints a single green/red result; a gate that needs AWS credentials is deferred offline, not failed.

For the individual assets:

- [`../tests/README.md`](../tests/README.md) — negative-path fixtures, plan-JSON assertions, offline self-test, and the offline-vs-credentials matrix.
- [`../tests/plan_checks.sh`](../tests/plan_checks.sh) — plan-JSON assertions over the planned bucket state; full run with credentials, deferred (never a false pass) offline.
- [`../examples/basic/`](../examples/basic/) — the runnable example used for validation and the test deployment.
