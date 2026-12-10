#!/usr/bin/env bash
# =============================================================================
# tests/plan_checks_selftest.sh — OFFLINE self-test for the plan_checks.sh
# assertion helpers (tasks 3.3 + 4.2 + 13.1 + 6.3).
#
# WHY THIS EXISTS
# ---------------
# plan_checks.sh runs its full plan-JSON assertions only WITH AWS credentials
# (the module's bucket policy reads data.aws_caller_identity.current /
# aws_partition.current at plan time). Offline it reports DEFERRED (exit 2).
# That means the assertion LOGIC itself — the jq programs and the python mirror —
# would otherwise never be exercised in the credential-less PR job.
#
# This self-test closes that gap. It SOURCES plan_checks.sh (whose bottom guard
# prevents main() from running when sourced) to reuse the exact assertion
# helpers, then runs every suite against the committed synthetic `terraform show
# -json` fixtures (tests/.synthetic_*.json). It verifies that:
#   * a known-GOOD plan (COH enabled)  -> every assertion PASSES (0 FAIL)
#   * a known-GOOD plan (COH disabled) -> every assertion PASSES (0 FAIL),
#     including the disabled-feature invariant (zero COH exports)
#   * a DELIBERATELY-VIOLATING plan (a wildcard "*" Allow action) -> exactly the
#     least-privilege assertion FAILS, proving the checks are not trivial passes.
#
# Both parser engines are exercised when available: the jq suites AND the
# python3 mirror (`_py_engine`). This is a genuine, no-credentials-needed check,
# so it runs in the blocking PR path — unlike the credential-gated plan_checks.sh.
#
# HONESTY (project-standards Unit 1): the synthetic fixtures are clearly labelled
# synthesized `terraform show -json` outputs (see tests/README.md). They exercise
# the assertion logic; they do NOT replace the credentialed sandbox run
# (plan_checks.sh with real credentials), which remains the source of truth for
# the LIVE plan. Nothing here fakes a live-plan pass.
#
# EXIT CODES
#   0  every self-test expectation held (all engines)
#   1  a self-test expectation failed (a helper passed when it should have failed
#      or vice-versa) — the offending case is printed
#   3  setup error (missing plan_checks.sh, no jq/python3, or a missing fixture)
# =============================================================================

set -o pipefail

SELFTEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SELFTEST_DIR
readonly PLAN_CHECKS="${SELFTEST_DIR}/plan_checks.sh"

if [ ! -f "${PLAN_CHECKS}" ]; then
  printf 'SETUP ERROR: cannot find plan_checks.sh next to this script (%s).\n' "${PLAN_CHECKS}" >&2
  exit 3
fi

# Source the assertion library. plan_checks.sh's bottom guard
# ([ "${BASH_SOURCE[0]}" = "${0}" ]) keeps main() from running on source, so we
# get the helpers and the JQ_* accessors without executing a live plan.
# shellcheck disable=SC1090
source "${PLAN_CHECKS}"

# plan_checks.sh installs `trap cleanup EXIT`, and cleanup does `rm -f
# ${PLAN_JSON_FILE}`. We point PLAN_JSON_FILE at TEMP COPIES only, but to be
# doubly safe we OVERRIDE the trap with our own temp-dir cleanup so the
# committed synthetic fixtures can never be deleted. (There is no live tfplan in
# self-test mode, so plan_checks.sh's cleanup has nothing else to do.)
readonly ST_WORK="$(mktemp -d)"
cleanup_selftest() { rm -rf "${ST_WORK}"; }
trap cleanup_selftest EXIT

# ---- self-test counters (distinct from the sourced PASS_COUNT/FAIL_COUNT) ----
ST_OK=0
ST_BAD=0
st_pass() { printf '  ok   %s\n' "$1"; ST_OK=$((ST_OK + 1)); }
st_fail() { printf '  BAD  %s\n' "$1"; ST_BAD=$((ST_BAD + 1)); }

# Engines available in this environment.
ENGINES=()
command -v jq      >/dev/null 2>&1 && ENGINES+=("jq")
command -v python3 >/dev/null 2>&1 && ENGINES+=("python3")
if [ "${#ENGINES[@]}" -eq 0 ]; then
  printf 'SETUP ERROR: neither jq nor python3 is available to run the assertions.\n' >&2
  exit 3
fi

# Run every suite for one engine against the plan JSON currently in
# PLAN_JSON_FILE. Emits the helpers' own "PASS "/"FAIL " lines on stdout.
run_all_suites() {
  local engine="$1" retention="$2" coh="$3" fmt="$4" comp="$5"
  if [ "${engine}" = "jq" ]; then
    PASS_COUNT=0
    FAIL_COUNT=0
    run_hardening_assertions "${retention}"
    run_policy_assertions
    run_correctness_assertions "${coh}"
    run_cur_export_assertions "${fmt}" "${comp}"
  else
    # python mirror runs everything in one program; drop its __COUNTS__ marker.
    _py_engine "${retention}" "${coh}" "${fmt}" "${comp}" | grep -v '^__COUNTS__'
  fi
}

# expect_case <label> <fixture-basename> <retention> <coh> <fmt> <comp>
#             <expected_fail_count> <fail_pattern-or-empty>
# For every available engine: copy the fixture to a temp file, run all suites,
# count "FAIL " lines, and assert the count matches AND (when >0) that every
# FAIL line matches <fail_pattern>. Also asserts a sane number of PASS lines so
# a case can't "pass" by running nothing.
expect_case() {
  local label="$1" fixture="$2" retention="$3" coh="$4" fmt="$5" comp="$6"
  local expected_fail="$7" fail_pattern="$8"
  local src="${SELFTEST_DIR}/${fixture}"

  printf '\n=== %s (%s) ===\n' "${label}" "${fixture}"
  if [ ! -f "${src}" ]; then
    st_fail "${label}: fixture not found: ${src}"
    return
  fi

  local engine out fails passes
  for engine in "${ENGINES[@]}"; do
    # Temp copy so the sourced cleanup/PLAN_JSON_FILE can never touch the original.
    PLAN_JSON_FILE="${ST_WORK}/${engine}_${fixture}"
    cp "${src}" "${PLAN_JSON_FILE}"

    out="$(run_all_suites "${engine}" "${retention}" "${coh}" "${fmt}" "${comp}" 2>&1)"
    fails="$(printf '%s\n' "${out}" | grep -c '^FAIL ')"
    passes="$(printf '%s\n' "${out}" | grep -c '^PASS ')"

    # 1) fail count matches expectation
    if [ "${fails}" -eq "${expected_fail}" ]; then
      st_pass "[${engine}] FAIL count == ${expected_fail}"
    else
      st_fail "[${engine}] FAIL count == ${expected_fail} (got ${fails})"
      printf '%s\n' "${out}" | grep '^FAIL ' | sed 's/^/        /'
    fi

    # 2) suites actually ran (guard against a vacuous pass)
    if [ "${passes}" -ge 15 ]; then
      st_pass "[${engine}] ran assertions (PASS lines=${passes})"
    else
      st_fail "[${engine}] too few PASS lines (${passes}); suites may not have run"
      printf '%s\n' "${out}" | sed 's/^/        /'
    fi

    # 3) when a failure is expected, it must be the RIGHT one
    if [ "${expected_fail}" -gt 0 ] && [ -n "${fail_pattern}" ]; then
      if printf '%s\n' "${out}" | grep '^FAIL ' | grep -q "${fail_pattern}"; then
        st_pass "[${engine}] expected failure matched: /${fail_pattern}/"
      else
        st_fail "[${engine}] expected failure /${fail_pattern}/ not found"
        printf '%s\n' "${out}" | grep '^FAIL ' | sed 's/^/        /'
      fi
    fi

    PLAN_JSON_FILE=""
  done
}

printf '=== plan_checks.sh assertion self-test (engines: %s) ===\n' "${ENGINES[*]}"

# Known-GOOD, COH enabled — every assertion must pass.
expect_case "GOOD plan (COH enabled)" ".synthetic_plan.json" \
  90 1 PARQUET PARQUET 0 ""

# Known-GOOD, COH disabled — every assertion must pass (coh count == 0).
expect_case "GOOD plan (COH disabled)" ".synthetic_nocoh.json" \
  90 0 PARQUET PARQUET 0 ""

# DELIBERATE violation — a wildcard "*" Allow action. Exactly the least-privilege
# assertion must FAIL; everything else must still pass.
expect_case "VIOLATING plan (wildcard Allow)" ".synthetic_wild.json" \
  90 1 PARQUET PARQUET 1 "least-privilege: no blanket wildcard"

# DELIBERATE violation — a prefix wildcard outside the rule-29 allowlist
# (ec2:Describe*). Exactly the least-privilege assertion must FAIL.
expect_case "VIOLATING plan (prefix wildcard not allowlisted)" ".synthetic_prefix.json" \
  90 1 PARQUET PARQUET 1 "least-privilege: no blanket wildcard"

printf '\n=== SUMMARY ===\n'
printf 'self-test checks passed: %d   failed: %d\n' "${ST_OK}" "${ST_BAD}"

if [ "${ST_BAD}" -gt 0 ]; then
  exit 1
fi
exit 0
