###############################################################################
# tests/harness/variables.tf — Pass-through variables for the test harness.
#
# These mirror the module's input contract (modules/aws-cost-data-export/
# variables.tf) so that values supplied via `-var-file=../fixtures/<file>.tfvars`
# are forwarded verbatim into the module under test (see main.tf).
#
# DELIBERATELY NO `validation` BLOCKS HERE: the whole point of task 2.3 is to
# exercise the MODULE's validation guards. If the harness re-validated, we could
# not tell whether a failure came from the harness or the module. Keeping the
# harness validation-free guarantees every negative result is attributable to
# the module's own guards.
#
# Defaults mirror the module defaults so a fixture only needs to override the
# variables relevant to the guard it targets, plus the security-critical inputs
# that have no module default.
###############################################################################

# --- Identity & tagging ------------------------------------------------------

variable "customer_id" {
  type        = string
  description = "Pass-through: customer identifier (no module default)."
}

variable "environment" {
  type        = string
  default     = "Production"
  description = "Pass-through: deployment environment."
}

variable "owner" {
  type        = string
  description = "Pass-through: deployment owner (no module default)."
}

# --- Cross-account trust -----------------------------------------------------

variable "external_principal_account_id" {
  type        = string
  default     = null
  description = "Pass-through: External_Principal account ID (null = module default)."
}

variable "external_principal_role_name" {
  type        = string
  default     = null
  description = "Pass-through: External_Principal role name (null = module default)."
}

variable "enable_optimization_enrollment" {
  type        = bool
  default     = true
  description = "Pass-through: enroll the Organization in COH and Compute Optimizer (mirrors module default true)."
}

variable "enable_legacy_cur_export" {
  type        = bool
  default     = true
  description = "Pass-through: provision the legacy CUR report (mirrors module default true)."
}

variable "legacy_cur_format" {
  type        = string
  default     = "textORcsv"
  description = "Pass-through: legacy CUR format, textORcsv or Parquet (mirrors module default textORcsv)."
}

variable "legacy_cur_compression" {
  type        = string
  default     = "ZIP"
  description = "Pass-through (mirrors module default): legacy_cur_compression: ZIP (default) or GZIP for textORcsv; Parquet for Parquet."
}

variable "legacy_cur_report_versioning" {
  type        = string
  default     = "CREATE_NEW_REPORT"
  description = "Pass-through (mirrors module default): legacy_cur_report_versioning: CREATE_NEW_REPORT (default) or OVERWRITE_REPORT."
}

variable "legacy_cur_include_split_cost_data" {
  type        = bool
  default     = false
  description = "Pass-through (mirrors module default): legacy_cur_include_split_cost_data: also include split cost allocation data (default false)."
}

variable "require_external_id" {
  type        = bool
  default     = null
  description = "Pass-through: whether the trust policy requires sts:ExternalId (null = module default false)."
}

variable "external_id" {
  type        = string
  default     = null
  sensitive   = true
  description = "Pass-through: sts:ExternalId shared secret (mirrors module default null)."
}

variable "ingestion_role_name" {
  type        = string
  default     = null
  description = "Pass-through: ingestion role name (null = module default)."
}

# --- Export format & feature toggles -----------------------------------------

variable "enable_csv_output" {
  type        = bool
  default     = false
  description = "Pass-through: CSV vs Parquet output toggle."
}

variable "enable_coh_export" {
  type        = bool
  default     = true
  description = "Pass-through: Cost Optimization Hub export toggle."
}

# --- Encryption --------------------------------------------------------------

variable "enable_kms_encryption" {
  type        = bool
  default     = false
  description = "Pass-through: SSE-KMS toggle."
}

variable "kms_key_arn" {
  type        = string
  default     = null
  description = "Pass-through: SSE-KMS key ARN."
}

# --- Region & lifecycle ------------------------------------------------------

variable "bucket_region" {
  type        = string
  description = "Pass-through: export bucket region (no module default)."
}

variable "retention_days" {
  type        = number
  default     = 730
  description = "Pass-through: lifecycle retention in days."
}

variable "enable_data_deletion" {
  type        = bool
  default     = false
  description = "Pass-through: bucket force_destroy toggle."
}
