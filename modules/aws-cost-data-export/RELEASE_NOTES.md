# Release Notes — aws-cost-data-export

## v1.0.0 — 2026-12-11

**Status:** Release candidate. Offline verification chain green; applied and verified in a test
management account (CUR 2.0 and legacy CUR delivered, role access checked, no drift).

### Overview

`aws-cost-data-export` is the Terraform module a customer deploys in their AWS Organization
**management (payer) account** so that SoftwareOne Cloud Cost Control ("CCC") can **pull** cost,
usage, recommendation and carbon-emissions data. It creates a hardened S3 bucket, native AWS cost
exports and one least-privilege, read-only role that CCC assumes. It creates **no data-processing
infrastructure** (no Lambda, Glue, EC2, ECS/EKS or Step Functions), and nothing in member accounts.

### What the customer gets

| Item | Detail |
|---|---|
| Bucket | `swo-ccc-{management account ID}`, private, encrypted, HTTPS-only, versioned, 730-day expiry |
| CUR 2.0 | `cur2/`, Parquet, daily, all accounts in the Organization |
| Legacy CUR (on by default) | `cur/`, CSV in ZIP, one timestamped subfolder per delivery |
| Cost Optimization Hub export | `coh/`, Parquet |
| Optimization enrollment | Cost Optimization Hub and Compute Optimizer, all accounts and regions; stays on after removal |
| Role for CCC | `SoftwareOneFinOpsConnector` (the `ingestion_role_name` every customer currently uses), read-only, assumable only by the CCC role |

### What CCC can read

Bucket files under `cur2/`, `cur/` and `coh/`; cost forecast; Reserved Instance and Savings Plans
purchase recommendations; rightsizing recommendations; carbon emissions; the account list; Compute
Optimizer and Cost Optimization Hub recommendations; Data Exports status. Nothing else: no resource
inventory, no metrics, no access to member accounts, no write access.

### Customer steps outside Terraform

- **Required: enable Cost Explorer rightsizing recommendations** in Cost Management preferences
  (console only; AWS has no API for it). Steps and a CLI
  check: [DEPLOYMENT.md, Step 2.1](docs/DEPLOYMENT.md#21-enable-cost-explorer-rightsizing-recommendations-required).
- Cost Optimization Hub and Compute Optimizer are enrolled by the module; nothing to do by hand.

### Not included (by design)

Unused-resource reports (idle instances, unattached volumes, old snapshots and AMIs, unused IPs)
need read access inside every member account. That is the opt-in Tier 2 add-on
(`aws-cost-member-inventory`). Without it, those CCC reports stay empty.

### Prerequisites and deployment

See [docs/PREREQUISITES.md](docs/PREREQUISITES.md) and [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md).

### Known limitations

- First delivery can take **up to ~24 hours** after deployment.
- **ExternalId:** `require_external_id` defaults to `false` while the CCC ingestion cannot send one. Set it to `true` only when SoftwareOne gives you an `external_id`.
  See the CHANGELOG Known debt entry.
- The COH export needs the `AWSServiceRoleForBCMDataExports` service-linked role; otherwise the
  apply fails loudly.
- The bucket name is fixed per account: re-deploying after a teardown that kept the bucket requires
  importing or deleting it first.
- Full plan-JSON assertions need management-account credentials; offline runs stop at
  `terraform validate`.
