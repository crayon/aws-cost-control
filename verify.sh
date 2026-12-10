#!/usr/bin/env bash
# =============================================================================
# verify.sh — Hands-off local verification entrypoint for the
# aws-cost-data-export Terraform module.
#
# OUTPUT CONTRACT (intentionally minimal, binary — no "warning" tier):
#   * All gates that CAN run in this environment pass  -> ONE line: all green.
#   * A gate FAILS                                      -> print ONLY the failing
#     gate(s) with enough detail to locate the cause (terraform errors carry the
#     file:line; fixture/alias failures name the offender), then exit 1.
#   * A gate is NOT APPLICABLE here (needs AWS creds or a tool that isn't
#     installed) -> skipped SILENTLY. These are CI/sandbox-owned gates
#     (documented below); skipping a not-applicable, delegated check is scoping,
#     not a silent failure (project-standards Unit 1). Nothing actually failed,
#     so there is nothing to action locally -> no noise.
#
# Philosophy (project-standards Unit 1 / Unit 9): fail-fast, no silent failures,
# no noise. This mirrors the CI workflow (.github/workflows/aws-cost-data-export.yml)
# so "green locally" means the deterministic gates are green. It delegates to
# the canonical test scripts under modules/aws-cost-data-export/tests (one
# source of truth; Unit 1 "No Duplicates"). Pure bash + terraform.
#
# ALWAYS-RUN gates (deterministic, offline, no extra deps):
#   1. terraform fmt -check -recursive
#   2. terraform validate (via tests/harness — module can't validate standalone)
#   3. terraform validate (examples/basic)
#   4. tests/validate_negative.sh        (all negative fixtures MUST fail)
#   5. tests/check_provider_aliases.sh   (pre-apply alias/region gate)
#   6. tests/plan_checks_selftest.sh     (offline assertion self-test; needs jq/python3)
# CONDITIONAL gates (run only when their prerequisite exists; else skipped):
#   7. tests/plan_checks.sh              (needs AWS creds; DEFERRED offline)
#   8. checkov                           (Checkov CLI; run only if installed)
#
# USAGE
#   ./verify.sh                  # minimal output
#   ./verify.sh --verbose        # stream every gate's full output (debugging)
#   ./verify.sh --skip-security  # do not attempt the Checkov gate
#   ./verify.sh --fixture PATH   # plan-checks against a specific fixture
#
# EXIT CODES
#   0  all applicable gates passed
#   1  one or more gates failed (details printed)
#   3  a required tool is missing (terraform / bash)
# =============================================================================

set -o pipefail

# ---- args -------------------------------------------------------------------
VERBOSE=0
SKIP_SECURITY=0
FIXTURE=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --verbose)       VERBOSE=1; shift ;;
    --skip-security) SKIP_SECURITY=1; shift ;;
    --fixture)       FIXTURE="${2:-}"; shift 2 ;;
    -h|--help)       sed -n '2,52p' "$0"; exit 0 ;;
    *) printf 'ERROR: unknown argument: %s\n' "$1" >&2; exit 3 ;;
  esac
done

# ---- paths ------------------------------------------------------------------
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly REPO_ROOT
readonly MODULE_DIR="${REPO_ROOT}/modules/aws-cost-data-export"
readonly HARNESS_DIR="${MODULE_DIR}/tests/harness"
readonly EXAMPLE_DIR="${MODULE_DIR}/examples/basic"
readonly TESTS_DIR="${MODULE_DIR}/tests"

# ---- failure accumulation (bash 3.2-safe: a temp dir, one file per failed gate)
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR}"' EXIT
FAIL_COUNT=0
FAILED_NAMES=()

has_tool() { command -v "$1" >/dev/null 2>&1; }

# record_failure <gate-name> <output-file>
record_failure() {
  local name="$1" outfile="$2"
  FAIL_COUNT=$((FAIL_COUNT + 1))
  FAILED_NAMES+=("${name}")
  # Keep the salient lines so the cause is identifiable in code; fall back to a
  # tail if no obvious error markers are present.
  {
    printf '\n===== FAILED: %s =====\n' "${name}"
    if grep -Eq 'Error:|error_message|\.tf(:| line )|must |FAIL|Denied|denied' "${outfile}"; then
      grep -En 'Error:|error_message|\.tf(:| line )|must |FAIL|Denied|denied' "${outfile}" | tail -n 40
    else
      tail -n 25 "${outfile}"
    fi
  } >>"${WORK_DIR}/report.txt"
}

# run_gate <gate-name> <cmd...>
# Runs quietly, capturing combined output. On non-zero exit, records the failure.
# In --verbose mode, streams the output live as well.
run_gate() {
  local name="$1"; shift
  local outfile="${WORK_DIR}/$(printf '%s' "${name}" | tr -c 'A-Za-z0-9' '_').out"
  if [ "${VERBOSE}" -eq 1 ]; then
    printf '\n--- %s ---\n' "${name}"
    "$@" 2>&1 | tee "${outfile}"
    local rc=${PIPESTATUS[0]}
  else
    "$@" >"${outfile}" 2>&1
    local rc=$?
  fi
  if [ "${rc}" -ne 0 ]; then
    record_failure "${name}" "${outfile}"
  fi
  return "${rc}"
}

# =============================================================================
# Preconditions (missing REQUIRED tooling is a setup error, not a gate failure)
# =============================================================================
if ! has_tool terraform; then
  printf 'SETUP ERROR: terraform is not installed / not on PATH (need >= 1.16.0).\n' >&2
  exit 3
fi
if ! has_tool bash; then
  printf 'SETUP ERROR: bash is not available (required for the test scripts).\n' >&2
  exit 3
fi

# =============================================================================
# ALWAYS-RUN gates
# =============================================================================
run_gate "terraform fmt" \
  terraform fmt -check -recursive "${MODULE_DIR}"

# harness init + validate (init failure and validate failure both surface)
if run_gate "terraform init (harness)" \
    terraform -chdir="${HARNESS_DIR}" init -backend=false -input=false; then
  run_gate "terraform validate (harness)" \
    terraform -chdir="${HARNESS_DIR}" validate
fi

if run_gate "terraform init (examples/basic)" \
    terraform -chdir="${EXAMPLE_DIR}" init -backend=false -input=false; then
  run_gate "terraform validate (examples/basic)" \
    terraform -chdir="${EXAMPLE_DIR}" validate
fi

run_gate "negative-path fixtures (validate_negative.sh)" \
  bash "${TESTS_DIR}/validate_negative.sh"

run_gate "provider alias/region gate (check_provider_aliases.sh)" \
  bash "${TESTS_DIR}/check_provider_aliases.sh"

# plan_checks assertion self-test — exercises the plan_checks.sh assertion
# helpers (tasks 3.3/4.2/13.1/6.3) against the synthetic plan-JSON fixtures.
# Fully offline, but needs a JSON engine (jq or python3); if neither is present
# it is skipped silently (CI always has both), consistent with the checkov gate.
if has_tool jq || has_tool python3; then
  run_gate "plan-checks assertion self-test (plan_checks_selftest.sh)" \
    bash "${TESTS_DIR}/plan_checks_selftest.sh"
fi

# =============================================================================
# CONDITIONAL gate 7 — plan-JSON assertions. Needs AWS creds. The script exits:
#   0 = all assertions passed (creds present)   -> pass
#   2 = DEFERRED (offline, no creds)             -> NOT APPLICABLE here, skip silently
#   other = real failure                         -> issue
# =============================================================================
plan_args=("${TESTS_DIR}/plan_checks.sh")
[ -n "${FIXTURE}" ] && plan_args+=("${FIXTURE}")
plan_out="${WORK_DIR}/plan_checks.out"
if [ "${VERBOSE}" -eq 1 ]; then
  bash "${plan_args[@]}" 2>&1 | tee "${plan_out}"; plan_rc=${PIPESTATUS[0]}
else
  bash "${plan_args[@]}" >"${plan_out}" 2>&1; plan_rc=$?
fi
case "${plan_rc}" in
  0) : ;;                                   # passed
  2) : ;;                                   # not applicable offline — skip silently
  *) record_failure "plan-JSON assertions (plan_checks.sh)" "${plan_out}" ;;
esac

# =============================================================================
# CONDITIONAL gate 8 — security scan (Checkov CLI). Runs ONLY if `checkov` is
# installed; if absent it is skipped silently (CI enforces it). This is the
# open-source Checkov CLI (no account/API key) — not the archived VS Code
# extension. `--hard-fail-on HIGH,CRITICAL` blocks only high/critical findings.
# =============================================================================
if [ "${SKIP_SECURITY}" -eq 0 ] && has_tool checkov; then
  run_gate "checkov (HIGH/CRITICAL)" \
    checkov --directory "${MODULE_DIR}" --framework terraform --compact --soft-fail --hard-fail-on HIGH,CRITICAL
fi

# =============================================================================
# Result — binary: green, or the failing gates only.
# =============================================================================
if [ "${FAIL_COUNT}" -eq 0 ]; then
  printf '\xE2\x9C\x85 Awesome — all green.\n'
  exit 0
fi

printf '\xE2\x9D\x8C %d gate(s) failed:\n' "${FAIL_COUNT}"
for n in "${FAILED_NAMES[@]}"; do printf '   - %s\n' "${n}"; done
cat "${WORK_DIR}/report.txt"
exit 1
