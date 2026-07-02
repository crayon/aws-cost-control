###############################################################################
# versions.tf — Single source of truth for ALL provider constraints.
#
# Per steering (terraform-standards rule 4), provider version constraints are
# declared ONLY in this file and nowhere else in the module.
#
# -----------------------------------------------------------------------------
# PROVIDER FLOOR NOTICE — aws_bcmdataexports_export effective floor: v5.34.0
# -----------------------------------------------------------------------------
# The `aws_bcmdataexports_export` resource (used by exports.tf for the CUR 2.0
# and Cost Optimization Hub exports) was INTRODUCED in AWS provider v5.34.0.
#
# Rationale: the steering pin `~> 5.20` means `>= 5.20.0, < 6.0.0`. That range
# resolves to the latest available 5.x release, which is well above 5.34.0, so
# the export resource IS available under this pin. The constraint is kept at
# `~> 5.20` per steering; this comment documents — rather than silently assumes
# — that the export resource has a real effective floor of v5.34.0 within that
# range (project-standards Unit 1: No Silent Failures / No Fallbacks).
#
# Upgrade guidance: if the pin is ever tightened, do NOT pin below 5.34.0 or the
# export resources will fail to resolve. When moving to provider v6.x (a future
# breaking change), re-verify the `aws_bcmdataexports_export` schema against the
# v6 provider docs before bumping the major constraint.
###############################################################################

terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.20"

      # The module does not configure providers internally (no hardcoded
      # regions). It requires the caller to pass BOTH a default provider and a
      # us-east-1 aliased provider via a `providers = { aws = …, aws.us_east_1 =
      # … }` block. `aws` owns the S3 bucket and IAM; `aws.us_east_1`
      # owns the export control plane (exports must be created in us-east-1).
      configuration_aliases = [aws, aws.us_east_1]
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}
