# DB Release Notes

This file tracks database-facing contract changes consumed by clients.

## Entry Template

- Date: YYYY-MM-DD
- Scope: migration / rpc / helper
- Summary: short description
- Semantic Catalog Version: v<semantic-codes.json.version>
- Semantic Codes:
  - Added: CODE_A, CODE_B
  - Changed: CODE_C (old behavior -> new behavior)
  - Removed: CODE_D
- Notes: compatibility, rollout or frontend impact

## 2026-03-02

## 2026-04-11

- Date: 2026-04-11
- Scope: migration / rpc / store
- Summary: replace legacy `create_business` canonical onboarding RPC with `create_business_account` and extend it with store locale/location parameters.
- Semantic Catalog Version: v4
- Semantic Codes:
  - Added: none
  - Changed: none
  - Removed: none
- Notes: canonical onboarding path is now `public.create_business_account`; `public.create_business` was removed from canonical SQL and dropped by migration because it depended on the legacy `plans/subscriptions` flow.

- Date: 2026-04-11
- Scope: migration / rpc / sales
- Summary: persist `sales.sale_timezone` as a store-timezone snapshot at sale creation and expose it in sale-returning RPCs.
- Semantic Catalog Version: v4
- Semantic Codes:
  - Added: none
  - Changed: none
  - Removed: none
- Notes: new sales snapshot field is backfilled from current `stores.timezone` for existing rows; `create_sale_pos` now stores `sale_timezone`, sale detail/history/register/public/fiscal listing RPCs now return it, and legacy `create_sale` overloads were dropped.

- Date: 2026-03-02
- Scope: docs / ci
- Summary: enforce semantic code catalog consistency in CI and formalize release-note version tracking.
- Semantic Catalog Version: v1
- Semantic Codes:
  - Added: none
  - Changed: none
  - Removed: none
- Notes: PRs now fail if SQL introduces `raise exception 'CODE'` not registered in `docs/db/semantic-codes.json`.

## 2026-03-08

- Date: 2026-03-08
- Scope: migration / rpc / helper / rls
- Summary: add fiscal Colombia module for Factus (tables, RPC lifecycle, RLS and seed reference catalogs).
- Semantic Catalog Version: v2
- Semantic Codes:
  - Added: FISCAL_SALE_NOT_FOUND, FISCAL_PROFILE_NOT_FOUND, FISCAL_NUMBERING_RANGE_NOT_FOUND, FISCAL_INVOICE_NOT_FOUND, FISCAL_INVOICE_ALREADY_EXISTS_FOR_SALE, FISCAL_INVOICE_NOT_VALIDATED, FISCAL_CREDIT_NOTE_NOT_FOUND, SESSION_ALREADY_OPEN, SESSION_ALREADY_CLOSED, PIN_REQUIRED, PIN_INVALID
  - Changed: none
  - Removed: none
- Notes: fiscal writes are service-role only; authenticated users have tenant-scoped read access on fiscal documents.

- Date: 2026-03-08
- Scope: migration / customers / rpc
- Summary: evolve `public.customers` with Colombia fiscal attributes, compatibility fallbacks, and fiscal completeness trigger.
- Semantic Catalog Version: v2
- Semantic Codes:
  - Added: none
  - Changed: none
  - Removed: none
- Notes: keeps POS legacy fields (`document_id`, `full_name`, `email`, `phone`) while fiscal RPC reads prefer new columns with fallback to legacy values.

- Date: 2026-03-08
- Scope: rpc / settings
- Summary: add store fiscal profile RPCs for create, update and fetch flows from frontend settings.
- Semantic Catalog Version: v2
- Semantic Codes:
  - Added: FISCAL_PROFILE_ALREADY_EXISTS
  - Changed: none
  - Removed: none
- Notes: RPCs are owner/admin only, validated through `require_rpc_auth_store_context`.

- Date: 2026-03-08
- Scope: rpc / customers
- Summary: extend `create_customer` to accept fiscal optional attributes at creation time.
- Semantic Catalog Version: v2
- Semantic Codes:
  - Added: none
  - Changed: none
  - Removed: none
- Notes: previous positional calls remain compatible via default parameters.

- Date: 2026-03-08
- Scope: rpc / fiscal-sync
- Summary: add fiscal sync RPCs for municipalities, store numbering ranges, and server-only Factus token persistence.
- Semantic Catalog Version: v2
- Semantic Codes:
  - Added: none
  - Changed: none
  - Removed: none
- Notes: token RPCs are service-role only; range/municipality sync is persisted in local tables; setup/readiness and active-range management RPCs were added for settings frontend flow.

- Date: 2026-03-08
- Scope: migration / customers / rpc
- Summary: remove legacy `customers.document_id` and `customers.address`, and align customer/fiscal RPCs to use only fiscal document fields.
- Semantic Catalog Version: v2
- Semantic Codes:
  - Added: none
  - Changed: none
  - Removed: none
- Notes: frontend must stop sending/reading `document_id` and `address` in customer contracts.

- Date: 2026-03-08
- Scope: migration / customers / rpc
- Summary: restore `customers.address` while keeping `document_id` removed from model and RPC contracts.
- Semantic Catalog Version: v2
- Semantic Codes:
  - Added: none
  - Changed: none
  - Removed: none
- Notes: frontend should send/read `address` again; keep using fiscal `document_number` + `document_type_code` (no `document_id`).

- Date: 2026-03-08
- Scope: migration / rpc / fiscal
- Summary: add paginated fiscal RPC to list electronic invoices with frontend filters and totals metadata.
- Semantic Catalog Version: v2
- Semantic Codes:
  - Added: none
  - Changed: none
  - Removed: none
- Notes: new `get_electronic_invoices` supports store/environment/status/search/date filters and returns `total_count` for pagination.

- Date: 2026-03-29
- Scope: migration / rpc / fiscal / credentials
- Summary: add store-scoped fiscal credentials and align fiscal profile, numbering, and token cache with `store + provider + environment`.
- Semantic Catalog Version: v3
- Semantic Codes:
  - Added: `FISCAL_CREDENTIALS_NOT_FOUND`
  - Changed: none
  - Removed: none
- Notes: adds `store_fiscal_credentials`, server-only context resolution, token cache by store/provider/environment, and readiness checks that now require active credentials.

- Date: 2026-03-09
- Scope: migration / rpc / fiscal
- Summary: extend `get_electronic_invoices` with sale context fields and item quantity aggregation.
- Semantic Catalog Version: v2
- Semantic Codes:
  - Added: none
  - Changed: none
  - Removed: none
- Notes: response now includes `sale_employee_name`, `sale_payment_method`, `sale_subtotal`, `sale_total`, `cash_register_name`, and `total_items_quantity`.

- Date: 2026-03-09
- Scope: migration / rpc / fiscal / table
- Summary: persist `sale_number` on `electronic_invoices` and extend invoice-list filters/search for frontend.
- Semantic Catalog Version: v2
- Semantic Codes:
  - Added: none
  - Changed: none
  - Removed: none
- Notes: `electronic_invoices.sale_number` is backfilled from `sales.invoice_id`; `get_electronic_invoices` supports explicit `p_status` filter and unified `p_search` by invoice/CUFE/sale/error/customer/cashier (including `sale_number`).

- Date: 2026-03-09
- Scope: migration / rpc / sales-history
- Summary: extend `get_sales_history` response with `sale_number` and additional sale details.
- Semantic Catalog Version: v2
- Semantic Codes:
  - Added: none
  - Changed: none
  - Removed: none
- Notes: response now includes `sale_number` (`sales.invoice_id`), customer/session fields, payment amounts, currency, refund/offline flags, and notes for richer frontend history tables.

- Date: 2026-03-09
- Scope: migration / rpc / sale
- Summary: add `get_sale_by_id_or_number` to fetch one sale by UUID or sale number for detail screens.
- Semantic Catalog Version: v2
- Semantic Codes:
  - Added: none
  - Changed: none
  - Removed: none
- Notes: RPC returns `found` flag, `has_electronic_invoice` boolean, sale header, `sale_items`, and linked electronic invoice metadata (`cufe`, `reference_code`, etc.) when present.

- Date: 2026-03-09
- Scope: migration / rpc / fiscal-public
- Summary: add `get_public_sale_by_number_or_cufe` for public `/sale/:query` lookup by sale number or CUFE.
- Semantic Catalog Version: v2
- Semantic Codes:
  - Added: none
  - Changed: none
  - Removed: none
- Notes: RPC is executable by `anon` and returns only public sale/invoice data, `has_electronic_invoice`, `has_dian_data`, `items`, and UI action flags (`can_download_pdf`, `can_copy_cufe`, `can_view_dian`).

- Date: 2026-03-09
- Scope: migration / rpc / sales-history
- Summary: extend `get_sales_history` with fiscal summary fields per sale row.
- Semantic Catalog Version: v2
- Semantic Codes:
  - Added: none
  - Changed: none
  - Removed: none
- Notes: each row now includes `has_electronic_invoice`, `electronic_invoice_status`, and `cufe` to link operational history with fiscal status in UI tables.

- Date: 2026-03-09
- Scope: migration / rpc / sales-history
- Summary: add free-text search support to `get_sales_history`.
- Semantic Catalog Version: v2
- Semantic Codes:
  - Added: none
  - Changed: none
  - Removed: none
- Notes: new `p_search` allows searching by sale id, sale number, electronic invoice number/reference/CUFE, customer name/email, and cashier name.

- Date: 2026-03-11
- Scope: migration / rpc / billing
- Summary: add canonical `get_plan_usage` and include customer usage in plan counters.
- Semantic Catalog Version: v2
- Semantic Codes:
  - Added: none
  - Changed: none
  - Removed: none
- Notes: `usage` now includes `customers`, and `overages` evaluates customer limit using `entitlements.limits.customers`.

- Date: 2026-03-31
- Scope: migration / rpc / helper / products
- Summary: normalize product tax persistence by store country and tribute catalog, adding localized tax validation for create/update flows.
- Semantic Catalog Version: v4
- Semantic Codes:
  - Added: STORE_COUNTRY_REQUIRED, INVALID_TAX_CODE, UNSUPPORTED_TAX_CODE_FOR_RETAIL, INVALID_TAX_TYPE, TAX_RATE_MANUAL_REQUIRED, INVALID_TAX_RATE, TAX_RATE_OUT_OF_RANGE
  - Changed: none
  - Removed: none
- Notes: `products` now persists `tax_country`, `tax_code`, `tax_name`, `tax_type`, and `tax_rate`; `products.tax` remains as compatibility alias synced from normalized rate.
