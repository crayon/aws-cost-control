# Release Notes — aws-cost-data-export

## v2.0.0 — 2026-07-01

**Status:** Pre-release / validated via `terraform validate` + `terraform plan`; sandbox apply
pending.

### Overview

`aws-cost-data-export` v2.0.0 is the initial clean, Terraform-only build of the exposure-and-access
layer a customer deploys in their AWS Organization **management (payer) account** so that SoftwareOne
Cloud Cost Control ("CCC") can **pull** cost, usage, and optimization-recommendation data. It
provisions a hardened S3 export bucket, native AWS Data Exports (CUR 2.0 and optional Cost
Optimization Hub), and a single least-privilege cross-account role that CCC assumes with an
ExternalId. It creates **zero data-processing infrastructure** (no Lambda, Glue, EC2, ECS/EKS, or
Step Functions) — all transformation happens on CCC's side.

This release supersedes the deprecated `modules/aws_cc` module, whose export schema was fabricated
and is not compatible with the AWS provider.

### Key capabilities

- **CUR 2.0 export** over `COST_AND_USAGE_REPORT` with the full enumerated column set, `DAILY`
  granularity, resources + split-cost-allocation data, Parquet output (gzip CSV opt-in), and
  `SYNCHRONOUS` refresh — delivered to the `cur2/` prefix.
- **Optional Cost Optimization Hub export** over `COST_OPTIMIZATION_RECOMMENDATIONS`, delivered to
  the `coh/` prefix, toggled by `enable_coh_export`.
- **Least-privilege `Ingestion_Role`** serving both consumption modes (one-time snapshot and live
  subscription) through a single role, scoped to S3 reads plus Cost Explorer / Compute Optimizer /
  Cost Optimization Hub / Organizations / Data Exports read APIs.
- **Management-account-only, org-wide by consolidation** — no member-account footprint; the
  consolidated CUR 2.0 export and org-level API reads cover the whole Organization.
- **Two-provider contract** — the caller supplies `aws` (bucket + IAM) and `aws.us_east_1` (Data
  Exports control plane); the module hardcodes no regions.

### Security posture highlights

- S3: all four public-access-block flags on, `BucketOwnerEnforced`, SSE-S3 default (optional
  SSE-KMS), TLS-deny bucket policy, versioning, and lifecycle retention.
- Confused-deputy protection: service-principal writes require both `aws:SourceAccount` and
  `aws:SourceArn`, scoped to the export prefixes only.
- IAM: `sts:ExternalId` trust condition (≥ 16 chars), `sts:AssumeRole` only, no IAM user or access
  key, no wildcard `Action = "*"` Allow, and no `ReadOnlyAccess` / `SecurityAudit` attachment.
- Conditional KMS-decrypt is scoped to the supplied key and guarded by `kms:ViaService`.

### Prerequisites

See [docs/PREREQUISITES.md](docs/PREREQUISITES.md) for the full list — management-account
credentials, consolidated billing, the `AWSServiceRoleForBCMDataExports` service-linked role (for
COH), the primary billing view, the two provider configurations, and the CCC-supplied trust inputs.

### Deployment

See [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md) for the step-by-step run (init → validate → plan →
apply → verify → teardown).

### Known limitations

- The COH export requires the Data Exports service-linked role
  **`AWSServiceRoleForBCMDataExports`** to exist in the account. If it is absent, the apply fails
  loudly — there is no silent fallback.
- First export delivery can take **up to ~24 hours** after the export is created; an empty prefix
  immediately after apply is expected.
- **Full plan-JSON assertions run in sandbox/CI, not fully offline.** The module reads
  `data.aws_caller_identity.current` (an STS `GetCallerIdentity` call), so a fully offline
  `terraform plan` cannot complete. Offline runs are limited to `terraform validate`; the complete
  plan-based assertions require management-account credentials.
