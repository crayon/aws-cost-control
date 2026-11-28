# -----------------------------------------------------------------------------
# exports.tf — the native AWS Data Exports (CUR 2.0 today; Cost Optimization Hub
# added by task 7.1). One-concern-per-file (project-standards Unit 2 (Separation of Concerns)): this file
# owns the aws_bcmdataexports_export resources ONLY.
#
# SCHEMA PROVENANCE (verified — NOT the fabricated schema of the now-removed legacy aws_cc module):
# The HCL below was validated against the VERIFIED provider schema for
# `aws_bcmdataexports_export` in the pinned AWS provider (6.x, `~> 6.0`;
# re-verified against the 6.74.0 schema on 2026-11-28). The
# schema shape is:
#
#   resource "aws_bcmdataexports_export" {
#     tags = map(string)                      # top-level attribute
#     export {                                # list-nested BLOCK
#       name        = string (required)
#       description = string (optional)
#       data_query {                          # list-nested BLOCK
#         query_statement      = string (required)
#         table_configurations = map(map(string))   # MAP ATTRIBUTE -> uses `=`
#       }
#       destination_configurations {          # list-nested BLOCK
#         s3_destination {                    # list-nested BLOCK
#           s3_bucket = string (required)
#           s3_prefix = string (required)
#           s3_region = string (required)
#           s3_output_configurations {        # list-nested BLOCK
#             compression = string (required)
#             format      = string (required)
#             output_type = string (required)
#             overwrite   = string (required)
#           }
#         }
#       }
#       refresh_cadence {                     # list-nested BLOCK
#         frequency = string (required)
#       }
#     }
#   }
#
# The critical distinction the legacy module got wrong: `table_configurations`
# is a MAP attribute (assigned with `=`), while everything else nests as BLOCKS
# (no `=`). This file uses the correct syntax for each.
# -----------------------------------------------------------------------------

# -----------------------------------------------------------------------------
# aws_bcmdataexports_export.cur — the CUR 2.0 (COST_AND_USAGE_REPORT) export.
#
# - provider = aws.us_east_1: the Data Exports control plane lives ONLY in
#   us-east-1 regardless of where the bucket lives (steering rule 5,
#   Requirements 3.1, 3.3). The bucket's own region flows into s3_region below.
# - depends_on the bucket policy: the export's service principals
#   (bcm-data-exports.amazonaws.com) must be authorised to write to the
#   bucket BEFORE the first synchronous refresh runs, otherwise the initial
#   delivery fails. Terraform cannot infer this ordering from an attribute
#   reference (the export does not reference the policy), so an explicit
#   depends_on is warranted here (steering rule 17).
# -----------------------------------------------------------------------------
resource "aws_bcmdataexports_export" "cur" {
  provider   = aws.us_east_1
  depends_on = [aws_s3_bucket_policy.export] # service principals can write on first refresh

  export {
    name        = "ccc-cur2-${var.customer_id}"
    description = "CCC CUR 2.0 full-column export"

    # data_query — the explicit SELECT over the fully-enumerated CUR 2.0 column
    # set (local.cur_query_statement; Data Exports SQL forbids SELECT *,
    # Requirement 2.2) against the fixed COST_AND_USAGE_REPORT table.
    data_query {
      query_statement = local.cur_query_statement

      # table_configurations is a map(map(string)) attribute keyed by the table
      # name, hence `=` and map literals (NOT block syntax). Every key AWS
      # requires for COST_AND_USAGE_REPORT is set explicitly (no silent
      # defaults, project-standards Unit 1 (No Silent Failures / No Fallbacks)):
      #   TIME_GRANULARITY = DAILY                      (Requirement 2.3)
      #   INCLUDE_RESOURCES = TRUE                       (Requirement 2.4)
      #   INCLUDE_SPLIT_COST_ALLOCATION_DATA = TRUE      (Requirement 2.5)
      #   INCLUDE_MANUAL_DISCOUNT_COMPATIBILITY = FALSE  (keeps discount cols;
      #     the column list in locals.tf is coupled to these flags)
      #   BILLING_VIEW_ARN = local.billing_view_arn      (required for CUR;
      #     built from partition + account, no hardcoded values)
      table_configurations = {
        COST_AND_USAGE_REPORT = {
          TIME_GRANULARITY                      = "DAILY"
          INCLUDE_RESOURCES                     = "TRUE"
          INCLUDE_SPLIT_COST_ALLOCATION_DATA    = "TRUE"
          INCLUDE_MANUAL_DISCOUNT_COMPATIBILITY = "FALSE"
          BILLING_VIEW_ARN                      = local.billing_view_arn
        }
      }
    }

    # destination_configurations — where and how the export is written. The
    # bucket may live in any region; s3_region is the BUCKET's region (not the
    # us-east-1 control plane) so the control plane writes to the right place
    # (Requirement 3.3, design "Region topology").
    destination_configurations {
      s3_destination {
        s3_bucket = aws_s3_bucket.export.bucket
        s3_prefix = local.cur_prefix                   # "cur2" — distinct export root
        s3_region = aws_s3_bucket.export.bucket_region # bucket region, not control-plane region

        # s3_output_configurations — all four fields are REQUIRED by the schema.
        #   output_type = CUSTOM                (Data Exports custom output)
        #   overwrite   = OVERWRITE_REPORT       (Requirement 2.7 — one current
        #                                         version per billing period)
        #   format/compression                   (Requirements 2.6/2.9/2.10 —
        #     coupled in locals: PARQUET/PARQUET default, TEXT_OR_CSV/GZIP when
        #     var.enable_csv_output is true)
        s3_output_configurations {
          output_type = "CUSTOM"
          overwrite   = "OVERWRITE_REPORT"
          format      = local.export_format
          compression = local.export_compression
        }
      }
    }

    # refresh_cadence — SYNCHRONOUS is the only valid frequency for this
    # resource (Requirement 2.8). No DAILY/WEEKLY schedule exists in this API.
    refresh_cadence {
      frequency = "SYNCHRONOUS"
    }
  }

  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# aws_bcmdataexports_export.coh — the Cost Optimization Hub
# (COST_OPTIMIZATION_RECOMMENDATIONS) export. OPTIONAL, gated by
# var.enable_coh_export.
#
# - count = var.enable_coh_export ? 1 : 0: optional resources use count so a
#   disabled feature is ABSENT from the plan rather than present-but-broken
#   (steering rule 18, project-standards Unit 1 (No Fallbacks) "no fallback features",
#   Requirement 4.5). enable_coh_export = false => zero COH resources.
# - provider = aws.us_east_1: same control-plane rule as the CUR export — the
#   Data Exports control plane lives ONLY in us-east-1 regardless of bucket
#   region (steering rule 5, Requirements 3.1/3.3/4.1).
# - depends_on the bucket policy: identical reasoning to the CUR export — the
#   service principal (bcm-data-exports.amazonaws.com) must be authorised
#   to write BEFORE the first synchronous refresh, and the export carries no
#   attribute reference to the policy for Terraform to infer the ordering
#   (steering rule 17).
#
# SERVICE-LINKED-ROLE PREREQUISITE (design "COH export configuration"):
#   Creating a COST_OPTIMIZATION_RECOMMENDATIONS export REQUIRES the Data
#   Exports service-linked role `AWSServiceRoleForBCMDataExports` to already
#   exist in the account. This module DOES NOT create it (creating an SLR is a
#   one-time account bootstrap outside this module's concern). If the SLR is
#   absent, the apply FAILS LOUDLY — there is no silent fallback or no-op
#   (project-standards Unit 1 (No Silent Failures / No Fallbacks), Requirement 16.2). Operators must ensure the
#   SLR exists (see docs/README.md "COH service-linked-role prerequisite").
#   Source: https://docs.aws.amazon.com/cur/latest/userguide/table-dictionary-cor.html
# -----------------------------------------------------------------------------
resource "aws_bcmdataexports_export" "coh" {
  count = var.enable_coh_export ? 1 : 0

  provider = aws.us_east_1
  # bucket policy: service principals can write on first refresh; enrollment:
  # AWS rejects the COH export until the Organization is enrolled.
  depends_on = [aws_s3_bucket_policy.export, aws_costoptimizationhub_enrollment_status.org]

  export {
    name        = "ccc-coh-${var.customer_id}"
    description = "CCC Cost Optimization Hub recommendations export"

    # data_query — the explicit SELECT over the fully-enumerated COH column set
    # (local.coh_query_statement; Data Exports SQL forbids SELECT *) against the
    # fixed COST_OPTIMIZATION_RECOMMENDATIONS table.
    data_query {
      query_statement = local.coh_query_statement

      # table_configurations is a map(map(string)) attribute keyed by the table
      # name, hence `=` and map literals (NOT block syntax). The COH table has
      # exactly ONE relevant config key, verified against AWS docs:
      #   INCLUDE_ALL_RECOMMENDATIONS = "TRUE" (valid values TRUE/FALSE) — keeps
      #   the full recommendation set (TRUE = "Group related recommendations"
      #   off, all recommendations retained; Requirement 4.1).
      #   FILTER = "{}" — an empty filter, so no recommendations are filtered
      #   out. Set explicitly because AWS stores "{}" when it is omitted, which
      #   the provider then reports as an inconsistent result after apply
      #   (verified against the live API, 2026-11-28).
      # Source: https://docs.aws.amazon.com/cur/latest/userguide/table-dictionary-cor.html
      table_configurations = {
        COST_OPTIMIZATION_RECOMMENDATIONS = {
          INCLUDE_ALL_RECOMMENDATIONS = "TRUE"
          FILTER                      = "{}"
        }
      }
    }

    # destination_configurations — distinct `coh` prefix so the COH dataset
    # never collides with the CUR 2.0 dataset in the bucket (Requirement 4.2).
    # s3_region is the BUCKET's region (not the us-east-1 control plane) so the
    # control plane writes to the right place (Requirement 3.3).
    destination_configurations {
      s3_destination {
        s3_bucket = aws_s3_bucket.export.bucket
        s3_prefix = local.coh_prefix                   # "coh" — distinct export root
        s3_region = aws_s3_bucket.export.bucket_region # bucket region, not control-plane region

        # s3_output_configurations — all four fields are REQUIRED by the schema.
        # Same output coupling as the CUR export: format/compression are driven
        # by the single var.enable_csv_output toggle via locals (PARQUET/PARQUET
        # default, TEXT_OR_CSV/GZIP when CSV is enabled).
        s3_output_configurations {
          output_type = "CUSTOM"
          overwrite   = "OVERWRITE_REPORT"
          format      = local.export_format
          compression = local.export_compression
        }
      }
    }

    # refresh_cadence — SYNCHRONOUS is the only valid frequency for this
    # resource (same as CUR). No DAILY/WEEKLY schedule exists in this API.
    refresh_cadence {
      frequency = "SYNCHRONOUS"
    }
  }

  tags = local.common_tags
}

# -----------------------------------------------------------------------------
# aws_cur_report_definition.legacy — OPTIONAL legacy Cost and Usage Report
# (Requirement 17), for consumers that only read the legacy CUR format today.
#
# - count: absent unless var.enable_legacy_cur_export (steering rule 18).
# - provider = aws.us_east_1: the legacy CUR API (cur:PutReportDefinition) is
#   only served from us-east-1; s3_region is the bucket's region.
# - Legacy CUR cannot be created through the Data Exports API, so this is the
#   only resource for it. It is used ONLY for this opt-in legacy export; CUR 2.0
#   stays on aws_bcmdataexports_export.
# - Settings: DAILY, closed months refreshed when AWS applies late
#   credits/refunds, no Athena/Redshift/QuickSight artifacts. Defaults match
#   the legacy CCC pipeline: CREATE_NEW_REPORT (one <assemblyId>/ subfolder per
#   delivery), ZIP, resource IDs only (split cost data opt-in). Note that
#   CREATE_NEW_REPORT keeps every delivery, so storage grows with retention.
# - depends_on the bucket policy: billingreports.amazonaws.com must be able to
#   check bucket ownership (GetBucketAcl/GetBucketPolicy) before AWS accepts the
#   report definition, and there is no attribute reference to infer it from.
# -----------------------------------------------------------------------------
resource "aws_cur_report_definition" "legacy" {
  count = var.enable_legacy_cur_export ? 1 : 0

  provider   = aws.us_east_1
  depends_on = [aws_s3_bucket_policy.export]

  report_name                = local.legacy_cur_report_name
  time_unit                  = "DAILY"
  format                     = var.legacy_cur_format
  compression                = var.legacy_cur_compression
  additional_schema_elements = local.legacy_cur_schema_elements
  additional_artifacts       = []
  s3_bucket                  = aws_s3_bucket.export.bucket
  s3_prefix                  = local.legacy_cur_prefix
  s3_region                  = aws_s3_bucket.export.bucket_region
  refresh_closed_reports     = true
  report_versioning          = var.legacy_cur_report_versioning

  tags = local.common_tags
}
