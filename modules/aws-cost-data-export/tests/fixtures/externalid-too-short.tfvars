# =============================================================================
# NEGATIVE FIXTURE — MUST FAIL VALIDATION (task 2.3)
#
# Targeted guard : external_id length guard (variables.tf)
# Expected error : "external_id must be at least 16 characters long
#                   (confused-deputy protection, steering rule 26)."
#
# Trips EXACTLY this guard: external_id = "short" is 5 characters (< 16). Every
# other variable below is valid so only the external_id length guard fails.
# =============================================================================

# --- The targeted-invalid value ---------------------------------------------
external_id = "short"

# --- Otherwise-valid required inputs -----------------------------------------
customer_id                   = "acme-corp"
owner                         = "team/finops"
external_principal_account_id = "084528496314"
external_principal_role_name  = "CCCExternalPrincipalRole"
ingestion_role_name           = "CCCIngestionRole"
bucket_region                 = "us-east-1"
