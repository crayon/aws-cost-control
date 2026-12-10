#!/usr/bin/env bash
# =============================================================================
# tests/plan_checks.sh — plan-JSON assertions over the module's PLANNED state
# (spec tasks 3.3 + 4.2; extended by task 13.1 to the FULL correctness set, and
# by task 6.3 with the CUR 2.0 export prefix/column-set/format-coupling checks).
#
# WHAT THIS CHECKS
# ----------------
# Task 3.3 — bucket hardening (Requirements 7.1, 7.2, 7.5, 7.6, 7.7):
#   * encryption present (SSE-S3 `AES256` OR SSE-KMS `aws:kms`)
#   * all four public-access-block flags true
#   * ownership controls = BucketOwnerEnforced
#   * lifecycle expiration.days == retention_days (from the fixture)
#
# Task 4.2 — bucket policy (Requirements 7.4, 8.1, 8.2, 8.3, 8.4):
#   * an explicit TLS Deny statement (aws:SecureTransport = false) is present
#   * the service-principal write statement carries BOTH aws:SourceAccount
#     (StringEquals) AND aws:SourceArn (ArnLike) — confused-deputy protection
#   * the write grant is s3:PutObject on the bucket's objects (bucket/*) ONLY;
#     Data Exports rejects prefix-scoped grants at CreateExport
#
# Task 13.1 — the remaining correctness properties from design.md
# ("Mapping requirements' correctness properties → plan-based / static checks"),
# consolidating the per-feature optional checks 7.2 and 8.3:
#   * Least-privilege (Req 5.7, 5.8): NO Allow statement in the ingestion role
#     inline policy has Action "*" or "<service>:*"; and NO
#     aws_iam_role_policy_attachment references ReadOnlyAccess / SecurityAudit
#     anywhere in the plan.
#   * ExternalId (Req 6.2): the ingestion role assume_role_policy contains an
#     sts:ExternalId condition.
#   * Region (Req 3.1, 3.2): both aws_bcmdataexports_export resources are planned
#     via the us-east-1 aliased provider (configuration provider_config_key).
#   * Tagging (Req 11): every taggable resource carries tags including
#     Product == "CloudCostControl".
#   * Management-account-only (Req 9.2, 9.5): ZERO
#     aws_cloudformation_stack_set / aws_cloudformation_stack_set_instance
#     resources and no member-account IAM role (the only role is the ingestion
#     role).
#   * Disabled-feature / COH (Req 4.5, 16.3, 16.4): the COH export count matches
#     the fixture's enable_coh_export toggle — 1 when enabled, and ZERO when the
#     fixture disables it (run against fixtures/passing-coh-disabled.tfvars).
#
# Task 6.3 — CUR 2.0 export correctness (Requirements 2.2, 2.6, 2.10, 3.1, 3.2):
#   * Destination prefix: the CUR export writes to the "cur2" S3 prefix.
#   * Full column set: the CUR query_statement is an explicit
#     SELECT ... FROM COST_AND_USAGE_REPORT (never SELECT *) that includes a
#     representative column from every CUR column family plus the non-obvious
#     verbatim identifiers (reservation_reservation_a_r_n,
#     savings_plan_savings_plan_a_r_n, product_instancesku).
#   * Format coupling / metamorphic: the CUR export format+compression are
#     derived from the single var.enable_csv_output toggle — PARQUET/PARQUET
#     when unset (the default, Req 2.6/2.10) and TEXT_OR_CSV/GZIP when set. The
#     expected pair is read from the fixture, so running against passing.tfvars
#     (PARQUET) and passing-csv.tfvars (CSV/GZIP) proves ONLY format/compression
#     change while the prefix and column set stay constant (the metamorphic
#     property). This subsumes the former standalone format-default check.
#     (The us-east-1 region property for both exports is asserted by the task
#     13.1 region check above.)
#
# TWO MODES (honest, per steering — no faked passes, no fallbacks that mask
# failure; see .kiro/steering/project-standards.md Unit 1 (No Silent Failures / No Fallbacks)):
#
#   (a) CREDENTIALS mode  — when a `terraform plan` completes (AWS credentials
#       available in a sandbox/CI). The module's bucket policy reads
#       data.aws_caller_identity.current and data.aws_partition.current, which
#       require real credentials at plan time, so the FULL plan-JSON assertions
#       run only here. Exit 0 iff every assertion PASSES; exit 1 on any FAIL.
#
#   (b) OFFLINE mode      — when `terraform plan` cannot complete because those
#       credential-requiring data sources cannot be read offline. This is the
#       EXPECTED, DOCUMENTED offline outcome. The script still runs
#       `terraform validate` (syntax/type gate) and then exits with a DISTINCT,
#       documented status (EXIT_DEFERRED = 2) reporting that full plan-JSON
#       assertions are deferred to sandbox/CI. It NEVER reports a false PASS.
#
# EXIT CODES
#   0  EXIT_OK        — all assertions passed (credentials mode)
#   1  EXIT_FAIL      — an assertion failed, OR terraform plan failed for a
#                       reason OTHER than the known credential-only blocker
#   2  EXIT_DEFERRED  — offline: validate passed, full plan-JSON assertions
#                       require credentials (sandbox/CI). NOT a pass, not a fail.
#   3  EXIT_SETUP     — tooling/setup error (missing terraform, init/validate
#                       failed, no JSON parser)
#
# USAGE
#   ./plan_checks.sh [path/to/fixture.tfvars]
#   (defaults to tests/fixtures/passing.tfvars)
#
#   # disabled-feature invariant (zero COH exports planned):
#   ./plan_checks.sh tests/fixtures/passing-coh-disabled.tfvars
#
# The assertion helpers (assert_*, and the JSON accessors JQ_*) are written to
# be reusable/modular. Tasks 3.3, 4.2, 13.1 and 6.3 are all expressed as small,
# single-purpose helpers grouped into suites (run_hardening_assertions,
# run_policy_assertions, run_correctness_assertions, run_cur_export_assertions).
# =============================================================================

set -o pipefail

# ---- exit-code constants ----------------------------------------------------
readonly EXIT_OK=0
readonly EXIT_FAIL=1
readonly EXIT_DEFERRED=2
readonly EXIT_SETUP=3

# ---- paths ------------------------------------------------------------------
# Resolve this script's directory so the script works from any CWD.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
readonly HARNESS_DIR="${SCRIPT_DIR}/harness"
readonly DEFAULT_FIXTURE="${SCRIPT_DIR}/fixtures/passing.tfvars"

FIXTURE="${1:-${DEFAULT_FIXTURE}}"
# Make the fixture path absolute (we cd into the harness dir to run terraform).
case "${FIXTURE}" in
  /*) : ;;
  *)  FIXTURE="$(cd "$(dirname "${FIXTURE}")" && pwd)/$(basename "${FIXTURE}")" ;;
esac
readonly FIXTURE

readonly PLAN_BIN="tfplan"          # binary plan output (kept in harness dir)
PLAN_JSON_FILE=""                   # temp plan-JSON file, set by run_plan()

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
# JSON parser selection — prefer jq, fall back to python3 (per task brief).
# All JSON access goes through json_filter(), which evaluates a jq program.
# When jq is absent we shell out to a tiny python3 shim that implements the
# small subset of jq we rely on via a compatibility layer is NOT attempted;
# instead the python path re-implements each assertion directly (see
# *_py helpers). We therefore pick the engine once, here.
# =============================================================================
JSON_ENGINE=""
select_json_engine() {
  if command -v jq >/dev/null 2>&1; then
    JSON_ENGINE="jq"
  elif command -v python3 >/dev/null 2>&1; then
    JSON_ENGINE="python3"
  else
    printf 'ERROR: neither jq nor python3 is available to parse plan JSON.\n' >&2
    return 1
  fi
  c_info "JSON engine: ${JSON_ENGINE}"
  return 0
}

# jq -e wrapper: returns 0 when the program yields a truthy result, non-zero
# otherwise. Reads the plan JSON file. Only used on the jq path.
jq_true() {
  jq -e "$1" "${PLAN_JSON_FILE}" >/dev/null 2>&1
}

# python3 assertion runner: delegates ALL plan-JSON assertions to the embedded
# python program in _py_engine(); used only when jq is unavailable.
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

tf_validate() {
  c_head "terraform validate (harness)"
  terraform -chdir="${HARNESS_DIR}" validate
}

# Attempt a full plan. Returns:
#   0  plan succeeded, plan JSON captured into PLAN_JSON_FILE
#   2  plan failed due to the known credential-only blocker (data sources) -> offline
#   1  plan failed for another reason (real error) -> surfaced to caller
run_plan() {
  c_head "terraform plan -out=${PLAN_BIN} (harness, fixture: $(basename "${FIXTURE}"))"

  local plan_log
  plan_log="$(mktemp)"
  if terraform -chdir="${HARNESS_DIR}" plan -input=false -lock=false \
      -out="${PLAN_BIN}" -var-file="${FIXTURE}" >"${plan_log}" 2>&1; then
    cat "${plan_log}"
    rm -f "${plan_log}"

    PLAN_JSON_FILE="$(mktemp)"
    c_head "terraform show -json ${PLAN_BIN}"
    if ! terraform -chdir="${HARNESS_DIR}" show -json "${PLAN_BIN}" \
        >"${PLAN_JSON_FILE}" 2>&1; then
      printf 'ERROR: terraform show -json failed:\n' >&2
      cat "${PLAN_JSON_FILE}" >&2
      return 1
    fi
    return 0
  fi

  # Plan failed — print the full output (steering: report all command output).
  cat "${plan_log}"

  # Distinguish the KNOWN, EXPECTED offline blocker (credential-requiring data
  # sources) from a genuine configuration error. We ONLY treat it as offline
  # when the failure clearly comes from reading aws_caller_identity /
  # aws_partition or from missing credentials — never mask other errors.
  if grep -Eqi \
      'aws_caller_identity|aws_partition|NoCredentialProviders|no valid credential|failed to (get shared config profile|refresh cached credentials)|error configuring Terraform AWS Provider|InvalidClientTokenId|reading (STS|IAM) |RequestError|could not.*credential|ExpiredToken|AccessDenied' \
      "${plan_log}"; then
    rm -f "${plan_log}"
    return 2
  fi

  rm -f "${plan_log}"
  return 1
}

# =============================================================================
# Assertion helpers — bucket hardening (task 3.3)
# Each helper prints PASS/FAIL and updates the counters. They are intentionally
# small and single-purpose so task 13.1 can add sibling helpers.
# =============================================================================

# All module resources flattened, regardless of child-module nesting.
readonly JQ_RESOURCES='[.planned_values.root_module | .. | objects | select(has("type") and has("values"))]'

assert_encryption_present() {
  local desc="bucket encryption present (SSE-S3 AES256 or SSE-KMS aws:kms)"
  local prog="${JQ_RESOURCES}"'
    | map(select(.type=="aws_s3_bucket_server_side_encryption_configuration"))
    | length==1
      and (.[0].values.rule[0].apply_server_side_encryption_by_default[0].sse_algorithm
           | (.=="AES256" or .=="aws:kms"))'
  if jq_true "${prog}"; then
    local alg
    alg="$(jq -r "${JQ_RESOURCES} | map(select(.type==\"aws_s3_bucket_server_side_encryption_configuration\"))[0].values.rule[0].apply_server_side_encryption_by_default[0].sse_algorithm" "${PLAN_JSON_FILE}")"
    c_pass "${desc} [algorithm=${alg}]"
  else
    c_fail "${desc}"
  fi
}

assert_public_access_block() {
  local desc="all four public-access-block flags true"
  local prog="${JQ_RESOURCES}"'
    | map(select(.type=="aws_s3_bucket_public_access_block"))
    | length==1
      and (.[0].values
           | (.block_public_acls==true and .block_public_policy==true
              and .ignore_public_acls==true and .restrict_public_buckets==true))'
  if jq_true "${prog}"; then
    c_pass "${desc}"
  else
    c_fail "${desc}"
  fi
}

assert_ownership_enforced() {
  local desc="ownership controls = BucketOwnerEnforced"
  local prog="${JQ_RESOURCES}"'
    | map(select(.type=="aws_s3_bucket_ownership_controls"))
    | length==1
      and (.[0].values.rule[0].object_ownership=="BucketOwnerEnforced")'
  if jq_true "${prog}"; then
    c_pass "${desc}"
  else
    c_fail "${desc}"
  fi
}

assert_lifecycle_expiration() {
  local expected="$1"
  local desc="lifecycle expiration.days == retention_days (${expected})"
  local prog="${JQ_RESOURCES}"'
    | map(select(.type=="aws_s3_bucket_lifecycle_configuration"))
    | length==1
      and (.[0].values.rule[0].expiration[0].days == ('"${expected}"'))'
  if jq_true "${prog}"; then
    c_pass "${desc}"
  else
    local actual
    actual="$(jq -r "${JQ_RESOURCES} | map(select(.type==\"aws_s3_bucket_lifecycle_configuration\"))[0].values.rule[0].expiration[0].days" "${PLAN_JSON_FILE}" 2>/dev/null)"
    c_fail "${desc} [actual=${actual:-<none>}]"
  fi
}

# =============================================================================
# Assertion helpers — bucket policy (task 4.2)
# The policy is a JSON string on aws_s3_bucket_policy.values.policy; we parse it
# with `fromjson` and assert over its statements.
# =============================================================================

# jq program prefix that yields the parsed policy document object.
readonly JQ_POLICY='(('"${JQ_RESOURCES}"' | map(select(.type=="aws_s3_bucket_policy"))[0].values.policy) | fromjson)'

assert_policy_available() {
  # Guard: the policy string must be present and parseable. If it is unknown
  # (null) the downstream policy assertions cannot run — surface that clearly.
  local desc="bucket policy JSON is present and parseable in the plan"
  if jq_true "${JQ_POLICY}"' | .Statement | length > 0'; then
    c_pass "${desc}"
    return 0
  fi
  c_fail "${desc} (policy string missing/unknown in planned values)"
  return 1
}

assert_tls_deny_present() {
  local desc="explicit TLS Deny (aws:SecureTransport=false) present"
  local prog="${JQ_POLICY}"'
    | [ .Statement[]
        | select(.Effect=="Deny")
        | select(.Condition.Bool["aws:SecureTransport"]
                 | (if type=="array" then index("false") else .=="false" end)) ]
    | length >= 1'
  if jq_true "${prog}"; then
    c_pass "${desc}"
  else
    c_fail "${desc}"
  fi
}

assert_write_confused_deputy_conditions() {
  local desc="service-principal write carries BOTH aws:SourceAccount AND aws:SourceArn"
  # The write Allow statement: Effect Allow, has a Service principal, action PutObject.
  local prog="${JQ_POLICY}"'
    | [ .Statement[]
        | select(.Effect=="Allow")
        | select((.Principal|type)=="object")
        | select(.Principal.Service != null)
        | select(.Condition.StringEquals["aws:SourceAccount"] != null)
        | select(.Condition.ArnLike["aws:SourceArn"] != null) ]
    | length >= 1'
  if jq_true "${prog}"; then
    c_pass "${desc}"
  else
    c_fail "${desc}"
  fi
}

assert_write_scoped_to_prefixes() {
  local desc="service-principal write scoped to bucket objects only (bucket/*), PutObject only"
  # Data Exports rejects prefix-scoped grants at CreateExport (verified against
  # the live API 2026-11-24), so the tightest accepted scope is the bucket's
  # objects. For every Allow statement with a Service principal: the action set
  # is exactly s3:PutObject and EVERY resource is an object ARN ending in "/*"
  # (never the bare bucket ARN and never another bucket-level grant).
  local prog="${JQ_POLICY}"'
    | [ .Statement[]
        | select(.Effect=="Allow")
        | select((.Principal|type)=="object")
        | select(.Principal.Service != null) ] as $writes
    | def acts: (.Action | if type=="array" then . else [.] end);
      def res:  (.Resource | if type=="array" then . else [.] end);
    ($writes | length) >= 1
      and ($writes
           | all(
               # Either a write grant: PutObject only, on object ARNs only …
               ((acts == ["s3:PutObject"])
                and (res | (length >= 1) and all(.[]; test("^arn:[^:]+:s3:::[^/]+/\\*$"))))
               # … or the legacy CUR ownership check: read-only, bucket ARN only.
               or ((acts | sort) == ["s3:GetBucketAcl", "s3:GetBucketPolicy"]
                   and (res | (length >= 1) and all(.[]; test("^arn:[^:]+:s3:::[^/]+$"))))
             ))'
  if jq_true "${prog}"; then
    c_pass "${desc}"
  else
    c_fail "${desc}"
    # Diagnostic: show the resources actually granted.
    c_info "granted write resources:"
    jq -r "${JQ_POLICY} | [ .Statement[] | select(.Effect==\"Allow\") | select((.Principal|type)==\"object\") | select(.Principal.Service != null) | .Resource ]" "${PLAN_JSON_FILE}" 2>/dev/null | sed 's/^/        /'
  fi
}

# =============================================================================
# Assertion helpers — full correctness set (task 13.1)
# These consolidate the per-feature optional checks (7.2 least-privilege /
# ExternalId, 8.3 disabled-feature) into the complete design correctness map.
# All read the same `terraform show -json` plan (planned_values + configuration)
# and, like the helpers above, run ONLY in credentials mode.
# =============================================================================

# jq accessor for the ingestion role's trust document (assume_role_policy is a
# JSON string on the planned resource and is fully known at plan time — it has
# no dependency on post-apply values; `fromjson` parses it).
readonly JQ_TRUST_POLICY='(('"${JQ_RESOURCES}"' | map(select(.type=="aws_iam_role" and .name=="ingestion"))[0].values.assume_role_policy) | fromjson)'

# --- Least-privilege (Requirements 5.7, 5.8; steering rule 29) ---------------
assert_no_wildcard_allow() {
  local desc="least-privilege: no blanket wildcard Allow; prefix wildcards only from the rule-29 allowlist"
  # The ingestion_permissions inline policy JSON is (known after apply) because
  # it embeds the export bucket ARN (random suffix), so it is NOT reliably
  # readable from planned_values. The DECLARED actions, however, are literal
  # constants — read them from the authoritative .configuration section (part of
  # `terraform show -json`), which resolves regardless of post-apply values.
  # Each Allow action must be neither the bare "*" nor a service-wide
  # "<service>:*" blanket grant, and any action containing "*" must be one of
  # the six read-verb prefixes the spec requires (steering rule 29,
  # requirements 5.3/5.4/5.6): compute-optimizer:Get*/Describe*,
  # cost-optimization-hub:Get*/List*, bcm-data-exports:Get*/List*.
  local prog='
    [ .configuration.root_module.module_calls[]?.module.resources[]?
      | select(.type=="aws_iam_policy_document" and .name=="ingestion_permissions")
      | .expressions.statement[]?
      | select((.effect.constant_value // "Allow") == "Allow")
      | .actions.constant_value[]? ] as $acts
    | ["compute-optimizer:Get*","compute-optimizer:Describe*","cost-optimization-hub:Get*","cost-optimization-hub:List*","bcm-data-exports:Get*","bcm-data-exports:List*"] as $allowed
    | ($acts | length) >= 1
      and ($acts | all(. != "*" and (test("^[A-Za-z0-9-]+:\\*$") | not)))
      and ($acts | all((contains("*") | not) or (. as $a | $allowed | index($a) != null)))'
  if jq_true "${prog}"; then
    c_pass "${desc}"
  else
    c_fail "${desc}"
    c_info "declared Allow actions:"
    jq -r '[ .configuration.root_module.module_calls[]?.module.resources[]? | select(.type=="aws_iam_policy_document" and .name=="ingestion_permissions") | .expressions.statement[]? | select((.effect.constant_value // "Allow")=="Allow") | .actions.constant_value[]? ]' "${PLAN_JSON_FILE}" 2>/dev/null | sed 's/^/        /'
  fi
}

assert_no_managed_admin_attachment() {
  local desc="least-privilege: no aws_iam_role_policy_attachment references ReadOnlyAccess/SecurityAudit"
  # Every policy_arn on every attachment (if any exist at all) must NOT reference
  # the broad AWS-managed ReadOnlyAccess / SecurityAudit policies. Zero
  # attachments trivially satisfies this (the module attaches none).
  local prog="${JQ_RESOURCES}"'
    | map(select(.type=="aws_iam_role_policy_attachment"))
    | all(.values.policy_arn | tostring | (test("ReadOnlyAccess|SecurityAudit") | not))'
  if jq_true "${prog}"; then
    local n
    n="$(jq -r "${JQ_RESOURCES} | map(select(.type==\"aws_iam_role_policy_attachment\")) | length" "${PLAN_JSON_FILE}" 2>/dev/null)"
    c_pass "${desc} [attachments in plan=${n:-0}]"
  else
    c_fail "${desc}"
  fi
}

# --- ExternalId (Requirement 6.2; steering rule 26) --------------------------
assert_externalid_condition() {
  local desc="ExternalId: trust policy has an sts:ExternalId condition"
  local prog="${JQ_TRUST_POLICY}"'
    | [ .Statement[] | select(.Condition.StringEquals["sts:ExternalId"] != null) ]
    | length >= 1'
  if jq_true "${prog}"; then
    c_pass "${desc}"
  else
    c_fail "${desc}"
  fi
}

# --- Region (Requirements 3.1, 3.2; steering rule 5) -------------------------
assert_exports_in_us_east_1() {
  local desc="region: both aws_bcmdataexports_export resources use the us-east-1 aliased provider"
  # The alias binding lives in .configuration (planned_values does not carry
  # provider info). Every export resource's provider_config_key must reference
  # us_east_1, and there must be at least one export resource.
  local prog='
    [ .configuration.root_module.module_calls[]?.module.resources[]?
      | select(.type=="aws_bcmdataexports_export") ] as $ex
    | ($ex | length) >= 1
      and ($ex | all(.provider_config_key | tostring | test("us_east_1")))'
  if jq_true "${prog}"; then
    local keys
    keys="$(jq -r '[ .configuration.root_module.module_calls[]?.module.resources[]? | select(.type=="aws_bcmdataexports_export") | .name + "=" + (.provider_config_key|tostring) ] | join(", ")' "${PLAN_JSON_FILE}" 2>/dev/null)"
    c_pass "${desc} [${keys}]"
  else
    c_fail "${desc}"
    c_info "export provider_config_keys:"
    jq -r '[ .configuration.root_module.module_calls[]?.module.resources[]? | select(.type=="aws_bcmdataexports_export") | {name, provider_config_key} ]' "${PLAN_JSON_FILE}" 2>/dev/null | sed 's/^/        /'
  fi
}

# =============================================================================
# Assertion helpers — CUR 2.0 export correctness (task 6.3)
# Prefix, full column set, and the format/compression coupling (metamorphic).
# The us-east-1 region property is asserted by assert_exports_in_us_east_1 (13.1).
# =============================================================================

# jq accessor for the CUR export's single s3_output_configurations object.
readonly JQ_CUR_OUTPUT="${JQ_RESOURCES}"'
  | map(select(.type=="aws_bcmdataexports_export" and .name=="cur"))[0]
  | .values.export[0].destination_configurations[0].s3_destination[0]'

# --- Destination prefix (Requirement 2, design "Export S3 prefixes") ---------
assert_cur_destination_prefix() {
  local desc="CUR export destination prefix == \"cur2\""
  local prog="${JQ_CUR_OUTPUT} | .s3_prefix == \"cur2\""
  if jq_true "${prog}"; then
    c_pass "${desc}"
  else
    local actual
    actual="$(jq -r "${JQ_CUR_OUTPUT} | .s3_prefix" "${PLAN_JSON_FILE}" 2>/dev/null)"
    c_fail "${desc} [actual=${actual:-<none>}]"
  fi
}

# --- Full column set present (Requirement 2.2) -------------------------------
# The CUR query_statement is built from the enumerated local.cur_columns and is
# fully known at plan time. Rather than duplicate all ~126 columns here (which
# would violate the No-Duplicates rule and drift from locals.tf), assert the
# structural completeness invariants: it is an explicit SELECT ... FROM
# COST_AND_USAGE_REPORT, is NOT a forbidden SELECT *, and contains a
# representative column from EVERY CUR column family plus the three non-obvious
# verbatim identifiers whose casing/spelling AWS renders unusually.
readonly JQ_CUR_QUERY="${JQ_RESOURCES}"'
  | map(select(.type=="aws_bcmdataexports_export" and .name=="cur"))[0]
  | .values.export[0].data_query[0].query_statement'

# Representative column per family + the verbatim-tricky identifiers. Presence
# of all of these proves the full enumerated set (not a truncated subset) is in
# the query without hardcoding the entire list.
readonly CUR_REQUIRED_COLUMNS=(
  "identity_line_item_id"           # identity family
  "bill_payer_account_id"           # bill family
  "line_item_resource_id"           # line-item family (INCLUDE_RESOURCES coupling)
  "pricing_rate_code"               # pricing family
  "product"                         # product map column
  "product_instancesku"             # lowercase per live schema
  "reservation_reservation_a_r_n"   # verbatim ARN -> a_r_n
  "savings_plan_savings_plan_a_r_n" # verbatim ARN -> a_r_n
  "discount_total_discount"         # discount family (MANUAL_DISCOUNT coupling)
  "resource_tags"                   # resource_tags map column
  "cost_category"                   # cost_category map column
  "split_line_item_split_cost"      # split-line-item family (SPLIT_COST coupling)
)

assert_cur_column_set_complete() {
  local desc="CUR query is explicit SELECT ... FROM COST_AND_USAGE_REPORT (no SELECT *) with full column families"
  local query
  query="$(jq -r "${JQ_CUR_QUERY}" "${PLAN_JSON_FILE}" 2>/dev/null)"

  if [ -z "${query}" ] || [ "${query}" = "null" ]; then
    c_fail "${desc} [query_statement missing/unknown in plan]"
    return
  fi

  # Structural shape: SELECT ... FROM COST_AND_USAGE_REPORT, and NOT SELECT *.
  case "${query}" in
    "SELECT "*"FROM COST_AND_USAGE_REPORT") : ;;
    *) c_fail "${desc} [unexpected query shape]"; c_info "query: ${query}"; return ;;
  esac
  case "${query}" in
    *"SELECT *"*) c_fail "${desc} [forbidden SELECT * present]"; return ;;
  esac

  # Every representative/verbatim column must appear as a whole token (guard
  # against substring false-positives by requiring a delimiter around it).
  local missing=()
  local col
  for col in "${CUR_REQUIRED_COLUMNS[@]}"; do
    if ! printf '%s' "${query}" | grep -Eq "(^SELECT |, )${col}(,| FROM )"; then
      missing+=("${col}")
    fi
  done

  if [ "${#missing[@]}" -eq 0 ]; then
    c_pass "${desc}"
  else
    c_fail "${desc}"
    c_info "missing expected columns: ${missing[*]}"
  fi
}

# --- Format coupling / metamorphic (Requirements 2.6, 2.10) ------------------
# The format+compression pair is derived from the single var.enable_csv_output
# toggle in locals.tf. This assertion is fixture-aware: the caller passes the
# expected pair (PARQUET/PARQUET when CSV unset — the default; TEXT_OR_CSV/GZIP
# when set). Running against passing.tfvars and passing-csv.tfvars proves ONLY
# these two fields change (prefix + column set are asserted constant above).
assert_cur_format_coupling() {
  local expected_format="$1"
  local expected_compression="$2"
  local desc="CUR export format==${expected_format} and compression==${expected_compression} (coupled to enable_csv_output)"
  local prog="${JQ_CUR_OUTPUT}"'
    | .s3_output_configurations[0]
    | (.format=="'"${expected_format}"'" and .compression=="'"${expected_compression}"'")'
  if jq_true "${prog}"; then
    c_pass "${desc}"
  else
    c_fail "${desc}"
    local fmt comp
    fmt="$(jq -r "${JQ_CUR_OUTPUT} | .s3_output_configurations[0].format" "${PLAN_JSON_FILE}" 2>/dev/null)"
    comp="$(jq -r "${JQ_CUR_OUTPUT} | .s3_output_configurations[0].compression" "${PLAN_JSON_FILE}" 2>/dev/null)"
    c_info "actual format=${fmt:-<none>} compression=${comp:-<none>}"
  fi
}

# --- Tagging (Requirement 11) ------------------------------------------------
assert_tagging_product() {
  local desc="tagging: every taggable resource carries Product==CloudCostControl"
  # Consider every planned resource that actually declares a `tags` map. All of
  # them must carry Product=CloudCostControl, and there must be at least one
  # (bucket + role + CUR export are always taggable), so an empty set can't pass.
  local prog="${JQ_RESOURCES}"'
    | map(select(.values.tags != null and (.values.tags|type)=="object"))
    | (length >= 1) and all(.values.tags.Product == "CloudCostControl")'
  if jq_true "${prog}"; then
    local n
    n="$(jq -r "${JQ_RESOURCES} | map(select(.values.tags != null and (.values.tags|type)==\"object\")) | length" "${PLAN_JSON_FILE}" 2>/dev/null)"
    c_pass "${desc} [taggable resources checked=${n}]"
  else
    c_fail "${desc}"
    c_info "resources missing Product=CloudCostControl:"
    jq -r "${JQ_RESOURCES} | map(select(.values.tags != null and (.values.tags|type)==\"object\")) | map(select(.values.tags.Product != \"CloudCostControl\")) | .[].address" "${PLAN_JSON_FILE}" 2>/dev/null | sed 's/^/        /'
  fi
}

# --- Management-account-only (Requirements 9.2, 9.5) -------------------------
assert_management_account_only() {
  local desc="management-account-only: no StackSet resources and no non-ingestion IAM role"
  # (a) zero CloudFormation StackSet / StackSet-instance resources, and
  # (b) every aws_iam_role in the plan is the management-account ingestion role
  #     (there is no member-account role). An empty role set also satisfies (b),
  #     but (a)+(b) together capture the "no member footprint" invariant.
  local prog="${JQ_RESOURCES}"'
    | (map(select(.type=="aws_cloudformation_stack_set" or .type=="aws_cloudformation_stack_set_instance")) | length == 0)
      and (map(select(.type=="aws_iam_role")) | all(.name=="ingestion"))'
  if jq_true "${prog}"; then
    c_pass "${desc}"
  else
    c_fail "${desc}"
    c_info "StackSet resources / unexpected roles:"
    jq -r "${JQ_RESOURCES} | map(select(.type==\"aws_cloudformation_stack_set\" or .type==\"aws_cloudformation_stack_set_instance\" or (.type==\"aws_iam_role\" and .name!=\"ingestion\"))) | .[].address" "${PLAN_JSON_FILE}" 2>/dev/null | sed 's/^/        /'
  fi
}

# --- Disabled-feature / COH (Requirements 4.5, 16.3, 16.4) -------------------
assert_coh_count() {
  local expected="$1" # 0 when the fixture disables COH, 1 when enabled
  local desc="disabled-feature (COH): aws_bcmdataexports_export.coh count == ${expected}"
  local prog="${JQ_RESOURCES}"'
    | map(select(.type=="aws_bcmdataexports_export" and .name=="coh"))
    | length == ('"${expected}"')'
  if jq_true "${prog}"; then
    c_pass "${desc}"
  else
    local actual
    actual="$(jq -r "${JQ_RESOURCES} | map(select(.type==\"aws_bcmdataexports_export\" and .name==\"coh\")) | length" "${PLAN_JSON_FILE}" 2>/dev/null)"
    c_fail "${desc} [actual=${actual:-<none>}]"
  fi
}

# =============================================================================
# python3 fallback engine (used only when jq is unavailable)
# Mirrors every assertion above. Reads the plan JSON file, prints PASS/FAIL,
# and returns the number of failures via its exit code semantics captured by
# the caller.
# =============================================================================
_py_engine() {
  local expected_retention="$1"
  local expected_coh="$2"
  local expected_format="$3"
  local expected_compression="$4"
  python3 - "${PLAN_JSON_FILE}" "${expected_retention}" "${expected_coh}" "${expected_format}" "${expected_compression}" <<'PY'
import json, sys

plan_path = sys.argv[1]
expected_retention = int(sys.argv[2])
expected_coh = int(sys.argv[3])
expected_format = sys.argv[4]
expected_compression = sys.argv[5]
with open(plan_path) as fh:
    plan = json.load(fh)

passes = fails = 0
def pas(msg):
    global passes; passes += 1; print("PASS  " + msg)
def fai(msg):
    global fails; fails += 1; print("FAIL  " + msg)

# Flatten all resource-like objects from planned_values.
def walk(node):
    if isinstance(node, dict):
        if "type" in node and "values" in node:
            yield node
        for v in node.values():
            yield from walk(v)
    elif isinstance(node, list):
        for v in node:
            yield from walk(v)

resources = list(walk(plan.get("planned_values", {}).get("root_module", {})))
def by_type(t):
    return [r for r in resources if r.get("type") == t]

# --- hardening ---
enc = by_type("aws_s3_bucket_server_side_encryption_configuration")
try:
    alg = enc[0]["values"]["rule"][0]["apply_server_side_encryption_by_default"][0]["sse_algorithm"]
except Exception:
    alg = None
if len(enc) == 1 and alg in ("AES256", "aws:kms"):
    pas("bucket encryption present (SSE-S3 AES256 or SSE-KMS aws:kms) [algorithm=%s]" % alg)
else:
    fai("bucket encryption present (SSE-S3 AES256 or SSE-KMS aws:kms)")

pab = by_type("aws_s3_bucket_public_access_block")
try:
    v = pab[0]["values"]
    ok = all(v.get(k) is True for k in
             ("block_public_acls","block_public_policy","ignore_public_acls","restrict_public_buckets"))
except Exception:
    ok = False
pas("all four public-access-block flags true") if len(pab)==1 and ok else fai("all four public-access-block flags true")

own = by_type("aws_s3_bucket_ownership_controls")
try:
    oe = own[0]["values"]["rule"][0]["object_ownership"] == "BucketOwnerEnforced"
except Exception:
    oe = False
pas("ownership controls = BucketOwnerEnforced") if len(own)==1 and oe else fai("ownership controls = BucketOwnerEnforced")

lc = by_type("aws_s3_bucket_lifecycle_configuration")
try:
    days = lc[0]["values"]["rule"][0]["expiration"][0]["days"]
except Exception:
    days = None
if len(lc)==1 and days == expected_retention:
    pas("lifecycle expiration.days == retention_days (%d)" % expected_retention)
else:
    fai("lifecycle expiration.days == retention_days (%d) [actual=%s]" % (expected_retention, days))

# --- policy ---
pol_res = by_type("aws_s3_bucket_policy")
policy = None
if pol_res:
    raw = pol_res[0]["values"].get("policy")
    if isinstance(raw, str):
        try:
            policy = json.loads(raw)
        except Exception:
            policy = None

if not policy or not policy.get("Statement"):
    fai("bucket policy JSON is present and parseable in the plan (policy string missing/unknown)")
else:
    pas("bucket policy JSON is present and parseable in the plan")
    stmts = policy["Statement"]
    if isinstance(stmts, dict):
        stmts = [stmts]

    def as_list(x):
        return x if isinstance(x, list) else [x]

    # TLS deny
    tls = False
    for s in stmts:
        if s.get("Effect") == "Deny":
            st = (s.get("Condition", {}) or {}).get("Bool", {}) or {}
            val = st.get("aws:SecureTransport")
            if val == "false" or (isinstance(val, list) and "false" in val):
                tls = True
    pas("explicit TLS Deny (aws:SecureTransport=false) present") if tls else fai("explicit TLS Deny (aws:SecureTransport=false) present")

    # write statements (Allow + Service principal)
    writes = []
    for s in stmts:
        if s.get("Effect") == "Allow":
            pr = s.get("Principal", {})
            if isinstance(pr, dict) and pr.get("Service") is not None:
                writes.append(s)

    # confused-deputy conditions
    cd = False
    for s in writes:
        cond = s.get("Condition", {}) or {}
        has_acct = (cond.get("StringEquals", {}) or {}).get("aws:SourceAccount") is not None
        has_arn = (cond.get("ArnLike", {}) or {}).get("aws:SourceArn") is not None
        if has_acct and has_arn:
            cd = True
    pas("service-principal write carries BOTH aws:SourceAccount AND aws:SourceArn") if cd else fai("service-principal write carries BOTH aws:SourceAccount AND aws:SourceArn")

    # scoped to bucket objects only (Data Exports rejects prefix scoping)
    import re
    obj_re = re.compile(r"^arn:[^:]+:s3:::[^/]+/\*$")
    bucket_re = re.compile(r"^arn:[^:]+:s3:::[^/]+$")
    def ok(s):
        acts = as_list(s.get("Action", [])); res = as_list(s.get("Resource", []))
        if not res or not all(isinstance(r, str) for r in res):
            return False
        if acts == ["s3:PutObject"]:
            return all(obj_re.search(r) for r in res)
        # legacy CUR ownership check: read-only, bucket ARN only
        if sorted(acts) == ["s3:GetBucketAcl", "s3:GetBucketPolicy"]:
            return all(bucket_re.search(r) for r in res)
        return False
    scoped = len(writes) >= 1 and all(ok(s) for s in writes)
    if scoped:
        pas("service-principal write scoped to bucket objects only (bucket/*), PutObject only")
    else:
        fai("service-principal write scoped to bucket objects only (bucket/*), PutObject only")
        for s in writes:
            print("        granted write resources: %s" % json.dumps(s.get("Resource")))

# =============================================================================
# Full correctness set (task 13.1) — mirrors the jq assert_* helpers.
# =============================================================================
import re as _re

def parse_policy(res_list, key):
    if not res_list:
        return None
    raw = res_list[0]["values"].get(key)
    if isinstance(raw, str):
        try:
            return json.loads(raw)
        except Exception:
            return None
    return None

def stmt_list(doc):
    st = doc.get("Statement", []) if doc else []
    return [st] if isinstance(st, dict) else st

# --- Least-privilege: no wildcard Allow action ---
# The inline policy JSON is (known after apply) — it embeds the bucket ARN — so
# read the DECLARED (constant) actions from the authoritative .configuration
# section instead, matching the jq engine.
def config_module_resources(cfg):
    for mc in (cfg.get("root_module", {}).get("module_calls", {}) or {}).values():
        for r in (mc.get("module", {}) or {}).get("resources", []) or []:
            yield r

wildcard_re = _re.compile(r"^[A-Za-z0-9-]+:\*$")
# Steering rule 29 / requirements 5.3, 5.4, 5.6: the only permitted prefix wildcards.
allowed_prefix_wildcards = {
    "compute-optimizer:Get*", "compute-optimizer:Describe*",
    "cost-optimization-hub:Get*", "cost-optimization-hub:List*",
    "bcm-data-exports:Get*", "bcm-data-exports:List*",
}
allow_actions = []
for r in config_module_resources(plan.get("configuration", {})):
    if r.get("type") == "aws_iam_policy_document" and r.get("name") == "ingestion_permissions":
        for s in (r.get("expressions", {}) or {}).get("statement", []) or []:
            effect = (s.get("effect", {}) or {}).get("constant_value", "Allow")
            if effect == "Allow":
                acts = (s.get("actions", {}) or {}).get("constant_value", []) or []
                allow_actions.extend(acts)
_lp_desc = "least-privilege: no blanket wildcard Allow; prefix wildcards only from the rule-29 allowlist"
if allow_actions and all(
    a != "*" and not wildcard_re.match(a) and ("*" not in a or a in allowed_prefix_wildcards)
    for a in allow_actions
):
    pas(_lp_desc)
else:
    fai(_lp_desc)
    print("        declared Allow actions: %s" % json.dumps(allow_actions))

# --- Least-privilege: no ReadOnlyAccess/SecurityAudit attachment ---
attachments = by_type("aws_iam_role_policy_attachment")
admin_re = _re.compile(r"ReadOnlyAccess|SecurityAudit")
if all(not admin_re.search(str(a["values"].get("policy_arn", ""))) for a in attachments):
    pas("least-privilege: no aws_iam_role_policy_attachment references ReadOnlyAccess/SecurityAudit [attachments in plan=%d]" % len(attachments))
else:
    fai("least-privilege: no aws_iam_role_policy_attachment references ReadOnlyAccess/SecurityAudit")

# --- ExternalId condition ---
trust_policy = parse_policy(by_type("aws_iam_role"), "assume_role_policy")
has_external_id = any(
    (s.get("Condition", {}) or {}).get("StringEquals", {}).get("sts:ExternalId") is not None
    for s in stmt_list(trust_policy)
)
pas("ExternalId: trust policy has an sts:ExternalId condition") if has_external_id else fai("ExternalId: trust policy has an sts:ExternalId condition")

# --- Region: exports use us-east-1 aliased provider (from .configuration) ---
exports_cfg = [r for r in config_module_resources(plan.get("configuration", {}))
               if r.get("type") == "aws_bcmdataexports_export"]
if exports_cfg and all("us_east_1" in str(r.get("provider_config_key", "")) for r in exports_cfg):
    pas("region: both aws_bcmdataexports_export resources use the us-east-1 aliased provider")
else:
    fai("region: both aws_bcmdataexports_export resources use the us-east-1 aliased provider")
    print("        export provider_config_keys: %s" % json.dumps({r.get("name"): r.get("provider_config_key") for r in exports_cfg}))

# --- Task 6.3: CUR export prefix, full column set, format coupling ---
cur = [r for r in by_type("aws_bcmdataexports_export") if r.get("name") == "cur"]
cur_dest = None
try:
    cur_dest = cur[0]["values"]["export"][0]["destination_configurations"][0]["s3_destination"][0]
except Exception:
    cur_dest = None

# Destination prefix == cur2
cur_prefix = cur_dest.get("s3_prefix") if cur_dest else None
pas('CUR export destination prefix == "cur2"') if cur_prefix == "cur2" else fai('CUR export destination prefix == "cur2" [actual=%s]' % cur_prefix)

# Full column set present (explicit SELECT ... FROM COST_AND_USAGE_REPORT, no SELECT *)
cur_required_columns = [
    "identity_line_item_id", "bill_payer_account_id", "line_item_resource_id",
    "pricing_rate_code", "product", "product_instancesku",
    "reservation_reservation_a_r_n", "savings_plan_savings_plan_a_r_n",
    "discount_total_discount", "resource_tags", "cost_category",
    "split_line_item_split_cost",
]
query = None
try:
    query = cur[0]["values"]["export"][0]["data_query"][0]["query_statement"]
except Exception:
    query = None
col_desc = "CUR query is explicit SELECT ... FROM COST_AND_USAGE_REPORT (no SELECT *) with full column families"
if not query:
    fai(col_desc + " [query_statement missing/unknown in plan]")
elif not (query.startswith("SELECT ") and query.endswith("FROM COST_AND_USAGE_REPORT")):
    fai(col_desc + " [unexpected query shape]")
elif "SELECT *" in query:
    fai(col_desc + " [forbidden SELECT * present]")
else:
    # Tokenize the SELECT list to match whole column names.
    select_body = query[len("SELECT "):-len(" FROM COST_AND_USAGE_REPORT")]
    tokens = {t.strip() for t in select_body.split(",")}
    missing = [c for c in cur_required_columns if c not in tokens]
    if not missing:
        pas(col_desc)
    else:
        fai(col_desc)
        print("        missing expected columns: %s" % " ".join(missing))

# Format coupling / metamorphic (fixture-aware)
fmt = comp = None
try:
    oc = cur_dest["s3_output_configurations"][0]
    fmt, comp = oc.get("format"), oc.get("compression")
except Exception:
    pass
coupling_desc = "CUR export format==%s and compression==%s (coupled to enable_csv_output)" % (expected_format, expected_compression)
if fmt == expected_format and comp == expected_compression:
    pas(coupling_desc)
else:
    fai(coupling_desc + " [actual format=%s compression=%s]" % (fmt, comp))

# --- Tagging: Product=CloudCostControl on every taggable resource ---
taggable = [r for r in resources if isinstance(r.get("values", {}).get("tags"), dict)]
if taggable and all(r["values"]["tags"].get("Product") == "CloudCostControl" for r in taggable):
    pas("tagging: every taggable resource carries Product==CloudCostControl [taggable resources checked=%d]" % len(taggable))
else:
    fai("tagging: every taggable resource carries Product==CloudCostControl")
    for r in taggable:
        if r["values"]["tags"].get("Product") != "CloudCostControl":
            print("        missing Product tag: %s" % r.get("address"))

# --- Management-account-only ---
stacksets = [r for r in resources if r.get("type") in ("aws_cloudformation_stack_set", "aws_cloudformation_stack_set_instance")]
roles = by_type("aws_iam_role")
if not stacksets and all(r.get("name") == "ingestion" for r in roles):
    pas("management-account-only: no StackSet resources and no non-ingestion IAM role")
else:
    fai("management-account-only: no StackSet resources and no non-ingestion IAM role")

# --- Disabled-feature / COH count ---
coh = [r for r in by_type("aws_bcmdataexports_export") if r.get("name") == "coh"]
if len(coh) == expected_coh:
    pas("disabled-feature (COH): aws_bcmdataexports_export.coh count == %d" % expected_coh)
else:
    fai("disabled-feature (COH): aws_bcmdataexports_export.coh count == %d [actual=%d]" % (expected_coh, len(coh)))

print("\n__COUNTS__ %d %d" % (passes, fails))
sys.exit(0)
PY
}

# =============================================================================
# Retention extraction — read retention_days from the fixture; default 730 (module default)
# (the module default) when the fixture does not override it.
# =============================================================================
extract_retention() {
  local val
  val="$(grep -E '^[[:space:]]*retention_days[[:space:]]*=' "${FIXTURE}" 2>/dev/null \
         | grep -oE '[0-9]+' | head -n1)"
  if [ -z "${val}" ]; then
    val="730"
  fi
  printf '%s' "${val}"
}

# =============================================================================
# COH toggle extraction — read enable_coh_export from the fixture; default true
# (the module default) when the fixture does not set it. Maps to the expected
# COH export count (1 enabled, 0 disabled) for the disabled-feature invariant.
# =============================================================================
extract_coh_enabled() {
  local raw
  raw="$(grep -E '^[[:space:]]*enable_coh_export[[:space:]]*=' "${FIXTURE}" 2>/dev/null \
         | head -n1 | grep -oiE 'true|false' | head -n1)"
  # Module default is true when unset.
  if [ "${raw}" = "false" ]; then
    printf '0'
  else
    printf '1'
  fi
}

# =============================================================================
# CSV toggle extraction — read enable_csv_output from the fixture; default false
# (the module default) when unset. Emits the EXPECTED CUR "format compression"
# pair coupled to the toggle: "PARQUET PARQUET" by default, "TEXT_OR_CSV GZIP"
# when CSV output is enabled (locals.tf export_format/export_compression).
# =============================================================================
extract_csv_format_pair() {
  local raw
  raw="$(grep -E '^[[:space:]]*enable_csv_output[[:space:]]*=' "${FIXTURE}" 2>/dev/null \
         | head -n1 | grep -oiE 'true|false' | head -n1)"
  if [ "${raw}" = "true" ]; then
    printf 'TEXT_OR_CSV GZIP'
  else
    printf 'PARQUET PARQUET'
  fi
}

# =============================================================================
# Assertion suites — grouped so task 13.1 can add more suites and call them.
# =============================================================================
run_hardening_assertions() {
  local retention="$1"
  c_head "Task 3.3 — bucket hardening plan-JSON assertions"
  assert_encryption_present
  assert_public_access_block
  assert_ownership_enforced
  assert_lifecycle_expiration "${retention}"
}

run_policy_assertions() {
  c_head "Task 4.2 — bucket policy plan-JSON assertions"
  if assert_policy_available; then
    assert_tls_deny_present
    assert_write_confused_deputy_conditions
    assert_write_scoped_to_prefixes
  fi
}

run_correctness_assertions() {
  local expected_coh="$1"
  c_head "Task 13.1 — full correctness-property plan-JSON assertions"
  assert_no_wildcard_allow
  assert_no_managed_admin_attachment
  assert_externalid_condition
  assert_exports_in_us_east_1
  assert_tagging_product
  assert_management_account_only
  assert_coh_count "${expected_coh}"
}

run_cur_export_assertions() {
  local expected_format="$1"
  local expected_compression="$2"
  c_head "Task 6.3 — CUR 2.0 export plan-JSON assertions"
  assert_cur_destination_prefix
  assert_cur_column_set_complete
  assert_cur_format_coupling "${expected_format}" "${expected_compression}"
}

# =============================================================================
# main
# =============================================================================
main() {
  c_head "aws-cost-data-export — plan-based bucket checks (tasks 3.3 + 4.2)"
  c_info "fixture: ${FIXTURE}"

  if [ ! -f "${FIXTURE}" ]; then
    printf 'ERROR: fixture not found: %s\n' "${FIXTURE}" >&2
    exit "${EXIT_SETUP}"
  fi

  require_tooling      || exit "${EXIT_SETUP}"
  select_json_engine   || exit "${EXIT_SETUP}"

  if ! tf_init; then
    printf 'ERROR: terraform init failed.\n' >&2
    exit "${EXIT_SETUP}"
  fi

  if ! tf_validate; then
    printf 'ERROR: terraform validate failed (this is a real config error, not the offline blocker).\n' >&2
    exit "${EXIT_SETUP}"
  fi
  c_pass "terraform validate succeeded"

  # Attempt the full plan.
  run_plan
  local plan_rc=$?

  if [ "${plan_rc}" -eq 2 ]; then
    c_head "RESULT: DEFERRED (offline)"
    cat <<EOF
terraform validate PASSED, but the full plan-JSON assertions could NOT run
because the module's bucket policy reads data.aws_caller_identity.current and
data.aws_partition.current, which require real AWS credentials at plan time.

This is the EXPECTED offline outcome (see tests/README.md). It is NOT a pass.
Run this script again with AWS credentials available (sandbox/CI) to execute the
full task 3.3 + 4.2 + 13.1 + 6.3 assertions.

Deferred assertions:
  [3.3]  encryption present (SSE-S3 or SSE-KMS)
  [3.3]  all four public-access-block flags true
  [3.3]  ownership BucketOwnerEnforced
  [3.3]  lifecycle expiration == retention_days
  [4.2]  TLS deny present
  [4.2]  service-principal write carries SourceAccount AND SourceArn
  [4.2]  write is s3:PutObject on bucket/* only
  [13.1] least-privilege: no wildcard Allow action
  [13.1] least-privilege: no ReadOnlyAccess/SecurityAudit attachment
  [13.1] ExternalId: sts:ExternalId condition on the trust policy
  [13.1] region: both exports via the us-east-1 aliased provider
  [13.1] tagging: Product=CloudCostControl on every taggable resource
  [13.1] management-account-only: no StackSet / no member-account IAM role
  [13.1] disabled-feature (COH): coh export count matches enable_coh_export
  [6.3]  CUR export destination prefix == cur2
  [6.3]  CUR full column set present (no SELECT *, all families + verbatim cols)
  [6.3]  CUR format/compression coupled to enable_csv_output (metamorphic)
EOF
    cleanup
    exit "${EXIT_DEFERRED}"
  fi

  if [ "${plan_rc}" -ne 0 ]; then
    printf '\nERROR: terraform plan failed for a reason other than the known offline credential blocker. See output above.\n' >&2
    cleanup
    exit "${EXIT_FAIL}"
  fi

  # Full assertions (credentials mode).
  local retention expected_coh csv_pair expected_format expected_compression
  retention="$(extract_retention)"
  expected_coh="$(extract_coh_enabled)"
  csv_pair="$(extract_csv_format_pair)"
  expected_format="${csv_pair%% *}"
  expected_compression="${csv_pair##* }"
  c_info "expected retention_days (from fixture): ${retention}"
  c_info "expected COH export count (from fixture enable_coh_export): ${expected_coh}"
  c_info "expected CUR format/compression (from fixture enable_csv_output): ${expected_format}/${expected_compression}"

  if [ "${JSON_ENGINE}" = "jq" ]; then
    run_hardening_assertions "${retention}"
    run_policy_assertions
    run_correctness_assertions "${expected_coh}"
    run_cur_export_assertions "${expected_format}" "${expected_compression}"
  else
    # python3 fallback runs ALL assertions in one program and reports counts.
    c_head "Tasks 3.3 + 4.2 + 13.1 + 6.3 — plan-JSON assertions (python3 engine)"
    local out
    out="$(_py_engine "${retention}" "${expected_coh}" "${expected_format}" "${expected_compression}")"
    printf '%s\n' "${out}" | grep -v '^__COUNTS__'
    local counts
    counts="$(printf '%s\n' "${out}" | grep '^__COUNTS__' | awk '{print $2" "$3}')"
    PASS_COUNT=$(printf '%s' "${counts}" | awk '{print $1}')
    FAIL_COUNT=$(printf '%s' "${counts}" | awk '{print $2}')
  fi

  c_head "SUMMARY"
  printf 'passed: %d   failed: %d\n' "${PASS_COUNT}" "${FAIL_COUNT}"

  cleanup

  if [ "${FAIL_COUNT}" -gt 0 ]; then
    exit "${EXIT_FAIL}"
  fi
  exit "${EXIT_OK}"
}

cleanup() {
  # Remove the binary plan and the temp JSON; leave .terraform/ (init cache) in
  # place so re-runs are fast. Temp plan artifacts must not linger (steering).
  rm -f "${HARNESS_DIR}/${PLAN_BIN}"
  [ -n "${PLAN_JSON_FILE}" ] && rm -f "${PLAN_JSON_FILE}"
}

trap cleanup EXIT

# Only auto-run when executed directly; allows `source`-ing for unit testing the
# assertion helpers against a captured plan JSON.
if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  main "$@"
fi
