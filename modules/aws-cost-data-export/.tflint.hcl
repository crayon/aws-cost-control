# =============================================================================
# .tflint.hcl — TFLint config for the aws-cost-data-export module (spec task 15.1).
#
# Enables the AWS ruleset so CI (terraform-module.yml -> static job) lints the
# module against AWS-specific best practices, satisfying the terraform-standards
# Unit 12 CI gate ("tflint with the AWS ruleset"). The plugin version is pinned
# for a deterministic toolchain (project-standards Unit 2).
#
# `tflint --init` installs the plugin; `tflint --recursive` then lints the
# module and its examples/tests subtrees.
# =============================================================================

config {
  # Lint modules called from this directory too (examples/, tests/harness).
  call_module_type = "all"
  force            = false
}

plugin "terraform" {
  enabled = true
  preset  = "recommended"
}

plugin "aws" {
  enabled = true
  version = "0.31.0"
  source  = "github.com/terraform-linters/tflint-ruleset-aws"
}
