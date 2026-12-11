# AWS Cost Control — cost data export for SoftwareOne CCC

Terraform module for SoftwareOne customers: it shares the cost and usage data of your AWS Organization with **SoftwareOne Cloud Cost Control (CCC)**. You deploy it once in your AWS Organization's management (payer) account; CCC then reads your billing data with a read-only role.

- **What it creates:** one private S3 bucket (`swo-ccc-<account ID>`), AWS cost exports (CUR 2.0 and the legacy CUR), and one read-only IAM role for CCC. Nothing in member accounts, no compute.
- **What CCC can read:** the export files, cost forecasts, Reserved Instance and Savings Plans recommendations, rightsizing recommendations, carbon emissions and the account list. No resource inventory, no write access.
- **Not included:** unused-resource reports. They need access inside each member account and are offered as a separate, opt-in add-on (not released yet).

## Get started

1. Sign a CCC contract with SoftwareOne and receive your onboarding values.
2. Follow the **[deployment tutorial](modules/aws-cost-data-export/docs/DEPLOYMENT.md)** (about 30 minutes). Already on the previous CloudFormation setup? Follow the **[migration guide](modules/aws-cost-data-export/docs/MIGRATION.md)** instead.
3. Send the outputs to SoftwareOne. The first data arrives within 24 hours.

> [!IMPORTANT]
> **One required step is manual:** enable Cost Explorer rightsizing recommendations in the AWS console ([tutorial Step 2.1](modules/aws-cost-data-export/docs/DEPLOYMENT.md#21-enable-cost-explorer-rightsizing-recommendations-required)). AWS has no API for it, so Terraform cannot do it.

Use a released version. Version tags are named after the module (`aws-cost-data-export-vX.Y.Z`):

```hcl
source = "git::https://github.com/crayon/aws-cost-control.git//modules/aws-cost-data-export?ref=aws-cost-data-export-v1.0.0"
```

## Documentation

Everything is indexed in [docs/README.md](docs/README.md): architecture, prerequisites, parameter and output reference, security rationale, testing, and the changelog.
