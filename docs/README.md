# AWS Cost Control — Documentation Index

This repository contains the **`aws-cost-data-export`** Terraform module: a management-account,
Terraform-only exposure-and-access layer a customer deploys in their AWS Organization payer account
so SoftwareOne Cloud Cost Control ("CCC") can pull cost, usage, and optimization-recommendation
data. It provisions a hardened S3 export bucket, native AWS cost exports (CUR 2.0, the legacy CUR
for the current CCC pipelines, and optional Cost Optimization Hub), and a least-privilege cross-account role — and **no data-processing
infrastructure**.

This file is the **canonical entry point** for documentation. Per the documentation SSoT policy,
detailed docs live **next to the module they describe** (standard Terraform practice: a reusable
module is self-contained and its docs travel with it). This index links to them; it does not
duplicate their content.

## Module documentation

Location: [`modules/aws-cost-data-export/`](../modules/aws-cost-data-export/)

| Document | Purpose |
|----------|---------|
| [docs/README.md](../modules/aws-cost-data-export/docs/README.md) | Module overview, parameter & output reference, schema-correction table, least-privilege rationale, provider-floor guidance, teardown, migration notes |
| [docs/ARCHITECTURE.md](../modules/aws-cost-data-export/docs/ARCHITECTURE.md) | What is deployed, how, and why — data-flow diagram, region topology, consumption modes, component map |
| [docs/PREREQUISITES.md](../modules/aws-cost-data-export/docs/PREREQUISITES.md) | Everything required before deploying |
| [docs/DEPLOYMENT.md](../modules/aws-cost-data-export/docs/DEPLOYMENT.md) | Customer tutorial: prepare, configure, deploy, hand off to SoftwareOne, verify, troubleshoot, tear down |
| [docs/MIGRATION.md](../modules/aws-cost-data-export/docs/MIGRATION.md) | Moving from the previous CloudFormation setup: deploy side by side, confirm, remove the old stack |
| [CHANGELOG.md](../modules/aws-cost-data-export/CHANGELOG.md) | Version history (SemVer; version owned by `local.module_version`) |
| [RELEASE_NOTES.md](../modules/aws-cost-data-export/RELEASE_NOTES.md) | Customer-facing release summary and known limitations |
| [TESTING_CHECKLIST.md](../modules/aws-cost-data-export/TESTING_CHECKLIST.md) | QA gates, negative fixtures, plan-checks, sandbox/teardown checklist |
| [tests/README.md](../modules/aws-cost-data-export/tests/README.md) | Test assets: negative-path fixtures and the plan-check harness |

## Engineering standards

The module is built to these rules, enforced by its tests and CI:

- **No fallbacks** — missing configuration or failed dependencies fail loudly, never silently
- **Least privilege** — scoped IAM actions, no `*` or `service:*` in Allow, no managed `ReadOnlyAccess`/`SecurityAudit`
- **Deterministic builds** — pinned provider versions, reproducible across environments
- **Separation of concerns** — one concern per file, explicit dependencies via the Terraform graph
- **Verification gates** — `fmt`, `validate`, negative fixtures, plan checks and `checkov` on every change

The checks are described in [TESTING_CHECKLIST.md](../modules/aws-cost-data-export/TESTING_CHECKLIST.md).

## Releases and versions

Version tags are named after the module, for example `aws-cost-data-export-v1.0.0`, so further
modules in this repository can be versioned on their own. Pin the module source to one of them (see
the root [README](../README.md)).

## Start here

- Deploying as a customer? Follow the [deployment tutorial](../modules/aws-cost-data-export/docs/DEPLOYMENT.md),
  including the required manual console step,
  [Step 2.1](../modules/aws-cost-data-export/docs/DEPLOYMENT.md#21-enable-cost-explorer-rightsizing-recommendations-required).
- New to the module? Read the [module README](../modules/aws-cost-data-export/docs/README.md), then
  [PREREQUISITES](../modules/aws-cost-data-export/docs/PREREQUISITES.md).
- Reviewing security? See the least-privilege rationale in the module README and
  [ARCHITECTURE](../modules/aws-cost-data-export/docs/ARCHITECTURE.md).
