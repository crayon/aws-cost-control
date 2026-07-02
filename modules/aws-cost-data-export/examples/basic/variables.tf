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

variable "customer_id" {
  type        = string
  description = "Stable, lowercase customer identifier embedded in the export bucket name and the CustomerId tag."
}

variable "owner" {
  type        = string
  description = "Team or individual that owns this deployment, recorded in the Owner tag."
}

variable "external_principal_account_id" {
  type        = string
  description = "12-digit AWS account ID of the CCC External_Principal permitted to assume the Ingestion_Role. Supplied by SoftwareOne."
}

variable "external_principal_role_name" {
  type        = string
  description = "IAM role name of the CCC External_Principal that assumes the Ingestion_Role. Supplied by SoftwareOne."
}

variable "external_id" {
  type        = string
  sensitive   = true
  description = "Shared secret enforced via sts:ExternalId on the Ingestion_Role trust policy (min 16 chars). Supplied by SoftwareOne. Keep out of version control."
}

variable "bucket_region" {
  type        = string
  description = "Region of the export S3 bucket (used for s3_region and the kms:ViaService condition). Typically the same as aws_region."
}
