# =============================================================================
# NEGATIVE FIXTURE — MUST FAIL VALIDATION (task 2.3)
#
# Targeted guard : retention_days range guard (variables.tf)
# Expected error : "retention_days must be between 30 and 730 inclusive."
#
# Trips EXACTLY this guard: retention_days = 10 is below the 30-day floor. Every
# other variable below is valid so only the retention guard fails.
# =============================================================================

# --- The targeted-invalid value ---------------------------------------------
retention_days = 10

# --- Otherwise-valid required inputs -----------------------------------------
customer_id                   = "acme-corp"
owner                         = "team/finops"
external_principal_account_id = "084528496314"
external_principal_role_name  = "CCCExternalPrincipalRole"
ingestion_role_name           = "CCCIngestionRole"
external_id                   = "test-external-id-0123456789"
bucket_region                 = "us-east-1"
