# =============================================================================
# NEGATIVE FIXTURE — MUST FAIL VALIDATION
#
# Targeted guard : customer_id length guard (variables.tf)
# Expected error : "customer_id must be at most 256 characters"
#
# Trips EXACTLY this guard: customer_id is 257 characters (one over the AWS
# tag-value limit) and uses only allowed characters, so the character-set
# guard passes. Every other variable below is valid so only the length guard
# fails.
# =============================================================================

# --- The targeted-invalid value (257 characters) ------------------------------
customer_id = "abcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefghijabcdefg"

# --- Otherwise-valid required inputs -----------------------------------------
owner                         = "team/finops"
external_principal_account_id = "084528496314"
external_principal_role_name  = "CCCExternalPrincipalRole"
ingestion_role_name           = "CCCIngestionRole"
external_id                   = "test-external-id-0123456789"
bucket_region                 = "us-east-1"
