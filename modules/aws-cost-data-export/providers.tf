###############################################################################
# providers.tf — Provider consumption contract (documentation only)
#
# This file intentionally contains NO provider blocks and NO resources.
#
# WHY THIS FILE HAS NO PROVIDER CONFIGURATION
# -------------------------------------------
# This module MUST NOT configure any AWS provider internally. Hardcoding a
# region (or any other provider setting) here would:
#   - violate the "no hardcoded values" rule (project-standards Unit 1; Requirement 10.1),
#   - prevent reuse across customers, regions, and credential/assume-role chains, and
#   - take control of credentials away from the caller.
#
# Instead, the module REQUIRES the caller to pass TWO provider configurations
# through the module's `providers` map. The matching `configuration_aliases`
# declaration lives in `versions.tf` (single source of provider constraints —
# terraform-standards rule 4); this file does NOT redeclare `required_providers`
# or `configuration_aliases` so it cannot conflict with `versions.tf`.
#
# REQUIRED CALLER WIRING (Requirements 3.1, 3.2, 3.3, 10.1)
# ---------------------------------------------------------
# The caller MUST provide:
#
#   providers = {
#     aws           = <default provider>     # customer's default / bucket region
#     aws.us_east_1 = <us-east-1 aliased>     # AWS Data Exports control plane
#   }
#
# Ownership split:
#   - `aws`           owns the S3 export bucket and all IAM resources (IAM is a
#                     global control plane; the bucket may live in any region).
#                     The module deploys ONLY in the management account — there
#                     is no StackSet and no member-account footprint.
#   - `aws.us_east_1` owns the AWS Data Exports control-plane resources
#                     (`aws_bcmdataexports_export` for CUR 2.0 and COH). These
#                     resources MUST be created in us-east-1; binding them to a
#                     dedicated us-east-1 alias lets deployment succeed from ANY
#                     caller region without error (Requirements 3.1–3.3). The
#                     export's `s3_region` is set to the bucket's region, so the
#                     us-east-1 control plane writes to a bucket that may live
#                     elsewhere.
#
# EXAMPLE CALLER (root module) HCL
# --------------------------------
#   # The caller's default provider — owns bucket + IAM.
#   provider "aws" {
#     region = var.customer_region
#   }
#
#   # A dedicated alias pinned to us-east-1 — owns the export control plane.
#   provider "aws" {
#     alias  = "use1"
#     region = "us-east-1"
#   }
#
#   module "cost_data_export" {
#     source = "./modules/aws-cost-data-export"
#
#     providers = {
#       aws           = aws
#       aws.us_east_1 = aws.use1
#     }
#
#     # … module variables …
#   }
#
# Rationale: passing the us-east-1 alias in (rather than configuring it here)
# keeps the module free of hardcoded regions, lets the customer control their
# credentials and assume-role chains, and still guarantees exports land in
# us-east-1 because the module pins those resources to `aws.us_east_1`
# (Requirements 3.3, 10.1).
###############################################################################
