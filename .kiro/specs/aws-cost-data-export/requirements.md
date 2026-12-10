# Requirements Document

## Introduction

This feature is a clean, simplified, Terraform-only module that a **customer deploys in their own AWS account(s)** to **expose** their AWS cost, usage, inventory, and optimization-recommendation data so that an **external party (SoftwareOne Cloud Cost Control, "CCC")** can **pull** it. The module is purely an *exposure and access* layer: it provisions native AWS Data Exports to S3 and a least-privilege cross-account read role. It creates **zero data-processing infrastructure** in AWS — no Lambda, no Glue, no compute of any kind. All transformation and ingestion happens on the external party's side and is out of scope.

Data is made available two complementary ways:
- **(a) S3 exports** — a CUR 2.0 cost/usage export and a Cost Optimization Hub recommendations export, written to a hardened S3 bucket by AWS service principals.
- **(b) Cross-account API read access** — a single IAM role the external party assumes to read the export bucket(s) and call standard cost, optimization, and organization read APIs live.

The module supports two consumption modes: a **one-time cost report** (external party pulls a snapshot from S3 to demonstrate value before subscription) and an **ongoing live subscription** (external party assumes the role and pulls continuously via S3 and APIs). It is deployed **only in the customer's management (payer) account** and creates **no resources in member accounts**. Org-wide coverage is achieved without any member-account footprint: the management-account CUR 2.0 export already contains consolidated billing for all member accounts, and Cost Explorer, Cost Optimization Hub, Compute Optimizer, and Organizations data are all queryable org-wide from the management account via the ingestion role.

This is a fresh build. There is no legacy CUR, no legacy-CUR reader, and no backward-compatibility behavior. A legacy module (`modules/aws_cc`, since **removed** from this repository) used a known-incorrect `aws_bcm_data_exports_export` schema and data selection; it is **not** the target.

The verification bar for this iteration is `terraform validate` and `terraform plan` against the pinned provider set (AWS `~> 6.0`, Terraform `>= 1.16.0`). A sandbox account exists for real applies in a later iteration.

## Glossary

- **CCC (Cloud Cost Control)**: SoftwareOne's external cost-management platform that pulls the customer's exposed data. Acts as the external ingestion party.
- **Customer**: The AWS Organization owner who deploys this module in their own account(s) to expose data to CCC.
- **Module**: The Terraform module defined by this specification, deployed by the Customer.
- **Management_Account**: The customer's AWS Organization management (payer) account, which is the sole deployment target for the module and holds all data-export resources and the ingestion role.
- **Ingestion_Role**: The cross-account IAM role that CCC assumes to read exposed data. Deployed only in the Management_Account, where it provides org-wide read access to consolidated cost/usage data and to organization-wide optimization and recommendation APIs.
- **External_Principal**: The specific CCC AWS principal (parameterized account ID and role) granted permission to assume the Ingestion_Role.
- **External_Id**: A per-customer secret shared-secret string (minimum 16 characters) required in the AssumeRole trust condition.
- **CUR_2.0_Export**: A native AWS Data Exports export of the Cost and Usage Report 2.0 table (`COST_AND_USAGE_REPORT`), created via `aws_bcmdataexports_export`.
- **COH_Export**: A native AWS Data Exports export of the Cost Optimization Hub recommendations table (`COST_OPTIMIZATION_RECOMMENDATIONS`), created via `aws_bcmdataexports_export`.
- **Export_Bucket**: The hardened S3 bucket that receives the CUR_2.0_Export and COH_Export objects.
- **Standard_Tags**: The required tag set applied to every resource: `Product`, `ManagedBy`, `CustomerId`, `Version`, `Environment`, `Owner`.
- **Control_Plane_Region**: `us-east-1`, where AWS Data Exports control-plane resources must be created regardless of the Customer's deployment region.
- **One_Time_Report_Mode**: Consumption mode in which CCC pulls a single CUR 2.0 / Cost Optimization Hub snapshot from the Export_Bucket.
- **Live_Subscription_Mode**: Consumption mode in which CCC assumes the Ingestion_Role and continuously pulls via S3 and read APIs.

## Requirements

### Requirement 1: No Data-Processing Infrastructure

**User Story:** As a customer security reviewer, I want the module to provision only data-exposure and access resources, so that no compute or data-processing infrastructure runs in my account.

#### Acceptance Criteria

1. THE Module SHALL provision only the following resource categories: S3 storage, S3 configuration, IAM roles and policies, AWS Data Exports exports, and randomness/identity data sources.
2. THE Module SHALL NOT create any Lambda function, Glue job, EC2 instance, ECS or EKS workload, Step Functions state machine, or any other compute or data-processing resource. *(Negative form is required: this is a non-negotiable scope boundary.)*
3. WHERE a feature would require AWS-side data processing to function, THE Module SHALL omit that feature and document the omission rather than introduce compute.

### Requirement 2: CUR 2.0 Cost and Usage Export

**User Story:** As CCC, I want a complete CUR 2.0 export delivered to S3, so that I can ingest the customer's full cost and usage data.

#### Acceptance Criteria

1. THE Module SHALL create a CUR_2.0_Export using the `aws_bcmdataexports_export` resource against the `COST_AND_USAGE_REPORT` table.
2. THE Module SHALL select the complete fixed CUR 2.0 column set by emitting a `query_statement` that selects all columns of the `COST_AND_USAGE_REPORT` table.
3. THE Module SHALL configure the CUR_2.0_Export with daily time granularity.
4. THE Module SHALL configure the CUR_2.0_Export to include resource IDs.
5. THE Module SHALL configure the CUR_2.0_Export to include split cost allocation data.
6. THE Module SHALL configure the CUR_2.0_Export output format as Parquet.
7. THE Module SHALL configure the CUR_2.0_Export overwrite behavior so that each refresh overwrites the previous version of a billing period.
8. THE Module SHALL configure the CUR_2.0_Export refresh cadence to SYNC so that closed and late-arriving bills are backfilled.
9. WHERE the customer enables CSV output via an explicit optional parameter, THE Module SHALL configure the CUR_2.0_Export output format as CSV.
10. THE Module SHALL default the CUR_2.0_Export output format to Parquet when the optional CSV parameter is not set.

### Requirement 3: Control-Plane Region Handling

**User Story:** As a customer operator deploying from any AWS region, I want the export control plane to target us-east-1 automatically, so that deployment does not fail when launched outside us-east-1.

#### Acceptance Criteria

1. THE Module SHALL create all AWS Data Exports control-plane resources in the Control_Plane_Region.
2. WHEN the Module is deployed from a region other than the Control_Plane_Region, THE Module SHALL create the exports in the Control_Plane_Region without error.
3. THE Module SHALL provide a dedicated AWS provider alias bound to the Control_Plane_Region for export control-plane resources.

### Requirement 4: Cost Optimization Recommendations Exposure

**User Story:** As CCC, I want both an S3 export and live API access to cost optimization recommendations, so that I can produce a one-time value report and support an ongoing subscription.

#### Acceptance Criteria

1. WHERE Cost Optimization Hub data export is available, THE Module SHALL create a COH_Export using the `aws_bcmdataexports_export` resource against the `COST_OPTIMIZATION_RECOMMENDATIONS` table.
2. THE Module SHALL deliver the COH_Export to the Export_Bucket under a dedicated prefix distinct from the CUR_2.0_Export prefix.
3. THE Module SHALL grant the Ingestion_Role cross-account read access to Cost Optimization Hub APIs so that recommendations can be pulled live.
4. THE Module SHALL grant the Ingestion_Role cross-account read access to Compute Optimizer APIs so that compute recommendations can be pulled live.
5. WHERE the COH_Export is enabled, THE Module SHALL allow the customer to enable or disable the COH_Export via an explicit parameter.

### Requirement 5: Least-Privilege Cross-Account Read Access

**User Story:** As a customer security reviewer, I want the cross-account role to grant only specific read actions, so that the external party cannot exceed the access required to pull cost data.

#### Acceptance Criteria

1. THE Module SHALL grant the Ingestion_Role `s3:GetObject` scoped to the export prefixes of the Export_Bucket only, and `s3:ListBucket` on the Export_Bucket (no prefix condition, so future CCC folders need no policy change; owner decision 2026-12-04).
2. THE Module SHALL grant the Ingestion_Role exactly the Cost Explorer read actions the CCC ingestion calls: `ce:GetCostForecast`, `ce:GetReservationPurchaseRecommendation`, `ce:GetRightsizingRecommendation`, `ce:GetSavingsPlansPurchaseRecommendation`.
3. THE Module SHALL grant the Ingestion_Role the Compute Optimizer read actions `compute-optimizer:Get*` and `compute-optimizer:Describe*`.
4. THE Module SHALL grant the Ingestion_Role the Cost Optimization Hub read actions `cost-optimization-hub:Get*` and `cost-optimization-hub:List*`.
5. THE Module SHALL grant the Ingestion_Role the Organizations read action `organizations:ListAccounts` only.
6. THE Module SHALL grant the Ingestion_Role the Data Exports read actions `bcm-data-exports:Get*` and `bcm-data-exports:List*` so that exports and manifests can be enumerated.
7. THE Module SHALL NOT attach the `ReadOnlyAccess` or `SecurityAudit` AWS managed policies to the Ingestion_Role. *(Negative form required: explicit prohibition from steering.)*
8. THE Module SHALL NOT include blanket wildcard actions (`*` or `service:*`) in any Allow statement of the Ingestion_Role policy. The read-verb prefixes required by 5.3, 5.4 and 5.6 (`compute-optimizer:Get*`/`Describe*`, `cost-optimization-hub:Get*`/`List*`, `bcm-data-exports:Get*`/`List*`) are the only permitted prefix wildcards (steering rule 29, owner decision 2026-12-04).
9. WHERE KMS encryption is enabled on the Export_Bucket, THE Module SHALL grant the Ingestion_Role KMS decrypt access scoped by a `kms:ViaService` condition matching `s3.{Control_Plane_Region or bucket region}.amazonaws.com`.
10. THE Module SHALL grant the Ingestion_Role the carbon emissions read actions `sustainability:GetEstimatedCarbonEmissions` and `sustainability:GetEstimatedCarbonEmissionsDimensionValues`.

### Requirement 6: External Puller Identity and Trust

**User Story:** As a customer security reviewer, I want the role trust restricted to CCC's specific principal with a per-customer secret, so that only the authorized external party can assume the role.

#### Acceptance Criteria

1. THE Module SHALL create the Ingestion_Role with a trust policy that grants `sts:AssumeRole` only to the External_Principal defined by a parameterized account ID and role.
2. WHERE `require_external_id` is true, THE Module SHALL require an `sts:ExternalId` condition on the Ingestion_Role trust policy equal to the supplied External_Id. `require_external_id` defaults to false while CCC cannot send an ExternalId (approved exception, owner decision 2026-12-10).
3. IF the supplied External_Id is shorter than 16 characters, THEN THE Module SHALL fail validation with an actionable error message.
4. THE Module SHALL accept the External_Id as a Terraform variable marked sensitive.
5. THE Module SHALL NOT create any IAM user or long-lived access key for external access. *(Negative form required: explicit prohibition; only role assumption is permitted.)*
6. THE Module SHALL accept the External_Principal account ID and role as parameters. They default to the CCC platform principal (`084528496314` / `GetCostFromExternalAccount-role-l9sq95cg`), the only values CCC supports, and any other value SHALL fail validation (owner decision 2026-12-10). No customer values are hardcoded.
7. THE Module SHALL default `ingestion_role_name` to `SoftwareOneFinOpsConnector` and SHALL fail validation for any other value, because CCC can only assume that role name (owner decision 2026-12-10).

### Requirement 7: S3 Export Bucket Hardening

**User Story:** As a customer security reviewer, I want the export bucket hardened by default, so that exposed cost data cannot be leaked or publicly accessed.

#### Acceptance Criteria

1. THE Module SHALL enable S3 default encryption on the Export_Bucket using SSE-S3 by default.
2. WHERE the customer selects KMS encryption via an explicit parameter, THE Module SHALL configure the Export_Bucket with SSE-KMS using a customer-supplied KMS key ARN.
3. IF KMS encryption is selected and no KMS key ARN is supplied, THEN THE Module SHALL fail validation with an actionable error message.
4. THE Module SHALL deny all non-TLS requests to the Export_Bucket via an explicit bucket policy `Deny` on `aws:SecureTransport = false`.
5. THE Module SHALL block all public access on the Export_Bucket by setting all four public access block flags to true.
6. THE Module SHALL set object ownership on the Export_Bucket to bucket-owner-enforced so that ACLs are disabled.
7. THE Module SHALL apply a lifecycle policy to the Export_Bucket with a configurable retention period.
8. IF the configured retention period is outside the range 30 to 730 days, THEN THE Module SHALL fail validation with an actionable error message.
9. THE Module SHALL set `force_destroy = false` on the Export_Bucket by default.
10. WHERE the customer explicitly opts in to data deletion via a parameter, THE Module SHALL allow the Export_Bucket and its objects to be deleted on teardown.

### Requirement 8: Export Bucket Policy and Confused-Deputy Protection

**User Story:** As a customer security reviewer, I want only the AWS billing and Data Exports service principals to write to the bucket under tight conditions, so that no other actor can write to the export location.

#### Acceptance Criteria

1. THE Module SHALL attach a bucket policy that grants write access only to the `bcm-data-exports.amazonaws.com` service principal (the only principal AWS documents for Data Exports delivery; `billing-reports.amazonaws.com` is not a valid principal and S3 rejects it as MalformedPolicy).
2. THE Module SHALL scope the service-principal write grant to `s3:PutObject` on the Export_Bucket's objects (`bucket/*`). Prefix scoping is not possible: Data Exports `CreateExport` rejects a prefix-scoped grant (verified 2026-11-24).
3. THE Module SHALL include an `aws:SourceAccount` condition equal to the Management_Account ID on the service-principal write grant.
4. THE Module SHALL include an `aws:SourceArn` condition matching the export ARN pattern on the service-principal write grant.

### Requirement 9: Organization-Wide Coverage from the Management Account

**User Story:** As a customer operator, I want org-wide cost and optimization data exposed without deploying anything into member accounts, so that CCC can pull data for the whole organization from the management account alone.

#### Acceptance Criteria

1. THE Module SHALL deploy only in the Management_Account.
2. THE Module SHALL create no resources in any member account.
3. THE Module SHALL make org-wide cost and usage data available through the consolidated CUR_2.0_Export, which contains billing data for all member accounts of the customer's AWS Organization.
4. THE Module SHALL make org-wide optimization and recommendation data available through the Management_Account Ingestion_Role's read access to the Cost Explorer, Compute Optimizer, Cost Optimization Hub, and Organizations APIs.
5. THE Module SHALL NOT create a CloudFormation StackSet or any member-account IAM role. *(Negative form required: this is a non-negotiable scope boundary.)*

### Requirement 10: Parameterization and No Hardcoded Values

**User Story:** As a customer operator, I want all customer-specific and account-specific values to be parameters or outputs, so that the module contains no embedded secrets or identifiers.

#### Acceptance Criteria

1. THE Module SHALL NOT contain hardcoded AWS account IDs, secrets, or customer-specific values in module code. *(Negative form required: explicit prohibition from steering.)*
2. THE Module SHALL expose every customer-specific and account-specific value as a Terraform variable.
3. THE Module SHALL define a `description` for every variable.
4. THE Module SHALL define a `validation` block with an actionable `error_message` for every variable that carries constraints.
5. THE Module SHALL mark every sensitive variable as `sensitive = true`.

### Requirement 11: Standard Tagging

**User Story:** As a customer FinOps owner, I want every resource tagged consistently, so that exposed-data resources are auditable and attributable.

#### Acceptance Criteria

1. THE Module SHALL apply the Standard_Tags set (`Product`, `ManagedBy`, `CustomerId`, `Version`, `Environment`, `Owner`) to every taggable resource.
2. THE Module SHALL set the `Product` tag value to `CloudCostControl`.
3. THE Module SHALL compute the Standard_Tags in a `locals` block and apply the same set to every taggable resource.

### Requirement 12: Onboarding Outputs

**User Story:** As CCC, I want the module to emit everything needed to onboard the customer, so that I can configure ingestion without manual discovery.

#### Acceptance Criteria

1. THE Module SHALL output the Management_Account ID.
2. THE Module SHALL output the Export_Bucket name(s) and export prefix(es).
3. THE Module SHALL output the region of the Export_Bucket and the Control_Plane_Region of the exports.
4. THE Module SHALL output the Ingestion_Role ARN.
5. THE Module SHALL output the External_Id marked as sensitive.
6. THE Module SHALL output the template version.
7. THE Module SHALL define a `description` for every output.

### Requirement 13: Consumption Modes

**User Story:** As CCC, I want both a one-time snapshot path and an ongoing subscription path, so that the customer can preview value before committing to a live subscription.

#### Acceptance Criteria

1. THE Module SHALL support One_Time_Report_Mode by exposing CUR 2.0 and Cost Optimization Hub snapshots in the Export_Bucket that CCC can pull via the Ingestion_Role.
2. THE Module SHALL support Live_Subscription_Mode by enabling CCC to assume the Ingestion_Role and pull continuously via S3 and read APIs.
3. THE Module SHALL provide, through the same Ingestion_Role, the access required for both consumption modes without requiring additional roles.

### Requirement 14: Offboarding and Teardown

**User Story:** As a customer operator, I want a supported teardown path, so that I can cleanly remove access and exports and optionally delete data with explicit confirmation.

#### Acceptance Criteria

1. THE Module SHALL support removal of the Ingestion_Role and exports via `terraform destroy`.
2. THE Module SHALL retain the Export_Bucket and its objects on teardown by default.
3. WHERE the customer explicitly opts in to data deletion, THE Module SHALL delete the Export_Bucket and its objects on teardown.
4. THE Module SHALL document the offboarding procedure including the explicit confirmation required to delete data.

### Requirement 15: Provider Pinning and Validation Bar

**User Story:** As a customer operator, I want the module pinned to known-good providers and to pass static validation, so that deployments are reproducible and verifiable.

#### Acceptance Criteria

1. THE Module SHALL pin Terraform to `>= 1.16.0` (cross-variable validations need 1.9; `lifecycle { destroy = false }` on the enrollments needs 1.16), and CI SHALL test on the newest stable Terraform release.
2. THE Module SHALL pin the AWS provider to `~> 6.0` (moved from `~> 5.20` on 2026-11-28; the newest major without breaking changes for the module).
3. THE Module SHALL NOT depend on the random provider (removed 2026-11-25 with the random bucket suffix).
4. THE Module SHALL declare all provider constraints in `versions.tf` only.
5. THE Module SHALL pass `terraform validate` with no errors.
6. THE Module SHALL produce a `terraform plan` with no errors against the pinned provider set.

### Requirement 16: Robustness and Explicit Failure

**User Story:** As a customer operator, I want misconfigurations to fail loudly and invalid states to be impossible, so that there are no silent failures or fallback behaviors.

#### Acceptance Criteria

1. IF a conditional dependency is unmet (for example KMS encryption enabled without a key ARN), THEN THE Module SHALL fail validation with an actionable error message.
2. THE Module SHALL NOT silently substitute a default when a security-critical input is missing. *(Negative form required: no-fallback philosophy from steering.)*
3. THE Module SHALL model optional features using `count` or `for_each` so that a disabled feature produces no resources rather than a broken resource.
4. WHERE a feature is disabled by configuration, THE Module SHALL exclude its resources from the plan entirely.

### Requirement 17: Optional Legacy CUR Report

**User Story:** As SoftwareOne, I want an opt-in legacy CUR report next to CUR 2.0, so that the CCC consumer, which only reads the legacy format today, can ingest the data.

#### Acceptance Criteria

1. WHEN `enable_legacy_cur_export` is true, THE Module SHALL create one `aws_cur_report_definition` in us-east-1 that delivers to the `cur/` prefix of the Export_Bucket (DAILY, closed reports refreshed), with defaults matching the legacy pipeline: `CREATE_NEW_REPORT`, `ZIP`, RESOURCES only (SPLIT_COST_ALLOCATION_DATA opt-in).
2. WHEN `enable_legacy_cur_export` is true, THE Module SHALL add the AWS-documented `billingreports.amazonaws.com` grants (GetBucketAcl/GetBucketPolicy on the bucket, PutObject on `bucket/*`) with `aws:SourceAccount` and `aws:SourceArn` = `arn:aws:cur:us-east-1:{account}:definition/*`, and SHALL grant the Ingestion_Role read on `cur/*`.
3. WHEN `enable_legacy_cur_export` is false, THE Module SHALL create no legacy CUR resource, bucket grant, or read path. The default SHALL be true until the CCC pipelines read CUR 2.0.
4. THE Module SHALL accept `legacy_cur_format` values `textORcsv` and `Parquet` only, and SHALL reject at plan time any `legacy_cur_compression` other than `ZIP`/`GZIP` for `textORcsv` and `Parquet` for `Parquet`.

### Requirement 18: Organization Optimization Enrollment

**User Story:** As SoftwareOne, I want the customer's Organization enrolled in Cost Optimization Hub and Compute Optimizer by the module, so that the recommendations CCC reads exist without manual console steps.

#### Acceptance Criteria

1. WHEN `enable_optimization_enrollment` is true (default), THE Module SHALL enroll the management account and all member accounts in Compute Optimizer and then in Cost Optimization Hub.
2. THE Module SHALL never opt the Organization out: destroy or `false` SHALL only stop managing the enrollment (`lifecycle { destroy = false }`).
3. THE Module SHALL reject `enable_coh_export = true` without the enrollment at plan time.
4. THE enrollment SHALL grant CCC no additional permissions.

## Correctness Properties (for later property-based / plan-based validation)

These properties express invariants intended for `terraform plan`-based and property-based validation in later phases.

- **Encryption invariant**: For all variable combinations, the planned Export_Bucket has server-side encryption configured (SSE-S3 or SSE-KMS); no combination yields an unencrypted bucket.
- **Public-access invariant**: For all variable combinations, all four public access block flags on the Export_Bucket are true.
- **TLS invariant**: For all variable combinations, the Export_Bucket policy contains a `Deny` on `aws:SecureTransport = false`.
- **Least-privilege invariant**: For all variable combinations, no Allow statement in the Ingestion_Role policy contains a wildcard action, and neither `ReadOnlyAccess` nor `SecurityAudit` is attached.
- **Confused-deputy invariant**: For all variable combinations where the bucket policy grants service-principal write, both `aws:SourceAccount` and `aws:SourceArn` conditions are present.
- **ExternalId invariant**: For all valid plans, the Ingestion_Role trust policy contains an `sts:ExternalId` condition, and any External_Id shorter than 16 characters is rejected at validation (error condition).
- **Region invariant**: For all deployment regions, the CUR_2.0_Export and COH_Export are planned in the Control_Plane_Region.
- **Format default invariant**: When the CSV parameter is unset, the planned export format is Parquet (metamorphic: setting the CSV parameter changes only the format field).
- **Disabled-feature invariant**: For all combinations where an optional feature is disabled, the plan contains zero resources for that feature (idempotent absence).
- **Management-account-only invariant**: For all variable combinations, the plan contains no CloudFormation StackSet resource and no member-account IAM role; all resources target the Management_Account.
- **Tagging invariant**: For all taggable resources in the plan, the full Standard_Tags set is present with `Product = CloudCostControl`.
- **Retention bounds (error condition)**: Any retention value outside 30–730 days is rejected at validation.
