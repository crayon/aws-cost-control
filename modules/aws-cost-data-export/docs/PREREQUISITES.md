# Prerequisites

Everything that must be in place **before** you deploy `aws-cost-data-export`. For an overview see [README.md](README.md); for the step-by-step run see [DEPLOYMENT.md](DEPLOYMENT.md).

## Tooling

- **Terraform** `>= 1.16.0` (pinned in `versions.tf`; the cross-variable validations need 1.9 and `lifecycle { destroy = false }` on the enrollments needs 1.16). CI tests on the newest stable release.
- **AWS provider** `~> 6.0` (`>= 6.0.0, < 7.0.0`), locked to the newest 6.x. `terraform init` downloads it.
- **AWS CLI / credentials** for the **management account** with permission to create S3, IAM, and AWS Data Exports resources. Credentials are needed at `plan` time as well as `apply` time — the configuration reads `data.aws_caller_identity.current` (an STS `GetCallerIdentity` call), so a plan cannot complete without valid credentials.

## Account context

- The module **must run in the AWS Organization management (payer) account**. It is the sole deployment target; the module creates no member-account resources.
- **Consolidated billing must be enabled** for the Organization so the management-account CUR 2.0 export covers all member accounts. Org-wide optimization data is surfaced through the `Ingestion_Role`'s org-level API reads from this same account.

## Data Exports service-linked role (required for the COH export)

Creating a `COST_OPTIMIZATION_RECOMMENDATIONS` export requires the Data Exports service-linked role **`AWSServiceRoleForBCMDataExports`** to already exist in the account.

- **This module does not create the SLR** — creating a service-linked role is a one-time account bootstrap outside the module's exposure-and-access concern.
- If the SLR is **absent, the apply fails loudly** — there is no silent fallback or no-op. Ensure the SLR exists before applying with `enable_coh_export = true`.
- The SLR is normally created automatically the first time you create a Data Exports export in the console/API, or you can create it explicitly, for example:

  ```bash
  aws iam create-service-linked-role \
    --aws-service-name bcm-data-exports.amazonaws.com
  ```

  (If it already exists, this call reports that and no action is needed.)

## CUR 2.0 / Data Exports availability

- AWS **Data Exports** and **CUR 2.0** must be available in the account. Exports are created in the `us-east-1` control plane regardless of the bucket region.
- The **primary billing view** must exist. The CUR export sets `BILLING_VIEW_ARN = arn:{partition}:billing::{account_id}:billingview/primary`; this `billingview/primary` view is the default billing view and must be resolvable in the management account.

## Cost Explorer rightsizing recommendations (manual step, required)

> [!IMPORTANT]
> **Required.** Cost Explorer rightsizing recommendations must be enabled in the management account. AWS has no API or Terraform resource for this setting, so it is a one-time manual step in the console.

- The steps and a CLI check are in [DEPLOYMENT.md, Step 2.1](DEPLOYMENT.md#21-enable-cost-explorer-rightsizing-recommendations-required).
- Only a **management or standalone account** can enable it. Once enabled, it covers the member accounts as well, unless the management account blocks member access.
- Recommendations can take up to 24 hours to appear.
- The Cost Optimization Hub and Compute Optimizer enrollment done by the module does **not** replace this setting.
- Terraform cannot read the setting, so the customer confirms it to SoftwareOne at handover (DEPLOYMENT.md, Step 7).

Source: [AWS — Getting started with rightsizing recommendations](https://docs.aws.amazon.com/cost-management/latest/userguide/rr-getting-started.html).

## CCC connection values

CCC only reads data from accounts under contract.

### Set by the module (nothing to enter)

The current CCC pipelines can only reach your account through these values, so the module uses them by default and rejects any other value at `terraform plan`. You do not set them. When CCC supports new values, a new module version changes the defaults.

| Input | Default | Accepted values |
|---|---|---|
| `ingestion_role_name` | `SoftwareOneFinOpsConnector` | only the default |
| `external_principal_account_id` | `084528496314` | only the default |
| `external_principal_role_name` | `GetCostFromExternalAccount-role-l9sq95cg` | only the default |
| `require_external_id` | `false` (CCC cannot send an ExternalId yet; approved exception, see CHANGELOG, Known debt) | `true` only when SoftwareOne gives you an `external_id` |

The account ID and role names combine into the `Ingestion_Role` trust policy: the role `SoftwareOneFinOpsConnector` in your management account, assumable only by `arn:aws:iam::084528496314:role/GetCostFromExternalAccount-role-l9sq95cg`.

### Issued to you by SoftwareOne at contract signing

- **`customer_id`** — your unique customer identifier: lowercase letters, digits and hyphens, at most 256 characters. It is recorded in the `CustomerId` tag on every resource; CCC reads it from the exports to confirm the account belongs to your contract before the first pull. It is not part of any name: the exports (`ccc-cur2`, `ccc-coh`), the legacy report (`ccc-cur-legacy`) and the bucket (`swo-ccc-<account ID>`) are named the same for every customer.
- **`external_id`** — only if SoftwareOne asks you to enforce one (`require_external_id = true`): the per-customer ExternalId, at least 16 characters, delivered separately and never committed.

## Two AWS provider configurations

The module configures no provider internally and declares `configuration_aliases = [aws, aws.us_east_1]`. The caller **must** supply both:

- **`aws`** (default) — the customer's bucket/IAM region.
- **`aws.us_east_1`** — an alias pinned to `us-east-1` for the Data Exports control plane.

The exact wiring is shown in [DEPLOYMENT.md](DEPLOYMENT.md#step-3--write-the-configuration).

## Optional: customer-managed KMS key

Only if you intend to set `enable_kms_encryption = true`:

- Provide a **customer-managed KMS key ARN** in `kms_key_arn`. It is required when KMS encryption is enabled (validation fails loudly if it is missing) and must be a valid KMS key ARN.
- The key is used for SSE-KMS on the bucket and for the scoped KMS-decrypt statement on the `Ingestion_Role`, which is guarded by `kms:ViaService = s3.<the bucket's region>.amazonaws.com`, read from the bucket itself. Ensure the key policy permits the account to use it via S3.

When `enable_kms_encryption = false` (default), the bucket uses SSE-S3 (AES256) and no KMS key is needed.
