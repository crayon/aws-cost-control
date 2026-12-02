# -----------------------------------------------------------------------------
# locals.tf — computed values, shared logic, and the standard tag set.
#
# One-concern-per-file (project-standards Unit 2 (Separation of Concerns)). This file owns the module's
# locals.
# -----------------------------------------------------------------------------

locals {
  # ---------------------------------------------------------------------------
  # module_version — SINGLE SOURCE OF TRUTH for the module version string.
  #
  # This value is the ONLY place the version is declared. It is consumed by:
  #   - the `Version` standard tag (local.common_tags below), and
  #   - the `template_version` output (task 10.1).
  # No other file may hardcode the version string (Requirement 10.1).
  # Keep this in sync with CHANGELOG / RELEASE_NOTES on every version bump.
  # ---------------------------------------------------------------------------
  module_version = "1.0.0"

  # ---------------------------------------------------------------------------
  # common_tags — the Standard_Tags map, computed once and applied to every
  # taggable resource (bucket, IAM role, exports).
  # Requirements 11.1, 11.2, 11.3 and steering rule 14.
  #
  # NOTE: var.customer_id, var.environment, and var.owner are defined by
  # task 2.1 (variables.tf). They resolve once variables.tf exists; this file
  # does not define them.
  # ---------------------------------------------------------------------------
  common_tags = {
    Product     = "CloudCostControl"
    ManagedBy   = "Terraform"
    CustomerId  = var.customer_id
    Version     = local.module_version
    Environment = var.environment
    Owner       = var.owner
  }

  # ---------------------------------------------------------------------------
  # Export S3 prefixes — distinct roots for each native AWS Data Export so the
  # CUR 2.0 and Cost Optimization Hub datasets never collide in the bucket.
  # ---------------------------------------------------------------------------
  cur_prefix        = "cur2" # CUR 2.0 export root (Requirement 2)
  coh_prefix        = "coh"  # Cost Optimization Hub export root (Requirement 4.2)
  legacy_cur_prefix = "cur"  # Legacy CUR report root (optional, Requirement 17)

  # ---------------------------------------------------------------------------
  # Export and report names — fixed, the same in every CCC setup (owner
  # decision 2026-11-26), so files always land in cur2/ccc-cur2/, coh/ccc-coh/
  # and cur/ccc-cur-legacy/. Names are unique per account, and this module is
  # deployed once per management account (the bucket name is per account too).
  # customer_id is carried by the CustomerId tag instead (onboarding check).
  # ---------------------------------------------------------------------------
  cur_export_name = "ccc-cur2"
  coh_export_name = "ccc-coh"

  # ---------------------------------------------------------------------------
  # Legacy CUR (aws_cur_report_definition) — optional, Requirement 17.
  # Resource IDs are always included; split cost allocation data only on
  # request (the legacy template does not carry those columns).
  # ---------------------------------------------------------------------------
  legacy_cur_report_name = "ccc-cur-legacy"
  legacy_cur_schema_elements = concat(
    ["RESOURCES"],
    var.legacy_cur_include_split_cost_data ? ["SPLIT_COST_ALLOCATION_DATA"] : [],
  )

  # Object prefixes the Ingestion_Role may read: always the Data Exports roots,
  # plus the legacy CUR root only when that export is enabled.
  readable_prefixes = concat(
    [local.cur_prefix, local.coh_prefix],
    var.enable_legacy_cur_export ? [local.legacy_cur_prefix] : [],
  )

  # ---------------------------------------------------------------------------
  # bucket_name — swo-ccc-{management account ID} (steering rule 31, approved
  # 2026-11-25). Always 20 characters, inside the legacy CCC SQL limit of 35,
  # and derivable by the CCC pipelines from the account ID alone. Globally
  # unique because account IDs are. A name someone else already holds makes the
  # create fail loudly; nothing is ever written to a bucket this module did not
  # create (Data Exports and CUR verify bucket ownership). Single source of
  # truth: no other file hardcodes the name.
  # ---------------------------------------------------------------------------
  bucket_name = "swo-ccc-${data.aws_caller_identity.current.account_id}"

  # ===========================================================================
  # CUR 2.0 (COST_AND_USAGE_REPORT) column enumeration — task 6.1 / Requirement 2.2
  # ===========================================================================
  #
  # THIS LIST IS THE SINGLE AUTHORITATIVE DEFINITION OF CUR 2.0 COLUMN
  # COMPLETENESS for this module (Requirement 2.2). AWS Data Exports SQL does
  # NOT support `SELECT *`, so every column that must appear in the export has
  # to be listed explicitly here.
  #
  # SOURCE (verified against authoritative AWS documentation — the CUR 2.0
  # Data Exports "table dictionary", per column group):
  #   - Overview / groups / table configs:
  #       https://docs.aws.amazon.com/cur/latest/userguide/table-dictionary-cur2.html
  #   - Identity:      .../table-dictionary-cur2-identity.html
  #   - Bill:          .../table-dictionary-cur2-bill.html
  #   - Line item:     .../table-dictionary-cur2-line-item.html
  #   - Pricing:       .../table-dictionary-cur2-pricing.html
  #   - Product:       .../table-dictionary-cur2-product.html
  #   - Reservation:   .../table-dictionary-cur2-reservation.html
  #   - Savings plan:  .../table-dictionary-cur2-savings-plan.html
  #   - Discount:      .../table-dictionary-cur2-discount.html
  #   - Resource tags: .../table-dictionary-cur2-resource-tags.html
  #   - Cost category: .../table-dictionary-cur2-cost-category.html
  #   - Split line item: .../table-dictionary-cur2-split-line-item.html
  #   - Nested/dot-operator columns & SQL guidance:
  #       https://docs.aws.amazon.com/cur/latest/userguide/data-exports-migrate-one.html
  # (Documentation content was reviewed and re-expressed here for compliance
  #  with source licensing; only the literal column identifiers are reproduced.)
  #
  # VERIFICATION NOTES — names that are NON-OBVIOUS and were confirmed verbatim
  # against the docs above (do NOT "normalize" these, or the export apply fails):
  #   * `reservation_reservation_a_r_n` and `savings_plan_savings_plan_a_r_n`
  #     — AWS renders the "ARN" acronym as `a_r_n` for the reservation/savings
  #     plan families (contrast: the capacity-reservation family uses `arn`).
  #   * `product_instancesku` is all lowercase. The docs render it as
  #     `product_instanceSKU`, but the Data Exports API rejects that casing
  #     (ValidationException: not a subset of COST_AND_USAGE_REPORT). Verified
  #     against the live schema: `aws bcm-data-exports get-table`.
  #   * The live schema is the source of truth for every name in this list;
  #     re-check with `get-table` whenever columns change.
  #   * `product` / `discount` / `resource_tags` / `cost_category` are MAP/struct
  #     columns. Selecting the map column returns all of its key-value pairs; the
  #     module selects the whole map (not `map.key` dot-projections) so the export
  #     carries the complete nested payload without enumerating volatile keys.
  #   * `product_servicename` is intentionally ABSENT: it is NOT part of the CUR
  #     2.0 static schema — it lives inside the `product` map column, so it is
  #     captured by selecting `product`. Listing it as a top-level column would
  #     be a fabricated name (the SELECT would fail). Flagged per steering.
  #
  # TABLE-CONFIG COUPLING — the column set below matches the table_configurations
  # this module sets on the CUR export (task 6.2):
  #   * INCLUDE_RESOURCES = TRUE                  -> `line_item_resource_id` present.
  #   * INCLUDE_SPLIT_COST_ALLOCATION_DATA = TRUE -> `split_line_item_*` present.
  #   * INCLUDE_MANUAL_DISCOUNT_COMPATIBILITY = FALSE -> `discount` /
  #     `discount_total_discount` present (these are REMOVED when it is TRUE).
  #   * INCLUDE_IAM_PRINCIPAL_DATA is NOT set -> `line_item_iam_principal` is
  #     deliberately EXCLUDED (the column is absent from the schema unless the
  #     config is enabled; selecting it would fail the export).
  #   * INCLUDE_CAPACITY_RESERVATION_DATA is NOT set -> `capacity_reservation_*`
  #     columns are deliberately EXCLUDED for the same reason.
  # If a future change toggles any of these configs, this list MUST be updated in
  # lockstep (no silent drift — project-standards Unit 1 (No Silent Failures / No Fallbacks)).
  # ---------------------------------------------------------------------------
  cur_columns = [
    # --- Identity (2) --------------------------------------------------------
    "identity_line_item_id",
    "identity_time_interval",

    # --- Bill (8) ------------------------------------------------------------
    "bill_bill_type",
    "bill_billing_entity",
    "bill_billing_period_end_date",
    "bill_billing_period_start_date",
    "bill_invoice_id",
    "bill_invoicing_entity",
    "bill_payer_account_id",
    "bill_payer_account_name",

    # --- Line item (24; includes line_item_resource_id via INCLUDE_RESOURCES) -
    "line_item_usage_account_id",
    "line_item_usage_account_name",
    "line_item_line_item_type",
    "line_item_usage_start_date",
    "line_item_usage_end_date",
    "line_item_product_code",
    "line_item_usage_type",
    "line_item_operation",
    "line_item_availability_zone",
    "line_item_resource_id",
    "line_item_usage_amount",
    "line_item_normalization_factor",
    "line_item_normalized_usage_amount",
    "line_item_currency_code",
    "line_item_unblended_rate",
    "line_item_unblended_cost",
    "line_item_blended_rate",
    "line_item_blended_cost",
    "line_item_line_item_description",
    "line_item_tax_type",
    "line_item_net_unblended_rate",
    "line_item_net_unblended_cost",
    "line_item_legal_entity",
    "line_item_user_identifier",

    # --- Pricing (10) --------------------------------------------------------
    "pricing_rate_code",
    "pricing_rate_id",
    "pricing_currency",
    "pricing_public_on_demand_cost",
    "pricing_public_on_demand_rate",
    "pricing_term",
    "pricing_unit",
    "pricing_lease_contract_length",
    "pricing_offering_class",
    "pricing_purchase_option",

    # --- Product (22; `product` map + flat static columns) -------------------
    "product", # map<string,string> — carries all non-static product attributes
    "product_comment",
    "product_fee_code",
    "product_fee_description",
    "product_from_location",
    "product_from_location_type",
    "product_from_region_code",
    "product_instancesku", # lowercase per live get-table schema (docs show instanceSKU; API rejects it)
    "product_instance_family",
    "product_instance_type",
    "product_location",
    "product_location_type",
    "product_operation",
    "product_pricing_unit",
    "product_product_family",
    "product_region_code",
    "product_sku",
    "product_servicecode",
    "product_to_location",
    "product_to_location_type",
    "product_to_region_code",
    "product_usagetype",

    # --- Reservation (27) ----------------------------------------------------
    "reservation_amortized_upfront_cost_for_usage",
    "reservation_amortized_upfront_fee_for_billing_period",
    "reservation_availability_zone",
    "reservation_effective_cost",
    "reservation_end_time",
    "reservation_modification_status",
    "reservation_net_amortized_upfront_cost_for_usage",
    "reservation_net_amortized_upfront_fee_for_billing_period",
    "reservation_net_effective_cost",
    "reservation_net_recurring_fee_for_usage",
    "reservation_net_unused_amortized_upfront_fee_for_billing_period",
    "reservation_net_unused_recurring_fee",
    "reservation_net_upfront_value",
    "reservation_normalized_units_per_reservation",
    "reservation_number_of_reservations",
    "reservation_recurring_fee_for_usage",
    "reservation_reservation_a_r_n", # ARN -> a_r_n (verbatim from AWS docs)
    "reservation_start_time",
    "reservation_subscription_id",
    "reservation_total_reserved_normalized_units",
    "reservation_total_reserved_units",
    "reservation_units_per_reservation",
    "reservation_unused_amortized_upfront_fee_for_billing_period",
    "reservation_unused_normalized_unit_quantity",
    "reservation_unused_quantity",
    "reservation_unused_recurring_fee",
    "reservation_upfront_value",

    # --- Savings plan (17) ---------------------------------------------------
    "savings_plan_amortized_upfront_commitment_for_billing_period",
    "savings_plan_end_time",
    "savings_plan_instance_type_family",
    "savings_plan_net_amortized_upfront_commitment_for_billing_period",
    "savings_plan_net_recurring_commitment_for_billing_period",
    "savings_plan_net_savings_plan_effective_cost",
    "savings_plan_offering_type",
    "savings_plan_payment_option",
    "savings_plan_purchase_term",
    "savings_plan_recurring_commitment_for_billing_period",
    "savings_plan_region",
    "savings_plan_savings_plan_a_r_n", # ARN -> a_r_n (verbatim from AWS docs)
    "savings_plan_savings_plan_effective_cost",
    "savings_plan_savings_plan_rate",
    "savings_plan_start_time",
    "savings_plan_total_commitment_to_date",
    "savings_plan_used_commitment",

    # --- Discount (3; `discount` map present because INCLUDE_MANUAL_DISCOUNT_
    #     COMPATIBILITY = FALSE) ---------------------------------------------
    "discount", # map<string,double> — all applicable discount key-value pairs
    "discount_bundled_discount",
    "discount_total_discount",

    # --- Resource tags (1; map) ---------------------------------------------
    "resource_tags", # map<string,string> — enabled cost-allocation resource tags

    # --- Cost category (1; map) ---------------------------------------------
    "cost_category", # map<string,string> — cost category key-value pairs

    # --- Split line item (11; present via INCLUDE_SPLIT_COST_ALLOCATION_DATA) -
    "split_line_item_parent_resource_id",
    "split_line_item_reserved_usage",
    "split_line_item_actual_usage",
    "split_line_item_split_usage_ratio",
    "split_line_item_split_usage",
    "split_line_item_split_cost",
    "split_line_item_unused_cost",
    "split_line_item_net_split_cost",
    "split_line_item_net_unused_cost",
    "split_line_item_public_on_demand_split_cost",
    "split_line_item_public_on_demand_unused_cost",
  ]

  # ---------------------------------------------------------------------------
  # cur_query_statement — the fully-explicit SELECT over the enumerated column
  # set. Data Exports SQL forbids `SELECT *`, so the complete list above is the
  # source of column completeness (Requirement 2.2). Table name is the fixed
  # CUR 2.0 SQL table `COST_AND_USAGE_REPORT`.
  # ---------------------------------------------------------------------------
  cur_query_statement = "SELECT ${join(", ", local.cur_columns)} FROM COST_AND_USAGE_REPORT"

  # ---------------------------------------------------------------------------
  # export_format / export_compression — coupled by the aws_bcmdataexports_export
  # API (Requirements 2.6, 2.9, 2.10). Parquet (columnar, cost-efficient) is the
  # default; enabling var.enable_csv_output switches BOTH fields together to
  # gzip-compressed CSV. There is no valid mixed combination, so the two locals
  # are derived from the single toggle to keep them in lockstep.
  #   enable_csv_output = false (default) -> PARQUET / PARQUET
  #   enable_csv_output = true            -> TEXT_OR_CSV / GZIP
  # ---------------------------------------------------------------------------
  export_format      = var.enable_csv_output ? "TEXT_OR_CSV" : "PARQUET"
  export_compression = var.enable_csv_output ? "GZIP" : "PARQUET"

  # ---------------------------------------------------------------------------
  # billing_view_arn — the primary billing view ARN required by the CUR 2.0
  # table_configurations BILLING_VIEW_ARN key (task 6.2). Built from the current
  # partition and account with no hardcoded values (Requirement 10.1). The
  # data.aws_partition.current and data.aws_caller_identity.current sources are
  # declared in s3.tf (task 4.1) — referenced here, not redeclared.
  # ---------------------------------------------------------------------------
  billing_view_arn = "arn:${data.aws_partition.current.partition}:billing::${data.aws_caller_identity.current.account_id}:billingview/primary"

  # ===========================================================================
  # Cost Optimization Hub (COH) column enumeration — task 7.1 / Requirement 4.1
  # ===========================================================================
  #
  # THIS LIST IS THE SINGLE AUTHORITATIVE DEFINITION OF COH COLUMN COMPLETENESS
  # for this module. AWS Data Exports SQL does NOT support `SELECT *`, so every
  # column of the COST_OPTIMIZATION_RECOMMENDATIONS table must be listed
  # explicitly here (mirrors the CUR 2.0 treatment above).
  #
  # SOURCE (verified against authoritative AWS documentation — the Data Exports
  # "table dictionary" for the Cost Optimization Hub table):
  #   - Table overview / SQL table name / table configurations / SLR:
  #       https://docs.aws.amazon.com/cur/latest/userguide/table-dictionary-cor.html
  #   - Full column dictionary (26 columns, verified verbatim):
  #       https://docs.aws.amazon.com/cur/latest/userguide/table-dictionary-cor-columns.html
  # (Documentation content was reviewed and re-expressed here for compliance
  #  with source licensing; only the literal column identifiers are reproduced.)
  #
  # The docs confirm: SQL table name = COST_OPTIMIZATION_RECOMMENDATIONS; the
  # column dictionary lists exactly the 26 columns below. All 26 are enumerated
  # (no config-gated columns exist for this table — unlike CUR's resource/split
  # families — so the full set always applies).
  #
  # VERIFICATION NOTES — non-obvious identifiers confirmed verbatim against the
  # column dictionary (do NOT "normalize" these or the export apply fails):
  #   * `recommendation_id` is all lowercase. The docs render it as
  #     `recommendation_ID`, but the Data Exports API rejects that casing
  #     (ValidationException: not a subset of COST_OPTIMIZATION_RECOMMENDATIONS).
  #     Verified against the live schema: `aws bcm-data-exports get-table`.
  #   * `tags` is a map column (map<string,string>); selecting it returns all of
  #     its key-value pairs (same pattern as CUR's `resource_tags`).
  #   * `current_resource_details` / `recommended_resource_details` are JSON
  #     STRING columns (not maps) per the dictionary — selected as-is.
  # ---------------------------------------------------------------------------
  coh_columns = [
    "account_id",
    "account_name",
    "action_type",
    "currency_code",
    "current_resource_details",
    "current_resource_summary",
    "current_resource_type",
    "estimated_monthly_cost_after_discount",
    "estimated_monthly_cost_before_discount",
    "estimated_monthly_savings_after_discount",
    "estimated_monthly_savings_before_discount",
    "estimated_savings_percentage_after_discount",
    "estimated_savings_percentage_before_discount",
    "implementation_effort",
    "last_refresh_timestamp",
    "recommendation_id", # lowercase per live get-table schema (docs show recommendation_ID; API rejects it)
    "recommendation_lookback_period_in_days",
    "recommendation_source",
    "recommended_resource_details",
    "recommended_resource_summary",
    "recommended_resource_type",
    "region",
    "resource_arn",
    "restart_needed",
    "rollback_possible",
    "tags", # map<string,string> — all tags on the recommended resource
  ]

  # ---------------------------------------------------------------------------
  # coh_query_statement — the fully-explicit SELECT over the enumerated COH
  # column set. Data Exports SQL forbids `SELECT *` (same rule as CUR), so the
  # list above is the source of column completeness. Table name is the fixed
  # COH SQL table `COST_OPTIMIZATION_RECOMMENDATIONS` (verified above).
  # ---------------------------------------------------------------------------
  coh_query_statement = "SELECT ${join(", ", local.coh_columns)} FROM COST_OPTIMIZATION_RECOMMENDATIONS"
}
