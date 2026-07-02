# =============================================================================
# POSITIVE FIXTURE — MUST PASS VALIDATION AND PRODUCE A CLEAN PLAN (tasks 3.3, 4.2)
#
# Unlike the negative fixtures in this directory (task 2.3), this is the single
# all-valid baseline used by the plan-check script (tests/plan_checks.sh) to
# assert over the export bucket's PLANNED state:
#
#   - bucket hardening   (task 3.3): encryption present, all four public-access-
#     block flags true, ownership BucketOwnerEnforced, lifecycle expiration ==
#     retention_days.
#   - bucket policy      (task 4.2): TLS deny present; the service-principal
#     write statement carries BOTH aws:SourceAccount and aws:SourceArn; write
#     scoped to the export prefixes (cur2/*, coh/*) only.
#
# Deliberate simplifications (keep the planned graph minimal and credential-
# light where possible):
#   - enable_kms_encryption  = false  → SSE-S3 (AES256); no KMS key needed. The
#     script asserts "encryption present (SSE-S3 OR SSE-KMS)", so AES256 is a
#     valid pass here; a KMS variant is covered separately if/when added.
#
# NOTE ON CREDENTIALS: the module's bucket policy reads
# data.aws_caller_identity.current and data.aws_partition.current, which require
# real AWS credentials at plan time. A fully offline `terraform plan` therefore
# CANNOT complete against this fixture — that is expected and documented in
# tests/README.md. The script runs the full plan + assertions only when
# credentials are available (sandbox/CI) and falls back to `terraform validate`
# offline WITHOUT reporting a false pass.
# =============================================================================

# --- Identity & tagging ------------------------------------------------------
customer_id = "acme-corp"
environment = "Production"
owner       = "team/finops"

# --- Cross-account trust -----------------------------------------------------
external_principal_account_id = "084528496314"
external_principal_role_name  = "CCCExternalPrincipalRole"
external_id                   = "test-external-id-0123456789"

# --- Encryption (SSE-S3; KMS off to keep the fixture simple) ------------------
enable_kms_encryption = false

# --- Region & lifecycle ------------------------------------------------------
bucket_region  = "eu-west-1"
retention_days = 90

# --- Feature toggles ---------------------------------------------------------
# COH export enabled so the coh/ prefix participates in the bucket policy scope
# assertions (write scoped to cur2/* AND coh/*).
enable_coh_export = true
