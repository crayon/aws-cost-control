# Testing Checklist — aws-cost-data-export (v2.0.0)

QA validation steps for the module. The verification bar is static per steering: `terraform fmt
-check`, `terraform validate`, a clean `terraform plan` against the pinned provider set, plus a
`checkov` CLI scan with no high-severity findings. Because this module is IaC (declarative
configuration, not a pure function), correctness is enforced through **expected `terraform validate`
failures** for negative fixtures and **assertions over `terraform show -json`** plan output — not
property-based tests.

All test assets live under `tests/` (see [tests/README.md](tests/README.md)).

## 1. Static gates

- [ ] **`terraform fmt -check`** — formatting gate; must report no diffs across the module `.tf`
      files.
- [ ] **`terraform validate`** (via the harness, which supplies both provider aliases):

      ```bash
      terraform -chdir=tests/harness init -backend=false
      terraform -chdir=tests/harness validate
      ```

      Must pass. The module declares `configuration_aliases = [aws, aws.us_east_1]`, so it cannot be
      validated standalone — the harness provides both providers.
- [ ] **`checkov` CLI (open-source; no account/API key)** — no high-severity findings.
      Not installed locally by default; this is the CI gate (task 15.1). Record the CI result here.

## 2. Negative-path fixtures (must FAIL validation, one guard each)

Run each from `tests/harness` (variable validation fires at plan time, before any AWS API call, so
**no credentials are needed**). A fixture is correct only when it fails with **its targeted**
`error_message`; failing for a missing required variable is a fixture bug.

```bash
cd tests/harness
terraform init -backend=false
terraform plan -input=false -var-file=../fixtures/<fixture>.tfvars
```

- [ ] **`kms-without-key.tfvars`** → `kms_key_arn must be provided when enable_kms_encryption is
      true.`
- [ ] **`retention-out-of-range.tfvars`** → `retention_days must be between 30 and 730 inclusive.`
- [ ] **`externalid-too-short.tfvars`** → `external_id must be at least 16 characters long …`
- [ ] **`bad-account-id.tfvars`** → `external_principal_account_id must be a 12-digit AWS account
      ID …`
- [ ] **`externalid-missing.tfvars`** → `external_id must be at least 16 characters long …`
- [ ] **`externalid-set-while-disabled.tfvars`** → `external_id must not be set when require_external_id is false …`
- [ ] **`legacy-cur-bad-format.tfvars`** → `legacy_cur_format must be one of: textORcsv, Parquet.`
- [ ] **`legacy-cur-zip-with-parquet.tfvars`** → `legacy_cur_compression must be Parquet when legacy_cur_format is Parquet …`
- [ ] **`coh-without-enrollment.tfvars`** → `enable_coh_export requires enable_optimization_enrollment = true …`
- [ ] **`customer-id-too-long.tfvars`** → `customer_id must be at most 256 characters …`
- [ ] **`ingestion-role-unsupported.tfvars`** → `ingestion_role_name is not supported by CCC …`
- [ ] **`principal-account-unsupported.tfvars`** → `external_principal_account_id is not supported by CCC …`
- [ ] **`principal-role-unsupported.tfvars`** → `external_principal_role_name is not supported by CCC …`

## 3. Plan-based checks — `tests/plan_checks.sh`

The script drives the positive baseline `tests/fixtures/passing.tfvars` and operates in two modes
(honest, no faked passes):

- **Offline (no credentials):** `init` → `validate` (must pass) → reports the plan-JSON assertions
  as **DEFERRED** and exits `2` (`EXIT_DEFERRED` — not a pass, not a fail). Offline plan cannot
  complete because the bucket policy reads `data.aws_caller_identity.current` /
  `data.aws_partition.current`, which require credentials.
- **Credentials (sandbox/CI):** `init` → `validate` → `plan -out` → `show -json` → runs **all**
  assertions, exiting `0` only if every assertion passes (`1` on any failure).

```bash
tests/plan_checks.sh                       # defaults to fixtures/passing.tfvars
tests/plan_checks.sh path/to/fixture.tfvars
```

- [ ] Offline: `terraform validate` passes and the script exits `2` (DEFERRED).
- [ ] Credentials/sandbox: the script exits `0` with all assertions PASS.

Invariants asserted (credentials mode):

- [ ] Bucket encryption present (SSE-S3 `AES256` or SSE-KMS `aws:kms`).
- [ ] All four public-access-block flags `true`.
- [ ] Ownership controls = `BucketOwnerEnforced`.
- [ ] Lifecycle `expiration.days` == `retention_days` (from the fixture).
- [ ] Explicit TLS `Deny` on `aws:SecureTransport = false` is present.
- [ ] Service-principal write statement carries **both** `aws:SourceAccount` and `aws:SourceArn`
      (confused-deputy protection).
- [ ] Service-principal write is `s3:PutObject` on the bucket's objects (`bucket/*`) only. Data
      Exports rejects a prefix-scoped grant, so `cur2/*` / `coh/*` scoping is not possible.
- [ ] CUR export destination prefix is `cur2`.
- [ ] CUR `query_statement` is an explicit `SELECT … FROM COST_AND_USAGE_REPORT` (never `SELECT *`)
      covering every column family plus the verbatim identifiers.
- [ ] CUR `format`/`compression` are coupled to `enable_csv_output`: `PARQUET`/`PARQUET` by default,
      `TEXT_OR_CSV`/`GZIP` when CSV output is enabled (run against `fixtures/passing-csv.tfvars`).

## 4. Sandbox apply checklist (DEFERRED — requires the reserved sandbox account)

- [ ] `terraform apply` completes cleanly against a passing fixture.
- [ ] After ~24h, objects appear under both export prefixes:

      ```bash
      aws s3 ls "s3://$(terraform output -raw export_bucket_name)/cur2/"
      aws s3 ls "s3://$(terraform output -raw export_bucket_name)/coh/"   # if enable_coh_export
      ```

- [ ] `aws sts assume-role` with the **correct** ExternalId succeeds; assuming with a **wrong** (or
      missing) ExternalId is **denied**.
- [ ] TLS-deny holds (a non-TLS request is denied) and public-access blocks hold (bucket is not
      publicly accessible).
- [ ] Drift check: `terraform plan` after apply reports **no changes**.

## 5. Teardown check

- [ ] `terraform destroy` removes the `Ingestion_Role` and both exports.
- [ ] The bucket is **retained** unless `enable_data_deletion = true`. To delete data: set
      `enable_data_deletion = true`, `terraform apply` (flips `force_destroy` to `true`), then
      `terraform destroy`.
