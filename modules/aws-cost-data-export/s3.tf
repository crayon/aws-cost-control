# -----------------------------------------------------------------------------
# s3.tf — the export S3 bucket and its random name suffix.
#
# One-concern-per-file (project-standards Unit 2 (Separation of Concerns)): this file owns the export
# bucket. Hardening sub-resources (public access block, ownership controls,
# encryption, versioning, lifecycle) are added by task 3.2, and the bucket
# policy (TLS deny + service-principal write grant) by task 4.1. Only the
# bucket and its random suffix are declared here.
# -----------------------------------------------------------------------------

# -----------------------------------------------------------------------------
# random_string.bucket_suffix — the 8-character, lowercase-alphanumeric suffix
# that makes the export bucket name globally unique (steering rule 31:
# softwareone-ccc-cur-{customer_id}-{random_suffix}, 8-char random, lowercase).
#
# special=false / upper=false keep the suffix to lowercase letters and digits
# only, which is the character set S3 bucket names permit. lower and numeric are
# left enabled so the suffix draws from [a-z0-9].
# -----------------------------------------------------------------------------
resource "random_string" "bucket_suffix" {
  length  = 8
  special = false
  upper   = false
  lower   = true
  numeric = true
}

# -----------------------------------------------------------------------------
# aws_s3_bucket.export — the export bucket that receives the CUR 2.0 and Cost
# Optimization Hub Data Exports.
#
# - Owned by the DEFAULT `aws` provider: the bucket lives in the caller's region
#   (bucket_region), NOT the us-east-1 export control plane. No provider alias.
# - Name comes from local.bucket_name (steering rule 31) — never hardcoded.
# - force_destroy is driven by var.enable_data_deletion (default false), so the
#   bucket is protected from deletion while it holds objects unless deletion is
#   explicitly enabled (Requirements 7.9, 7.10, 14.2, 14.3).
# - common_tags applies the standard tag set (Requirement 11.1).
# -----------------------------------------------------------------------------
resource "aws_s3_bucket" "export" {
  bucket        = local.bucket_name
  force_destroy = var.enable_data_deletion

  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# aws_s3_bucket_public_access_block.export — block ALL public access.
#
# All four flags are set true (steering rules 15, 22): the bucket is private and
# may never be exposed publicly via ACL or policy. This is a hard security
# blocker, not a tunable.
# -----------------------------------------------------------------------------
resource "aws_s3_bucket_public_access_block" "export" {
  bucket = aws_s3_bucket.export.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# -----------------------------------------------------------------------------
# aws_s3_bucket_ownership_controls.export — disable ACLs entirely.
#
# BucketOwnerEnforced (steering rule 23) makes the bucket owner the owner of
# every object and disables ACLs, so access is governed solely by IAM and the
# bucket policy. This is the AWS-recommended posture for service-written data.
# -----------------------------------------------------------------------------
resource "aws_s3_bucket_ownership_controls" "export" {
  bucket = aws_s3_bucket.export.id

  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# -----------------------------------------------------------------------------
# aws_s3_bucket_server_side_encryption_configuration.export — encryption at rest.
#
# SSE-S3 (AES256) is the secure-by-default minimum (steering rules 15, 27). When
# var.enable_kms_encryption is true the bucket uses SSE-KMS with the customer
# key in var.kms_key_arn instead. The KMS-enabled-requires-key cross-variable
# guard lives in variables.tf (task 2.2), so kms_key_arn is guaranteed non-null
# here when encryption is KMS — no silent fallback (Requirements 7.1, 7.2).
# -----------------------------------------------------------------------------
resource "aws_s3_bucket_server_side_encryption_configuration" "export" {
  bucket = aws_s3_bucket.export.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = var.enable_kms_encryption ? "aws:kms" : "AES256"
      kms_master_key_id = var.enable_kms_encryption ? var.kms_key_arn : null
    }
  }
}

# -----------------------------------------------------------------------------
# aws_s3_bucket_versioning.export — keep recoverable object history.
#
# Versioning is Enabled so that the exports' OVERWRITE_REPORT behaviour (which
# overwrites the current data for a billing period) still leaves prior versions
# recoverable. Noncurrent versions are bounded by the lifecycle rule below so
# history does not accumulate unbounded (Requirement 7.7).
# -----------------------------------------------------------------------------
resource "aws_s3_bucket_versioning" "export" {
  bucket = aws_s3_bucket.export.id

  versioning_configuration {
    status = "Enabled"
  }
}

# -----------------------------------------------------------------------------
# aws_s3_bucket_lifecycle_configuration.export — auto-expire old data.
#
# A single Enabled rule expires current objects after var.retention_days
# (steering rule 30, bounded 30–730 by variable validation) and bounds
# noncurrent versions to 7 days so the versioning history above stays small.
# The empty `filter {}` applies the rule to all objects, as required by AWS
# provider 5.x (a filter or prefix is mandatory on every lifecycle rule).
# -----------------------------------------------------------------------------
resource "aws_s3_bucket_lifecycle_configuration" "export" {
  bucket = aws_s3_bucket.export.id

  rule {
    id     = "expire-exports"
    status = "Enabled"

    filter {}

    expiration {
      days = var.retention_days
    }

    noncurrent_version_expiration {
      noncurrent_days = 7
    }
  }
}

# -----------------------------------------------------------------------------
# Bucket policy — confused-deputy protection + TLS enforcement (Requirements
# 7.4, 8.1, 8.2, 8.3, 8.4; steering rules 24, 25).
#
# Two data sources resolve the deploying account and partition so the policy
# never hardcodes an account ID or partition (works in aws / aws-us-gov /
# aws-cn). Both use the DEFAULT aws provider — the bucket and its policy live in
# the caller's region, not the us-east-1 export control plane.
# -----------------------------------------------------------------------------
data "aws_caller_identity" "current" {}

data "aws_partition" "current" {}

# -----------------------------------------------------------------------------
# aws_iam_policy_document.bucket_policy — the bucket policy with two statements:
#
#   1. AllowDataExportsWrite — grants the AWS Data Exports service principal
#      (bcm-data-exports.amazonaws.com, the only principal AWS documents for
#      Data Exports delivery:
#      https://docs.aws.amazon.com/cur/latest/userguide/dataexports-s3-bucket.html)
#      the single action s3:PutObject on the bucket's objects (bucket/*).
#      Prefix scoping (cur2/*, coh/*) is NOT possible: CreateExport validates
#      the policy and rejects a prefix-scoped grant, and also rejects bucket/*
#      combined with a Deny outside the prefixes ("S3 bucket permission
#      validation failed"; verified against the live API, 2026-11-24). The
#      validation writes `aws-programmatic-access-test-object` at the bucket
#      ROOT, which is why any prefix restriction fails. The
#      bucket is dedicated to these exports, and the conditions below limit
#      writes to this account's own exports. Confused-deputy protection
#      (steering rule 25) requires BOTH conditions on the write grant:
#        - aws:SourceAccount = this account (8.3), and
#        - aws:SourceArn ArnLike the bcm-data-exports export ARN pattern in
#          us-east-1 for this account (8.4).
#
#   2. DenyNonTLS — explicit Deny of all s3:* for any principal when the request
#      does not travel over TLS (aws:SecureTransport = false), covering both the
#      bucket and its objects (Requirement 7.4; steering rule 24).
# -----------------------------------------------------------------------------
data "aws_iam_policy_document" "bucket_policy" {
  statement {
    sid    = "AllowDataExportsWrite"
    effect = "Allow"

    principals {
      type        = "Service"
      identifiers = ["bcm-data-exports.amazonaws.com"]
    }

    actions = ["s3:PutObject"]

    # Objects only (never the bucket ARN itself). See header: Data Exports
    # rejects any narrower scope at CreateExport time.
    resources = ["${aws_s3_bucket.export.arn}/*"]

    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }

    condition {
      test     = "ArnLike"
      variable = "aws:SourceArn"
      values   = ["arn:${data.aws_partition.current.partition}:bcm-data-exports:us-east-1:${data.aws_caller_identity.current.account_id}:export/*"]
    }
  }

  # Legacy CUR delivery (Requirement 17) — emitted only when
  # var.enable_legacy_cur_export is true; otherwise ZERO statements exist.
  # Mirrors the AWS-documented legacy CUR bucket policy
  # (https://docs.aws.amazon.com/cur/latest/userguide/cur-s3.html): the
  # billingreports.amazonaws.com principal checks bucket ownership
  # (GetBucketAcl/GetBucketPolicy on the bucket) and writes objects (PutObject
  # on bucket/*), both limited to this account's own report definitions.
  dynamic "statement" {
    for_each = var.enable_legacy_cur_export ? [1] : []

    content {
      sid    = "AllowLegacyCurBucketCheck"
      effect = "Allow"

      principals {
        type        = "Service"
        identifiers = ["billingreports.amazonaws.com"]
      }

      actions   = ["s3:GetBucketAcl", "s3:GetBucketPolicy"]
      resources = [aws_s3_bucket.export.arn]

      condition {
        test     = "StringEquals"
        variable = "aws:SourceAccount"
        values   = [data.aws_caller_identity.current.account_id]
      }

      condition {
        test     = "ArnLike"
        variable = "aws:SourceArn"
        values   = ["arn:${data.aws_partition.current.partition}:cur:us-east-1:${data.aws_caller_identity.current.account_id}:definition/*"]
      }
    }
  }

  dynamic "statement" {
    for_each = var.enable_legacy_cur_export ? [1] : []

    content {
      sid    = "AllowLegacyCurWrite"
      effect = "Allow"

      principals {
        type        = "Service"
        identifiers = ["billingreports.amazonaws.com"]
      }

      actions   = ["s3:PutObject"]
      resources = ["${aws_s3_bucket.export.arn}/*"]

      condition {
        test     = "StringEquals"
        variable = "aws:SourceAccount"
        values   = [data.aws_caller_identity.current.account_id]
      }

      condition {
        test     = "ArnLike"
        variable = "aws:SourceArn"
        values   = ["arn:${data.aws_partition.current.partition}:cur:us-east-1:${data.aws_caller_identity.current.account_id}:definition/*"]
      }
    }
  }

  statement {
    sid    = "DenyNonTLS"
    effect = "Deny"

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    actions = ["s3:*"]

    resources = [
      aws_s3_bucket.export.arn,
      "${aws_s3_bucket.export.arn}/*",
    ]

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

# -----------------------------------------------------------------------------
# aws_s3_bucket_policy.export — attach the document above to the export bucket.
# Terraform infers the dependency on the bucket and the policy document from the
# references, so no explicit depends_on is needed (steering rule 17).
# -----------------------------------------------------------------------------
resource "aws_s3_bucket_policy" "export" {
  bucket = aws_s3_bucket.export.id
  policy = data.aws_iam_policy_document.bucket_policy.json
}
