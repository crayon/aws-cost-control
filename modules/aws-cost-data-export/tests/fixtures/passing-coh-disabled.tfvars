# =============================================================================
# POSITIVE FIXTURE (COH DISABLED) — MUST PASS VALIDATION AND PRODUCE A CLEAN PLAN
#
# Second passing baseline used by tests/plan_checks.sh to assert the
# DISABLED-FEATURE invariant (design "Correctness Properties" → disabled-feature;
# Requirements 4.5, 16.3, 16.4):
#
#   with enable_coh_export = false, ZERO aws_bcmdataexports_export.coh resources
#   are planned — the optional feature is ABSENT from the plan rather than
#   present-but-broken (steering rule 18, project-standards Unit 1 "No Fallbacks").
#
# It is identical to fixtures/passing.tfvars EXCEPT enable_coh_export = false, so
# the ONLY planned-graph difference the script observes is the removal of the COH
# export. Every other correctness assertion (encryption, PAB, TLS, confused-
# deputy, least-privilege, ExternalId, region, format-default, tagging,
# management-account-only) still holds under this fixture too.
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
# COH export DISABLED — this is the value under test for the disabled-feature
# invariant: the plan must contain ZERO aws_bcmdataexports_export.coh resources.
enable_coh_export = false
