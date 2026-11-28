# Deployment

Step-by-step execution guide for `aws-cost-data-export`. For prerequisites see [PREREQUISITES.md](PREREQUISITES.md); for the overview and reference tables see [README.md](README.md).

## Step 0 — Confirm prerequisites

Work through [PREREQUISITES.md](PREREQUISITES.md) first. In particular: you are in the **management account** with valid credentials, the `AWSServiceRoleForBCMDataExports` service-linked role exists (needed for the COH export), Cost Explorer **rightsizing recommendations are enabled** (a console-only step, see [PREREQUISITES.md](PREREQUISITES.md#cost-explorer-rightsizing-recommendations-manual-step-required)), and you have the CCC-supplied `external_id`, `external_principal_account_id`, and `external_principal_role_name`.

## Step 1 — Write the caller configuration

The module requires **two providers**: a default `aws` (owns the bucket + IAM) and an `aws` alias pinned to `us-east-1` (owns the export control plane). Wire them through the `providers` map. Replace the placeholder values below with your own — never commit a real `external_id`.

```hcl
# providers
provider "aws" {
  region = "eu-west-1"          # your bucket / IAM region
}

provider "aws" {
  alias  = "use1"
  region = "us-east-1"          # Data Exports control plane (required)
}

# module call
module "cost_data_export" {
  source = "./modules/aws-cost-data-export"

  providers = {
    aws           = aws
    aws.us_east_1 = aws.use1
  }

  # Identity & tagging
  customer_id = "acme-corp"
  environment = "Production"
  owner       = "team/finops"

  # Cross-account trust (values supplied by SoftwareOne)
  external_principal_account_id = "084528496314"
  external_principal_role_name  = "CCCExternalPrincipalRole"
  external_id                   = var.external_id     # pass via TF_VAR / tfvars, keep out of VCS
  # While CCC cannot send an ExternalId: require_external_id = false and omit external_id.

  # Region & lifecycle
  bucket_region  = "eu-west-1"
  retention_days = 730

  # Feature toggles (defaults shown)
  enable_legacy_cur_export = true   # legacy CUR for the CCC pipelines (cur/)
  enable_coh_export        = true   # needs Cost Optimization Hub enabled
  enable_csv_output        = false
  enable_kms_encryption    = false
}

output "onboarding" {
  value = {
    management_account_id = module.cost_data_export.management_account_id
    export_bucket_name    = module.cost_data_export.export_bucket_name
    export_prefixes       = module.cost_data_export.export_prefixes
    legacy_cur_report     = module.cost_data_export.legacy_cur_report_name
    external_id_enforced  = module.cost_data_export.external_id_enforced
    export_bucket_region  = module.cost_data_export.export_bucket_region
    control_plane_region  = module.cost_data_export.control_plane_region
    ingestion_role_arn    = module.cost_data_export.ingestion_role_arn
    template_version      = module.cost_data_export.template_version
    encryption_type       = module.cost_data_export.encryption_type
  }
}
```

Supply `external_id` as a sensitive variable (for example `TF_VAR_external_id`, or a `*.tfvars` file kept out of version control). It must be at least 16 characters.

While CCC cannot send an ExternalId (approved exception, see CHANGELOG, Unreleased), set `require_external_id = false` and leave `external_id` unset; the module rejects a value it would not enforce. The `external_id_enforced` output tells CCC which mode a deployment uses.

## Step 2 — Initialize

```bash
terraform init
```

## Step 3 — Format and validate

```bash
terraform fmt -check
terraform validate
```

Both must pass. `terraform validate` also surfaces the module's variable-validation failures (for example a `retention_days` outside 30–730, an `external_id` shorter than 16 characters, or `enable_kms_encryption = true` without `kms_key_arn`).

## Step 4 — Plan

```bash
terraform plan
```

Expect the plan to create:

- the export bucket (`aws_s3_bucket.export`) plus its hardening sub-resources — public-access block, ownership controls, SSE configuration, versioning, lifecycle — and the bucket policy;
- the CUR 2.0 export (`aws_bcmdataexports_export.cur`);
- the Cost Optimization Hub export (`aws_bcmdataexports_export.coh`) **when** `enable_coh_export = true`;
- the legacy CUR report (`aws_cur_report_definition.legacy`) **when** `enable_legacy_cur_export = true` (the default);
- the `Ingestion_Role` and its inline scoped policy.

The bucket is named `swo-ccc-<management account ID>`.

**Credentials at plan time:** the configuration reads `data.aws_caller_identity.current` (an STS `GetCallerIdentity` call), so the plan needs valid management-account credentials and cannot complete fully offline.

## Step 5 — Apply

```bash
terraform apply
```

Review the plan and confirm.

## Step 6 — Capture and hand off outputs

Read the outputs and hand the **non-sensitive** set to CCC for onboarding: `management_account_id`, `export_bucket_name`, `export_prefixes`, `legacy_cur_report_name`, `export_bucket_region`, `control_plane_region`, `ingestion_role_arn`, `external_id_enforced`, `template_version`, `encryption_type`.

The legacy CUR lives at `s3://<export_bucket_name>/cur/<legacy_cur_report_name>/`; each month has a `<yyyymmdd>-<yyyymmdd>/` folder whose manifest points to the latest timestamped delivery subfolder.

Deliver the **`external_id` out-of-band** — it is marked sensitive and is not shown in normal output. If you need to read it locally:

```bash
terraform output -raw external_id
```

## Step 7 — Post-deploy verification

- **First delivery latency.** The first CUR 2.0 / COH delivery can take up to ~24 hours after the export is created. Absence of objects immediately after apply is expected.
- **Confirm objects appear** under the export prefixes once delivery starts:

  ```bash
  aws s3 ls "s3://$(terraform output -raw export_bucket_name)/cur2/"
  aws s3 ls "s3://$(terraform output -raw export_bucket_name)/coh/"     # only if enable_coh_export = true
  aws s3 ls "s3://$(terraform output -raw export_bucket_name)/cur/"     # legacy CUR (on by default)
  ```

- **Confirm rightsizing recommendations are enabled.** In the management account, Cost Management preferences → General → **Rightsizing - legacy** must show as enabled. If it isn't, `ce:GetRightsizingRecommendation` returns no recommendations and the corresponding CCC reports stay empty. Allow up to 24 hours after enabling.

- **Confirm cross-account assumption** works with the ExternalId. From a CCC-side principal that matches `external_principal_account_id` / `external_principal_role_name`:

  ```bash
  aws sts assume-role \
    --role-arn "$(terraform output -raw ingestion_role_arn)" \
    --role-session-name ccc-verify \
    --external-id "<the ExternalId>"
  ```

  An assume without the correct ExternalId must be denied. With `require_external_id = false`, omit `--external-id`; the call must succeed only from the configured External_Principal role.

## Teardown

- `terraform destroy` removes the `Ingestion_Role` and both exports.
- The bucket is **retained by default**: `force_destroy = var.enable_data_deletion`, and `enable_data_deletion` defaults to `false`, so a destroy against a non-empty bucket fails rather than deleting data silently.
- To delete the bucket **and its data**, opt in explicitly:

  1. Set `enable_data_deletion = true`.
  2. `terraform apply` (so the bucket's `force_destroy` flips to `true`).
  3. `terraform destroy` (removes role, exports, and the now-deletable bucket).
- **Re-deploying into the same account after a teardown that kept the bucket:** the name `swo-ccc-<account ID>` is fixed, so a new apply fails because the bucket already exists. Import it first (`terraform import 'module.cost_data_export.aws_s3_bucket.export' swo-ccc-<account ID>`) or delete it.

## Validation and negative-path testing

If you are working from this repository, the quickest local check is the one-command gate at the **repository root**:

```bash
./verify.sh              # runs all applicable offline gates; add --verbose to stream output
```

`verify.sh` runs the deterministic offline gates — `terraform fmt -check`, `terraform validate` (via the test harness and `examples/basic`), the negative-path fixtures, the provider alias/region gate, and the offline assertion self-test — and conditionally adds the credentialed plan-JSON checks and `checkov` when those are available. It prints a single green/red result and skips not-applicable gates silently (a gate that needs AWS credentials is deferred offline, not failed).

For the individual assets and finer-grained control:

- [`../tests/README.md`](../tests/README.md) — the negative-path validation fixtures (each `*.tfvars` must fail validation for one guard), the plan-JSON assertions, and the offline assertion self-test (`plan_checks_selftest.sh`), with the offline-vs-credentials matrix.
- [`../tests/plan_checks.sh`](../tests/plan_checks.sh) — plan-JSON assertions over the export bucket's planned state (hardening + bucket policy). It runs the full assertions when credentials are available and defers (without a false pass) when offline.
