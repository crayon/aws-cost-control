# =============================================================================
# NEGATIVE FIXTURE — MUST FAIL VALIDATION
#
# Targeted guard : enable_coh_export requires enable_optimization_enrollment
# Expected error : "enable_coh_export requires enable_optimization_enrollment = true"
#
# Trips EXACTLY this guard: the COH export is on (default) while the enrollment
# is switched off. Every other variable below is valid.
# =============================================================================
# --- The targeted-invalid combination ---------------------------------------
enable_optimization_enrollment = false
# enable_coh_export left at its default (true) — the failure under test.
# --- Otherwise-valid required inputs -----------------------------------------
customer_id                   = "acme-corp"
owner                         = "team/finops"
external_principal_account_id = "084528496314"
external_principal_role_name  = "CCCExternalPrincipalRole"
ingestion_role_name           = "CCCIngestionRole"
external_id                   = "test-external-id-0123456789"
bucket_region                 = "us-east-1"
