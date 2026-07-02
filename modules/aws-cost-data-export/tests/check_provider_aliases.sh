#!/usr/bin/env bash
# =============================================================================
# tests/check_provider_aliases.sh — pre-apply provider-alias/region gate
# (spec task 15.3; Requirements 3.3, 15.6, 16.2).
#
# WHAT THIS CHECKS (deterministic, OFFLINE, no AWS calls)
# ------------------------------------------------------
# The module under test declares `configuration_aliases = [aws, aws.us_east_1]`
# (versions.tf) and MUST be called with BOTH a default `aws` provider and a
# us-east-1 aliased provider. CUR 2.0 / COH exports can ONLY be created in
# us-east-1, so the `aws.us_east_1` slot MUST resolve to a provider whose region
# is literally `us-east-1`. This gate asserts, for every caller configuration,
# BEFORE any `terraform apply`, that:
#
#   1. a DEFAULT `provider "aws"` block (no alias) is declared; and
#   2. an ALIASED `provider "aws"` block with `region = "us-east-1"` is declared;
#      and
#   3. the module call's `providers = { … }` map wires
#         aws           = <default provider>
#         aws.us_east_1 = <some aws.ALIAS>
#      and that the ALIAS it points to is exactly the aliased provider whose
#      region is `us-east-1`.
#
# If the `aws.us_east_1` slot is MISSING, or points at an alias whose region is
# NOT `us-east-1`, the check FAILS LOUDLY with a non-zero exit — there is NO
# silent fallback to a default region (steering: project-standards Unit 1 "No
# Fallbacks / No Silent Failures"; terraform-standards rule 5).
#
# It parses the `.tf` files directly (awk); it makes NO AWS API calls and needs
# NO credentials, so it is safe to run as a pre-apply CI gate.
#
# CONFIGURATIONS CHECKED (default set):
#   * modules/aws-cost-data-export/examples/basic
#   * modules/aws-cost-data-export/tests/harness
# Override by passing one or more directories as arguments.
#
# EXIT CODES
#   0  EXIT_OK     — every configuration passed all three assertions
#   1  EXIT_FAIL   — a configuration is missing the alias/mapping, or the
#                    us-east-1 slot resolves to a non-us-east-1 region
#   3  EXIT_SETUP  — tooling/setup error (missing awk, no .tf files, bad dir)
#
# USAGE
#   ./check_provider_aliases.sh
#   ./check_provider_aliases.sh path/to/root-module [more/dirs …]
# =============================================================================

set -o pipefail

# ---- exit-code constants ----------------------------------------------------
readonly EXIT_OK=0
readonly EXIT_FAIL=1
readonly EXIT_SETUP=3

# ---- required region for the aliased export provider ------------------------
readonly REQUIRED_US_EAST_1="us-east-1"

# ---- paths ------------------------------------------------------------------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
# The module root is two levels up from tests/.
MODULE_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
readonly MODULE_DIR

# Default configurations to check (a real example caller + the test harness).
DEFAULT_DIRS=(
  "${MODULE_DIR}/examples/basic"
  "${MODULE_DIR}/tests/harness"
)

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
# Tooling
# =============================================================================
require_tooling() {
  if ! command -v awk >/dev/null 2>&1; then
    printf 'ERROR: awk is not installed / not on PATH.\n' >&2
    return 1
  fi
  return 0
}

# =============================================================================
# Parser — emit structured records for all *.tf files in a directory.
#
# Records (tab-separated), one per line:
#   PROVIDER_DEFAULT <region>            — a `provider "aws"` block with NO alias
#   PROVIDER_ALIAS   <alias>   <region>  — a `provider "aws"` block WITH an alias
#   MAP_DEFAULT      <rhs>               — providers-map entry `aws = <rhs>`
#   MAP_US_EAST_1    <rhs>               — providers-map entry `aws.us_east_1 = <rhs>`
#
# Brace depth is counted per block so nested/inline braces are handled; provider
# and module blocks here are flat, but the counter keeps the parse robust.
# =============================================================================
parse_tf() {
  local dir="$1"
  awk '
    # count occurrences of a (string) regex pattern in str. NOTE: the pattern is
    # passed as a STRING ("[{]"), never as a /regex/ literal — a /regex/ literal
    # used as a function argument is evaluated as ($0 ~ /regex/) (0/1), which
    # would silently break the brace count (project-standards Unit 1).
    function count(str, pat,   c, tmp) { tmp = str; c = gsub(pat, "&", tmp); return c }
    BEGIN { mode=""; blockdepth=0; inpmap=0 }
    {
      if (mode == "") {
        if ($0 ~ /^[[:space:]]*provider[[:space:]]+"aws"[[:space:]]*\{/) {
          mode="provider"; palias=""; pregion="";
          blockdepth = count($0, "[{]") - count($0, "[}]");
          next
        }
        if ($0 ~ /^[[:space:]]*module[[:space:]]+"[^"]+"[[:space:]]*\{/) {
          mode="module"; inpmap=0;
          blockdepth = count($0, "[{]") - count($0, "[}]");
          next
        }
        next
      }
      if (mode == "provider") {
        if ($0 ~ /[[:space:]]*alias[[:space:]]*=/) {
          v=$0; sub(/.*alias[[:space:]]*=[[:space:]]*/, "", v); gsub(/["[:space:]]/, "", v); palias=v
        }
        if ($0 ~ /[[:space:]]*region[[:space:]]*=/) {
          v=$0; sub(/.*region[[:space:]]*=[[:space:]]*/, "", v); gsub(/["[:space:]]/, "", v); pregion=v
        }
        blockdepth += count($0, "[{]") - count($0, "[}]");
        if (blockdepth <= 0) {
          if (palias == "") printf "PROVIDER_DEFAULT\t%s\n", pregion;
          else              printf "PROVIDER_ALIAS\t%s\t%s\n", palias, pregion;
          mode="";
        }
        next
      }
      if (mode == "module") {
        if ($0 ~ /providers[[:space:]]*=[[:space:]]*\{/) {
          inpmap=1;
        } else if (inpmap == 1) {
          if ($0 ~ /aws\.us_east_1[[:space:]]*=/) {
            v=$0; sub(/.*=[[:space:]]*/, "", v); gsub(/[[:space:]]/, "", v); printf "MAP_US_EAST_1\t%s\n", v
          } else if ($0 ~ /^[[:space:]]*aws[[:space:]]*=/) {
            v=$0; sub(/.*=[[:space:]]*/, "", v); gsub(/[[:space:]]/, "", v); printf "MAP_DEFAULT\t%s\n", v
          }
          if ($0 ~ /\}/) inpmap=0;
        }
        blockdepth += count($0, "[{]") - count($0, "[}]");
        if (blockdepth <= 0) mode="";
        next
      }
    }
  ' "${dir}"/*.tf
}

# =============================================================================
# Check one configuration directory.
# =============================================================================
check_dir() {
  local dir="$1"
  local label
  label="$(basename "$(dirname "${dir}")")/$(basename "${dir}")"

  c_head "config: ${label}"
  c_info "dir: ${dir}"

  if [ ! -d "${dir}" ]; then
    c_fail "${label} — directory not found"
    return
  fi
  # Ensure there is at least one .tf file (nullglob-free, bash 3.2 safe check).
  local has_tf=0 f
  for f in "${dir}"/*.tf; do
    [ -f "${f}" ] && has_tf=1 && break
  done
  if [ "${has_tf}" -eq 0 ]; then
    c_fail "${label} — no .tf files found"
    return
  fi

  local records
  records="$(parse_tf "${dir}")"

  # --- collect parsed facts --------------------------------------------------
  local default_provider_found=0
  local map_default_rhs="" map_us_east_1_rhs=""
  # alias -> region table, kept as newline-separated "alias<TAB>region" lines.
  local alias_regions=""

  local rec type a b
  while IFS=$'\t' read -r type a b; do
    case "${type}" in
      PROVIDER_DEFAULT) default_provider_found=1 ;;
      PROVIDER_ALIAS)   alias_regions="${alias_regions}${a}"$'\t'"${b}"$'\n' ;;
      MAP_DEFAULT)      map_default_rhs="${a}" ;;
      MAP_US_EAST_1)    map_us_east_1_rhs="${a}" ;;
    esac
  done <<EOF
${records}
EOF

  # --- assertion 1: default provider present --------------------------------
  if [ "${default_provider_found}" -eq 1 ]; then
    c_pass "${label} — default \`provider \"aws\"\` (no alias) is declared"
  else
    c_fail "${label} — no default \`provider \"aws\"\` block declared"
  fi

  # --- assertion 2: an aliased provider pinned to us-east-1 exists -----------
  local us_east_1_alias_name=""
  local al reg
  while IFS=$'\t' read -r al reg; do
    [ -z "${al}" ] && continue
    if [ "${reg}" = "${REQUIRED_US_EAST_1}" ]; then
      us_east_1_alias_name="${al}"
    fi
  done <<EOF
$(printf '%s' "${alias_regions}")
EOF

  if [ -n "${us_east_1_alias_name}" ]; then
    c_pass "${label} — aliased \`provider \"aws\"\` with region=${REQUIRED_US_EAST_1} is declared (alias=${us_east_1_alias_name})"
  else
    c_fail "${label} — NO aliased \`provider \"aws\"\` pinned to region=${REQUIRED_US_EAST_1} (no silent fallback allowed)"
    c_info "aliased providers found (alias -> region):"
    printf '%s' "${alias_regions}" | sed 's/^/        /'
  fi

  # --- assertion 3: providers map wires aws + aws.us_east_1 correctly --------
  # Default slot must map `aws = aws`.
  if [ "${map_default_rhs}" = "aws" ]; then
    c_pass "${label} — module call maps default \`aws = aws\`"
  else
    c_fail "${label} — module call default slot is \`aws = ${map_default_rhs:-<missing>}\` (expected \`aws = aws\`)"
  fi

  # us-east-1 slot must be present …
  if [ -z "${map_us_east_1_rhs}" ]; then
    c_fail "${label} — module call is MISSING the \`aws.us_east_1 = …\` provider mapping"
    return
  fi

  # … and must reference an aliased provider (form: aws.<ALIAS>) …
  case "${map_us_east_1_rhs}" in
    aws.*) : ;;
    *)
      c_fail "${label} — \`aws.us_east_1\` maps to \`${map_us_east_1_rhs}\`, which is not an aliased \`aws.<alias>\` provider"
      return
      ;;
  esac
  local mapped_alias="${map_us_east_1_rhs#aws.}"

  # … whose region resolves to us-east-1 (the crux: no silent fallback).
  local mapped_region=""
  local found_mapped=0
  while IFS=$'\t' read -r al reg; do
    [ -z "${al}" ] && continue
    if [ "${al}" = "${mapped_alias}" ]; then
      mapped_region="${reg}"
      found_mapped=1
    fi
  done <<EOF
$(printf '%s' "${alias_regions}")
EOF

  if [ "${found_mapped}" -eq 0 ]; then
    c_fail "${label} — \`aws.us_east_1 = ${map_us_east_1_rhs}\` but no \`provider \"aws\" { alias = \"${mapped_alias}\" }\` block is declared"
  elif [ "${mapped_region}" = "${REQUIRED_US_EAST_1}" ]; then
    c_pass "${label} — \`aws.us_east_1\` resolves to alias \`${mapped_alias}\` pinned to region=${REQUIRED_US_EAST_1}"
  else
    c_fail "${label} — \`aws.us_east_1\` resolves to alias \`${mapped_alias}\` whose region=${mapped_region:-<unset>} (MUST be ${REQUIRED_US_EAST_1}; no silent fallback)"
  fi
}

# =============================================================================
# main
# =============================================================================
main() {
  c_head "aws-cost-data-export — pre-apply provider-alias/region gate (task 15.3)"

  require_tooling || exit "${EXIT_SETUP}"

  local dirs=()
  if [ "$#" -gt 0 ]; then
    dirs=("$@")
  else
    dirs=("${DEFAULT_DIRS[@]}")
  fi

  local d
  for d in "${dirs[@]}"; do
    check_dir "${d}"
  done

  c_head "SUMMARY"
  printf 'assertions passed: %d   assertions failed: %d\n' "${PASS_COUNT}" "${FAIL_COUNT}"

  if [ "${FAIL_COUNT}" -gt 0 ]; then
    printf '\nRESULT: FAIL — provider alias/region contract not satisfied for at least one caller.\n'
    exit "${EXIT_FAIL}"
  fi

  printf '\nRESULT: PASS — every caller passes both aliases and aws.us_east_1 maps to us-east-1.\n'
  exit "${EXIT_OK}"
}

main "$@"
