###############################################################################
# versions.tf — Single source of truth for ALL provider constraints.
#
# Per steering (terraform-standards rule 4), provider version constraints are
# declared ONLY in this file and nowhere else in the module.
#
# -----------------------------------------------------------------------------
# AWS PROVIDER — `~> 6.0` (>= 6.0.0, < 7.0.0), locked to the newest 6.x.
#
# Moved from `~> 5.20` on 2026-11-28 after diffing the 5.100.0 and 6.74.0 schemas
# for every resource and data source this module uses. The only change that
# affected the module: aws_s3_bucket `region` now means "region the resource is
# managed in" (Enhanced Region Support); the bucket's own region is
# `bucket_region`, which exports.tf and outputs.tf now use. Everything else used
# here is unchanged or only gained optional arguments.
#
# Upgrade guidance: when moving to the next major (7.x), diff the provider
# schemas again for the resources listed in docs/README.md and read the
# provider's upgrade guide before bumping the constraint.
###############################################################################

terraform {
  required_version = ">= 1.16.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"

      # The module does not configure providers internally (no hardcoded
      # regions). It requires the caller to pass BOTH a default provider and a
      # us-east-1 aliased provider via a `providers = { aws = …, aws.us_east_1 =
      # … }` block. `aws` owns the S3 bucket and IAM; `aws.us_east_1`
      # owns the export control plane (exports must be created in us-east-1).
      configuration_aliases = [aws, aws.us_east_1]
    }
  }
}
