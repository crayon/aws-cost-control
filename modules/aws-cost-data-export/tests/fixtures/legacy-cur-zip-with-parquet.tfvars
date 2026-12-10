# =============================================================================
# NEGATIVE FIXTURE — MUST FAIL VALIDATION
#
# Targeted guard : legacy_cur_compression / legacy_cur_format pairing (variables.tf)
# Expected error : "legacy_cur_compression must be Parquet when legacy_cur_format
#                   is Parquet, and ZIP or GZIP when legacy_cur_format is textORcsv."
#
# Trips EXACTLY this guard: Parquet format with the default ZIP compression.
# Every other variable below is valid.
# =============================================================================
# --- The targeted-invalid combination ---------------------------------------
enable_legacy_cur_export = true
legacy_cur_format        = "Parquet"
# legacy_cur_compression left at its default (ZIP) — the failure under test.
# --- Otherwise-valid required inputs -----------------------------------------
customer_id                   = "acme-corp"
owner                         = "team/finops"
external_principal_account_id = "084528496314"
external_principal_role_name  = "CCCExternalPrincipalRole"
ingestion_role_name           = "CCCIngestionRole"
external_id                   = "test-external-id-0123456789"
bucket_region                 = "us-east-1"
