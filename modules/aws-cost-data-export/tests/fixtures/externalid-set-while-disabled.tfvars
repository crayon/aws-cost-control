# =============================================================================
# NEGATIVE FIXTURE — MUST FAIL VALIDATION
#
# Targeted guard : external_id unenforced-value guard (variables.tf)
# Expected error : "external_id must not be set when require_external_id is
#                   false, because the trust policy would not enforce it."
#
# Trips EXACTLY this guard: require_external_id = false while a valid-length
# external_id is supplied. Every other variable below is valid.
# =============================================================================
# --- The targeted-invalid combination ---------------------------------------
require_external_id = false
external_id         = "test-external-id-0123456789"
# --- Otherwise-valid required inputs -----------------------------------------
customer_id                   = "acme-corp"
owner                         = "team/finops"
external_principal_account_id = "084528496314"
external_principal_role_name  = "CCCExternalPrincipalRole"
ingestion_role_name           = "CCCIngestionRole"
bucket_region                 = "us-east-1"
