# Design Document: AWS Cost Data Export

## Overview

This module is a **Terraform-only, exposure-and-access layer** that a customer deploys in their
own AWS account(s) so that SoftwareOne Cloud Cost Control ("CCC") can **pull** the customer's
cost, usage, inventory, and optimization-recommendation data. It provisions:

- A hardened **S3 export bucket** that receives two native AWS Data Exports.
- A **CUR 2.0 export** (`COST_AND_USAGE_REPORT`) and a **Cost Optimization Hub export**
  (`COST_OPTIMIZATION_RECOMMENDATIONS`), both created in `us-east-1`.
- A **least-privilege cross-account IAM role** (the Ingestion_Role) that CCC assumes to read the
  bucket and to call scoped cost/optimization/organization read APIs live.

The module is deployed **only in the customer's management (payer) account** and creates **no
member-account resources** (Requirement 9). Org-wide coverage is achieved without any member
footprint: the management-account **consolidated CUR 2.0 export** already contains billing for all
member accounts of the Organization, and the Ingestion_Role's **org-level read access** to Cost
Explorer, Compute Optimizer, Cost Optimization Hub, and Organizations APIs surfaces optimization and
recommendation data across the whole Organization from the management account alone.

The module creates **zero data-processing infrastructure** — no Lambda, Glue, EC2, ECS/EKS, or
Step Functions. All transformation and ingestion happen on CCC's side and are out of scope
(Requirement 1).

It supports two consumption modes through a single role (Requirement 13):
- **One-time report mode** — CCC pulls a CUR 2.0 / COH snapshot from S3 to demonstrate value.
- **Live subscription mode** — CCC assumes the role and pulls continuously via S3 and read APIs.

The verification bar for this iteration is static: `terraform fmt`, `terraform validate`, and a
clean `terraform plan` against the pinned provider set (Requirement 15). A sandbox account is
reserved for real applies in a later iteration.

### Critical schema correction (verified against provider docs)

A legacy module (`modules/aws_cc`, since **removed** from this repository) used a **fabricated schema** for the export resource. It is
**not** the target and must not be reintroduced. Verified facts against the HashiCorp AWS provider docs:

| Item | Fabricated (old module) — WRONG | Verified correct |
|------|----------------------------------|------------------|
| Resource type | `aws_bcm_data_exports_export` | **`aws_bcmdataexports_export`** (no underscores in `bcmdataexports`) |
| Top-level shape | `export_definition { report_type, dimensions, metrics, time_period, schedule }` | `export { name, description, data_query { … }, destination_configurations { … }, refresh_cadence { … } }` |
| Column/data selection | `dimensions` + `metrics` lists | SQL `query_statement` against a named table + `table_configurations` |
| Format/compression | `report_format`, `compression` at top level | `s3_output_configurations { format, compression, output_type, overwrite }` |
| Destination | `output_settings { destination_type, s3_destination { bucket_arn, prefix } }` | `destination_configurations { s3_destination { s3_bucket, s3_prefix, s3_region, s3_output_configurations {…} } }` |
| Cadence value | `schedule { frequency = "DAILY" }` | `refresh_cadence { frequency = "SYNCHRONOUS" }` (only `SYNCHRONOUS` is valid) |

**Version caveat (historical; since 2026-11-28 the module pins `~> 6.0`, re-verified against 6.74.0):** The `aws_bcmdataexports_export` resource was introduced in a 5.x minor release
**after 5.20.0** (provider v5.34.0). The steering pin `~> 5.20` means `>= 5.20.0, < 6.0.0`, which
resolves to the latest available 5.x and therefore **includes** this resource. The design keeps
the `~> 5.20` constraint per steering, but `versions.tf` will carry an inline comment recording
that the export resource requires an effective provider floor of v5.34.0. This is documented, not
silently assumed (Requirement 16.2).

**Replacement caveat:** Provider issue #46402 reports that changes to
`data_query.table_configurations` force resource replacement. Because our `table_configurations`
values are fixed by design (daily granularity, resources + split-cost on), this is acceptable; it
is called out in `docs/README.md` so operators understand that toggling these flags re-creates the
export.

---

## Architecture

The customer's **management (payer) account** holds the export bucket, both exports, and the
Ingestion_Role. The module creates **no member-account resources**: org-wide coverage comes from
the consolidated CUR 2.0 export (which already contains all member-account billing) and the
Ingestion_Role's org-level read APIs. CCC reaches everything by assuming a role with an ExternalId —
it never receives long-lived credentials.

```mermaid
flowchart TB
    subgraph CCC["CCC Platform Account (External — out of module scope)"]
        EXT["External_Principal\n(parameterized account_id + role)"]
    end

    subgraph MGMT["Customer Management / Payer Account (sole deployment target)"]
        direction TB
        subgraph CP["Control Plane (us-east-1 provider alias)"]
            CUR["aws_bcmdataexports_export\nCUR 2.0  (COST_AND_USAGE_REPORT)\nconsolidated: all member accounts"]
            COH["aws_bcmdataexports_export\nCOH  (COST_OPTIMIZATION_RECOMMENDATIONS)"]
        end
        BUCKET["Export_Bucket (S3, bucket region)\nPAB on / BucketOwnerEnforced / SSE / TLS-deny\nprefixes: cur2/  coh/"]
        ROLE["Ingestion_Role\ntrust: External_Principal + ExternalId\nscoped read: S3 + ce + compute-optimizer\n+ cost-optimization-hub + organizations\n+ bcm-data-exports (+ kms via service)\norg-level API reads cover all accounts"]
    end

    %% Export delivery (AWS service principals write to S3)
    CUR -- "bcm-data-exports\nwrite (SourceAccount + SourceArn)" --> BUCKET
    COH -- "service-principal write\n(SourceAccount + SourceArn)" --> BUCKET

    %% Consumption mode (a): one-time S3 snapshot
    EXT -- "AssumeRole + ExternalId" --> ROLE
    ROLE -- "(a) one-time: GetObject/ListBucket\nsnapshot pull" --> BUCKET

    %% Consumption mode (b): live API + S3
    ROLE -- "(b) live: ce:*Get/List/Describe,\ncompute-optimizer, cost-optimization-hub,\norganizations, bcm-data-exports (org-wide)" --> CP
```

### Region topology (Requirement 3)

- The provider configured by the **caller** (the customer's default region) owns the S3 bucket and
  all IAM resources (IAM is a global control plane; the bucket can live in any region).
- A **dedicated provider alias bound to `us-east-1`** (`aws.us_east_1`) owns both export
  control-plane resources. This makes deployment from any region succeed without error
  (Requirements 3.1–3.3). The export's `s3_region` argument is set to the **bucket's** region so the
  control plane in `us-east-1` writes to a bucket that may live elsewhere.

### Consumption modes (Requirement 13)

Both modes are served by the **same** Ingestion_Role — no extra roles:
- **One-time report mode (a):** CCC assumes the role and reads CUR 2.0 / COH snapshots from the
  export prefixes in the bucket (`s3:GetObject`, `s3:ListBucket`).
- **Live subscription mode (b):** CCC assumes the same role and additionally calls Cost Explorer,
  Compute Optimizer, Cost Optimization Hub, Organizations, and Data Exports read APIs. Because these
  APIs are called from the management account, they return org-wide data for all member accounts
  without any member-account role.

---

## Components and Interfaces

The module follows one-concern-per-file modular design (project-standards Unit 2, Separation of Concerns). All `.tf` files
live in the module root (`modules/aws-cost-data-export/`).

### `versions.tf`
- Declares `terraform { required_version = ">= 1.16.0" }` and `required_providers` for `aws ~> 6.0`
  (Requirements 15.1–15.4; the random provider was removed on 2026-11-25). **All** provider constraints live here and nowhere
  else (steering rule 4).
- Declares the two provider **configuration aliases** the module expects via `configuration_aliases`
  inside `required_providers.aws` — `aws` (default/bucket region) and `aws.us_east_1` (control
  plane). See "Provider consumption contract" below.
- Carries the inline comment recording the v5.34.0 effective floor for `aws_bcmdataexports_export`.

### `providers.tf` (consumption contract, not a configured provider)
The module **must not** configure providers internally with hardcoded regions (that would prevent
reuse and violate "no hardcoded values"). Instead it **requires the caller to pass two provider
configurations** through a `providers = { aws = …, aws.us_east_1 = … }` block. `versions.tf`
declares these via `configuration_aliases`. The README documents the consumption pattern:

```hcl
# Caller (root) module
provider "aws" { region = var.customer_region }          # bucket + IAM
provider "aws" { alias = "use1"  region = "us-east-1" }   # control plane

module "cost_data_export" {
  source = "./modules/aws-cost-data-export"
  providers = {
    aws           = aws
    aws.us_east_1 = aws.use1
  }
  # … variables …
}
```

Rationale: passing the alias in (rather than configuring it internally) keeps the module free of
hardcoded regions, lets the customer control credentials/assume-role chains, and still guarantees
exports land in `us-east-1` because the module pins those resources to `aws.us_east_1`
(Requirements 3.3, 10.1).

### `locals.tf`
- `common_tags` — the Standard_Tags map computed once and reused everywhere (Requirements 11.1–11.3).
- `module_version` — **single source of truth** for the version string, consumed by the `Version`
  tag and the `template_version` output (Requirement 10, no duplicated version strings).
- `cur_columns` — the fixed, fully-enumerated CUR 2.0 column list (see Data Models).
- `cur_query_statement` / `coh_query_statement` — computed SQL strings.
- `export_format` / `export_compression` — derived from the CSV toggle (see Data Models).
- `cur_prefix` / `coh_prefix` — distinct S3 prefixes.
- `bucket_name` — `swo-ccc-{management account ID}` (steering rule 31, revised 2026-11-25).

### `s3.tf`
Owns the export bucket and every hardening sub-resource:
`aws_s3_bucket`, `aws_s3_bucket_public_access_block`, `aws_s3_bucket_ownership_controls`,
`aws_s3_bucket_server_side_encryption_configuration`, `aws_s3_bucket_lifecycle_configuration`,
`aws_s3_bucket_versioning`, and `aws_s3_bucket_policy`.
(Requirements 7, 8.)

### `exports.tf`
Owns `aws_bcmdataexports_export.cur` (always) and `aws_bcmdataexports_export.coh` (optional, via
`count`). Both use `provider = aws.us_east_1` and `depends_on` the bucket policy so the service
principals can write on first refresh. (Requirements 2, 3, 4.1–4.2.)

### `iam.tf`
Owns the management-account `aws_iam_role.ingestion` (trust policy) and its inline
`aws_iam_role_policy` documents built with `aws_iam_policy_document` data sources for readability and
correctness. (Requirements 5, 6.)

### `variables.tf`
All input variables with `description` + `validation` blocks (Requirements 10, 16).

### `outputs.tf`
All onboarding outputs; `external_id` marked sensitive (Requirement 12).

### Interface summary (inputs → resources → outputs)

| Caller provides | Module produces | CCC consumes |
|-----------------|-----------------|--------------|
| `customer_id`, region, `external_principal_*`, `external_id`, toggles | Bucket + exports + Ingestion_Role (management account only) | Role ARN + ExternalId + bucket/prefixes/region |

---

## Data Models

### CUR 2.0 export configuration (Requirement 2)

`aws_bcmdataexports_export.cur` maps requirement clauses to verified arguments:

```hcl
export {
  name        = local.cur_export_name # "ccc-cur2", fixed in every setup
  description = "CCC CUR 2.0 full-column export"

  data_query {
    query_statement = local.cur_query_statement   # SELECT <all CUR2 columns> FROM COST_AND_USAGE_REPORT
    table_configurations = {
      COST_AND_USAGE_REPORT = {
        TIME_GRANULARITY                      = "DAILY"   # Req 2.3
        INCLUDE_RESOURCES                     = "TRUE"    # Req 2.4
        INCLUDE_SPLIT_COST_ALLOCATION_DATA    = "TRUE"    # Req 2.5
        INCLUDE_MANUAL_DISCOUNT_COMPATIBILITY = "FALSE"   # required: all keys must be set
        BILLING_VIEW_ARN                      = local.billing_view_arn  # required for CUR
      }
    }
  }

  destination_configurations {
    s3_destination {
      s3_bucket = aws_s3_bucket.export.bucket
      s3_prefix = local.cur_prefix              # "cur2"
      s3_region = aws_s3_bucket.export.region   # bucket region, not control-plane region
      s3_output_configurations {
        output_type = "CUSTOM"
        overwrite   = "OVERWRITE_REPORT"        # Req 2.7
        format      = local.export_format       # Req 2.6 / 2.9 / 2.10
        compression = local.export_compression
      }
    }
  }

  refresh_cadence {
    frequency = "SYNCHRONOUS"                   # Req 2.8 ("SYNC" → only valid value is SYNCHRONOUS)
  }
}
```

**Full-column selection (Requirement 2.2).** Data Exports SQL does not support `SELECT *`; the
complete CUR 2.0 schema must be enumerated explicitly. `local.cur_columns` holds the fixed CUR 2.0
column list (identity_*, bill_*, line_item_*, product_*, pricing_*, reservation_*, savings_plan_*,
discount_*, resource_tags, cost_category, split_line_item_* families) and
`local.cur_query_statement = "SELECT ${join(", ", local.cur_columns)} FROM COST_AND_USAGE_REPORT"`.
Keeping the list in a local makes the "complete column set" auditable and testable by a plan check.

**Format toggle (Requirements 2.6, 2.9, 2.10).** Format and compression are coupled in this API:

| `enable_csv_output` | `format` | `compression` |
|---------------------|----------|---------------|
| `false` (default)   | `PARQUET` | `PARQUET` |
| `true`              | `TEXT_OR_CSV` | `GZIP` |

```hcl
export_format      = var.enable_csv_output ? "TEXT_OR_CSV" : "PARQUET"
export_compression = var.enable_csv_output ? "GZIP" : "PARQUET"
```

This is the metamorphic "format default" invariant: with the toggle unset the plan yields Parquet;
setting it changes only the format/compression fields.

### Cost Optimization Hub export configuration (Requirement 4)

`aws_bcmdataexports_export.coh` (created when `enable_coh_export = true`, via `count`):
- Table: `COST_OPTIMIZATION_RECOMMENDATIONS`.
- `table_configurations` key for this table is `INCLUDE_ALL_RECOMMENDATIONS` (valid `TRUE`/`FALSE`).
  Default `"TRUE"` to expose the full recommendation set.
- Delivered to a **distinct prefix** `coh/` (Requirement 4.2).
- Same output coupling (Parquet default / CSV opt-in).
- **Note:** the COH export requires the Data Exports **service-linked role**
  (`AWSServiceRoleForBCMDataExports`). The module documents this prerequisite; it does not create
  compute. If the SLR is absent the apply fails loudly (no silent fallback, Requirement 16.2).

### S3 layout / prefixes & manifest discovery

```
s3://swo-ccc-{management account ID}/
├── cur2/                       # CUR 2.0 export root (Req 2)
│   └── ccc-cur2/
│       ├── metadata/           # manifest + schema (BILLING_PERIOD partitioned)
│       └── data/               # Parquet (or CSV.gz) partitions
└── coh/                        # Cost Optimization Hub export root (Req 4.2)
    └── ccc-coh/
        ├── metadata/
        └── data/
```

**Manifest discovery (informational for CCC).** Data Exports writes a manifest under each export's
`metadata/` path that enumerates the current data files for a billing period. Because `overwrite =
OVERWRITE_REPORT`, each billing period has a single current version; CCC reads the manifest to
locate the latest data files rather than listing blindly. The module exposes the bucket name and
both prefixes as outputs so CCC can resolve manifest paths without manual discovery (Requirement
12.2). No module-side processing is implied — discovery happens on CCC's side.

### Standard tags data model (Requirement 11)

`local.common_tags = { Product = "CloudCostControl", ManagedBy = "Terraform", CustomerId =
var.customer_id, Version = local.module_version, Environment = var.environment, Owner = var.owner }`
applied to every taggable resource (bucket, role, exports).

---

## IAM Design (Requirements 5, 6)

### Trust policy (Ingestion_Role)
- Principal: `arn:${partition}:iam::${var.external_principal_account_id}:role/${var.external_principal_role_name}`
  — the External_Principal is fully parameterized; **no hardcoded account ID** (Requirements 6.1,
  6.6, 10.1).
- Action: `sts:AssumeRole` only.
- Condition: `StringEquals { "sts:ExternalId" = var.external_id }` (Requirements 6.2), emitted only when
  `require_external_id = true`. The default is `false`, the approved exception while CCC cannot send
  an ExternalId; `external_id` must then be null (plan-time guards both ways).
- ExternalId is a **sensitive** variable, validated to ≥ 16 chars (Requirements 6.3, 6.4).
- **No IAM user, no access key** is ever created — role assumption only (Requirement 6.5).

### Permissions policy (scoped, no blanket wildcard actions in Allow — Requirement 5.8, steering rule 29)

| Sid | Actions | Resource scope | Req |
|-----|---------|----------------|-----|
| `ReadExportBucket` | `s3:GetObject`, `s3:ListBucket` | `GetObject`: `cur2/*`, `coh/*`, `cur/*` (legacy CUR) only; `ListBucket`: bucket ARN, no prefix condition | 5.1 |
| `CostExplorerRead` | `ce:GetCostForecast`, `ce:GetReservationPurchaseRecommendation`, `ce:GetRightsizingRecommendation`, `ce:GetSavingsPlansPurchaseRecommendation` | `*` (CE has no resource-level ARNs) | 5.2 |
| `SustainabilityRead` | `sustainability:GetEstimatedCarbonEmissions`, `sustainability:GetEstimatedCarbonEmissionsDimensionValues` | `*` (no resource-level ARNs) | 5.10 |
| `ComputeOptimizerRead` | `compute-optimizer:Get*`, `compute-optimizer:Describe*` | `*` | 4.4, 5.3 |
| `CostOptimizationHubRead` | `cost-optimization-hub:Get*`, `cost-optimization-hub:List*` | `*` | 4.3, 5.4 |
| `OrganizationsRead` | `organizations:ListAccounts` | `*` | 5.5 |
| `DataExportsRead` | `bcm-data-exports:Get*`, `bcm-data-exports:List*` | `*` | 5.6 |
| `KmsDecryptViaS3` (conditional) | `kms:Decrypt`, `kms:DescribeKey` | `var.kms_key_arn` | 5.9 |

Notes on least-privilege compliance:
- **No blanket wildcard actions** (`*` or `service:*`) appear in any Allow statement. The only
  prefix wildcards are the six read-verb prefixes Requirements 5.3, 5.4 and 5.6 mandate
  (`compute-optimizer:Get*`/`Describe*`, `cost-optimization-hub:Get*`/`List*`,
  `bcm-data-exports:Get*`/`List*`; steering rule 29, owner decision 2026-12-04). Cost Explorer,
  carbon emissions, Organizations, S3 and KMS use exact actions.
- **No `ReadOnlyAccess` / `SecurityAudit`** managed policies are attached (Requirement 5.7).
- `Resource = "*"` is used **only** for services that do not support resource-level permissions
  (CE, Compute Optimizer, COH, Organizations, Data Exports). S3 and KMS are tightly scoped.
- The `KmsDecryptViaS3` statement is added via `for_each`/conditional only when
  `enable_kms_encryption = true`, and carries `StringEquals { "kms:ViaService" =
  "s3.${var.bucket_region}.amazonaws.com" }` (Requirement 5.9, steering rule 28). When KMS is off,
  the statement does not exist (no `Resource = "*"` KMS fallback).

---

## S3 Hardening Design (Requirements 7, 8)

| Control | Design | Req / rule |
|---------|--------|-----------|
| Encryption | `aws_s3_bucket_server_side_encryption_configuration`: SSE-S3 (`AES256`) by default; SSE-KMS (`aws:kms` + `var.kms_key_arn`) when `enable_kms_encryption = true` | 7.1, 7.2 / 27 |
| KMS guard | validation: `enable_kms_encryption ⇒ kms_key_arn != null` | 7.3 / 11 |
| TLS deny | bucket policy `Deny` `s3:*` on `aws:SecureTransport = false`, principal `*` | 7.4 / 24 |
| Public access block | all four flags `true` | 7.5 / 22 |
| Ownership | `BucketOwnerEnforced` (ACLs disabled) | 7.6 / 23 |
| Lifecycle | `aws_s3_bucket_lifecycle_configuration` expiration = `var.retention_days` | 7.7 / 30 |
| Retention bounds | validation: `30 ≤ retention_days ≤ 730` | 7.8 / 30 |
| Deletion safety | `force_destroy = var.enable_data_deletion` (default `false`) | 7.9, 7.10, 14 / 15 |
| Versioning | enabled so `OVERWRITE_REPORT` keeps recoverable history; noncurrent expiration bounded | hardening |

### Bucket policy — confused-deputy protection (Requirement 8)
A single `aws_iam_policy_document` produces the bucket policy with two statements:

1. **Service-principal write grant** — `Effect = Allow`, `Action = s3:PutObject`, principal
   `bcm-data-exports.amazonaws.com` (only), `Resource` scoped to
   `cur2/*` and `coh/*` (Requirements 8.1, 8.2), with:
   - `StringEquals { "aws:SourceAccount" = data.aws_caller_identity.current.account_id }` (8.3)
   - `ArnLike { "aws:SourceArn" = "arn:${partition}:bcm-data-exports:us-east-1:${account_id}:export/*" }` (8.4)
2. **TLS deny** — as above.

Both `SourceAccount` and `SourceArn` are always present on the service-principal statement
(confused-deputy invariant).

---

## Variables Design (Requirements 10, 16)

Every variable has a `description`; every constrained variable has a `validation` block with an
actionable `error_message`; sensitive variables are `sensitive = true`. Customer-specific inputs have
no default; the CCC connection values default to the only supported values and reject any other
(owner decision 2026-12-10).

| Variable | Type | Default | Validation | Sensitive |
|----------|------|---------|------------|-----------|
| `customer_id` | string | — | non-empty, `^[a-z0-9-]+$`, length ≤ 256 (AWS tag-value limit; used only in the `CustomerId` tag, names are fixed) | no |
| `environment` | string | `Production` | one of allowed env values | no |
| `owner` | string | — | non-empty | no |
| `external_principal_account_id` | string | `084528496314` | 12-digit regex; only the default accepted | no |
| `external_principal_role_name` | string | `GetCostFromExternalAccount-role-l9sq95cg` | IAM role name regex; only the default accepted | no |
| `require_external_id` | bool | `false` | — (default is the approved exception) | no |
| `external_id` | string | `null` | length ≥ 16 when required; null when not (Req 6.3) | **yes** |
| `ingestion_role_name` | string | `SoftwareOneFinOpsConnector` | IAM name regex; only the default accepted | no |
| `enable_csv_output` | bool | `false` | — | no |
| `enable_coh_export` | bool | `true` | — | no |
| `enable_legacy_cur_export` | bool | `true` | — (Req 17) | no |
| `legacy_cur_format` | string | `textORcsv` | `textORcsv` or `Parquet` | no |
| `legacy_cur_compression` | string | `ZIP` | `ZIP`/`GZIP`/`Parquet`; cross-var: must match the format | no |
| `legacy_cur_report_versioning` | string | `CREATE_NEW_REPORT` | `CREATE_NEW_REPORT` or `OVERWRITE_REPORT` | no |
| `legacy_cur_include_split_cost_data` | bool | `false` | — | no |
| `enable_kms_encryption` | bool | `false` | cross-var: requires `kms_key_arn` | no |
| `kms_key_arn` | string | `null` | null or valid KMS ARN regex | no |
| `bucket_region` | string | — | valid region; used for KMS ViaService + `s3_region` | no |
| `retention_days` | number | `730` | `30 ≤ x ≤ 730` (Req 7.8) | no |
| `enable_data_deletion` | bool | `false` | — | no |

Cross-variable validation uses Terraform `validation` blocks that reference the constrained
variable plus a guard expression (TF ≥ 1.9 supports cross-variable references in `validation`; the
pinned floor is ≥ 1.5.0, so where cross-var references are unavailable the same guards are enforced
with a `precondition` in a `null_resource`-free `check` block / resource `lifecycle.precondition`
on the dependent resource). Version string comes solely from `local.module_version` (no duplication,
Requirement 10).

---

## Outputs Design (Requirement 12)

| Output | Source | Sensitive | Req |
|--------|--------|-----------|-----|
| `management_account_id` | `data.aws_caller_identity.current.account_id` | no | 12.1 |
| `export_bucket_name` | `aws_s3_bucket.export.bucket` | no | 12.2 |
| `export_prefixes` | `{ cur2, coh }` plus `cur_legacy` when the legacy CUR is on | no | 12.2 |
| `legacy_cur_report_name` | report name, or null when off | no | 17 |
| `export_bucket_region` | `aws_s3_bucket.export.region` | no | 12.3 |
| `control_plane_region` | `"us-east-1"` | no | 12.3 |
| `ingestion_role_arn` | `aws_iam_role.ingestion.arn` | no | 12.4 |
| `external_id` | `var.external_id` | **yes** | 12.6 |
| `external_id_enforced` | `var.require_external_id` | no | 6 |
| `template_version` | `local.module_version` | no | 12.7 |
| `encryption_type` | `var.enable_kms_encryption ? "SSE-KMS" : "SSE-S3"` | no | rule 21 |

Every output has a `description` (Requirement 12.8).

---

## Legacy CUR report (Requirement 17)

`aws_cur_report_definition.legacy` (count-gated by `enable_legacy_cur_export`, default `true`) is
created through the `aws.us_east_1` alias, because the legacy CUR API is served only from
us-east-1. It writes to `cur/` in the same bucket with `DAILY`, `refresh_closed_reports = true` and
the legacy-pipeline defaults: `CREATE_NEW_REPORT` (one timestamped `<assemblyId>/` subfolder per
delivery, the month manifest points to the latest), `ZIP`, `RESOURCES` only. When enabled, the
bucket policy adds the AWS-documented `billingreports.amazonaws.com` statements (ownership check on
the bucket, `PutObject` on `bucket/*`, both with `aws:SourceAccount` and
`aws:SourceArn = arn:aws:cur:us-east-1:{account}:definition/*`), and the Ingestion_Role may read
`cur/*`. When disabled, none of these exist. Exit plan: switch off once the CCC pipelines read
CUR 2.0.

## Organization-Wide Coverage from the Management Account (Requirement 9)

Org-wide coverage is achieved **entirely from the management account** — the module creates no
CloudFormation StackSet and no member-account IAM role (Requirements 9.2, 9.5), so there is zero
member-account footprint.

- **Consolidated CUR 2.0 covers all member accounts.** The `COST_AND_USAGE_REPORT` export created in
  the management (payer) account is inherently consolidated: it contains line items for every member
  account in the customer's AWS Organization. CCC therefore obtains org-wide cost and usage data
  from the single management-account export, with no per-account export needed (Requirement 9.3).
- **Org-level API reads cover optimization data.** The Ingestion_Role's scoped Cost Explorer,
  Compute Optimizer, Cost Optimization Hub, and Organizations read permissions are called from the
  management account, where these APIs return organization-wide results. This surfaces optimization
  and recommendation data for all member accounts without assuming any member-account role
  (Requirement 9.4).
- **No member footprint.** Because there is no StackSet and no member role, there is nothing to
  auto-enroll and no cross-account fan-out to manage; new accounts added to the Organization are
  automatically covered by the consolidated CUR and org-level APIs as soon as AWS includes them in
  consolidated billing.

---

## Correctness Properties

**Property-based testing is intentionally omitted for this feature.** This module is Infrastructure
as Code — declarative configuration rather than a pure function with input/output behavior — so
there is no algorithm to exercise across many generated inputs. The meaningful correctness
guarantees concern the **planned resource graph**, not computed runtime values. Per the project's
testing guidance, IaC is a case where PBT does not apply.

The invariants that would otherwise be "properties" are instead expressed as **plan-based and
static checks** and are fully enumerated in the Testing Strategy section under "Mapping
requirements' correctness properties → plan-based / static checks". Those checks (plan-JSON
assertions plus expected `terraform validate` failures for negative fixtures) are the correctness
mechanism for this module.

## Error Handling

The module fails **loudly at plan/validate time** for every invalid combination; it never
substitutes a silent default and never emits a broken resource.

| Condition | Mechanism | Req |
|-----------|-----------|-----|
| KMS enabled without key ARN | variable `validation` (cross-var guard) → actionable error | 7.3, 16.1 |
| `retention_days` outside 30–730 | variable `validation` | 7.8, 16.1 |
| ExternalId < 16 chars | variable `validation` | 6.3, 16.1 |
| Account ID / role name / region malformed | per-variable regex `validation` | 10.4 |
| Optional features disabled | `count`/`for_each` ⇒ zero resources, not broken ones | 16.3, 16.4 |
| Missing customer-specific input | no default; required variable ⇒ Terraform errors | 16.2 |
| CCC connection value other than the supported one | supported-value `validation` ⇒ plan fails | 6.6, 6.7 |

No `try()`/fallback defaults are used to mask missing security inputs. Optional features
(`coh_export`, `kms`, `data_deletion`) are modeled with `count`/`for_each` so a
disabled feature is **absent** from the plan rather than present-but-broken.

---

## Testing Strategy

### Why property-based testing does NOT apply here
This module is **Infrastructure as Code** — declarative configuration, not a pure function with
input/output behavior. Per the project's testing guidance, PBT is inappropriate for IaC: there is no
algorithm to exercise across 100+ generated inputs, and the meaningful guarantees are about the
**planned resource graph**, not runtime values. Accordingly there is **no Correctness Properties
(property-based) section** in this design. The "Correctness Properties" listed in `requirements.md`
are explicitly framed for **plan-based / static validation** and are mapped to concrete static
checks below.

### Verification bar (Requirement 15)
1. `terraform fmt -check` — formatting gate.
2. `terraform validate` — syntax/type validation; also surfaces variable `validation` failures for
   the negative cases below (with fixture `*.tfvars`).
3. `terraform plan` (against pinned providers, using a fixture var file) — must produce **no
   errors** and the expected resource set.
4. `checkov` (open-source CLI, version-pinned) — no high-severity findings (steering CI gate).
5. Sandbox `terraform apply` + post-apply `plan` drift check — **deferred to a later iteration**
   (sandbox account reserved); noted here so it is not forgotten.

### Mapping requirements' correctness properties → plan-based / static checks

Each invariant from `requirements.md` is verified by inspecting the plan JSON
(`terraform plan -out tfplan && terraform show -json tfplan`) or by asserting a `validate` failure.
These are implemented as lightweight assertions (e.g., a test harness using `terraform show -json`
parsed in Go `terraform-plugin-testing`/Terratest, or `conftest`/OPA policies over the plan JSON) in
a later iteration; the design fixes **what** each check asserts:

| Requirements property | Static / plan-based check |
|-----------------------|---------------------------|
| Encryption invariant | Plan shows SSE config on bucket for both KMS on/off fixtures; no fixture yields an unencrypted bucket. |
| Public-access invariant | Plan shows all four PAB flags `true`. |
| TLS invariant | Bucket policy JSON contains the `Deny` on `aws:SecureTransport=false`. |
| Least-privilege invariant | No Allow statement in the role policy has `Action` equal to `*`/`service:*`; no `ReadOnlyAccess`/`SecurityAudit` attachment exists. |
| Confused-deputy invariant | Service-principal write statement contains both `aws:SourceAccount` and `aws:SourceArn`. |
| ExternalId invariant | Trust policy contains `sts:ExternalId`; a `<16`-char fixture makes `validate` fail. |
| Region invariant | Both export resources are planned with the `aws.us_east_1` provider. |
| Format-default invariant | CSV-unset fixture → `format=PARQUET`; setting the toggle changes only format/compression. |
| Disabled-feature invariant | Disabling each optional feature yields zero planned resources for it. |
| Management-account-only invariant | Plan contains no `aws_cloudformation_stack_set`/`_instance` resource and no member-account IAM role; all resources target the management account. |
| Tagging invariant | Every taggable resource in the plan carries the full Standard_Tags set with `Product=CloudCostControl`. |
| Retention bounds (error) | Out-of-range `retention_days` fixture makes `validate` fail. |

### Negative-path fixtures (must fail validation, loudly)
`kms-without-key.tfvars`, `retention-out-of-range.tfvars`,
`externalid-too-short.tfvars`, `bad-account-id.tfvars`. Each is expected to fail `terraform
validate`/plan with the specific `error_message`, proving no silent fallback (Requirement 16.2).

### Unit / example checks (not PBT)
- A `plan`-time check that `local.cur_columns` is non-empty and the query string targets
  `COST_AND_USAGE_REPORT` (full-column completeness, Requirement 2.2).
- Snapshot of the rendered bucket policy and role policy JSON for review-time diffing.

---

## Offboarding and Teardown (Requirement 14)

- `terraform destroy` removes the Ingestion_Role and exports (Requirement 14.1).
- The Export_Bucket is **retained by default** because `force_destroy = false`; objects survive
  teardown so historical exports are not lost (Requirement 14.2).
- Explicit opt-in: setting `enable_data_deletion = true` flips `force_destroy` to `true`, allowing
  the bucket and all objects to be deleted on `destroy` (Requirements 7.10, 14.3).
- The offboarding procedure — including the explicit `enable_data_deletion = true` confirmation
  required to delete data, and the order of operations (destroy access first, then optionally
  delete data) — is documented in `docs/README.md` (Requirement 14.4).

---

## Requirements Traceability Matrix

| Requirement | Satisfied by (design section) |
|-------------|-------------------------------|
| 1 — No data-processing infra | Overview; Components (only S3/IAM/exports/data sources) |
| 2 — CUR 2.0 export | Data Models → CUR config; `exports.tf` |
| 3 — Control-plane region | Architecture → Region topology; `providers.tf`; `versions.tf` aliases |
| 4 — Cost Optimization exposure | Data Models → COH config; IAM (COH + Compute Optimizer); `exports.tf` |
| 5 — Least-privilege read | IAM Design → permissions policy table |
| 6 — External identity & trust | IAM Design → trust policy; Variables (`external_*`) |
| 7 — S3 hardening | S3 Hardening Design table |
| 8 — Bucket policy / confused-deputy | S3 Hardening → bucket policy |
| 9 — Org-wide coverage from management account | Organization-Wide Coverage from the Management Account section |
| 10 — Parameterization / no hardcoding | Variables Design; `locals.tf` (`module_version`); `providers.tf` |
| 11 — Standard tagging | `locals.tf`; Data Models → tags |
| 12 — Onboarding outputs | Outputs Design table |
| 13 — Consumption modes | Architecture → Consumption modes; single Ingestion_Role |
| 14 — Offboarding / teardown | Offboarding section; `force_destroy`/`enable_data_deletion` |
| 15 — Provider pinning / validation bar | `versions.tf`; Testing Strategy → verification bar |
| 16 — Robustness / explicit failure | Error Handling table; `count`/`for_each`; validations |

---

## Open Items / Notes for Implementation

- Confirm the exact CUR 2.0 column list against the Data Exports table dictionary at implementation
  time and freeze it in `local.cur_columns`; this list is the only place column completeness is
  defined.
- `BILLING_VIEW_ARN` resolves to the primary billing view
  (`arn:${partition}:billing::${account_id}:billingview/primary`) — confirm availability in the
  target partition.
- Provider issue #46402 (table_configurations changes force replacement) is acceptable given fixed
  config values; documented in README.
- (Revised 2026-11-28: the module now pins `~> 6.0`; the v5.34.0 floor below is historical.) Effective provider floor for `aws_bcmdataexports_export` was v5.34.0 within the `~> 5.20` pin —
  recorded inline in `versions.tf`.
- Member-account first-hand inventory was intentionally descoped in favor of org-level recommendation
  and cost feeds (consolidated CUR 2.0 + org-level APIs); this is reversible if CCC later requires
  per-account inventory that only a member-account role can provide.
- Sandbox apply + drift check is deferred to the next iteration per the stated verification bar.
