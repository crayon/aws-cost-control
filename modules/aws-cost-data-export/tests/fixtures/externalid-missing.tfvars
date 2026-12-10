# =============================================================================
# NEGATIVE FIXTURE — MUST FAIL VALIDATION
#
# Targeted guard : external_id length guard (variables.tf), null branch
# Expected error : "external_id must be at least 16 characters long
#                   (confused-deputy protection, steering rule 26) while
#                   require_external_id is true."
#
# Trips EXACTLY this guard: require_external_id stays at its default (true) and
# external_id is omitted (null). Every other variable below is valid.
# =============================================================================
# --- The targeted-invalid combination ---------------------------------------
# require_external_id omitted (defaults to true); external_id omitted (null).
# --- Otherwise-valid required inputs -----------------------------------------
customer_id                   = "acme-corp"
owner                         = "team/finops"
external_principal_account_id = "084528496314"
external_principal_role_name  = "CCCExternalPrincipalRole"
ingestion_role_name           = "CCCIngestionRole"
bucket_region                 = "us-east-1"
