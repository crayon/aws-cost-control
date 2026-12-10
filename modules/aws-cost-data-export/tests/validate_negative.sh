#!/usr/bin/env bash
# =============================================================================
# tests/validate_negative.sh — negative-path validation harness (spec task 13.2).
#
# WHAT THIS CHECKS
# ----------------
# Drives each negative fixture (tests/fixtures/*.tfvars from task 2.3) through
# `terraform plan` in the tests/harness root module and asserts that EACH one
# FAILS with its OWN specific, targeted variable-validation error_message.
#
# Every fixture is engineered to trip EXACTLY ONE guard (variables.tf, task 2.2)
# while supplying otherwise-valid required inputs. A fixture is only "correct"
# when the plan fails for its intended reason — a failure for a DIFFERENT reason
# (e.g., an unknown variable, or a missing required variable) is a BUG in the
# fixture and is reported as FAIL, never masked (steering: project-standards
# Unit 1 "No Silent Failures / No Fallbacks").
#
# OFFLINE BY DESIGN
# -----------------
# Terraform variable validation fires at PLAN time, BEFORE any AWS API call, so
# these checks need NO AWS credentials and MUST PASS fully offline. The harness
# configures dummy credentials + skip_* flags purely so terraform is willing to
# start; validation fails before any endpoint is contacted. Unlike
# plan_checks.sh (which needs credentials because the module's bucket policy
# reads data.aws_caller_identity.current), this script has no such dependency —
# the plan never gets far enough to read a data source.
#
# EXIT CODES
#   0  EXIT_OK     — ALL fixtures failed as expected (each with its own error)
#   1  EXIT_FAIL   — at least one fixture unexpectedly SUCCEEDED, or failed for
#                    the wrong reason (unknown/missing variable, etc.)
#   3  EXIT_SETUP  — tooling/setup error (missing terraform, init failed)
#
# USAGE
#   ./validate_negative.sh
#   (no arguments; iterates the negative fixtures listed below)
# =============================================================================

set -o pipefail

# ---- hermetic inputs --------------------------------------------------------
# Fixtures must be the ONLY source of variable values. An ambient TF_VAR_* in
# the caller's shell (e.g. TF_VAR_external_id from a real deployment) would
# silently fill an input a fixture deliberately omits and mask its guard.
for _tf_var in $(env | sed -n 's/^\(TF_VAR_[A-Za-z0-9_]*\)=.*/\1/p'); do
  unset "${_tf_var}"
done
unset _tf_var

# ---- exit-code constants ----------------------------------------------------
readonly EXIT_OK=0
readonly EXIT_FAIL=1
readonly EXIT_SETUP=3

# ---- paths ------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly HARNESS_DIR="${SCRIPT_DIR}/harness"

# ---- fixture → expected-error mapping ---------------------------------------
# Each entry is "fixture_filename|expected error_message substring". The
# substring is a verbatim excerpt of the guard's error_message in variables.tf
# (task 2.2). Keep these in lockstep with variables.tf — if a guard's message
# changes, update it here too (no silent drift).
FIXTURES=(
  "kms-without-key.tfvars|kms_key_arn must be provided when enable_kms_encryption is true."
  "retention-out-of-range.tfvars|retention_days must be between 30 and 730 inclusive."
  "externalid-too-short.tfvars|external_id must be at least 16 characters long"
  "bad-account-id.tfvars|external_principal_account_id must be a 12-digit AWS account ID"
  "externalid-missing.tfvars|external_id must be at least 16 characters long"
  "externalid-set-while-disabled.tfvars|external_id must not be set when require_external_id is false"
  "legacy-cur-bad-format.tfvars|legacy_cur_format must be one of: textORcsv, Parquet."
  "legacy-cur-zip-with-parquet.tfvars|legacy_cur_compression must be Parquet when legacy_cur_format is Parquet"
  "coh-without-enrollment.tfvars|enable_coh_export requires enable_optimization_enrollment = true"
  "customer-id-too-long.tfvars|customer_id must be at most 256 characters"
  "ingestion-role-unsupported.tfvars|ingestion_role_name is not supported by CCC"
  "principal-account-unsupported.tfvars|external_principal_account_id is not supported by CCC"
  "principal-role-unsupported.tfvars|external_principal_role_name is not supported by CCC"
)

# Wrong-reason markers: if a plan fails but the output matches one of these
# instead of the expected substring, the fixture failed for the WRONG reason
# (a fixture bug) and must be reported as FAIL, not a pass.
readonly WRONG_REASON_RE='Unsupported argument|no value for required variable|not expected here|Reference to undeclared|Missing required argument'

# ---- counters ---------------------------------------------------------------
PASS_COUNT=0
FAIL_COUNT=0

# =============================================================================
# Output helpers
# =============================================================================
c_pass() { printf 'PASS  %s\n' "$1"; PASS_COUNT=$((PASS_COUNT + 1)); }
c_fail() { printf 'FAIL  %s\n' "$1"; FAIL_COUNT=$((FAIL_COUNT + 1)); }
c_info() { printf '%s\n' "----  $1"; }
c_head() { printf '\n=== %s ===\n' "$1"; }

# =============================================================================
# terraform driver
# =============================================================================
require_tooling() {
  if ! command -v terraform >/dev/null 2>&1; then
    printf 'ERROR: terraform is not installed / not on PATH.\n' >&2
    return 1
  fi
  return 0
}

tf_init() {
  c_head "terraform init -backend=false (harness)"
  terraform -chdir="${HARNESS_DIR}" init -backend=false -input=false
}

# Run one fixture. Args: fixture_filename, expected_substring.
# Prints PASS/FAIL and updates the counters.
run_fixture() {
  local fixture="$1"
  local expected="$2"
  local fixture_path="${SCRIPT_DIR}/fixtures/${fixture}"

  c_head "fixture: ${fixture}"
  c_info "expected error substring: ${expected}"

  if [ ! -f "${fixture_path}" ]; then
    c_fail "${fixture} (fixture file not found at ${fixture_path})"
    return
  fi

  local out rc
  # -input=false so a missing variable errors out instead of prompting.
  # -no-color so grep matches the raw message text. Relative var-file path
  # matches the documented invocation (run from tests/harness).
  out="$(terraform -chdir="${HARNESS_DIR}" plan -input=false -no-color -lock=false \
    -var-file="../fixtures/${fixture}" 2>&1)"
  rc=$?

  if [ "${rc}" -eq 0 ]; then
    c_fail "${fixture} — plan UNEXPECTEDLY SUCCEEDED (guard did not trip)"
    printf '%s\n' "${out}" | sed 's/^/        /' | tail -n 20
    return
  fi

  if printf '%s\n' "${out}" | grep -qF -- "${expected}"; then
    c_pass "${fixture} — failed with its expected error"
    return
  fi

  # Failed, but NOT for the intended reason. Distinguish a wrong-reason failure
  # (fixture bug) from a mismatch and surface the actual error either way.
  if printf '%s\n' "${out}" | grep -Eq "${WRONG_REASON_RE}"; then
    c_fail "${fixture} — failed for the WRONG reason (fixture bug: unknown/missing/undeclared variable), not the targeted guard"
  else
    c_fail "${fixture} — failed, but the expected error substring was not found"
  fi
  c_info "actual terraform error (excerpt):"
  printf '%s\n' "${out}" | grep -E 'Error:|error_message|must ' | sed 's/^/        /' | head -n 20
}

# =============================================================================
# main
# =============================================================================
main() {
  c_head "aws-cost-data-export — negative-path validation (task 13.2, OFFLINE)"
  c_info "harness: ${HARNESS_DIR}"
  c_info "fixtures: ${SCRIPT_DIR}/fixtures"

  require_tooling || exit "${EXIT_SETUP}"

  if ! tf_init; then
    printf 'ERROR: terraform init failed (setup error, not a fixture failure).\n' >&2
    exit "${EXIT_SETUP}"
  fi

  local entry fixture expected
  for entry in "${FIXTURES[@]}"; do
    fixture="${entry%%|*}"
    expected="${entry#*|}"
    run_fixture "${fixture}" "${expected}"
  done

  c_head "SUMMARY"
  printf 'fixtures failing as expected: %d   problems: %d\n' "${PASS_COUNT}" "${FAIL_COUNT}"

  if [ "${FAIL_COUNT}" -gt 0 ]; then
    printf '\nRESULT: FAIL — at least one negative fixture did not fail as expected.\n'
    exit "${EXIT_FAIL}"
  fi

  printf '\nRESULT: PASS — every negative fixture failed with its targeted validation error.\n'
  exit "${EXIT_OK}"
}

main "$@"
