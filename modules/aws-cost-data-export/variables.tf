# -----------------------------------------------------------------------------
# variables.tf — module input contract.
#
# One-concern-per-file (project-standards Unit 2 (Separation of Concerns)): this file declares EVERY
# input variable from the design's "Variables Design" table. Per steering:
#   - every variable carries a `description` (rule 6),
#   - customer-specific inputs have NO default and must be supplied explicitly
#     (rule 9): customer_id, owner, bucket_region,
#   - the CCC connection values default to the only values CCC supports and
#     reject anything else (see the CCC connection section below),
#   - secrets are marked `sensitive = true` (rule 8): external_id.
#
# Validation blocks live next to the variable they check.
# -----------------------------------------------------------------------------

# --- Identity & tagging ------------------------------------------------------

variable "customer_id" {
  type        = string
  description = "Stable, lowercase customer identifier issued by SoftwareOne, recorded in the CustomerId standard tag on every resource; CCC reads it from the exports to confirm account ownership at onboarding. Not part of any resource name (export, report and bucket names are fixed). At most 256 characters (AWS tag-value limit). Security-critical: no default — must be supplied explicitly."

  validation {
    # Must be non-empty and contain ONLY lowercase letters, digits, and hyphens,
    # the identifier format SoftwareOne issues and the CCC pipelines store. The
    # `+` quantifier also rejects the empty string.
    condition     = can(regex("^[a-z0-9-]+$", var.customer_id))
    error_message = "customer_id must be non-empty and contain only lowercase letters, digits, and hyphens (^[a-z0-9-]+$), the format SoftwareOne issues."
  }

  validation {
    # customer_id is only used as the CustomerId tag value, and AWS tag values
    # allow at most 256 characters (IAM, S3, Data Exports, CUR). Checked here so
    # a too-long value fails at plan time instead of at apply.
    condition     = length(var.customer_id) <= 256
    error_message = "customer_id must be at most 256 characters, the AWS tag-value limit (it is the CustomerId tag)."
  }
}

variable "environment" {
  type        = string
  default     = "Production"
  description = "Deployment environment for the Environment standard tag. One of: Production, Staging, Development, Test. Defaults to Production."

  validation {
    # Constrain to a documented set of environment names so the Environment
    # standard tag is consistent and queryable across deployments. Adjust this
    # set deliberately if new environments are introduced.
    condition     = contains(["Production", "Staging", "Development", "Test"], var.environment)
    error_message = "environment must be one of: Production, Staging, Development, Test."
  }
}

variable "owner" {
  type        = string
  description = "Team or individual that owns this deployment, recorded in the Owner standard tag. No default — must be supplied explicitly."

  validation {
    # The Owner tag must carry a real value for audit/ownership traceability;
    # reject empty or whitespace-only input.
    condition     = length(trimspace(var.owner)) > 0
    error_message = "owner must be a non-empty string identifying the team or individual that owns this deployment."
  }
}

# --- Cross-account trust (External_Principal + ExternalId) -------------------

# CCC connection values (owner decision 2026-12-10). The current CCC pipelines
# can only reach a customer through exactly these values, so each defaults to the
# one supported value and any other value fails at plan time, instead of
# deploying a role CCC can never assume. When CCC supports new values (a new role
# name, ExternalId), a new module version changes the defaults and the
# supported-value lists here, and customers see the change in their next plan.
# nullable = false: passing null (for example from a wrapper) uses the default.
# Amends steering rules 26, 32 and 33 for these four inputs.

variable "external_principal_account_id" {
  type        = string
  default     = "084528496314"
  nullable    = false
  description = "AWS account ID of the CCC External_Principal permitted to assume the Ingestion_Role. Defaults to the CCC platform account, the only value CCC supports today; any other value fails at plan time."

  validation {
    # AWS account IDs are exactly 12 digits. Validating here prevents a
    # malformed trust principal ARN from reaching the IAM role.
    condition     = can(regex("^[0-9]{12}$", var.external_principal_account_id))
    error_message = "external_principal_account_id must be a 12-digit AWS account ID (^[0-9]{12}$)."
  }

  validation {
    condition     = !can(regex("^[0-9]{12}$", var.external_principal_account_id)) || contains(["084528496314"], var.external_principal_account_id)
    error_message = "external_principal_account_id is not supported by CCC: use 084528496314 (or omit it to use that default). Any other account cannot reach the Ingestion_Role for CCC."
  }
}

variable "external_principal_role_name" {
  type        = string
  default     = "GetCostFromExternalAccount-role-l9sq95cg"
  nullable    = false
  description = "IAM role name of the CCC External_Principal that assumes the Ingestion_Role; combined with external_principal_account_id to form the trust principal ARN. Defaults to the only role CCC supports today; any other value fails at plan time."

  validation {
    # IAM role names allow word chars plus + = , . @ - (AWS naming rules). The
    # `+` quantifier rejects the empty string.
    condition     = can(regex("^[\\w+=,.@-]+$", var.external_principal_role_name))
    error_message = "external_principal_role_name must be a non-empty valid IAM role name (allowed characters: alphanumerics and + = , . @ - )."
  }

  validation {
    condition     = !can(regex("^[\\w+=,.@-]+$", var.external_principal_role_name)) || contains(["GetCostFromExternalAccount-role-l9sq95cg"], var.external_principal_role_name)
    error_message = "external_principal_role_name is not supported by CCC: use GetCostFromExternalAccount-role-l9sq95cg (or omit it to use that default)."
  }
}

variable "require_external_id" {
  type        = bool
  default     = false
  nullable    = false
  description = "When true, the Ingestion_Role trust policy requires sts:ExternalId = external_id. Defaults to false because the CCC ingestion cannot send an ExternalId yet: the trust then pins the External_Principal role ARN with no condition. Set true only when SoftwareOne gives you an external_id. Approved exception to steering rule 26 (see CHANGELOG, Known debt)."
}

variable "external_id" {
  type        = string
  default     = null
  sensitive   = true
  description = "Shared secret enforced via the sts:ExternalId condition on the Ingestion_Role trust policy (confused-deputy protection). Minimum 16 characters. Required when require_external_id is true; must be null when it is false. Sensitive: never logged or shown in plan output."

  validation {
    # ExternalId must be at least 16 characters (Req 6.3, steering rule 26) so
    # the confused-deputy guard is not trivially guessable. Null-safe without
    # relying on && short-circuit (same pattern as the kms_key_arn guard).
    condition     = !var.require_external_id || length(var.external_id != null ? var.external_id : "") >= 16
    error_message = "external_id must be at least 16 characters long (confused-deputy protection, steering rule 26) while require_external_id is true."
  }

  validation {
    # Reject a value that would not be enforced: with require_external_id =
    # false the trust policy carries no ExternalId condition, so accepting one
    # would give a false sense of protection (steering rule 12).
    condition     = var.require_external_id || var.external_id == null
    error_message = "external_id must not be set when require_external_id is false, because the trust policy would not enforce it."
  }
}

variable "ingestion_role_name" {
  type        = string
  default     = "SoftwareOneFinOpsConnector"
  nullable    = false
  description = "Name of the management-account Ingestion_Role that CCC assumes to read cost data. Defaults to SoftwareOneFinOpsConnector, the only name CCC supports for this module; any other value fails at plan time, because CCC could never assume the role."

  validation {
    condition     = can(regex("^[\\w+=,.@-]+$", var.ingestion_role_name))
    error_message = "ingestion_role_name must be a non-empty valid IAM role name (allowed characters: alphanumerics and + = , . @ - )."
  }

  validation {
    condition     = !can(regex("^[\\w+=,.@-]+$", var.ingestion_role_name)) || contains(["SoftwareOneFinOpsConnector"], var.ingestion_role_name)
    error_message = "ingestion_role_name is not supported by CCC: use SoftwareOneFinOpsConnector (or omit it to use that default)."
  }
}

# --- Export format & feature toggles -----------------------------------------

variable "enable_csv_output" {
  type        = bool
  default     = false
  description = "When true, exports are delivered as gzip-compressed CSV (TEXT_OR_CSV/GZIP); when false (default) Parquet is used (PARQUET/PARQUET), the recommended cost-efficient columnar format."
}

variable "enable_coh_export" {
  type        = bool
  default     = true
  description = "When true (default), provisions the optional Cost Optimization Hub export (COST_OPTIMIZATION_RECOMMENDATIONS) to the coh/ prefix; when false the COH export is absent from the plan."

  validation {
    # The COH export only works once the Organization is enrolled in Cost
    # Optimization Hub (CreateExport otherwise fails with "unable to create an
    # export against this Table"). Fail at plan time instead.
    condition     = !var.enable_coh_export || var.enable_optimization_enrollment
    error_message = "enable_coh_export requires enable_optimization_enrollment = true (AWS only accepts the Cost Optimization Hub export once the Organization is enrolled)."
  }
}

variable "enable_optimization_enrollment" {
  type        = bool
  default     = true
  description = "When true (default), enrolls the Organization (management and all member accounts) in Cost Optimization Hub and Compute Optimizer, so AWS produces the recommendations CCC reads. Destroy or false never opts out: Terraform only stops managing the enrollment (lifecycle destroy = false)."
}

variable "enable_legacy_cur_export" {
  type        = bool
  default     = true
  description = "When true (default, until the CCC pipelines read CUR 2.0), also provisions a legacy Cost and Usage Report (aws_cur_report_definition) to the cur/ prefix. When false, no legacy CUR resource, bucket-policy grant, or read path exists."
}

variable "legacy_cur_format" {
  type        = string
  default     = "textORcsv"
  description = "Format of the legacy CUR report: textORcsv (CSV, default) or Parquet. Only used when enable_legacy_cur_export is true."

  validation {
    condition     = contains(["textORcsv", "Parquet"], var.legacy_cur_format)
    error_message = "legacy_cur_format must be one of: textORcsv, Parquet."
  }
}

variable "legacy_cur_compression" {
  type        = string
  default     = "ZIP"
  description = "Compression of the legacy CUR report: ZIP (default, what the legacy unzip pipeline reads) or GZIP for textORcsv; Parquet for Parquet. Only used when enable_legacy_cur_export is true."

  validation {
    condition     = contains(["ZIP", "GZIP", "Parquet"], var.legacy_cur_compression)
    error_message = "legacy_cur_compression must be one of: ZIP, GZIP, Parquet."
  }

  validation {
    # Cross-variable guard (Terraform >= 1.9, like the kms_key_arn guard):
    # the legacy CUR API accepts ZIP/GZIP only with textORcsv and Parquet only
    # with Parquet. Fail at plan time instead of at the AWS API.
    condition     = (var.legacy_cur_format == "Parquet") == (var.legacy_cur_compression == "Parquet")
    error_message = "legacy_cur_compression must be Parquet when legacy_cur_format is Parquet, and ZIP or GZIP when legacy_cur_format is textORcsv."
  }
}

variable "legacy_cur_report_versioning" {
  type        = string
  default     = "CREATE_NEW_REPORT"
  description = "Legacy CUR versioning: CREATE_NEW_REPORT (default) writes each delivery to its own <assemblyId>/ subfolder under the billing period, which the legacy pipeline expects; OVERWRITE_REPORT replaces the files in place. Only used when enable_legacy_cur_export is true."

  validation {
    condition     = contains(["CREATE_NEW_REPORT", "OVERWRITE_REPORT"], var.legacy_cur_report_versioning)
    error_message = "legacy_cur_report_versioning must be one of: CREATE_NEW_REPORT, OVERWRITE_REPORT."
  }
}

variable "legacy_cur_include_split_cost_data" {
  type        = bool
  default     = false
  description = "When true, the legacy CUR also includes split cost allocation data (ECS/EKS). Default false: resource IDs only, matching the legacy template. Only used when enable_legacy_cur_export is true."
}

# --- Encryption --------------------------------------------------------------

variable "enable_kms_encryption" {
  type        = bool
  default     = false
  description = "When true, the export bucket uses SSE-KMS with the key in kms_key_arn; when false (default) SSE-S3 (AES256) is used. Enabling this requires kms_key_arn (enforced by task 2.2 validation)."
}

variable "kms_key_arn" {
  type        = string
  default     = null
  description = "ARN of the customer-managed KMS key used for SSE-KMS bucket encryption and the scoped KMS-decrypt IAM statement. Required only when enable_kms_encryption is true; null otherwise."

  validation {
    # When provided, the value must be a syntactically valid KMS key ARN. null
    # is allowed (the key is only required when KMS encryption is enabled, which
    # is enforced by the cross-variable guard below).
    condition     = var.kms_key_arn == null || can(regex("^arn:aws[a-zA-Z-]*:kms:", var.kms_key_arn))
    error_message = "kms_key_arn must be null or a valid KMS key ARN beginning with arn:aws:kms: (or a partition variant such as arn:aws-us-gov:kms:)."
  }

  validation {
    # Cross-variable guard (Req 7.3 / 16.1, steering rule 11): SSE-KMS cannot be
    # configured without a key. Fail loudly at plan time rather than silently
    # falling back to SSE-S3. TF >= 1.9 permits referencing other variables in
    # validation conditions (environment runs v1.12.1).
    #
    # The right operand is written to be null-safe on its own (no reliance on
    # &&/|| short-circuit): the ternary yields "" for a null key, so trimspace
    # never receives null and the condition simply evaluates to false. `coalesce`
    # is deliberately NOT used here — coalesce(null, "") raises a hard "no
    # non-null, non-empty-string arguments" error instead of returning false,
    # which masked this guard's custom message.
    condition     = !var.enable_kms_encryption || length(trimspace(var.kms_key_arn != null ? var.kms_key_arn : "")) > 0
    error_message = "kms_key_arn must be provided when enable_kms_encryption is true."
  }
}

# --- Region & lifecycle ------------------------------------------------------

variable "bucket_region" {
  type        = string
  description = "Region of the export S3 bucket. Used for the export s3_region argument and the kms:ViaService condition (s3.{bucket_region}.amazonaws.com). Security-critical: no default — must be supplied explicitly."

  validation {
    # Validate the standard AWS region shape (e.g., eu-west-1, us-east-1) so a
    # malformed region cannot reach the kms:ViaService condition or s3_region.
    condition     = can(regex("^[a-z]{2}-[a-z]+-[0-9]$", var.bucket_region))
    error_message = "bucket_region must be a valid AWS region of the form ^[a-z]{2}-[a-z]+-[0-9]$ (e.g., us-east-1, eu-west-1)."
  }
}

variable "retention_days" {
  type        = number
  default     = 730
  description = "Number of days before exported objects are expired by the bucket lifecycle policy. Defaults to 730 (two years; the CCC pipelines need at least 13 months, and expired months cannot be reloaded); valid range 30–730 (enforced by validation)."

  validation {
    # Bound the lifecycle expiration (Req 7.8, steering rule 30): at least 30
    # days so recent data is retained, at most 730 days to cap storage cost.
    condition     = var.retention_days >= 30 && var.retention_days <= 730
    error_message = "retention_days must be between 30 and 730 inclusive."
  }
}

variable "enable_data_deletion" {
  type        = bool
  default     = false
  description = "Controls the bucket force_destroy setting. When false (default) the bucket is protected from deletion while it contains objects; set true only to permit teardown of a non-empty bucket."
}
