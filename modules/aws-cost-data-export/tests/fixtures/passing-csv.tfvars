# =============================================================================
# POSITIVE FIXTURE (CSV OUTPUT) — MUST PASS VALIDATION AND PRODUCE A CLEAN PLAN
#
# Third passing baseline used by tests/plan_checks.sh for the CUR-export
# METAMORPHIC invariant (spec task 6.3; design "Correctness Properties" →
# format-default / metamorphic; Requirements 2.6, 2.10):
#
#   enabling var.enable_csv_output flips BOTH the CUR export format AND
#   compression together (PARQUET/PARQUET -> TEXT_OR_CSV/GZIP) and changes
#   NOTHING ELSE about the export — the cur2 destination prefix and the full
#   enumerated column set stay identical to fixtures/passing.tfvars.
#
# It is identical to fixtures/passing.tfvars EXCEPT enable_csv_output = true, so
# the ONLY planned-graph difference the script observes on the CUR export is the
# format/compression pair. Running plan_checks.sh against BOTH passing.tfvars
# (PARQUET/PARQUET) and this fixture (TEXT_OR_CSV/GZIP) demonstrates the
# metamorphic property: same prefix, same columns, only the output encoding
# differs (the format coupling is derived from a single toggle in locals.tf).
#
# NOTE ON CREDENTIALS: same as passing.tfvars — the module's bucket policy reads
# data.aws_caller_identity.current and data.aws_partition.current, which require
# real AWS credentials at plan time. A fully offline `terraform plan` therefore
# CANNOT complete against this fixture; the script reports DEFERRED (exit 2)
# offline and runs the full assertions only with credentials (sandbox/CI). This
# is documented in tests/README.md and is NOT a false pass.
# =============================================================================

# --- Identity & tagging ------------------------------------------------------
customer_id = "acme-corp"
environment = "Production"
owner       = "team/finops"

# --- Cross-account trust -----------------------------------------------------
external_principal_account_id = "084528496314"
external_principal_role_name  = "CCCExternalPrincipalRole"
ingestion_role_name           = "CCCIngestionRole"
external_id                   = "test-external-id-0123456789"

# --- Encryption (SSE-S3; KMS off to keep the fixture simple) ------------------
enable_kms_encryption = false

# --- Region & lifecycle ------------------------------------------------------
bucket_region  = "eu-west-1"
retention_days = 90

# --- Feature toggles ---------------------------------------------------------
# CSV output ENABLED — this is the value under test for the metamorphic
# invariant: the CUR export must switch to TEXT_OR_CSV / GZIP while its cur2
# prefix and full column set remain unchanged. COH stays enabled so the coh/
# prefix still participates in the bucket-policy scope assertions.
enable_csv_output = true
enable_coh_export = true
