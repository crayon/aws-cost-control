# =============================================================================
# NEGATIVE FIXTURE — MUST FAIL VALIDATION
#
# Targeted guard : legacy_cur_format allowed-values guard (variables.tf)
# Expected error : "legacy_cur_format must be one of: textORcsv, Parquet."
#
# Trips EXACTLY this guard: "csv" is not a legacy CUR API format value. Every
# other variable below is valid.
# =============================================================================
# --- The targeted-invalid value ---------------------------------------------
enable_legacy_cur_export = true
legacy_cur_format        = "csv"
# --- Otherwise-valid required inputs -----------------------------------------
customer_id   = "acme-corp"
owner         = "team/finops"
bucket_region = "us-east-1"
