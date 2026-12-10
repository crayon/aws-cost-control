# Module tests

This directory holds the test assets for the `aws-cost-data-export` module. There
are four complementary suites:

1. **Negative-path validation fixtures** (task 2.3) — `*.tfvars` files that are
   **expected to FAIL** `terraform` variable validation, one guard each. They
   prove the module fails loudly rather than silently accepting an invalid
   configuration.
2. **Negative-path validation harness** (`validate_negative.sh`, task 13.2) —
   drives every negative fixture through `terraform plan` and asserts each one
   fails with its **own targeted** `error_message`. Runs **fully offline** (no
   AWS credentials) because variable validation fires before any AWS API call.
3. **Plan-based correctness checks** (`plan_checks.sh`, tasks 3.3 + 4.2 +
   **13.1** + **6.3**) — assertions over the module's **planned state** (bucket
   hardening, bucket policy, the full correctness-property set, and the CUR 2.0
   export prefix/column-set/format coupling), parsed from
   `terraform show -json`. Runs the full assertions only **with credentials**
   (sandbox/CI); offline it reports `DEFERRED` (exit `2`) and never a false pass.
4. **Assertion self-test** (`plan_checks_selftest.sh`) — sources the
   `plan_checks.sh` helpers and runs every suite against the committed synthetic
   `terraform show -json` fixtures (`.synthetic_*.json`). Runs **fully offline**
   (no AWS credentials, no terraform) in both the `jq` and `python3` engines, so
   the assertion logic itself is exercised on every PR rather than deferred to a
   credentialed run.

All of these are permanent test assets, not temporary scratch files.

## Offline vs credentials — at a glance

| Script | Needs AWS credentials? | Offline behavior |
| ------ | ---------------------- | ---------------- |
| `validate_negative.sh` (task 13.2) | **No** — validation fires before any AWS call | **Must PASS offline** (exit `0` when all negative fixtures fail as expected) |
| `plan_checks.sh` (tasks 3.3 + 4.2 + 13.1 + 6.3) | **Yes** — the bucket policy reads `aws_caller_identity`/`aws_partition` at plan time | Reports `DEFERRED` (exit `2`); full assertions run only in sandbox/CI |
| `plan_checks_selftest.sh` | **No** — runs the helpers against synthetic plan JSON | **Must PASS offline** (exit `0`; both `jq` and `python3` engines) |

## Negative-path validation fixtures

Each fixture is a `*.tfvars` file that is **expected to FAIL** `terraform`
variable validation for one specific guard (steering: project-standards Unit 1 (No Silent Failures / No Fallbacks), terraform-standards rules 7, 11, 12). They prove the module's validation
guards (variables.tf, task 2.2) fail loudly rather than silently accepting an
invalid configuration.

## Layout

```
tests/
├── README.md              ← this file
├── plan_checks.sh         ← plan-JSON assertions over the planned state
│                            (tasks 3.3 + 4.2 + 13.1 + 6.3); needs credentials
├── plan_checks_selftest.sh ← sources plan_checks.sh and runs every suite against
│                            the .synthetic_*.json fixtures; OFFLINE (no creds)
├── validate_negative.sh   ← runs every negative fixture through plan and asserts
│                            each fails with its targeted error (task 13.2); OFFLINE
├── .synthetic_plan.json   ← self-test fixture: a known-good plan JSON
│                            (COH enabled) — every assertion must PASS
├── .synthetic_nocoh.json  ← self-test fixture: known-good plan JSON with
│                            COH disabled (asserts coh export count == 0)
├── .synthetic_wild.json   ← self-test fixture: a DELIBERATELY-violating
│                            plan (wildcard Allow action) to prove the least-
│                            privilege assertion catches it (no trivial pass)
├── .synthetic_prefix.json ← self-test fixture: a DELIBERATELY-violating
│                            plan (prefix wildcard ec2:Describe* outside the
│                            steering rule 29 allowlist)
├── harness/               ← tiny reusable root module that wires both providers
│   ├── providers.tf       ← provider "aws" + provider "aws" { alias = us_east_1 }
│   ├── variables.tf       ← pass-through variables (NO validation of their own)
│   └── main.tf            ← sources ../../ with providers = { aws, aws.us_east_1 }
└── fixtures/              ← *.tfvars inputs
    ├── passing.tfvars                 ← POSITIVE baseline for plan_checks.sh (COH on)
    ├── passing-coh-disabled.tfvars    ← POSITIVE baseline with enable_coh_export=false
    │                                    (disabled-feature invariant: zero COH exports)
    ├── passing-csv.tfvars              ← POSITIVE baseline with enable_csv_output=true
    │                                    (CUR metamorphic: format flips to CSV/GZIP only)
    ├── kms-without-key.tfvars         → kms_key_arn required when KMS enabled
    ├── retention-out-of-range.tfvars  → retention_days must be 30–730
    ├── externalid-too-short.tfvars    → external_id must be ≥ 16 chars
    ├── bad-account-id.tfvars          → external_principal_account_id 12 digits
    ├── externalid-missing.tfvars      → external_id required while require_external_id = true
    ├── externalid-set-while-disabled.tfvars → external_id rejected when require_external_id = false
    ├── legacy-cur-bad-format.tfvars   → legacy_cur_format must be textORcsv or Parquet
    ├── legacy-cur-zip-with-parquet.tfvars → compression must match the legacy CUR format
    ├── coh-without-enrollment.tfvars  → COH export requires the optimization enrollment
    ├── customer-id-too-long.tfvars    → customer_id must be ≤ 256 chars
    ├── ingestion-role-unsupported.tfvars    → ingestion_role_name must be SoftwareOneFinOpsConnector
    ├── principal-account-unsupported.tfvars → external_principal_account_id must be the CCC account
    └── principal-role-unsupported.tfvars    → external_principal_role_name must be the CCC role
```

The `.synthetic_*.json` files are synthesized `terraform show -json` outputs
consumed by `plan_checks_selftest.sh` to exercise the `plan_checks.sh` assertion
helpers **offline** (both the `jq` and `python3` engines), since a live plan
needs credentials. They let CI verify the assertion logic itself — including
that a violating plan is correctly rejected — without a sandbox account. The CUR
`query_statement` in these fixtures is generated from the module's own
`local.cur_columns` / `local.coh_columns`, so it stays faithful to the real
export schema.

## Assertion self-test — `plan_checks_selftest.sh`

`plan_checks.sh` runs its full assertions only **with AWS credentials** (the
bucket policy reads `data.aws_caller_identity.current` /
`data.aws_partition.current` at plan time), so offline it can only report
`DEFERRED`. That would leave the assertion **logic** — the `jq` programs and the
`python3` mirror — unexercised on credential-less PRs.

`plan_checks_selftest.sh` closes that gap. It **sources** `plan_checks.sh`
(whose bottom guard prevents `main()` from running on source) to reuse the exact
helpers, then runs every suite (tasks 3.3 + 4.2 + 13.1 + 6.3) against the
committed `.synthetic_*.json` fixtures and asserts:

- `.synthetic_plan.json` (COH enabled) → **every** assertion PASSES (0 FAIL).
- `.synthetic_nocoh.json` (COH disabled) → every assertion PASSES, including the
  disabled-feature invariant (zero COH exports).
- `.synthetic_wild.json` (a deliberate wildcard `*` Allow action) → **exactly**
  the least-privilege assertion FAILS and everything else passes — proving the
  checks are not trivial passes.
- `.synthetic_prefix.json` (a deliberate `ec2:Describe*`) → **exactly** the
  least-privilege assertion FAILS: the only prefix wildcards allowed are the six
  read-verb prefixes of steering rule 29 (`compute-optimizer:Get*`/`Describe*`,
  `cost-optimization-hub:Get*`/`List*`, `bcm-data-exports:Get*`/`List*`).

Both engines are exercised when present. It needs **no AWS credentials and no
terraform**, so it runs in the blocking PR path (CI job `selftest`) and as an
always-run gate in `verify.sh`. It does **not** replace the credentialed
`plan_checks.sh` run, which remains the source of truth for the live plan.

```bash
# From anywhere:
bash modules/aws-cost-data-export/tests/plan_checks_selftest.sh
```

Exit-code contract:

| Code | Meaning |
| ---- | ------- |
| `0` | every self-test expectation held (all available engines) |
| `1` | a helper passed when it should have failed, or vice-versa (offender printed) |
| `3` | setup error (missing `plan_checks.sh`, no `jq`/`python3`, or a missing fixture) |

## Why a harness is required

The module declares `configuration_aliases = [aws, aws.us_east_1]` in
`versions.tf`, so it **cannot be planned standalone** — a caller must pass both a
default provider and a `us-east-1` aliased provider. The `harness/` root module
provides exactly that wiring and forwards every variable straight through to the
module under test.

Variable validation fires at **plan time, before any AWS API call**, so the
negative fixtures need **no AWS credentials**. The harness configures dummy
credentials and `skip_*` flags purely so `terraform` is happy to start; the
fixtures fail validation before any endpoint is contacted.

## How to run

From this `tests/` directory:

```bash
cd harness
terraform init -backend=false

# Each of these MUST fail, with the error message noted above.
terraform plan -input=false -var-file=../fixtures/kms-without-key.tfvars
terraform plan -input=false -var-file=../fixtures/retention-out-of-range.tfvars
terraform plan -input=false -var-file=../fixtures/externalid-too-short.tfvars
terraform plan -input=false -var-file=../fixtures/bad-account-id.tfvars
```

A fixture is **correct** when the plan fails with that fixture's targeted
`error_message`. A fixture failing for a *missing required variable* (or any
other reason) is a **bug in the fixture** — every fixture intentionally supplies
all required variables (`customer_id`, `owner`, `bucket_region`) with otherwise
valid values and leaves the CCC connection values at their defaults, so that
**exactly one** guard trips.

## Expected results

| Fixture                          | Expected failure (error_message excerpt)                                  |
| -------------------------------- | ------------------------------------------------------------------------- |
| `kms-without-key.tfvars`         | `kms_key_arn must be provided when enable_kms_encryption is true.`        |
| `retention-out-of-range.tfvars`  | `retention_days must be between 30 and 730 inclusive.`                    |
| `externalid-too-short.tfvars`    | `external_id must be at least 16 characters long …`                       |
| `bad-account-id.tfvars`          | `external_principal_account_id must be a 12-digit AWS account ID …`       |
| `externalid-missing.tfvars`      | `external_id must be at least 16 characters long …`                       |
| `externalid-set-while-disabled.tfvars` | `external_id must not be set when require_external_id is false …`   |
| `legacy-cur-bad-format.tfvars`   | `legacy_cur_format must be one of: textORcsv, Parquet.`                   |
| `legacy-cur-zip-with-parquet.tfvars` | `legacy_cur_compression must be Parquet when legacy_cur_format is Parquet …` |
| `coh-without-enrollment.tfvars`  | `enable_coh_export requires enable_optimization_enrollment = true …`      |
| `customer-id-too-long.tfvars`    | `customer_id must be at most 256 characters …`                            |
| `ingestion-role-unsupported.tfvars` | `ingestion_role_name is not supported by CCC …` |
| `principal-account-unsupported.tfvars` | `external_principal_account_id is not supported by CCC …` |
| `principal-role-unsupported.tfvars` | `external_principal_role_name is not supported by CCC …` |

### Automated runner — `validate_negative.sh` (task 13.2)

Rather than running each fixture's `terraform plan` by hand, `validate_negative.sh`
automates the whole negative-path suite:

- `terraform init -backend=false` on the harness (once), then for each fixture
  it runs `terraform plan -input=false -var-file=../fixtures/<f>` and asserts the
  plan **fails with that fixture's specific expected `error_message` substring**.
- A fixture that **unexpectedly succeeds**, or fails for the **wrong reason**
  (an unknown/missing/undeclared variable rather than the targeted guard), is
  reported as `FAIL` — never masked (steering: project-standards Unit 1, No
  Silent Failures / No Fallbacks).
- It prints `PASS`/`FAIL` per fixture and a summary.

**Runs fully offline.** Variable validation fires before any AWS API call, so no
credentials are needed and the script **must pass offline**.

Exit-code contract:

| Code | Meaning |
| ---- | ------- |
| `0` | `EXIT_OK` — ALL negative fixtures failed as expected (each with its own error) |
| `1` | `EXIT_FAIL` — a fixture unexpectedly succeeded, or failed for the wrong reason |
| `3` | `EXIT_SETUP` — tooling/setup error (missing `terraform`, `init` failed) |

```bash
# From anywhere:
bash modules/aws-cost-data-export/tests/validate_negative.sh
```

The fixture → expected-error mapping lives in the script's `FIXTURES` array and
is kept in lockstep with the guard `error_message` strings in `variables.tf`
(task 2.2). If a guard message changes, update the array too (no silent drift).

## Plan-based correctness checks — `plan_checks.sh` (tasks 3.3 + 4.2 + 13.1 + 6.3)

`plan_checks.sh` asserts over the module's **planned state** using
`terraform show -json`. Unlike the negative fixtures (which fail *validation*),
this script drives a positive baseline (`fixtures/passing.tfvars` by default) and
inspects the planned resource graph. It covers three tasks:

**Task 3.3 — bucket hardening** (Requirements 7.1, 7.2, 7.5, 7.6, 7.7):

- encryption present — SSE-S3 (`AES256`) **or** SSE-KMS (`aws:kms`)
- all four public-access-block flags `true`
- ownership controls = `BucketOwnerEnforced`
- lifecycle `expiration.days` == `retention_days` (read from the fixture)

**Task 4.2 — bucket policy** (Requirements 7.4, 8.1, 8.2, 8.3, 8.4):

- an explicit TLS `Deny` statement (`aws:SecureTransport = false`) is present
- the service-principal write statement carries **both** `aws:SourceAccount`
  (`StringEquals`) **and** `aws:SourceArn` (`ArnLike`) — confused-deputy
  protection
- the write grant is `s3:PutObject` on the bucket's objects (`bucket/*`) **only**;
  Data Exports rejects prefix-scoped grants at `CreateExport`

**Task 13.1 — full correctness-property set** (design "Mapping requirements'
correctness properties → plan-based / static checks"; consolidates the optional
per-feature checks 7.2 and 8.3):

- **Least-privilege** (Req 5.7, 5.8) — no `Allow` statement in the ingestion
  inline policy has Action `*` or a bare `<service>:*`, and no
  `ReadOnlyAccess`/`SecurityAudit` managed-policy attachment exists in the plan.
- **ExternalId** (Req 6.2) — the ingestion role's `assume_role_policy` contains
  an `sts:ExternalId` condition.
- **Region** (Req 3.1, 3.2) — both `aws_bcmdataexports_export` resources are
  planned via the `us-east-1` aliased provider (`provider_config_key`).
- **Tagging** (Req 11) — every taggable resource carries tags with
  `Product == "CloudCostControl"`.
- **Management-account-only** (Req 9.2, 9.5) — ZERO
  `aws_cloudformation_stack_set` / `aws_cloudformation_stack_set_instance`
  resources and no member-account IAM role (the only role is `ingestion`).
- **Disabled-feature / COH** (Req 4.5, 16.3, 16.4) — the `coh` export count
  matches the fixture's `enable_coh_export` toggle: `1` when enabled, and `0`
  when run against `fixtures/passing-coh-disabled.tfvars`.

**Task 6.3 — CUR 2.0 export correctness** (Requirements 2.2, 2.6, 2.10, 3.1,
3.2; run via the `run_cur_export_assertions` suite):

- **Destination prefix** — the CUR export writes to the `cur2` S3 prefix.
- **Full column set** — the CUR `query_statement` is an explicit
  `SELECT … FROM COST_AND_USAGE_REPORT` (never a forbidden `SELECT *`) that
  contains a representative column from every CUR column family plus the
  non-obvious verbatim identifiers (`reservation_reservation_a_r_n`,
  `savings_plan_savings_plan_a_r_n`, `product_instancesku`). This proves the
  full enumerated set is present without duplicating all ~126 columns from
  `locals.tf`.
- **Format coupling / metamorphic** (Req 2.6, 2.10) — the CUR export
  `format`+`compression` are derived from the single `var.enable_csv_output`
  toggle: `PARQUET`/`PARQUET` when unset (the default) and `TEXT_OR_CSV`/`GZIP`
  when set. The expected pair is read from the fixture, so running against
  `passing.tfvars` (Parquet) and `passing-csv.tfvars` (CSV/GZIP) demonstrates
  that **only** `format`/`compression` change while the prefix and column set
  stay constant. (The us-east-1 region property is covered by the task 13.1
  region check above.) This subsumes the former standalone format-default check.

### The csv fixture

`fixtures/passing-csv.tfvars` is identical to `passing.tfvars` except
`enable_csv_output = true`. The script reads the toggle from whichever fixture
it is given and asserts the matching CUR `format`/`compression` pair, so the
metamorphic invariant is directly runnable:

```bash
modules/aws-cost-data-export/tests/plan_checks.sh \
  modules/aws-cost-data-export/tests/fixtures/passing-csv.tfvars
```

### The coh-disabled fixture

`fixtures/passing-coh-disabled.tfvars` is identical to `passing.tfvars` except
`enable_coh_export = false`. The script reads the toggle from whichever fixture
it is given and asserts the matching COH export count, so the disabled-feature
invariant (zero `aws_bcmdataexports_export.coh` planned) is directly runnable:

```bash
modules/aws-cost-data-export/tests/plan_checks.sh \
  modules/aws-cost-data-export/tests/fixtures/passing-coh-disabled.tfvars
```

Each assertion prints `PASS` / `FAIL`; the script exits non-zero on any `FAIL`.
The assertion helpers are grouped into reusable suites
(`run_hardening_assertions`, `run_policy_assertions`,
`run_correctness_assertions`, `run_cur_export_assertions`) and are **mirrored in
both the `jq` and `python3` engines** so either parser covers the identical set
of checks.

### JSON parser

The script prefers `jq`. If `jq` is not installed it falls back to `python3`
(both parse the same `terraform show -json` output and produce identical
`PASS`/`FAIL` results).

### The two modes and the credential requirement (IMPORTANT)

The module's bucket policy reads `data.aws_caller_identity.current` and
`data.aws_partition.current`. `aws_caller_identity` calls STS
`GetCallerIdentity`, which **requires real AWS credentials at plan time**. A
fully offline `terraform plan` therefore **cannot complete** — it fails while
reading that data source (observed: `InvalidClientTokenId` / `reading STS Caller
Identity`). This is expected and is **not** worked around with a stub or a fake
value (steering: project-standards Unit 1 (No Silent Failures / No Fallbacks) — no fallbacks that mask
failure, no fabricated passes).

Accordingly the script runs in one of two modes automatically:

| Mode | When | What runs | Exit code |
| ---- | ---- | --------- | --------- |
| **Credentials** (sandbox/CI) | `terraform plan` completes | `init` → `validate` → `plan -out` → `show -json` → **all** task 3.3 + 4.2 + 13.1 + 6.3 assertions | `0` all pass · `1` any assertion fails |
| **Offline** (no credentials) | `plan` fails reading the credential-only data sources | `init` → `validate` (must pass) → reports the plan-JSON assertions are **DEFERRED** to sandbox/CI | `2` (DEFERRED — *not* a pass, *not* a fail) |

The script distinguishes the **known, expected** offline blocker (a failure
reading `aws_caller_identity` / `aws_partition`, or missing/invalid credentials)
from a **genuine** configuration error. A real `plan` error that is *not* the
credential blocker exits `1` and is surfaced in full — it is never masked as
"deferred".

Full exit-code contract:

| Code | Meaning |
| ---- | ------- |
| `0` | `EXIT_OK` — all plan-JSON assertions passed (credentials mode) |
| `1` | `EXIT_FAIL` — an assertion failed, or `plan` failed for a reason other than the credential blocker |
| `2` | `EXIT_DEFERRED` — offline: `validate` passed; full plan-JSON assertions require credentials (sandbox/CI). **Not** a false pass. |
| `3` | `EXIT_SETUP` — tooling/setup error (missing `terraform`, `init`/`validate` failed, no JSON parser) |

### How to run

```bash
# From anywhere; defaults to fixtures/passing.tfvars
modules/aws-cost-data-export/tests/plan_checks.sh

# Or against a specific fixture
modules/aws-cost-data-export/tests/plan_checks.sh path/to/fixture.tfvars
```

- **Offline (no AWS credentials):** the script prints the full `plan` output,
  then a `RESULT: DEFERRED (offline)` block listing the deferred assertions (the
  full task 3.3 + 4.2 + 13.1 set), and exits `2`. `terraform validate` still
  runs and must pass.
- **With credentials (sandbox/CI):** the script runs the full plan, parses the
  plan JSON, and prints a `PASS`/`FAIL` line per assertion plus a summary,
  exiting `0` only when every assertion passes.

The script cleans up its own `tfplan` binary and the temporary plan-JSON file on
exit; it leaves the `.terraform/` init cache in place so re-runs are fast.
