# Changelog

All notable changes to the `aws-cost-data-export` Terraform module are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this module
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html). The version string is owned
by `local.module_version` in `locals.tf` (the single source of truth); entries here MUST match it.

## [Unreleased]

### Added
- Carbon emissions read on the `Ingestion_Role`: `sustainability:GetEstimatedCarbonEmissions` and
  `sustainability:GetEstimatedCarbonEmissionsDimensionValues`.
- Legacy CUR report (`enable_legacy_cur_export`, **default `true`** until the CCC pipelines read
  CUR 2.0; `legacy_cur_format`
  `textORcsv` or `Parquet`) via `aws_cur_report_definition` in us-east-1, delivered to `cur/` in the
  same bucket: DAILY, closed months refreshed. Defaults match the legacy CCC pipeline:
  `CREATE_NEW_REPORT` (one `<assemblyId>/` subfolder per delivery), `ZIP`, resource IDs only;
  configurable via `legacy_cur_compression`, `legacy_cur_report_versioning` and
  `legacy_cur_include_split_cost_data`. `CREATE_NEW_REPORT` keeps every delivery, so storage grows
  with retention. When enabled, the bucket policy adds the AWS-documented `billingreports.amazonaws.com`
  grants and the `Ingestion_Role` can also read `cur/*`. New output `legacy_cur_report_name`.
- `require_external_id` (default `true`) and the `external_id_enforced` output. With `false`, the
  `Ingestion_Role` trust policy omits the `sts:ExternalId` condition and `external_id` must be
  unset. Two negative fixtures cover the new guards (`externalid-missing`,
  `externalid-set-while-disabled`).

### Changed
- **Bucket name is now `swo-ccc-<management account ID>`** (approved 2026-11-25), replacing
  `softwareone-ccc-cur-<customer_id>-<random 8>`. Always 20 characters, within the legacy CCC SQL
  limit of 35, and derivable from the account ID. The random provider and `random_string.bucket_suffix`
  are removed. **Breaking for existing deployments:** the bucket is replaced (S3 cannot rename);
  data in the old bucket is not migrated.
- `retention_days` default raised from 90 to 730 days (approved 2026-11-25). The CCC pipelines need at
  least 13 months of history, and expired months cannot be reloaded. The 30–730 range is unchanged.
- Least privilege (steering rule 29): Cost Explorer narrowed from `ce:Get*/List*/Describe*` to the
  four actions CCC calls (`GetCostForecast`, `GetReservationPurchaseRecommendation`,
  `GetRightsizingRecommendation`, `GetSavingsPlansPurchaseRecommendation`); Organizations narrowed
  from `List*/Describe*` to `ListAccounts` (no longer exposes SCP contents via `DescribePolicy`).
  Any other CE/Organizations call the ingestion makes will now be denied.

### Fixed (found by the first real apply against a test management account)
- Bucket policy principal `billing-reports.amazonaws.com` does not exist (S3 `MalformedPolicy`).
  Data Exports documents only `bcm-data-exports.amazonaws.com`.
- Column casing: the Data Exports API rejects `product_instanceSKU` and `recommendation_ID`;
  the live `get-table` schema uses `product_instancesku` and `recommendation_id`.
- Bucket policy write grant is now `s3:PutObject` on `bucket/*`. `CreateExport` rejects the previous
  `cur2/*` / `coh/*` scoping, and also `bucket/*` combined with a Deny outside those prefixes
  ("S3 bucket permission validation failed"). Verified with probe exports against the live API.
- `tests/validate_negative.sh` now clears ambient `TF_VAR_*` so a shell value cannot mask a
  fixture's guard.

### Known debt
- Legacy CUR exists only because the CCC consumer cannot read CUR 2.0 yet. Exit: once CCC reads
  CUR 2.0, set `enable_legacy_cur_export = false` (removes the report, its bucket grants and the
  `cur/*` read path), then remove the option.
- **Approved exception to steering rule 26** (2026-11-24, approved by Michael Filipsen,
  SoftwareOne): `require_external_id = false` while the CCC ingestion cannot send an ExternalId.
  ExternalId support is on the CCC roadmap. Risk: without the ExternalId, CCC must verify
  customer ownership of each management account ID at onboarding (confused-deputy). Exit: once
  CCC sends ExternalId, set `require_external_id = true` per customer, re-apply (in-place role
  update), then remove the toggle. Marked `TODO(debt)` in `iam.tf`.
- Cross-variable validations (`kms_key_arn`, `external_id`) need Terraform >= 1.9, but
  `versions.tf` declares `>= 1.5.0`.

## [2.0.0] - 2026-07-01

Initial clean, Terraform-only, **management-account-only** build of the exposure-and-access layer a
customer deploys in their AWS Organization management (payer) account so SoftwareOne Cloud Cost
Control ("CCC") can pull cost, usage, and optimization data. This is a ground-up rebuild that
supersedes the deprecated `modules/aws_cc` module (see Design decisions / notes).

### Added

- **Hardened S3 export bucket** (`s3.tf`) — `softwareone-ccc-cur-{customer_id}-{random_suffix}`:
  - all four public-access-block flags `true`;
  - `BucketOwnerEnforced` ownership (ACLs disabled);
  - SSE-S3 (`AES256`) by default, optional SSE-KMS (`aws:kms` + `kms_key_arn`) when
    `enable_kms_encryption = true`;
  - bucket policy with a TLS `Deny` on `aws:SecureTransport = false` and a service-principal write
    grant carrying confused-deputy protection (`aws:SourceAccount` + `aws:SourceArn`), scoped to the
    `cur2/*` and `coh/*` prefixes only;
  - lifecycle retention (`retention_days`, default 90, bounded 30–730) and bucket versioning.
- **CUR 2.0 export** (`exports.tf`, `aws_bcmdataexports_export.cur`) over `COST_AND_USAGE_REPORT`:
  - full, explicitly enumerated CUR 2.0 column set (`local.cur_columns`; Data Exports SQL forbids
    `SELECT *`);
  - `TIME_GRANULARITY = DAILY`, `INCLUDE_RESOURCES = TRUE`,
    `INCLUDE_SPLIT_COST_ALLOCATION_DATA = TRUE`, `INCLUDE_MANUAL_DISCOUNT_COMPATIBILITY = FALSE`,
    `BILLING_VIEW_ARN` set to the account's primary billing view;
  - Parquet output (`OVERWRITE_REPORT`) by default, gzip CSV when `enable_csv_output = true`;
  - `refresh_cadence { frequency = "SYNCHRONOUS" }`; created via the `aws.us_east_1` provider alias.
- **Optional Cost Optimization Hub (COH) export** (`aws_bcmdataexports_export.coh`) over
  `COST_OPTIMIZATION_RECOMMENDATIONS`, gated by `count = var.enable_coh_export ? 1 : 0`, delivered to
  a distinct `coh/` prefix with `INCLUDE_ALL_RECOMMENDATIONS = "TRUE"`.
- **Least-privilege cross-account `Ingestion_Role`** (`iam.tf`):
  - trust restricted to the parameterized `External_Principal` ARN with an `sts:ExternalId`
    condition and `sts:AssumeRole` only — no IAM user, no long-lived access key;
  - scoped read access: S3 (`GetObject`/`ListBucket` on the bucket + `cur2/*`/`coh/*`),
    `ce:Get*/List*/Describe*`, `compute-optimizer:Get*/Describe*`,
    `cost-optimization-hub:Get*/List*`, `organizations:List*/Describe*`,
    `bcm-data-exports:Get*/List*`;
  - conditional KMS-decrypt statement (only when `enable_kms_encryption = true`), scoped to
    `kms_key_arn` and guarded by `kms:ViaService = s3.{bucket_region}.amazonaws.com`;
  - no wildcard `Action = "*"` Allow; no `ReadOnlyAccess` / `SecurityAudit` attachment.
- **Two-provider consumption contract** — the module configures no provider internally and declares
  `configuration_aliases = [aws, aws.us_east_1]`. The caller passes `aws` (bucket + IAM) and
  `aws.us_east_1` (Data Exports control plane) via a `providers = { … }` block.
- **Provider pinning** (`versions.tf`, the single source of constraints): Terraform `>= 1.5.0`,
  AWS `~> 5.20` (with a documented effective floor of v5.34.0 for `aws_bcmdataexports_export`),
  random `~> 3.6`.
- **Onboarding outputs** (`outputs.tf`): `management_account_id`, `export_bucket_name`,
  `export_prefixes`, `export_bucket_region`, `control_plane_region`, `ingestion_role_arn`,
  `external_id` (sensitive), `template_version`, `encryption_type`.
- **Standard tag set** on every taggable resource: `Product = CloudCostControl`, `ManagedBy`,
  `CustomerId`, `Version` (= `local.module_version`), `Environment`, `Owner`.
- **Input validation guards** with actionable error messages: `customer_id` charset,
  `external_principal_account_id` 12-digit, `external_id` length ≥ 16, `retention_days` 30–730,
  `bucket_region` format, and the cross-variable `enable_kms_encryption ⇒ kms_key_arn` guard.
- **Negative-path validation fixtures + plan-check script** (`tests/`): four `*.tfvars` fixtures
  that must fail `terraform validate` (kms-without-key, retention-out-of-range,
  externalid-too-short, bad-account-id), a `passing.tfvars` baseline, a two-provider harness, and
  `plan_checks.sh` asserting the bucket-hardening and bucket-policy invariants over `terraform show
  -json`.
- **Documentation** (`docs/`): README (index, parameter/output reference, schema-correction table,
  least-privilege rationale, provider-floor guidance, teardown), ARCHITECTURE, PREREQUISITES, and
  DEPLOYMENT.

### Design decisions / notes

- **Management-account-only, org-wide by consolidation.** Every resource targets the management
  (payer) account. The module intentionally creates **no CloudFormation StackSet and no
  member-account IAM role** — the member-account StackSet path is descoped. Org-wide coverage comes
  from the consolidated CUR 2.0 export (which already contains billing for all member accounts) plus
  the `Ingestion_Role`'s org-level API reads (Cost Explorer, Compute Optimizer, Cost Optimization
  Hub, Organizations) from the management account.
- **Supersedes `modules/aws_cc`.** The deprecated `modules/aws_cc` module used a **fabricated**
  export schema (`aws_bcm_data_exports_export` with a `dimensions`/`metrics` shape) that does not
  match the AWS provider. This module replaces it with the verified `aws_bcmdataexports_export`
  resource (enumerated `query_statement` + `table_configurations`). The legacy module is a reference
  for security patterns only and must not be copied.
