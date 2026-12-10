# =============================================================================
# NEGATIVE FIXTURE — MUST FAIL VALIDATION
#
# Targeted guard : external_id length guard (variables.tf)
# Expected error : "external_id must be at least 16 characters long
#                   (confused-deputy protection)."
#
# Trips EXACTLY this guard: external_id = "short" is 5 characters (< 16). Every
# other variable below is valid so only the external_id length guard fails.
# =============================================================================

# --- The targeted-invalid value ---------------------------------------------
require_external_id = true
external_id         = "short"

# --- Otherwise-valid required inputs -----------------------------------------
customer_id   = "acme-corp"
owner         = "team/finops"
bucket_region = "us-east-1"
