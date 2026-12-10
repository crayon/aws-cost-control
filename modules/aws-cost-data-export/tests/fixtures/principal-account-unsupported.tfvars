# =============================================================================
# NEGATIVE FIXTURE — MUST FAIL VALIDATION
#
# Targeted guard : external_principal_account_id supported-value guard (variables.tf)
# Expected error : "external_principal_account_id is not supported by CCC"
#
# Trips EXACTLY this guard: a well-formed 12-digit account that is not the CCC platform account. It is a valid IAM
# value, so the format guard passes. Every other CCC connection value uses its
# default, so only this guard fails.
# =============================================================================

# --- The targeted-invalid value ----------------------------------------------
external_principal_account_id = "111111111111"

# --- Otherwise-valid required inputs -----------------------------------------
customer_id   = "acme-corp"
owner         = "team/finops"
bucket_region = "us-east-1"
