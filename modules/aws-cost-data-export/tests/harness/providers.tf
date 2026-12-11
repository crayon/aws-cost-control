###############################################################################
# tests/harness/providers.tf — Test-only provider wiring.
#
# This root module exists SOLELY to exercise the aws-cost-data-export module's
# variable-level validation guards (task 2.3 negative fixtures). The module
# under test declares `configuration_aliases = [aws, aws.us_east_1]` and so
# CANNOT be planned standalone — it requires a caller to pass both a default
# provider and a us-east-1 aliased provider. This harness provides exactly that.
#
# IMPORTANT: variable validation fires at PLAN time, BEFORE any AWS API call, so
# NO credentials are required to run the negative fixtures. The hardcoded
# us-east-1 region below is a test convenience only; it is never contacted
# because validation fails first (which is the whole point of these fixtures).
#
# This is a TEST ASSET, not module code. It deliberately configures providers
# here (something the module itself must never do — see the module's
# providers.tf) because a root module is the correct place to bind providers.
###############################################################################

# Default provider — in the real module this owns the S3 bucket and IAM.
# Region is fixed to a test region; no calls are made during negative
# validation.
provider "aws" {
  region                      = "us-east-1"
  access_key                  = "testing"
  secret_key                  = "testing"
  skip_credentials_validation = true
  skip_metadata_api_check     = true
  skip_requesting_account_id  = true
}

# us-east-1 aliased provider — in the real module this owns the AWS Data Exports
# control plane (exports must be created in us-east-1).
provider "aws" {
  alias                       = "us_east_1"
  region                      = "us-east-1"
  access_key                  = "testing"
  secret_key                  = "testing"
  skip_credentials_validation = true
  skip_metadata_api_check     = true
  skip_requesting_account_id  = true
}
