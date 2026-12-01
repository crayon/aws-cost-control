###############################################################################
# examples/basic/main.tf — Minimal root-module caller for aws-cost-data-export.
#
# This is a runnable ROOT module: it configures the two AWS providers the module
# requires and wires them through the `providers` map. Unlike the test harness,
# it configures real providers (region-only; credentials come from the standard
# AWS credential chain), so it validates standalone.
#
# Provider ownership split (see the module's providers.tf):
#   - default `aws`     : owns the S3 export bucket + all IAM (management account)
#   - `aws.use1` (alias): owns the AWS Data Exports control plane (us-east-1)
#
# This example passes ONLY the module's current (management-account-only) inputs.
# There are NO member-account / StackSet variables — the module deploys solely in
# the management/payer account.
#
# NOTE: `terraform plan`/`apply` read data.aws_caller_identity.current (an STS
# GetCallerIdentity call), so they require valid management-account credentials.
# `terraform init -backend=false` + `terraform validate` run offline.
###############################################################################

terraform {
  # Providers are inherited via the module's own required_providers /
  # configuration_aliases contract (declared in the module's versions.tf).
  # A root module only needs to pin the Terraform core version here.
  required_version = ">= 1.16.0"
}

# Default provider — owns the export bucket and IAM. Region is the customer's
# bucket/IAM region. Credentials come from the ambient AWS credential chain.
# allowed_account_ids makes the provider fail fast (before any API write) if the
# ambient credentials resolve to any account other than the intended target
# (project-standards Unit 5: never point a configuration at the wrong target).
provider "aws" {
  region              = var.aws_region
  allowed_account_ids = [var.target_account_id]
}

# us-east-1 aliased provider — owns the Data Exports control plane. CUR 2.0 and
# COH exports MUST be created in us-east-1 regardless of the bucket region.
# Same account guard as the default provider.
provider "aws" {
  alias               = "use1"
  region              = "us-east-1"
  allowed_account_ids = [var.target_account_id]
}

module "cost_data_export" {
  source = "../../"

  providers = {
    aws           = aws
    aws.us_east_1 = aws.use1
  }

  # Identity & tagging
  customer_id = var.customer_id
  environment = var.environment
  owner       = var.owner

  # Cross-account trust. Currently the same for every customer
  # (084528496314 / GetCostFromExternalAccount-role-l9sq95cg, no ExternalId);
  # see docs/PREREQUISITES.md, "CCC connection values".
  external_principal_account_id = var.external_principal_account_id
  external_principal_role_name  = var.external_principal_role_name
  require_external_id           = var.require_external_id
  external_id                   = var.external_id

  # Name of the management-account role CCC assumes. Required, no module
  # default; currently CrayonFinOpsAccess for every customer.
  ingestion_role_name = var.ingestion_role_name

  # Region of the export bucket
  bucket_region = var.bucket_region

  # Teardown control — false (default) retains a non-empty bucket on destroy.
  enable_data_deletion = var.enable_data_deletion

  enable_coh_export              = var.enable_coh_export
  enable_optimization_enrollment = var.enable_optimization_enrollment

  # Optional legacy CUR report for consumers that cannot read CUR 2.0 yet.
  enable_legacy_cur_export           = var.enable_legacy_cur_export
  legacy_cur_format                  = var.legacy_cur_format
  legacy_cur_compression             = var.legacy_cur_compression
  legacy_cur_report_versioning       = var.legacy_cur_report_versioning
  legacy_cur_include_split_cost_data = var.legacy_cur_include_split_cost_data

  # CUR 2.0 / COH output format (false = Parquet, true = gzip CSV).
  enable_csv_output = var.enable_csv_output

  # Lifecycle and encryption. The module validates retention_days (30–730) and
  # requires kms_key_arn when enable_kms_encryption is true.
  retention_days        = var.retention_days
  enable_kms_encryption = var.enable_kms_encryption
  kms_key_arn           = var.kms_key_arn

  # Every module input is forwarded, so all settings come from terraform.tfvars.
}

# --- Re-exposed module outputs -----------------------------------------------
# The secret `external_id` is intentionally NOT re-output here. Deliver it to
# CCC out-of-band; read it locally with `terraform output` on the module if
# absolutely required.

output "management_account_id" {
  description = "Management/payer account ID where the deployment landed."
  value       = module.cost_data_export.management_account_id
}

output "ingestion_role_arn" {
  description = "ARN of the Ingestion_Role that CCC assumes (with the ExternalId) to read cost data."
  value       = module.cost_data_export.ingestion_role_arn
}

output "export_bucket_name" {
  description = "Name of the hardened S3 export bucket receiving the CUR 2.0 and COH exports."
  value       = module.cost_data_export.export_bucket_name
}

output "export_prefixes" {
  description = "Map of S3 key prefixes per export (cur2, coh)."
  value       = module.cost_data_export.export_prefixes
}

output "export_bucket_region" {
  description = "Region of the export S3 bucket."
  value       = module.cost_data_export.export_bucket_region
}

output "legacy_cur_report_name" {
  description = "Name of the legacy CUR report (files under cur/<report_name>/), or null when disabled."
  value       = module.cost_data_export.legacy_cur_report_name
}

output "encryption_type" {
  description = "Server-side encryption mode applied to the export bucket (SSE-S3 or SSE-KMS)."
  value       = module.cost_data_export.encryption_type
}
