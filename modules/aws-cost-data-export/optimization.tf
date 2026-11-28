# -----------------------------------------------------------------------------
# optimization.tf — Organization enrollment in Cost Optimization Hub and
# Compute Optimizer (Requirement 18).
#
# Both are management-account settings (Tier 1 scope): they grant CCC nothing
# new, because the Ingestion_Role can already read both services. They are
# needed because AWS only produces these recommendations, and only accepts the
# COH export, once the Organization is enrolled. include_member_accounts = true
# enrolls every member account, and AWS enrolls accounts that join later.
#
# destroy = false (owner decision, 2026-11-27): terraform destroy, or switching
# the feature off, only stops managing the enrollment and never opts the
# Organization out. A customer who enrolled before deploying keeps their
# setting, and recommendations history is not lost. Needs Terraform >= 1.16.
#
# Cost Optimization Hub has a single endpoint in us-east-1, hence the alias.
#
# Order: Compute Optimizer first, then Cost Optimization Hub (which uses its
# recommendations). Both enable trusted access in AWS Organizations; running
# them in parallel made the Compute Optimizer one fail ("Enable service access
# for Compute Optimizer failed", test account 2026-11-28).
# -----------------------------------------------------------------------------

resource "aws_costoptimizationhub_enrollment_status" "org" {
  count    = var.enable_optimization_enrollment ? 1 : 0
  provider = aws.us_east_1

  depends_on = [aws_computeoptimizer_enrollment_status.org]

  include_member_accounts = true

  lifecycle {
    destroy = false
  }
}

resource "aws_computeoptimizer_enrollment_status" "org" {
  count    = var.enable_optimization_enrollment ? 1 : 0
  provider = aws.us_east_1

  status                  = "Active"
  include_member_accounts = true

  lifecycle {
    destroy = false
  }
}
