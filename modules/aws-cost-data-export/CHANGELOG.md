# Changelog

All notable changes to the `aws-cost-data-export` Terraform module are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this module
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html). The version string is owned
by `local.module_version` in `locals.tf` (the single source of truth); entries here MUST match it.

## [1.0.0] - Unreleased

First public release: the exposure-and-access layer a customer deploys in their AWS Organization
management (payer) account so SoftwareOne Cloud Cost Control ("CCC") can pull cost, usage,
recommendation and emissions data. Management-account-only by design; unused-resource discovery is
the separate, opt-in Tier 2 add-on (`aws-cost-member-inventory`).

### Added

- **Hardened S3 export bucket** (`s3.tf`), named `swo-ccc-{management account ID}` (always 20
  characters; within the 34-character limit of the legacy CCC pipelines, which derive the name from
  the account ID):
  - all four public-access-block flags `true`; `BucketOwnerEnforced` (ACLs disabled);
  - SSE-S3 (`AES256`) by default, optional SSE-KMS (`enable_kms_encryption` + `kms_key_arn`);
  - bucket policy: TLS `Deny` on `aws:SecureTransport = false`; `s3:PutObject` on `bucket/*` for
    `bcm-data-exports.amazonaws.com` (and, with the legacy CUR, the AWS-documented
    `billingreports.amazonaws.com` grants), each limited to this account's own exports via
    `aws:SourceAccount` + `aws:SourceArn`;
  - versioning, and lifecycle expiry `retention_days` (default 730, range 30–730; the CCC pipelines
    need at least 13 months, and expired months cannot be reloaded).
- **CUR 2.0 export** (`aws_bcmdataexports_export.cur`) over `COST_AND_USAGE_REPORT` to `cur2/`:
  explicitly enumerated column set (`local.cur_columns`, verified against the live `get-table`
  schema), `DAILY`, resource IDs and split cost allocation data, Parquet by default (gzip CSV with
  `enable_csv_output`), created through the `aws.us_east_1` provider alias.
- **Legacy CUR report** (`aws_cur_report_definition.legacy`, **on by default** via
  `enable_legacy_cur_export` until the CCC pipelines read CUR 2.0) to `cur/`: `DAILY`, closed months
  refreshed, and defaults matching the legacy CCC pipeline: `CREATE_NEW_REPORT` (one timestamped
  `<assemblyId>/` subfolder per delivery), `ZIP`, resource IDs only. Configurable via
  `legacy_cur_format`, `legacy_cur_compression`, `legacy_cur_report_versioning` and
  `legacy_cur_include_split_cost_data`; invalid format/compression pairs fail at plan time.
- **Organization enrollment** in Compute Optimizer and Cost Optimization Hub (`optimization.tf`,
  `enable_optimization_enrollment`, default `true`): management and all member accounts, all regions,
  new accounts automatically. `lifecycle { destroy = false }`: destroy never opts the Organization
  out (owner decision 2026-11-28). Compute Optimizer is enrolled first; enabling both trusted-access
  integrations in parallel failed in the test account.
- **Cost Optimization Hub export** (`aws_bcmdataexports_export.coh`, `enable_coh_export`) to `coh/`,
  after the enrollment (validated: the export requires it). `FILTER = "{}"` is set explicitly,
  because AWS stores it when omitted and the provider then reports an inconsistent result.
- **Least-privilege `Ingestion_Role`** (`iam.tf`) named `SoftwareOneFinOpsConnector`, trusted only by
  `084528496314` / `GetCostFromExternalAccount-role-l9sq95cg`:
  - trust: only the parameterized CCC `External_Principal` role ARN, `sts:AssumeRole` only, with an
    `sts:ExternalId` condition unless `require_external_id = false` (see Known debt);
  - reads: the export bucket (`cur2/*`, `cur/*` with the legacy CUR, `coh/*`); exactly four Cost
    Explorer actions (`GetCostForecast`, `GetReservationPurchaseRecommendation`,
    `GetRightsizingRecommendation`, `GetSavingsPlansPurchaseRecommendation`); carbon emissions
    (`sustainability:GetEstimatedCarbonEmissions`, `GetEstimatedCarbonEmissionsDimensionValues`);
    `organizations:ListAccounts`; Compute Optimizer, Cost Optimization Hub and Data Exports reads;
    optional KMS decrypt scoped by `kms:ViaService`;
  - no IAM user or access key, no `Action = "*"`, no `ReadOnlyAccess` / `SecurityAudit`.
- **Onboarding outputs**: `management_account_id`, `export_bucket_name`, `export_prefixes`,
  `legacy_cur_report_name`, `export_bucket_region`, `control_plane_region`, `ingestion_role_arn`,
  `external_id` (sensitive), `external_id_enforced`, `template_version`, `encryption_type`.
- **Standard tags** on every taggable resource: `Product`, `ManagedBy`, `CustomerId`, `Version`,
  `Environment`, `Owner`.
- **Two-provider contract** (`configuration_aliases = [aws, aws.us_east_1]`) and pinning in
  `versions.tf`: Terraform `>= 1.16.0` (CI tests on the newest stable release, 1.17.2), AWS `~> 6.0`
  (locked at 6.74.0, the newest 6.x; moved from 5.x after a schema diff, the bucket region is read
  from the bucket's `bucket_region` attribute). Dependabot proposes updates weekly.
- **Fixed names, the same in every CCC setup**: exports `ccc-cur2` and `ccc-coh`, legacy report
  `ccc-cur-legacy`, so files land in `cur2/ccc-cur2/`, `coh/ccc-coh/` and `cur/ccc-cur-legacy/`.
  `customer_id` is not part of any name; it is the `CustomerId` tag, which SoftwareOne reads to
  verify that the account belongs to the customer's contract.
- **`customer_id` checks at plan time**: lowercase letters, digits and hyphens only, at most 256
  characters (the AWS tag-value limit).
- **Tests** (`tests/`): 13 negative-path fixtures, plan-JSON assertions and an offline assertion
  self-test; `./verify.sh` runs all offline gates.
- **Runnable example** (`examples/basic`) that forwards every module input and guards the target
  account with `allowed_account_ids`.

### Design decisions / notes

- **Management-account-only, org-wide by consolidation.** No StackSet, no member-account role, no
  resource-level reads (no EC2, CloudWatch or similar). The consolidated CUR covers every member
  account, and the org-level read APIs run from the management account. Unused-resource discovery
  needs access inside member accounts, so it lives in the opt-in Tier 2 add-on.
- **Verified against the live API** in a test management account before release: the Data Exports
  principal is `bcm-data-exports.amazonaws.com` (`billing-reports.amazonaws.com` does not exist);
  `CreateExport` rejects prefix-scoped write grants, because its permission check writes a test
  object at the bucket root; the schema uses `product_instancesku` and `recommendation_id` in
  lowercase.
- **Prefix wildcards only where the module needs them** (2026-12-04): `compute-optimizer:Get*`/`Describe*`, `cost-optimization-hub:Get*`/
  `List*`, `bcm-data-exports:Get*`/`List*`. Every other action is exact, never `*` or `service:*`;
  the plan checks enforce this allowlist. The optional KMS statement grants only `kms:Decrypt` and
  `kms:DescribeKey` (the read-only role never needs `kms:GenerateDataKey*`).
- **CCC connection values default to the only supported values** (owner decision 2026-12-10):
  `ingestion_role_name`, `external_principal_account_id` and `external_principal_role_name` default
  to CCC's values and reject any other at `plan`, so a typo cannot deploy a role CCC can never
  assume; `require_external_id` defaults to `false` (see Known debt). Customers enter only
  `customer_id`, `owner` and `environment`. New CCC values come with a new module
  version.
- **No `bucket_region` input** (review of the public PR, 2026-12-10): the bucket is created in the
  default provider's region, and the exports, the `export_bucket_region` output and the KMS
  `kms:ViaService` condition all read the bucket's actual region. A separate input could disagree
  with it and silently leave CCC unable to decrypt SSE-KMS files.
- **No "bring your own bucket" option** (owner decision 2026-12-04). The module always creates its
  own bucket: the CCC pipelines need the data in its layout, and a second bucket costs little.
  Customers moving from the previous CloudFormation setup run both side by side, then remove the
  old stack (`docs/MIGRATION.md`).
- **Supersedes the internal `modules/aws_cc` prototype**, whose export schema did not match the AWS
  provider.

### Known debt

- **Legacy CUR** exists only because the CCC pipelines cannot read CUR 2.0 yet. Exit: set
  `enable_legacy_cur_export = false` (removes the report, its bucket grants and the `cur/*` read
  path), then remove the option.
- **Approved exception: no ExternalId yet** (2026-11-24, approved by the CCC product owner,
  SoftwareOne): `require_external_id = false` while the CCC ingestion cannot send an ExternalId
  (on the CCC roadmap). Since 2026-12-10 this is also the **default** (owner decision), so a
  customer who leaves it out does not end up with a role CCC cannot assume. Until then, SoftwareOne
  verifies that each account belongs to the customer's contract before the first pull. Exit: a module
  version that defaults `require_external_id` to `true`, with the per-customer `external_id`
  issued by SoftwareOne (in-place role update), then remove the toggle. Marked `TODO(debt)` in
  `iam.tf`.
