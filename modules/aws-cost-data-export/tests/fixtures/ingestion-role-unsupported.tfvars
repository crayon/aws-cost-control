# =============================================================================
# NEGATIVE FIXTURE — MUST FAIL VALIDATION
#
# Targeted guard : ingestion_role_name supported-value guard (variables.tf)
# Expected error : "ingestion_role_name is not supported by CCC"
#
# Trips EXACTLY this guard: the legacy CloudFormation role name, which the module must never create. It is a valid IAM
# value, so the format guard passes. Every other CCC connection value uses its
# default, so only this guard fails.
# =============================================================================

# --- The targeted-invalid value ----------------------------------------------
ingestion_role_name = "CrayonFinOpsAccess"

# --- Otherwise-valid required inputs -----------------------------------------
customer_id   = "acme-corp"
owner         = "team/finops"
bucket_region = "us-east-1"
