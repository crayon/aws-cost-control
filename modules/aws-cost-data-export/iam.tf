# -----------------------------------------------------------------------------
# iam.tf — the management-account Ingestion_Role that CCC assumes to read the
# customer's cost data.
#
# One-concern-per-file (project-standards Unit 2 (Separation of Concerns)): this file owns the ingestion
# IAM role, its trust policy, and its single inline scoped-permissions policy.
# It creates NO IAM user and NO access key — access is via role assumption ONLY
# (Requirement 6.5, steering rule 16).
#
# Everything here uses the DEFAULT `aws` provider (no alias): IAM is a global
# control plane, so the role is created against the caller's default provider,
# not the us-east-1 export control plane.
#
# The data.aws_partition.current and data.aws_caller_identity.current sources
# are declared once in s3.tf (task 4.1) and REFERENCED here — never redeclared
# (project-standards Unit 1 (Hands-off Correctness): verify before creating).
# -----------------------------------------------------------------------------

# =============================================================================
# Task 8.1 — Trust policy + role
# =============================================================================

# -----------------------------------------------------------------------------
# aws_iam_policy_document.ingestion_trust — the AssumeRole trust policy for the
# Ingestion_Role.
#
# - Principal: the CCC External_Principal role, built from the parameterized
#   account id + role name (Requirements 6.1, 6.6, 10.1). The ARN uses the
#   current partition so it is correct in aws / aws-us-gov / aws-cn — NO
#   hardcoded account id or partition.
# - Action: sts:AssumeRole ONLY (no other trust actions).
# - Condition: StringEquals sts:ExternalId = var.external_id — confused-deputy
#   protection on the AssumeRole (Requirement 6.2, steering rules 16, 26). The
#   ExternalId is a sensitive variable validated to >= 16 chars in variables.tf.
#   Emitted only when var.require_external_id is true (the default).
#
# TODO(debt): require_external_id = false is an APPROVED EXCEPTION to steering
# rule 26 (approved 2026-11-24 by Michael Filipsen, SoftwareOne) because the CCC
# ingestion cannot send an ExternalId yet; ExternalId support is on the CCC
# roadmap. Without the condition the trust is pinned to the single
# External_Principal role ARN, but CCC itself must verify customer ownership of
# the account ID at onboarding (confused-deputy risk). Remove this exception
# and the toggle once CCC sends ExternalId. Tracked in CHANGELOG (Unreleased).
# -----------------------------------------------------------------------------
data "aws_iam_policy_document" "ingestion_trust" {
  statement {
    sid     = var.require_external_id ? "AllowCCCAssumeWithExternalId" : "AllowCCCAssumeWithoutExternalId"
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "AWS"
      identifiers = ["arn:${data.aws_partition.current.partition}:iam::${var.external_principal_account_id}:role/${var.external_principal_role_name}"]
    }

    dynamic "condition" {
      for_each = var.require_external_id ? [1] : []

      content {
        test     = "StringEquals"
        variable = "sts:ExternalId"
        values   = [var.external_id]
      }
    }
  }
}

# -----------------------------------------------------------------------------
# aws_iam_role.ingestion — the management-account role CCC assumes to read cost
# data. Name comes from var.ingestion_role_name, a required input with no
# default (steering rule 32); the current value is listed in
# docs/PREREQUISITES.md. Standard tags applied (steering rule 14).
#
# No aws_iam_user and no aws_iam_access_key exist anywhere in this module —
# role assumption is the only access path (Requirement 6.5).
# -----------------------------------------------------------------------------
resource "aws_iam_role" "ingestion" {
  name               = var.ingestion_role_name
  assume_role_policy = data.aws_iam_policy_document.ingestion_trust.json

  tags = local.common_tags
}

# =============================================================================
# Task 8.2 — Scoped permissions policy (least privilege)
# =============================================================================

# -----------------------------------------------------------------------------
# aws_iam_policy_document.ingestion_permissions — the scoped read permissions
# CCC needs, one statement per service for readability and auditability.
#
# Least-privilege compliance (Requirements 5.1–5.9, 13.1, 13.2; steering rules
# 16, 29):
#   - NO bare Action = "*" and NO service-wide "service:*" blanket grant appears
#     in any Allow statement. The enumerated Get*/List*/Describe* patterns are
#     the specific read actions the requirements mandate.
#   - NO ReadOnlyAccess / SecurityAudit managed policy is attached.
#   - Resource = "*" is used ONLY for services that do not support resource-level
#     ARNs (Cost Explorer, Compute Optimizer, Cost Optimization Hub,
#     Organizations, Data Exports). S3 and KMS are tightly scoped.
#
# The KMS-decrypt statement is emitted via a `dynamic "statement"` block that
# produces ZERO statements when var.enable_kms_encryption is false — so when KMS
# is disabled the statement is ABSENT entirely (no Resource = "*" KMS fallback,
# Requirement 5.9, steering rule 28, project-standards Unit 1 (No Fallbacks)).
# -----------------------------------------------------------------------------
data "aws_iam_policy_document" "ingestion_permissions" {
  # --- S3 read: bucket listing + object reads scoped to the export prefixes ---
  # Requirement 5.1 / 13.1 (one-time snapshot pull) and 13.2 (live pull).
  # s3:GetObject is limited to the cur2/* and coh/* object prefixes, plus cur/*
  # only when the legacy CUR export is enabled (local.readable_prefixes); no
  # other object can be read. s3:ListBucket applies to the bucket ARN without a
  # prefix condition, so CCC can list every key name in this bucket (owner
  # decision 2026-12-04: future CCC folders must not need a policy change; the
  # bucket holds only cost exports).
  statement {
    sid    = "ReadExportBucket"
    effect = "Allow"

    actions = [
      "s3:GetObject",
      "s3:ListBucket",
    ]

    resources = concat(
      [aws_s3_bucket.export.arn],
      [for p in local.readable_prefixes : "${aws_s3_bucket.export.arn}/${p}/*"],
    )
  }

  # --- Cost Explorer read (Requirement 5.2) ---------------------------------
  # Exactly the Cost Explorer actions the CCC ingestion calls (confirmed list,
  # 2026-11-25; steering rule 29). CE has no resource-level ARNs, so
  # Resource = "*" is the only valid scope. Add an action here only when the
  # ingestion starts calling it.
  statement {
    sid    = "CostExplorerRead"
    effect = "Allow"

    actions = [
      "ce:GetCostForecast",
      "ce:GetReservationPurchaseRecommendation",
      "ce:GetRightsizingRecommendation",
      "ce:GetSavingsPlansPurchaseRecommendation",
    ]

    resources = ["*"]
  }

  # --- Carbon emissions read (Requirement 5.10) -----------------------------
  # AWS Sustainability API, read-only. The service supports no resource ARNs
  # or condition keys, so Resource = "*" is the only valid scope:
  # https://docs.aws.amazon.com/service-authorization/latest/reference/list_sustainability.html
  statement {
    sid    = "SustainabilityRead"
    effect = "Allow"

    actions = [
      "sustainability:GetEstimatedCarbonEmissions",
      "sustainability:GetEstimatedCarbonEmissionsDimensionValues",
    ]

    resources = ["*"]
  }

  # --- Compute Optimizer read (Requirements 4.4, 5.3) -----------------------
  statement {
    sid    = "ComputeOptimizerRead"
    effect = "Allow"

    actions = [
      "compute-optimizer:Get*",
      "compute-optimizer:Describe*",
    ]

    resources = ["*"]
  }

  # --- Cost Optimization Hub read (Requirements 4.3, 5.4) -------------------
  statement {
    sid    = "CostOptimizationHubRead"
    effect = "Allow"

    actions = [
      "cost-optimization-hub:Get*",
      "cost-optimization-hub:List*",
    ]

    resources = ["*"]
  }

  # --- Organizations read (Requirement 5.5) ---------------------------------
  # Only the account list. The former Describe* also allowed DescribePolicy,
  # which exposes the Organization's SCP contents; CCC does not need that.
  statement {
    sid    = "OrganizationsRead"
    effect = "Allow"

    actions = [
      "organizations:ListAccounts",
    ]

    resources = ["*"]
  }

  # --- Data Exports read (Requirement 5.6) ----------------------------------
  statement {
    sid    = "DataExportsRead"
    effect = "Allow"

    actions = [
      "bcm-data-exports:Get*",
      "bcm-data-exports:List*",
    ]

    resources = ["*"]
  }

  # --- Conditional KMS decrypt (Requirement 5.9, steering rule 28) ----------
  # Emitted ONLY when SSE-KMS is enabled. The for_each iterates an empty list
  # when KMS is disabled, so the statement does not exist at all — there is no
  # Resource = "*" KMS fallback. When enabled it is scoped to the single
  # customer key (var.kms_key_arn) and guarded by kms:ViaService so the key can
  # only be used through S3 in the bucket's region.
  dynamic "statement" {
    for_each = var.enable_kms_encryption ? [1] : []

    content {
      sid    = "KmsDecryptViaS3"
      effect = "Allow"

      actions = [
        "kms:Decrypt",
        "kms:DescribeKey",
      ]

      resources = [var.kms_key_arn]

      condition {
        test     = "StringEquals"
        variable = "kms:ViaService"
        values   = ["s3.${var.bucket_region}.amazonaws.com"]
      }
    }
  }
}

# -----------------------------------------------------------------------------
# aws_iam_role_policy.ingestion — attach the scoped permissions as an INLINE
# policy on the Ingestion_Role. Inline (rather than a managed policy) keeps the
# permissions bound 1:1 to this role and prevents accidental reuse/over-grant.
# Terraform infers the role dependency from the reference (steering rule 17).
# -----------------------------------------------------------------------------
resource "aws_iam_role_policy" "ingestion" {
  name   = "CCCIngestionPolicy"
  role   = aws_iam_role.ingestion.id
  policy = data.aws_iam_policy_document.ingestion_permissions.json
}
