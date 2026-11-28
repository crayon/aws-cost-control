# =============================================================================
# NEGATIVE FIXTURE — MUST FAIL VALIDATION (task 2.3)
#
# Targeted guard : external_principal_account_id format guard (variables.tf)
# Expected error : "external_principal_account_id must be a 12-digit AWS account
#                   ID (^[0-9]{12}$)."
#
# Trips EXACTLY this guard: external_principal_account_id = "12345" is only 5
# digits (not 12). Every other variable below is valid so only the account-id
# format guard fails.
# =============================================================================

# --- The targeted-invalid value ---------------------------------------------
external_principal_account_id = "12345"

# --- Otherwise-valid required inputs -----------------------------------------
customer_id                  = "acme-corp"
owner                        = "team/finops"
external_principal_role_name = "CCCExternalPrincipalRole"
ingestion_role_name          = "CCCIngestionRole"
external_id                  = "test-external-id-0123456789"
bucket_region                = "us-east-1"
