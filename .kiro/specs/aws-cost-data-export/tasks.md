# Implementation Plan: AWS Cost Data Export

## Overview

This plan converts the approved design into incremental, dependency-ordered Terraform coding tasks
for the new module at `modules/aws-cost-data-export/`. The legacy `modules/aws_cc` module has been
**removed** from this repository; its export schema was known-incorrect and MUST NOT be reintroduced.

Each task builds on the previous ones and ends by wiring resources into the module graph so there
is no orphaned code. The verification bar for every task is static and non-negotiable per steering:
`terraform fmt -check`, `terraform validate`, and a clean `terraform plan` against the pinned
provider set (AWS `~> 6.0` since 2026-11-28, Terraform `>= 1.16.0`), plus a `checkov` CLI scan with no
high-severity findings. Steering is binding: no shortcuts, no fallbacks, no silent failures,
one-concern-per-file modular design, fully verified.

Because this module is Infrastructure as Code (declarative configuration, not a pure function),
property-based testing does not apply (per the design's Testing Strategy). The correctness
mechanism is **plan-based and static checks**: expected `terraform validate` failures for negative
fixtures, and assertions over `terraform show -json` plan output. These appear as concrete tasks
below rather than property-test sub-tasks.

## Tasks

- [x] 1. Module scaffolding and provider contract
  - [x] 1.1 Create `versions.tf` with pinned providers and configuration aliases
    - Create `modules/aws-cost-data-export/versions.tf`
    - Declare `terraform { required_version = ">= 1.16.0" }`
    - Declare `required_providers` for `aws` (`~> 5.20`) and `random` (`~> 3.6`); all provider
      constraints live ONLY in this file
    - Declare `configuration_aliases = [aws, aws.us_east_1]` inside `required_providers.aws`
    - Add a prominent inline comment recording that `aws_bcmdataexports_export` has an effective
      provider floor of v5.34.0 (within `~> 5.20`), with rationale and upgrade guidance
    - _Requirements: 3.3, 15.1, 15.2, 15.3, 15.4_

  - [x] 1.2 Create `providers.tf` consumption-contract documentation
    - Create `modules/aws-cost-data-export/providers.tf`
    - Do NOT configure providers internally (no hardcoded regions); document the required caller
      `providers = { aws = …, aws.us_east_1 = … }` block as a header comment
    - Explain that `aws` owns the bucket/IAM and `aws.us_east_1` owns the export control plane
    - _Requirements: 3.1, 3.2, 3.3, 10.1_

  - [x] 1.3 Create `locals.tf` skeleton with single-source version and tags
    - Create `modules/aws-cost-data-export/locals.tf`
    - Define `common_tags` (Product=`CloudCostControl`, ManagedBy, CustomerId, Version, Environment, Owner)
    - Define `module_version` as the single source of truth for the version string (consumed by the
      `Version` tag and `template_version` output)
    - Stub placeholders for `bucket_name`, `cur_prefix`, `coh_prefix` to be filled in later tasks
    - _Requirements: 10.1, 11.1, 11.2, 11.3, 15.4_

  - [x]* 1.4 Verify scaffolding with fmt and validate
    - Run `terraform fmt -check` and `terraform init -backend=false && terraform validate`
    - _Requirements: 15.5_

- [x] 2. Input variables and validation
  - [x] 2.1 Create `variables.tf` with all variables from the design Variables table
    - Create `modules/aws-cost-data-export/variables.tf`
    - Define every variable in the design (customer_id, environment, owner, external_principal_*,
      external_id, ingestion_role_name, enable_csv_output, enable_coh_export, enable_kms_encryption,
      kms_key_arn, bucket_region, retention_days, enable_data_deletion)
    - Every variable has a `description`; security-critical inputs have no default
    - Mark `external_id` `sensitive = true`
    - _Requirements: 10.2, 10.3, 10.5, 6.4_

  - [x] 2.2 Add per-variable and cross-variable validation guards
    - Regex/length validations: `customer_id` (`^[a-z0-9-]+$`; length ≤ 19 added 2026-11-26, legacy CCC name limit 34), `external_principal_account_id`
      (12-digit), `external_id` (length ≥ 16), `kms_key_arn` (null or valid KMS ARN),
      `bucket_region` (valid region), IAM role-name regexes, `retention_days` (`30 ≤ x ≤ 730`)
    - Cross-variable guards (validation block or resource `precondition`): KMS-enabled requires
      `kms_key_arn`
    - Every validation has an actionable `error_message`
    - _Requirements: 6.3, 7.3, 7.8, 10.4, 16.1, 16.2_

  - [x]* 2.3 Add negative-path validation fixtures
    - Create `modules/aws-cost-data-export/tests/fixtures/` `*.tfvars` that MUST fail validate:
      `kms-without-key.tfvars`, `retention-out-of-range.tfvars`,
      `externalid-too-short.tfvars`, `bad-account-id.tfvars`
    - _Requirements: 16.1, 16.2_

- [x] 3. S3 export bucket and hardening
  - [x] 3.1 Create the bucket and random suffix in `s3.tf`
    - Create `modules/aws-cost-data-export/s3.tf`
    - `random_string.bucket_suffix` (8-char, lowercase) and `aws_s3_bucket.export` named
      `softwareone-ccc-cur-{customer_id}-{suffix}` via `local.bucket_name` (revised 2026-11-25:
      now `swo-ccc-{account ID}`, random suffix removed)
    - `force_destroy = var.enable_data_deletion` (default false)
    - Apply `local.common_tags`
    - _Requirements: 7.9, 7.10, 11.1, 14.2, 14.3_

  - [x] 3.2 Add bucket hardening sub-resources
    - `aws_s3_bucket_public_access_block` (all four flags true)
    - `aws_s3_bucket_ownership_controls` (`BucketOwnerEnforced`)
    - `aws_s3_bucket_server_side_encryption_configuration` (SSE-S3 `AES256` default; SSE-KMS
      `aws:kms` + `var.kms_key_arn` when `enable_kms_encryption`)
    - `aws_s3_bucket_versioning` (enabled) and `aws_s3_bucket_lifecycle_configuration`
      (expiration = `var.retention_days`, bounded noncurrent expiration)
    - _Requirements: 7.1, 7.2, 7.5, 7.6, 7.7_

  - [x]* 3.3 Write unit/plan checks for bucket hardening
    - Plan-JSON assertions: encryption present (SSE-S3 or SSE-KMS), all four PAB flags true,
      ownership `BucketOwnerEnforced`, lifecycle expiration equals `retention_days`
    - _Requirements: 7.1, 7.2, 7.5, 7.6, 7.7_

- [x] 4. Bucket policy and confused-deputy protection
  - [x] 4.1 Build the bucket policy document and attach it
    - In `s3.tf`, add `data.aws_caller_identity.current` and an `aws_iam_policy_document` producing:
      (1) service-principal write Allow for `bcm-data-exports.amazonaws.com`
      (corrected: `billing-reports.amazonaws.com` is not a valid principal), scoped to `bucket/*` (Data Exports rejects prefix scoping), with
      `aws:SourceAccount` = account id and `aws:SourceArn` ArnLike on the export ARN pattern;
      (2) TLS `Deny` on `aws:SecureTransport = false` for principal `*`
    - Attach via `aws_s3_bucket_policy.export`
    - _Requirements: 7.4, 8.1, 8.2, 8.3, 8.4_

  - [x]* 4.2 Write plan checks for the bucket policy
    - Plan-JSON assertions: TLS deny present; service-principal write statement carries both
      `SourceAccount` and `SourceArn`; write is `s3:PutObject` on `bucket/*` only
    - _Requirements: 7.4, 8.1, 8.2, 8.3, 8.4_

- [x] 5. Checkpoint - bucket and policy verified
  - Ensure all tests pass, ask the user if questions arise.
  - Run `terraform fmt -check`, `terraform validate`, `terraform plan` on a passing fixture; run
    `checkov` and confirm no high-severity S3 findings.

- [x] 6. CUR 2.0 export
  - [x] 6.1 Add CUR locals (column enumeration, query, format coupling, prefixes)
    - In `locals.tf`: fully enumerate `cur_columns` (identity_*, bill_*, line_item_*, product_*,
      pricing_*, reservation_*, savings_plan_*, discount_*, resource_tags, cost_category,
      split_line_item_* families); `cur_query_statement = "SELECT … FROM COST_AND_USAGE_REPORT"`;
      `export_format`/`export_compression` derived from `enable_csv_output`
      (PARQUET/PARQUET default, TEXT_OR_CSV/GZIP when CSV); set `cur_prefix = "cur2"`,
      `coh_prefix = "coh"`; `billing_view_arn`
    - _Requirements: 2.2, 2.6, 2.9, 2.10_

  - [x] 6.2 Create the CUR 2.0 export resource in `exports.tf`
    - Create `modules/aws-cost-data-export/exports.tf`
    - `aws_bcmdataexports_export.cur` with `provider = aws.us_east_1`, `depends_on` the bucket policy
    - `data_query` using `local.cur_query_statement` and `table_configurations` for
      `COST_AND_USAGE_REPORT` (TIME_GRANULARITY=DAILY, INCLUDE_RESOURCES=TRUE,
      INCLUDE_SPLIT_COST_ALLOCATION_DATA=TRUE, INCLUDE_MANUAL_DISCOUNT_COMPATIBILITY=FALSE,
      BILLING_VIEW_ARN)
    - `destination_configurations` (s3_bucket, `cur2` prefix, `s3_region` = bucket region,
      output_type CUSTOM, overwrite OVERWRITE_REPORT, format/compression from locals)
    - `refresh_cadence { frequency = "SYNCHRONOUS" }`; apply `local.common_tags`
    - _Requirements: 2.1, 2.3, 2.4, 2.5, 2.7, 2.8, 3.1, 3.3_

  - [x]* 6.3 Write plan checks for the CUR export
    - Plan-JSON assertions: export planned in `us-east-1`; format defaults to Parquet when CSV
      unset and only format/compression change when set (metamorphic); full column set present;
      destination prefix `cur2`
    - _Requirements: 2.2, 2.6, 2.10, 3.1, 3.2_

- [x] 7. Cost Optimization Hub export
  - [x] 7.1 Add COH locals and the optional export resource
    - In `locals.tf`: `coh_query_statement` against `COST_OPTIMIZATION_RECOMMENDATIONS`
    - In `exports.tf`: `aws_bcmdataexports_export.coh` gated by `count = var.enable_coh_export ? 1 : 0`,
      `provider = aws.us_east_1`, table_configurations key `INCLUDE_ALL_RECOMMENDATIONS = "TRUE"`,
      distinct `coh` prefix, same format coupling, `depends_on` bucket policy, common tags
    - _Requirements: 4.1, 4.2, 4.5_

  - [x]* 7.2 Write plan checks for the COH export toggle
    - Plan-JSON assertions: with `enable_coh_export = false` zero COH resources are planned
      (disabled-feature invariant); when enabled, the `coh` prefix differs from `cur2`
    - _Requirements: 4.2, 4.5, 16.3, 16.4_

- [x] 8. Ingestion IAM role (management account)
  - [x] 8.1 Create the trust policy and role in `iam.tf`
    - Create `modules/aws-cost-data-export/iam.tf`
    - `aws_iam_role.ingestion` with trust `aws_iam_policy_document`: principal built from
      `external_principal_account_id` + `external_principal_role_name` (no hardcoded account),
      action `sts:AssumeRole` only, `StringEquals` `sts:ExternalId = var.external_id`
    - Create no IAM user and no access key; apply common tags
    - _Requirements: 6.1, 6.2, 6.5, 6.6, 13.3_

  - [x] 8.2 Create the scoped permissions policy
    - Build permissions via `aws_iam_policy_document` with statements: S3 read scoped to bucket +
      `cur2/*`/`coh/*`; the four CE actions CCC calls (2026-11-25: narrowed from `ce:Get*/List*/Describe*`);
      `sustainability:GetEstimatedCarbonEmissions*`; `compute-optimizer:Get*/Describe*`;
      `cost-optimization-hub:Get*/List*`; `organizations:ListAccounts`;
      `bcm-data-exports:Get*/List*`; conditional KMS-decrypt statement (only when
      `enable_kms_encryption`) scoped to `var.kms_key_arn` with `kms:ViaService` =
      `s3.{bucket_region}.amazonaws.com`
    - No `Action = "*"` Allow; do NOT attach `ReadOnlyAccess`/`SecurityAudit`
    - Attach as inline `aws_iam_role_policy`
    - _Requirements: 4.3, 4.4, 5.1, 5.2, 5.3, 5.4, 5.5, 5.6, 5.7, 5.8, 5.9, 13.1, 13.2_

  - [x]* 8.3 Write plan checks for least-privilege
    - Plan-JSON assertions: no wildcard action in any Allow; `ReadOnlyAccess`/`SecurityAudit` absent;
      trust policy contains `sts:ExternalId`; KMS statement present only when KMS enabled
    - _Requirements: 5.7, 5.8, 5.9, 6.2_

- [x] 9. Organization-wide coverage (management-account only) — verification
  - [x] 9.1 Verify no member-account footprint exists in the plan
    - Assert the module contains NO `aws_cloudformation_stack_set` / `aws_cloudformation_stack_set_instance`
      resources and NO member-account IAM role anywhere in the module
    - Confirm no `stackset.tf` file remains and no `member_template_body` local persists
    - Confirm org-wide coverage relies solely on the consolidated CUR 2.0 export (all member-account
      billing) plus the Ingestion_Role's org-level API read access (Cost Explorer, Compute Optimizer,
      Cost Optimization Hub, Organizations)
    - _Requirements: 9.1, 9.2, 9.3, 9.4, 9.5_

- [x] 10. Outputs
  - [x] 10.1 Create `outputs.tf` with all onboarding outputs
    - Create `modules/aws-cost-data-export/outputs.tf`
    - `management_account_id`, `export_bucket_name`, `export_prefixes`, `export_bucket_region`,
      `control_plane_region`, `ingestion_role_arn`, `external_id` (sensitive),
      `template_version` (from `local.module_version`), `encryption_type`
    - Every output has a `description`
    - _Requirements: 12.1, 12.2, 12.3, 12.4, 12.5, 12.6, 12.7, 12.8_

- [x] 11. Checkpoint - module compiles and plans end to end
  - Ensure all tests pass, ask the user if questions arise.
  - Run `terraform fmt -check`, `terraform validate`, `terraform plan` on a passing fixture; confirm
    the expected resource set and `checkov` no high-severity findings.

- [x] 12. Example usage
  - [x] 12.1 Create `examples/basic` caller wiring both provider aliases
    - Create `modules/aws-cost-data-export/examples/basic/main.tf` (and `variables.tf`/`terraform.tfvars`
      as needed) declaring `provider "aws"` (default) and `provider "aws" { alias = "use1" }`
      (us-east-1), passing `providers = { aws = aws, aws.us_east_1 = aws.use1 }`
    - Provide minimal variables (management-account only; no member/StackSet variables); ensure
      `source` resolves to the correct module path
    - _Requirements: 3.3, 10.1_

  - [x]* 12.2 Verify the example validates and plans
    - Run fmt/validate/plan in `examples/basic` against the pinned providers
    - _Requirements: 15.5, 15.6_

- [x] 13. Plan-based / static correctness checks (full mapping)
  - [x]* 13.1 Implement plan-JSON assertion script for correctness invariants
    - Create a script under `modules/aws-cost-data-export/tests/` that runs `terraform plan -out` +
      `terraform show -json` on a passing fixture and asserts each correctness property:
      encryption, public-access, TLS, least-privilege, confused-deputy, ExternalId, region,
      format-default, disabled-feature, opt-out, tagging (Product=CloudCostControl), retention bounds
    - _Requirements: 16.1, 16.2, 16.3, 16.4_

  - [x]* 13.2 Automate negative-path validate tests
    - Script that runs `terraform validate` against each fixture from 2.3 and asserts each FAILS
      with the expected actionable error
    - _Requirements: 16.1, 16.2_

- [x] 14. Documentation
  - [x] 14.1 Write `docs/README.md`
    - Create `modules/aws-cost-data-export/docs/README.md` covering: architecture; provider-alias
      consumption contract showing BOTH aliases; full parameter reference; least-privilege
      rationale; the published schema-correction table for auditors; the provider-floor rationale
      (v5.34.0 effective floor under `~> 5.20`) with upgrade guidance; the COH service-linked-role
      (`AWSServiceRoleForBCMDataExports`) prerequisite; offboarding/teardown including the
      `enable_data_deletion` confirmation; a note explaining that org-wide coverage is
      management-account-only (consolidated CUR 2.0 export covers all member-account billing and the
      Ingestion_Role's org-level API reads cover optimization/recommendation data — no member-account
      footprint); and a migration note for users of the old `aws_cc` module name showing how to
      supply `aws.us_east_1` and enumerate CUR columns
    - _Requirements: 1.3, 3.3, 4.1, 5.8, 12.2, 14.4_

  - [x] 14.2 Write CHANGELOG, RELEASE_NOTES, and TESTING_CHECKLIST
    - Create `modules/aws-cost-data-export/CHANGELOG.md`, `RELEASE_NOTES.md`, and
      `TESTING_CHECKLIST.md` (fmt/validate/plan/checkov gates + negative-path + plan-JSON checks)
    - Version strings match `local.module_version`
    - _Requirements: 12.7, 14.4_

- [x] 15. CI wiring
  - [x] 15.1 Add CI workflow for fmt, validate, and security scan
    - Create a CI workflow under the module (e.g., `.github/workflows/` or repo CI config) running
      `terraform fmt -check`, `terraform init -backend=false`, `terraform validate`, and
      the `checkov` CLI (fail on high severity)
    - _Requirements: 15.1, 15.2, 15.3, 15.5_

  - [x] 15.2 Add CI step running the negative-path validate tests
    - Wire the script from 13.2 into CI so each negative fixture must fail validation
    - _Requirements: 16.1, 16.2_

  - [x] 15.3 Add CI pre-apply alias/region check
    - Add a pre-apply validation step asserting the caller passed both provider aliases and that
      `aws.us_east_1` maps to `us-east-1` (fail loudly otherwise — no silent fallback)
    - _Requirements: 3.3, 15.6, 16.2_

- [x] 16. Final verification
  - [x] 16.1 Run the full validation chain against a fixture and clean up
    - Run `terraform fmt -check`, `terraform validate`, and `terraform plan` against a passing
      fixture; confirm no errors and the expected resource set (bucket + hardening + policy + CUR
      export + optional COH + ingestion role + outputs)
    - Remove any temporary plan/`.terraform`/`tfplan` artifacts created during verification
    - _Requirements: 15.5, 15.6_

- [ ] 17. Credentialed sandbox verification (release gate — OUTSTANDING)
  - Tasks 1–16 are complete and CI-green, but the full plan-JSON assertions (tasks 3.3 + 4.2 +
    13.1 + 6.3) run only WITH AWS credentials. They are currently exercised OFFLINE against
    synthetic plan JSON via the assertion self-test (`tests/plan_checks_selftest.sh`); they have NOT
    been run against a real plan/apply. This task converts the DEFERRED assertions into verified PASS
    and is the only substantive work outstanding before release sign-off.
  - [ ] 17.1 Configure sandbox credentials for the gated CI job
    - Provide `AWS_SANDBOX_ROLE_ARN` + `AWS_REGION` (OIDC) so the gated `plan-checks` CI job runs
      `tests/plan_checks.sh` with real management-account credentials and exits 0 on all assertions
      (currently the job reports `skipping`)
    - _Requirements: 3.3, 4.2, 13.1, 6.3 (credentialed execution)_
  - [ ] 17.2 Complete the sandbox apply checklist
    - Execute `TESTING_CHECKLIST.md` §4 (sandbox apply) against the reserved sandbox account: apply,
      verify the deployed bucket/policy/exports/role, capture outputs, then teardown (§5)
    - _Requirements: TESTING_CHECKLIST §4–5_
  - [ ] 17.3 Reconcile and attach evidence
    - Attach the credentialed plan-checks output and the sandbox apply/teardown evidence; flip the
      `TESTING_CHECKLIST.md` DEFERRED lines to PASS
    - _Requirements: 15.5, 15.6_

## Notes

- Tasks marked with `*` are optional (tests, verification helpers, and CI/plan-check scripting) and
  can be skipped for a faster MVP; core implementation tasks are never optional.
- This module is IaC, so there are no property-based tests; correctness is enforced through
  `terraform validate` negative fixtures and `terraform show -json` plan assertions (tasks 13.1/13.2).
- Each task references specific requirement clauses for traceability; the legacy `modules/aws_cc`
  module has been removed and must not be reintroduced.
- Checkpoints (tasks 5, 11) ensure incremental validation against the steering quality gates.
- User-requested additions are explicit tasks: provider-floor documentation (1.1, 14.1), CI
  pre-apply alias/region check (15.3), published schema-correction table (14.1), automated
  negative-path tests (13.2, 15.2), and the old-module migration note (14.1).

## Task Dependency Graph

```json
{
  "waves": [
    { "id": 0, "tasks": ["1.1", "1.2", "1.3"] },
    { "id": 1, "tasks": ["1.4", "2.1"] },
    { "id": 2, "tasks": ["2.2"] },
    { "id": 3, "tasks": ["2.3", "3.1"] },
    { "id": 4, "tasks": ["3.2"] },
    { "id": 5, "tasks": ["3.3", "4.1"] },
    { "id": 6, "tasks": ["4.2", "6.1"] },
    { "id": 7, "tasks": ["6.2"] },
    { "id": 8, "tasks": ["6.3", "7.1"] },
    { "id": 9, "tasks": ["7.2", "8.1"] },
    { "id": 10, "tasks": ["8.2"] },
    { "id": 11, "tasks": ["8.3", "10.1"] },
    { "id": 12, "tasks": ["9.1", "12.1"] },
    { "id": 13, "tasks": ["12.2", "13.1", "13.2"] },
    { "id": 14, "tasks": ["14.1", "14.2"] },
    { "id": 15, "tasks": ["15.1", "15.2", "15.3"] },
    { "id": 16, "tasks": ["16.1"] }
  ]
}
```
