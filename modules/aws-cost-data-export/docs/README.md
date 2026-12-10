# aws-cost-data-export

Canonical documentation index for the `aws-cost-data-export` Terraform module (module version `1.0.0`, unreleased).

## Purpose

`aws-cost-data-export` is a Terraform module a customer deploys **in their AWS Organization management (payer) account** to **expose** cost/usage and optimization-recommendation data so that SoftwareOne Cloud Cost Control ("CCC") can **pull** it. It provisions only an exposure-and-access layer — a hardened S3 export bucket, native AWS Data Exports, and a least-privilege cross-account IAM role — and creates **zero data-processing infrastructure** (no Lambda, Glue, EC2, ECS/EKS, or Step Functions). The exposed data supports two consumption modes through a single role: a **one-time snapshot** (CCC pulls a CUR 2.0 / COH snapshot from S3 to demonstrate value) and a **live subscription** (CCC assumes the role and pulls continuously via S3 and read APIs).

## What gets deployed (at a glance)

- **Hardened S3 export bucket** — `swo-ccc-{management account ID}` (always 20 characters; CCC pipelines can derive it from the account ID), with all four public-access-block flags on, `BucketOwnerEnforced` ownership, SSE-S3 (or optional SSE-KMS), versioning, a retention lifecycle rule, and a bucket policy that denies non-TLS access and limits service-principal writes to `s3:PutObject` on the bucket's objects for this account's own exports (`s3.tf`).
- **CUR 2.0 export** — `aws_bcmdataexports_export.cur` over the `COST_AND_USAGE_REPORT` table, written to the `cur2/` prefix (`exports.tf`).
- **Legacy CUR report (on by default)** — `aws_cur_report_definition.legacy`, written to the `cur/` prefix for the CCC pipelines that still read the legacy format; set `enable_legacy_cur_export = false` to omit it (`exports.tf`).
- **Organization enrollment in Cost Optimization Hub and Compute Optimizer** (on by default) — `optimization.tf`; a management-account setting that enrolls every account in all regions so AWS generates rightsizing, idle-resource and savings recommendations. Destroy leaves the enrollment on.
- **Optional Cost Optimization Hub export** — `aws_bcmdataexports_export.coh` over `COST_OPTIMIZATION_RECOMMENDATIONS`, written to the `coh/` prefix; created only when `enable_coh_export = true` (`exports.tf`).
- **Least-privilege cross-account `Ingestion_Role`** — the read-only role CCC assumes (with an ExternalId unless `require_external_id = false`) to read the bucket and call scoped cost, recommendation, emissions and account-list APIs (`iam.tf`).

**Not covered by design:** unused-resource reports (idle instances, unattached volumes, old snapshots and AMIs, unused IPs). They need read access inside every member account, which is the opt-in Tier 2 add-on (`aws-cost-member-inventory`). Without it, those CCC reports stay empty.

**Management-account-only, org-wide by consolidation.** Every resource targets the management account; the module creates **no CloudFormation StackSet and no member-account IAM role**. Org-wide coverage comes for free: the management-account consolidated CUR 2.0 export already contains billing for all member accounts, and the `Ingestion_Role`'s org-level API reads (Cost Explorer, Compute Optimizer, Cost Optimization Hub, Organizations) return organization-wide results from the management account alone.

## Documentation map

| Document | Read it for |
| -------- | ----------- |
| This README | Overview, parameter/output reference, schema-correction table, provider/least-privilege rationale, teardown, migration |
| [ARCHITECTURE.md](ARCHITECTURE.md) | How the pieces fit together — data flow, region topology, consumption modes, file/component map |
| [PREREQUISITES.md](PREREQUISITES.md) | Everything required **before** you deploy |
| [DEPLOYMENT.md](DEPLOYMENT.md) | Step-by-step execution guide (init → plan → apply → verify → teardown) |
| [../tests/README.md](../tests/README.md) | Negative-path validation fixtures and the plan-JSON bucket checks (`tests/plan_checks.sh`) |

> **Local verification:** from the repository root, `./verify.sh` runs all applicable offline gates (fmt, validate, negative-path fixtures, provider alias/region, and the offline assertion self-test), and conditionally the credentialed plan-JSON checks and `checkov` when available — a single green/red result. See [../tests/README.md](../tests/README.md) for the individual suites and the offline-vs-credentials matrix.

## Parameter reference

All inputs are declared in `variables.tf`. Customer-specific inputs have **no default** and must be supplied explicitly. The CCC connection values default to the only values CCC supports and reject any other ([PREREQUISITES.md](PREREQUISITES.md#ccc-connection-values)).

| Name | Type | Default | Required | Purpose |
| ---- | ---- | ------- | -------- | ------- |
| `customer_id` | string | — | yes | Lowercase customer identifier issued by SoftwareOne, recorded in the `CustomerId` tag; CCC reads it for the [onboarding verification](#onboarding-verification-softwareone-side). Not part of any name: the exports (`ccc-cur2`, `ccc-coh`), the legacy report (`ccc-cur-legacy`) and the bucket (`swo-ccc-<account ID>`) are named the same in every setup. Must match `^[a-z0-9-]+$`, at most 256 characters (AWS tag-value limit). |
| `environment` | string | `Production` | no | Value of the `Environment` tag. One of `Production`, `Staging`, `Development`, `Test`. |
| `owner` | string | — | yes | Team/individual recorded in the `Owner` tag. Must be non-empty. |
| `external_principal_account_id` | string | `084528496314` | no | AWS account ID of the CCC principal allowed to assume the `Ingestion_Role`. Only the default is accepted ([CCC connection values](PREREQUISITES.md#ccc-connection-values)). |
| `external_principal_role_name` | string | `GetCostFromExternalAccount-role-l9sq95cg` | no | IAM role name of the CCC principal; combined with the account ID to form the trust principal ARN. Only the default is accepted. |
| `require_external_id` | bool | `false` | no | `true` adds the `sts:ExternalId` trust condition; set it only when SoftwareOne gives you an `external_id`. The default `false` is an approved exception (see CHANGELOG, Known debt) for while CCC cannot send an ExternalId: the trust pins the principal role ARN with no condition. |
| `external_id` | string (sensitive) | `null` | conditional | Shared secret enforced via the `sts:ExternalId` trust condition. Minimum 16 characters. Required when `require_external_id = true`; must be unset when `false`. |
| `ingestion_role_name` | string | `SoftwareOneFinOpsConnector` | no | Name of the management-account `Ingestion_Role`; must match the role name the CCC ingestion calls. Only the default is accepted. |
| `enable_csv_output` | bool | `false` | no | `true` delivers exports as gzip CSV (`TEXT_OR_CSV`/`GZIP`); `false` uses Parquet (`PARQUET`/`PARQUET`). |
| `enable_optimization_enrollment` | bool | `true` | no | Enrolls the Organization (management + all member accounts, all regions) in Cost Optimization Hub and Compute Optimizer so AWS produces the recommendations CCC reads. Never opted out on destroy or when set to `false` (`lifecycle { destroy = false }`). |
| `enable_coh_export` | bool | `true` | no | `true` provisions the Cost Optimization Hub export to `coh/`; `false` omits it from the plan entirely. Requires `enable_optimization_enrollment = true` (validated). |
| `enable_legacy_cur_export` | bool | `true` | no | On by default until the CCC pipelines read CUR 2.0. `true` also delivers a legacy Cost and Usage Report (`aws_cur_report_definition`) to `cur/` for consumers that cannot read CUR 2.0 yet. Adds the `billingreports.amazonaws.com` bucket grants and `cur/*` read access only when enabled. |
| `legacy_cur_format` | string | `textORcsv` | no | Legacy CUR format: `textORcsv` (CSV) or `Parquet`. Used only when `enable_legacy_cur_export = true`. |
| `legacy_cur_compression` | string | `ZIP` | no | `ZIP` or `GZIP` with `textORcsv`; `Parquet` with `Parquet` (validated). |
| `legacy_cur_report_versioning` | string | `CREATE_NEW_REPORT` | no | `CREATE_NEW_REPORT` writes each delivery to its own `<assemblyId>/` subfolder (legacy pipeline); `OVERWRITE_REPORT` replaces files in place. Every delivery is kept, so storage grows with retention. |
| `legacy_cur_include_split_cost_data` | bool | `false` | no | Adds split cost allocation data (ECS/EKS) to the legacy CUR. Default: resource IDs only. |
| `enable_kms_encryption` | bool | `false` | no | `true` encrypts the bucket with SSE-KMS using `kms_key_arn`; `false` uses SSE-S3 (AES256). Requires `kms_key_arn` when true. |
| `kms_key_arn` | string | `null` | conditional | Customer-managed KMS key ARN for SSE-KMS and the scoped KMS-decrypt statement. Required only when `enable_kms_encryption = true`. |
| `bucket_region` | string | — | yes | Region of the export bucket; used for the export `s3_region` and the `kms:ViaService` condition. Must match `^[a-z]{2}-[a-z]+-[0-9]$`. |
| `retention_days` | number | `730` | no | Lifecycle expiration for exported objects (default two years; the CCC pipelines need at least 13 months). Valid range 30–730 inclusive. |
| `enable_data_deletion` | bool | `false` | no | Drives bucket `force_destroy`. `false` protects a non-empty bucket from deletion; set `true` only to permit teardown of a non-empty bucket. |

## Outputs reference

All outputs are declared in `outputs.tf`; every output carries a `description`.

| Name | Value | Sensitive |
| ---- | ----- | --------- |
| `management_account_id` | `data.aws_caller_identity.current.account_id` — the deployment target account | no |
| `export_bucket_name` | `aws_s3_bucket.export.bucket` | no |
| `export_prefixes` | `{ cur2 = "cur2", coh = "coh" }`, plus `cur_legacy = "cur"` when the legacy CUR is enabled | no |
| `legacy_cur_report_name` | `ccc-cur-legacy` when enabled, else `null` | no |
| `export_bucket_region` | `aws_s3_bucket.export.region` — the bucket's region (the export `s3_region`) | no |
| `control_plane_region` | `"us-east-1"` — fixed Data Exports control-plane region | no |
| `ingestion_role_arn` | `aws_iam_role.ingestion.arn` | no |
| `external_id` | `var.external_id` (`null` when not enforced) | **yes** |
| `external_id_enforced` | `var.require_external_id` — tells CCC whether to send the ExternalId | no |
| `template_version` | `local.module_version` (`1.0.0`) | no |
| `encryption_type` | `SSE-KMS` when `enable_kms_encryption` is true, else `SSE-S3` | no |

Hand the non-sensitive outputs to CCC for onboarding; deliver `external_id` out-of-band (see [DEPLOYMENT.md](DEPLOYMENT.md)).

## Schema-correction table (for auditors)

The export resource in this module was verified against the AWS provider schema. The legacy `modules/aws_cc` module used a **fabricated** resource name and shape; it is not the target and must not be copied.

| Item | Fabricated (legacy) — WRONG | Verified correct |
| ---- | --------------------------- | ---------------- |
| Resource type | `aws_bcm_data_exports_export` | `aws_bcmdataexports_export` (no underscores in `bcmdataexports`) |
| Top-level shape | `export_definition { report_type, dimensions, metrics, time_period, schedule }` | `export { name, description, data_query { … }, destination_configurations { … }, refresh_cadence { … } }` |
| Column/data selection | `dimensions` + `metrics` lists | SQL `query_statement` against a named table + `table_configurations` |
| Format/compression | `report_format`, `compression` at top level | `s3_output_configurations { format, compression, output_type, overwrite }` |
| Destination | `output_settings { destination_type, s3_destination { bucket_arn, prefix } }` | `destination_configurations { s3_destination { s3_bucket, s3_prefix, s3_region, s3_output_configurations {…} } }` |
| Cadence value | `schedule { frequency = "DAILY" }` | `refresh_cadence { frequency = "SYNCHRONOUS" }` (only `SYNCHRONOUS` is valid) |

The one syntactic trap: `data_query.table_configurations` is a **map** attribute (assigned with `=`), while everything else nests as **blocks** (no `=`). `exports.tf` uses the correct form for each.

## Provider floor and upgrade guidance

Constraints live only in `versions.tf`: Terraform `>= 1.16.0`, AWS provider `~> 6.0` (locked to the newest 6.x, 6.74.0 at release). The random provider is not used.

- `~> 6.0` means `>= 6.0.0, < 7.0.0`; Dependabot proposes new 6.x releases weekly, and CI must pass before they are merged.
- The module moved from 5.x on 2026-11-28 after diffing the 5.100.0 and 6.74.0 schemas for every resource it uses. The only relevant change: `aws_s3_bucket.region` now means the region the resource is managed in, so the module reads the bucket's own region from `bucket_region`.
- Before a move to **7.x**, diff the schemas again for `aws_s3_bucket*`, `aws_bcmdataexports_export`, `aws_cur_report_definition`, `aws_iam_role*`, the two enrollment resources and the `aws_caller_identity` / `aws_partition` / `aws_iam_policy_document` data sources, read the upgrade guide, and plan against a test account.

## Least-privilege rationale (for security reviewers)

The `Ingestion_Role` (`iam.tf`) grants exactly the scoped read access CCC needs and nothing more:

- **S3** — `s3:GetObject` on the `cur2/*`, `coh/*` and (with the legacy CUR) `cur/*` prefixes only; no other object can be read. `s3:ListBucket` on the export bucket without a prefix condition, so CCC can list all key names in this bucket (it holds only cost exports), which leaves room for future CCC folders without a policy change.
- **Cost Explorer** — exactly `ce:GetCostForecast`, `ce:GetReservationPurchaseRecommendation`, `ce:GetRightsizingRecommendation`, `ce:GetSavingsPlansPurchaseRecommendation`.
- **Carbon emissions** — `sustainability:GetEstimatedCarbonEmissions`, `sustainability:GetEstimatedCarbonEmissionsDimensionValues` (the service supports no resource ARNs).
- **Compute Optimizer** — `compute-optimizer:Get*`, `compute-optimizer:Describe*`.
- **Cost Optimization Hub** — `cost-optimization-hub:Get*`, `cost-optimization-hub:List*`.
- **Organizations** — `organizations:ListAccounts` only (no `Describe*`, so SCP contents are not readable).
- **Data Exports** — `bcm-data-exports:Get*`, `bcm-data-exports:List*`.
- **KMS (conditional)** — `kms:Decrypt` and `kms:DescribeKey`, emitted **only** when `enable_kms_encryption = true`, scoped to the single `kms_key_arn` and guarded by `kms:ViaService = s3.{bucket_region}.amazonaws.com`. When KMS is off the statement does not exist (no `Resource = "*"` KMS fallback).

Non-negotiables enforced in code:

- **No `ReadOnlyAccess` and no `SecurityAudit`** managed policies are attached.
- **No wildcard `Action = "*"` / `service:*` blanket grant** appears in any `Allow` statement. The only prefix wildcards are the six read-verb prefixes the spec requires (Compute Optimizer `Get*`/`Describe*`, Cost Optimization Hub `Get*`/`List*`, Data Exports `Get*`/`List*`); the plan checks reject any other. `Resource = "*"` is used only for services with no resource-level ARNs (CE, Compute Optimizer, COH, Organizations, Data Exports); S3 and KMS are tightly scoped.
- **Trust is restricted** to the parameterized `External_Principal` ARN with an `sts:ExternalId` condition; the action is `sts:AssumeRole` only. Under the approved `require_external_id = false` exception the ExternalId condition is omitted, and CCC must verify customer ownership of the account ID at onboarding.
- **No IAM user and no long-lived access key** are created — access is via role assumption only.

## Onboarding verification (SoftwareOne side)

Anyone can deploy this public module, and CCC's trust principal is the same for every customer. A wrong or unknown account ID is harmless: without this deployment, no role trusts CCC and `AssumeRole` fails. The remaining risk is one contracted customer naming **another** customer's management account. That account's role does trust CCC, so the pull would succeed and the data would reach the wrong customer.

Until the ingestion sends a per-customer ExternalId, CCC must therefore confirm ownership **before the first pull**:

1. SoftwareOne issues a unique `customer_id` with the contract.
2. After assuming the role in the account the customer named, CCC reads the `CustomerId` tag of the CUR 2.0 export `ccc-cur2` (read access already granted through `bcm-data-exports:List*`):

   ```bash
   ARN=$(aws bcm-data-exports list-exports --region us-east-1 \
     --query "Exports[?ExportName=='ccc-cur2'].ExportArn" --output text)
   aws bcm-data-exports list-tags-for-resource --region us-east-1 --resource-arn "$ARN" \
     --query "ResourceTags[?Key=='CustomerId'].Value" --output text
   ```

3. The account is verified only if the export `ccc-cur2` exists and its `CustomerId` tag equals **that contract's** `customer_id`. A missing export, a missing tag or any other value means the account belongs to someone else: stop and do not pull.

This works because only the account owner can deploy into the account with that `customer_id`; the export, report and bucket names are the same in every account, so they prove nothing on their own. The check is a CCC process step; the module only makes it possible. A per-customer ExternalId (see CHANGELOG, Known debt) replaces it as the long-term control.

## Offboarding and teardown

- `terraform destroy` removes the `Ingestion_Role` and both exports.
- The export bucket is **retained by default** because `force_destroy = var.enable_data_deletion` and `enable_data_deletion` defaults to `false`. A destroy against a non-empty bucket fails rather than silently deleting data.
- To delete the bucket **and its data** on teardown, explicitly set `enable_data_deletion = true`, apply that change so `force_destroy = true` takes effect, then run `terraform destroy`.

Order of operations for a full teardown that removes data:

1. Set `enable_data_deletion = true`.
2. `terraform apply` (updates the bucket's `force_destroy`).
3. `terraform destroy` (removes role, exports, and the now-deletable bucket).

- **Re-deploying into the same account after a teardown that kept the bucket:** the name `swo-ccc-<account ID>` is fixed, so a new apply fails because the bucket already exists. Import it first (`terraform import 'module.cost_data_export.aws_s3_bucket.export' swo-ccc-<account ID>`) or delete it.

Full step detail is in [DEPLOYMENT.md](DEPLOYMENT.md#teardown).

## Migration from the old `modules/aws_cc` module

The legacy module used the fabricated `aws_bcm_data_exports_export` resource name and a `dimensions`/`metrics` data-selection shape (see the schema-correction table above). This module fixes both and changes the caller contract in two ways:

1. **You must pass two providers.** The module declares `configuration_aliases = [aws, aws.us_east_1]` and configures no provider internally, so the caller must supply both a default provider and a `us-east-1`-aliased provider:

   ```hcl
   provider "aws" {
     region = var.customer_region        # owns the bucket + IAM
   }

   provider "aws" {
     alias  = "use1"
     region = "us-east-1"                 # owns the export control plane
   }

   module "cost_data_export" {
     source = "./modules/aws-cost-data-export"

     providers = {
       aws           = aws
       aws.us_east_1 = aws.use1           # <-- new: required alias
     }

     # … variables …
   }
   ```

2. **Column selection is enumerated internally.** Data Exports SQL forbids `SELECT *`, so the module carries the full, verified CUR 2.0 column list in `locals.tf` and emits an explicit `SELECT … FROM COST_AND_USAGE_REPORT`. Callers no longer pass `dimensions`/`metrics`; the enumerated column set is owned by the module.

See [ARCHITECTURE.md](ARCHITECTURE.md) for the region-topology reasoning behind the two-provider split.
