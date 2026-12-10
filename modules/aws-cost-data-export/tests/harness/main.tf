###############################################################################
# tests/harness/main.tf — Minimal caller for the module under test.
#
# Wires BOTH required provider aliases into the aws-cost-data-export module and
# forwards every harness variable through to it. This lets the negative-path
# fixtures in ../fixtures/*.tfvars drive the module's variable validation guards
# at plan time (no AWS credentials/API calls are needed — validation fails
# first).
#
# versions.tf is intentionally absent here: the harness inherits the module's
# pinned provider constraints via the module call, and `terraform init` against
# this directory resolves them. The harness only needs the provider blocks in
# providers.tf to satisfy the module's configuration_aliases contract.
###############################################################################

module "cost_data_export" {
  source = "../../"

  providers = {
    aws           = aws
    aws.us_east_1 = aws.us_east_1
  }

  # Identity & tagging
  customer_id = var.customer_id
  environment = var.environment
  owner       = var.owner

  # Cross-account trust
  external_principal_account_id = var.external_principal_account_id
  external_principal_role_name  = var.external_principal_role_name
  require_external_id           = var.require_external_id
  external_id                   = var.external_id
  ingestion_role_name           = var.ingestion_role_name

  # Export format & feature toggles
  enable_csv_output                  = var.enable_csv_output
  enable_coh_export                  = var.enable_coh_export
  enable_optimization_enrollment     = var.enable_optimization_enrollment
  enable_legacy_cur_export           = var.enable_legacy_cur_export
  legacy_cur_format                  = var.legacy_cur_format
  legacy_cur_compression             = var.legacy_cur_compression
  legacy_cur_report_versioning       = var.legacy_cur_report_versioning
  legacy_cur_include_split_cost_data = var.legacy_cur_include_split_cost_data

  # Encryption
  enable_kms_encryption = var.enable_kms_encryption
  kms_key_arn           = var.kms_key_arn

  # Region & lifecycle
  bucket_region        = var.bucket_region
  retention_days       = var.retention_days
  enable_data_deletion = var.enable_data_deletion
}
