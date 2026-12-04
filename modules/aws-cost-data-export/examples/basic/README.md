# Basic example — `aws-cost-data-export`

A minimal, runnable root-module caller for the `aws-cost-data-export` module. It
wires the two required AWS providers and passes the management-account-only
inputs.

## What this deploys

Calling the module with the defaults provisions, in the **management/payer
account**:

- a hardened S3 export bucket (`swo-ccc-{management account ID}`) with
  public-access block, TLS-only policy, SSE-S3 encryption, versioning, and a
  730-day lifecycle;
- the CUR 2.0 Data Export and the Cost Optimization Hub (COH) export, both
  created in `us-east-1`;
- the `SoftwareOneFinOpsConnector` role (read-only, assumable only by the CCC
  principal role; ExternalId enforced only when `require_external_id = true`)
  and its scoped read policy;
- the legacy CUR report and the organization enrollment in Cost Optimization
  Hub and Compute Optimizer.

The example requires `environment` (so a test deploy is never tagged with the
module default of `Production`) and exposes `enable_data_deletion` (default
`false`) for teardown. Every other module input is passed through with the
module's default (`enable_csv_output`, `enable_coh_export`,
`enable_legacy_cur_export` / `legacy_cur_format`, `retention_days`,
`enable_kms_encryption` / `kms_key_arn`, `ingestion_role_name`,
`require_external_id` / `external_id`), so every setting is changed in
`terraform.tfvars`, not in `main.tf`. The module validates the values.

## Providers

Two providers are required and configured here:

- default `aws` (`var.aws_region`) — owns the bucket and IAM;
- `aws.use1` (`us-east-1`) — owns the Data Exports control plane.

Both set `allowed_account_ids = [var.target_account_id]`, so a plan or apply
fails before making any change if the ambient credentials resolve to a
different account.

## Prerequisites

- Terraform >= 1.16.0.
- **Management-account credentials** available via the standard AWS credential
  chain. `terraform plan`/`apply` read `data.aws_caller_identity.current` (an STS
  `GetCallerIdentity` call), so they cannot complete without credentials.
- The `customer_id` issued by SoftwareOne. `terraform.tfvars.example` already
  holds the CCC connection values every customer uses (`SoftwareOneFinOpsConnector`,
  `084528496314`, `GetCostFromExternalAccount-role-l9sq95cg`,
  `require_external_id = false`); see
  [PREREQUISITES.md](../../docs/PREREQUISITES.md#ccc-connection-values).
- An `external_id` only if SoftwareOne asks you to enforce one.

## How to run

```bash
# 1. Provide inputs
cp terraform.tfvars.example terraform.tfvars
# edit terraform.tfvars and fill in real values (keep external_id out of VCS)

# 2. Initialize
terraform init

# 3. Review the plan (needs management-account credentials)
terraform plan

# 4. Apply
terraform apply
```

## Offline validation (no credentials)

```bash
terraform init -backend=false
terraform validate
```

`validate` also surfaces the module's variable-validation guards. A full
`terraform plan` is deferred to a credentialed environment because it reads the
caller identity.

## Outputs

- `management_account_id`
- `ingestion_role_arn`
- `export_bucket_name`
- `export_prefixes`
- `legacy_cur_report_name`
- `export_bucket_region`
- `encryption_type`

The `external_id` is intentionally **not** re-exposed here — deliver it to CCC
out-of-band.
