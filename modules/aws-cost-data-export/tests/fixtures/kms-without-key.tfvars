# =============================================================================
# NEGATIVE FIXTURE — MUST FAIL VALIDATION (task 2.3)
#
# Targeted guard : kms_key_arn cross-variable guard (variables.tf)
# Expected error : "kms_key_arn must be provided when enable_kms_encryption is
#                   true."
#
# Trips EXACTLY this guard: enable_kms_encryption = true while kms_key_arn is
# omitted (defaults to null). Every other variable below is valid, so this
# fixture must fail for the KMS reason and nothing else.
# =============================================================================

# --- The targeted-invalid combination ---------------------------------------
enable_kms_encryption = true
# kms_key_arn intentionally omitted (null) — this is the failure under test.

# --- Otherwise-valid required inputs -----------------------------------------
customer_id   = "acme-corp"
owner         = "team/finops"
bucket_region = "us-east-1"
