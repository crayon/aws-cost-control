###############################################################################
# examples/basic/variables.tf — example-level inputs.
#
# Minimal set: only the values a caller must supply to run this example. Types
# and descriptions only; the module itself owns the authoritative validation of
# these values (customer_id shape, account-id shape, external_id length, etc.),
# so we do not duplicate those guards here.
###############################################################################

variable "aws_region" {
  type        = string
  description = "Region for the default AWS provider (owns the export bucket and IAM). This is the customer's bucket/IAM region."
}

variable "target_account_id" {
  type        = string
  description = "12-digit ID of the management/payer account this deployment is allowed to touch. Both providers set allowed_account_ids to this value, so a plan/apply with credentials for any other account fails before any change."

  # Example-owned input (not a module input), so the shape guard lives here.
  validation {
    condition     = can(regex("^[0-9]{12}$", var.target_account_id))
    error_message = "target_account_id must be a 12-digit AWS account ID (^[0-9]{12}$)."
  }
}

variable "environment" {
  type        = string
  description = "Environment standard tag passed to the module (Production, Staging, Development, Test). Required here so a test deploy is never silently tagged with the module default of Production."
}

variable "enable_data_deletion" {
  type        = bool
  default     = false
  description = "Passed to the module's enable_data_deletion (bucket force_destroy). Keep false unless you intend terraform destroy to delete the bucket and its data."
}

variable "customer_id" {
  type        = string
  description = "Stable, lowercase customer identifier issued by SoftwareOne, used in the export and report names (ccc-cur2-, ccc-coh-, ccc-cur-legacy-{customer_id}) and the CustomerId tag. Not part of the bucket name (swo-ccc-{account ID})."
}

variable "owner" {
  type        = string
  description = "Team or individual that owns this deployment, recorded in the Owner tag."
}

variable "external_principal_account_id" {
  type        = string
  description = "12-digit AWS account ID of the CCC External_Principal permitted to assume the Ingestion_Role. Currently 084528496314 for every customer."
}

variable "external_principal_role_name" {
  type        = string
  description = "IAM role name of the CCC External_Principal that assumes the Ingestion_Role. Currently GetCostFromExternalAccount-role-l9sq95cg for every customer."
}

variable "enable_coh_export" {
  type        = bool
  default     = true
  description = "Passed to the module's enable_coh_export. Requires Cost Optimization Hub to be enrolled in the account."
}

variable "enable_optimization_enrollment" {
  type        = bool
  default     = true
  description = "Passed to the module's enable_optimization_enrollment: enroll the Organization in Cost Optimization Hub and Compute Optimizer (never opted out on destroy)."
}

variable "enable_legacy_cur_export" {
  type        = bool
  default     = true
  description = "Passed to the module's enable_legacy_cur_export: also deliver a legacy CUR report to cur/ (default true, like the module)."
}

variable "legacy_cur_format" {
  type        = string
  default     = "textORcsv"
  description = "Passed to the module's legacy_cur_format: textORcsv (CSV) or Parquet."
}

variable "legacy_cur_compression" {
  type        = string
  default     = "ZIP"
  description = "Passed to the module's legacy_cur_compression: ZIP (default) or GZIP for textORcsv; Parquet for Parquet."
}

variable "legacy_cur_report_versioning" {
  type        = string
  default     = "CREATE_NEW_REPORT"
  description = "Passed to the module's legacy_cur_report_versioning: CREATE_NEW_REPORT (default) or OVERWRITE_REPORT."
}

variable "legacy_cur_include_split_cost_data" {
  type        = bool
  default     = false
  description = "Passed to the module's legacy_cur_include_split_cost_data: also include split cost allocation data (default false)."
}

variable "enable_csv_output" {
  type        = bool
  default     = false
  description = "Passed to the module's enable_csv_output: false (default) delivers CUR 2.0 and COH as Parquet, true as gzip CSV."
}

variable "retention_days" {
  type        = number
  default     = 730
  description = "Passed to the module's retention_days: days before exported files expire (30–730; validated by the module)."
}

variable "enable_kms_encryption" {
  type        = bool
  default     = false
  description = "Passed to the module's enable_kms_encryption: true uses SSE-KMS with kms_key_arn, false (default) uses SSE-S3."
}

variable "kms_key_arn" {
  type        = string
  default     = null
  description = "Passed to the module's kms_key_arn: customer-managed KMS key ARN, required by the module when enable_kms_encryption is true."
}

variable "require_external_id" {
  type        = bool
  default     = true
  description = "Passed to the module's require_external_id. Keep true; set false only under the approved exception while CCC cannot send an ExternalId."
}

variable "external_id" {
  type        = string
  default     = null
  sensitive   = true
  description = "Shared secret enforced via sts:ExternalId on the Ingestion_Role trust policy (min 16 chars). Required when require_external_id is true; leave unset when false. Keep out of version control."
}

variable "ingestion_role_name" {
  type        = string
  description = "Name of the management-account Ingestion_Role that CCC assumes; must match the role ARN the CCC ingestion calls sts:AssumeRole on. Currently CrayonFinOpsAccess for every customer."
}

variable "bucket_region" {
  type        = string
  description = "Region of the export S3 bucket (used for s3_region and the kms:ViaService condition). Typically the same as aws_region."
}
