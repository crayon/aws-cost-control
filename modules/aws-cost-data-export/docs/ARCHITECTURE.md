# Architecture

How the `aws-cost-data-export` module fits together — what is deployed, how, and why. For the parameter/output tables and rationale, see [README.md](README.md).

## What is deployed, and why

Everything lives in the customer's **management (payer) account**. There is no StackSet and no member-account role. Org-wide coverage is achieved without any member footprint:

- the consolidated **CUR 2.0 export** already contains billing line items for every member account of the Organization, and
- the **`Ingestion_Role`**'s org-level API reads (Cost Explorer, Compute Optimizer, Cost Optimization Hub, Organizations) return organization-wide results when called from the management account.

CCC reaches everything by assuming the role with an ExternalId; it never receives long-lived credentials.

```mermaid
flowchart TB
    subgraph CCC["CCC platform account (external — out of module scope)"]
        EXT["External_Principal\n(parameterized account_id + role)"]
    end

    subgraph MGMT["Customer management / payer account (sole deployment target)"]
        direction TB
        subgraph CP["Control plane (us-east-1 provider alias)"]
            CUR["aws_bcmdataexports_export.cur\nCOST_AND_USAGE_REPORT\nconsolidated: all member accounts"]
            COH["aws_bcmdataexports_export.coh (optional)\nCOST_OPTIMIZATION_RECOMMENDATIONS"]
            LCUR["aws_cur_report_definition.legacy (default on)\nlegacy CUR, CSV in ZIP"]
        end
        BUCKET["Export bucket (S3, bucket region)\nPAB on / BucketOwnerEnforced / SSE / TLS-deny\nswo-ccc-{account ID}\nprefixes: cur2/  cur/  coh/"]
        ROLE["Ingestion_Role\ntrust: External_Principal (+ ExternalId when required)\nscoped read: S3 + 4 ce actions + sustainability\n+ organizations:ListAccounts + compute-optimizer\n+ cost-optimization-hub + bcm-data-exports (+ kms via service)"]
    end

    CUR -- "bcm-data-exports\nwrite (SourceAccount + SourceArn)" --> BUCKET
    COH -- "service-principal write\n(SourceAccount + SourceArn)" --> BUCKET
    LCUR -- "billingreports\nwrite (SourceAccount + SourceArn)" --> BUCKET

    EXT -- "AssumeRole (+ ExternalId when required)" --> ROLE
    ROLE -- "(a) one-time: GetObject / ListBucket snapshot pull" --> BUCKET
    ROLE -- "(b) live: ce / sustainability / compute-optimizer\n/ cost-optimization-hub / organizations / bcm-data-exports (org-wide)" --> CP
```

## Region topology (the two-provider split)

The module configures no provider internally (no hardcoded regions) and instead requires the caller to pass two provider configurations via the `providers` map. `versions.tf` declares them with `configuration_aliases = [aws, aws.us_east_1]`.

- **`aws` (default provider)** owns the **S3 bucket and all IAM resources**. IAM is a global control plane, and the bucket may live in any region (`bucket_region`).
- **`aws.us_east_1` (aliased)** owns the **Data Exports control-plane resources** (`aws_bcmdataexports_export` for CUR 2.0 and COH). These must be created in `us-east-1` regardless of the caller's region, so binding them to a dedicated `us-east-1` alias lets deployment succeed from any region.

The export's `s3_region` argument is set to the **bucket's** region (`aws_s3_bucket.export.region`), so the `us-east-1` control plane writes to a bucket that may live elsewhere. This is why `control_plane_region` (always `us-east-1`) and `export_bucket_region` are distinct outputs.

## Consumption modes (one role, two paths)

Both modes are served by the same `Ingestion_Role` — no extra roles:

- **One-time report mode** — CCC assumes the role and reads CUR 2.0 / COH snapshots from the `cur2/` and `coh/` prefixes (`s3:GetObject`, `s3:ListBucket`).
- **Live subscription mode** — CCC assumes the same role and additionally calls the scoped Cost Explorer, Compute Optimizer, Cost Optimization Hub, Organizations, and Data Exports read APIs. Because those calls originate from the management account, they return org-wide data.

## S3 layout

```
s3://swo-ccc-{management account ID}/
├── cur2/                       # CUR 2.0 export root
│   └── ccc-cur2-{customer_id}/
│       ├── metadata/           # manifest + schema
│       └── data/               # Parquet (or CSV.gz) partitions
├── cur/                        # Legacy CUR root (enable_legacy_cur_export, default true)
│   └── ccc-cur-legacy-{customer_id}/
│       └── {yyyymmdd}-{yyyymmdd}/  # per billing period: Manifest.json (points to the latest assembly)
│           └── {assemblyId}/       # one per delivery (CREATE_NEW_REPORT), a timestamp such as 20261127T032501Z: .csv.zip
└── coh/                        # Cost Optimization Hub export root (when enabled)
    └── ccc-coh-{customer_id}/
        ├── metadata/
        └── data/
```

The exports use `overwrite = OVERWRITE_REPORT`, so each billing period has a single current version; CCC reads the per-export manifest under `metadata/` to locate current data files. Bucket versioning is enabled so overwrites still leave prior versions recoverable, and a lifecycle rule bounds noncurrent versions to 7 days.

## Data-flow write path

The exports are created with `depends_on = [aws_s3_bucket_policy.export]` because the AWS Data Exports service principal (`bcm-data-exports.amazonaws.com`, the only principal AWS documents for Data Exports delivery) must be authorized to write to the bucket **before** the first synchronous refresh runs. Terraform cannot infer this ordering from an attribute reference (the export does not reference the policy), so the dependency is explicit. The bucket policy limits those writes to `s3:PutObject` on the bucket's objects (Data Exports rejects prefix-scoped grants) and enforces `aws:SourceAccount` + `aws:SourceArn` (confused-deputy protection).

## File / component map

| File | Owns |
| ---- | ---- |
| `versions.tf` | Terraform + provider version constraints and the two `configuration_aliases` (single source of provider constraints) |
| `providers.tf` | Documentation-only provider **consumption contract** (no provider blocks, no resources) |
| `locals.tf` | `module_version`, `common_tags`, the enumerated CUR/COH column lists and query statements, prefixes, bucket name, format/compression toggle, billing-view ARN |
| `variables.tf` | All input variables with `description` + `validation` |
| `s3.tf` | Export bucket, all hardening sub-resources, and the bucket policy |
| `exports.tf` | `aws_bcmdataexports_export.cur` (always), `.coh` (via `count`) on the `aws.us_east_1` provider, and the legacy `aws_cur_report_definition` |
| `optimization.tf` | Organization enrollment in Compute Optimizer and Cost Optimization Hub (count-gated, `destroy = false`) |
| `iam.tf` | `Ingestion_Role`, its trust policy, and its inline scoped-permissions policy |
| `outputs.tf` | Onboarding outputs (`external_id` marked sensitive) |

## Export configuration highlights

- **CUR 2.0** (`aws_bcmdataexports_export.cur`) — `table_configurations` for `COST_AND_USAGE_REPORT` set `TIME_GRANULARITY = DAILY`, `INCLUDE_RESOURCES = TRUE`, `INCLUDE_SPLIT_COST_ALLOCATION_DATA = TRUE`, `INCLUDE_MANUAL_DISCOUNT_COMPATIBILITY = FALSE`, and `BILLING_VIEW_ARN = arn:{partition}:billing::{account}:billingview/primary`. Output is `CUSTOM` / `OVERWRITE_REPORT`; refresh cadence is `SYNCHRONOUS`.
- **COH** (`aws_bcmdataexports_export.coh`) — created only when `enable_coh_export = true`; `table_configurations` for `COST_OPTIMIZATION_RECOMMENDATIONS` sets `INCLUDE_ALL_RECOMMENDATIONS = TRUE`. Same output/cadence coupling as CUR.
- **Format toggle** — `enable_csv_output = false` (default) → `PARQUET`/`PARQUET`; `true` → `TEXT_OR_CSV`/`GZIP`. The format and compression locals move together from the single toggle.

> The column completeness for both tables is enumerated explicitly in `locals.tf` because Data Exports SQL does not support `SELECT *`. Toggling any `table_configurations` flag can force export replacement, so the flags and the column list are kept coupled in code.
