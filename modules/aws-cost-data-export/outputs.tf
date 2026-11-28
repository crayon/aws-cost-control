# -----------------------------------------------------------------------------
# outputs.tf — onboarding outputs CCC needs to integrate with this deployment.
#
# One-concern-per-file (project-standards Unit 2 (Separation of Concerns)): this file owns EVERY module
# output from the design's "Outputs Design" table (Requirement 12). Per steering:
#   - every output carries a `description` (rule 19, Requirement 12.8),
#   - the secret `external_id` is marked `sensitive = true` (rule 20,
#     Requirement 12.6),
#   - the operational integration set is complete — bucket name, prefixes,
#     regions, role ARN, version, and encryption type
#     (rule 21).
#
# Outputs run against the module's DEFAULT provider context; they reference
# resources/data already declared elsewhere in the module and never need a
# provider argument:
#   - data.aws_caller_identity.current  -> declared in s3.tf (task 4.1)
#   - aws_s3_bucket.export              -> declared in s3.tf
#   - aws_iam_role.ingestion            -> declared in iam.tf
#   - local.cur_prefix / coh_prefix / module_version -> declared in locals.tf
# The version string is sourced SOLELY from local.module_version (single source
# of truth, Requirement 10.1) — no duplicated literal here.
# -----------------------------------------------------------------------------

# --- Account & bucket identity -----------------------------------------------

output "management_account_id" {
  description = "AWS account ID of the customer management/payer account where the export bucket, exports, and Ingestion_Role are provisioned. CCC uses this to confirm the onboarding target account. (Requirement 12.1)"
  value       = data.aws_caller_identity.current.account_id
}

output "export_bucket_name" {
  description = "Name of the hardened S3 export bucket that receives the CUR 2.0 and Cost Optimization Hub Data Exports. CCC combines this with the export prefixes to resolve manifest and data paths. (Requirement 12.2)"
  value       = aws_s3_bucket.export.bucket
}

output "export_prefixes" {
  description = "Map of the distinct S3 key prefixes per dataset: `cur2` for the CUR 2.0 export root, `coh` for the Cost Optimization Hub export root, and `cur_legacy` for the legacy CUR root when enable_legacy_cur_export is true. CCC uses these to locate each dataset within the export bucket. (Requirement 12.2)"
  value = merge(
    {
      cur2 = local.cur_prefix
      coh  = local.coh_prefix
    },
    var.enable_legacy_cur_export ? { cur_legacy = local.legacy_cur_prefix } : {},
  )
}

output "legacy_cur_report_name" {
  description = "Name of the legacy CUR report (files land under cur/<report_name>/), or null when enable_legacy_cur_export is false. (Requirement 17)"
  value       = var.enable_legacy_cur_export ? aws_cur_report_definition.legacy[0].report_name : null
}

# --- Region topology ---------------------------------------------------------

output "export_bucket_region" {
  description = "Region in which the export S3 bucket resides (the caller's bucket region). This is the `s3_region` the us-east-1 export control plane writes to and may differ from the control-plane region. (Requirement 12.3)"
  value       = aws_s3_bucket.export.bucket_region
}

output "control_plane_region" {
  description = "Region of the Data Exports control plane. CUR 2.0 and COH exports are always created in us-east-1 regardless of the bucket region, so this is fixed. (Requirement 12.3)"
  value       = "us-east-1"
}

# --- Cross-account access ----------------------------------------------------

output "ingestion_role_arn" {
  description = "ARN of the management-account Ingestion_Role that CCC assumes (with the ExternalId when external_id_enforced is true) to read the export bucket and call the scoped cost/optimization/organization read APIs. (Requirement 12.4)"
  value       = aws_iam_role.ingestion.arn
}

output "external_id" {
  description = "Shared secret enforced via the sts:ExternalId condition on the Ingestion_Role trust policy; null when require_external_id is false. Marked sensitive so it is never rendered in plan/CLI output. (Requirement 12.6)"
  value       = var.external_id
  sensitive   = true
}

output "external_id_enforced" {
  description = "Whether the Ingestion_Role trust policy requires sts:ExternalId. CCC uses this to know whether to send the ExternalId on AssumeRole. false only under the approved require_external_id exception."
  value       = var.require_external_id
}

# --- Metadata ----------------------------------------------------------------

output "template_version" {
  description = "Version string of this module deployment, sourced solely from local.module_version (single source of truth). CCC records this to correlate a deployment with its schema/behaviour. (Requirement 12.7)"
  value       = local.module_version
}

output "encryption_type" {
  description = "Server-side encryption mode applied to the export bucket: `SSE-KMS` when enable_kms_encryption is true, otherwise `SSE-S3`. (steering rule 21)"
  value       = var.enable_kms_encryption ? "SSE-KMS" : "SSE-S3"
}
