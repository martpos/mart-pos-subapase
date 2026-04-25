# rpc

Store canonical RPC function definitions exposed to clients.

## Canonical RPCs
- `rpc_noop.sql`: minimal test RPC.
## Product kinds

Every row in `public.products` carries `product_kind ∈ {unit, presentation, bulk, variant, variant_child}` (immutable after creation). The kind declares which extension tables apply:

- `unit` — simple product. No extension tables. Row is sellable on its own.
- `presentation` — base row is sellable (the default unit); optional additional rows in `product_presentations` represent bundles / groupings with their own `unit_factor`. Stock always lives on the base row; presentation sales decrement base stock via `unit_factor`. The base row is never auto-duplicated as a synthetic presentation.
- `bulk` — base row plus one row in `product_bulk_configs` carrying `measure_unit_code` (one of `unit|g|kg|lb|oz|ml|l|gal|cm|m`), `quantity_step`, `min_quantity`, `stock_unit_factor`, `allows_fraction`.
- `variant` — head of a variant group. Row is a fully sellable product with its own price/stock (e.g. "T-Shirt Red"). Never has `parent_product_id`.
- `variant_child` — sibling variant under a `variant` parent. Row is fully sellable, has its own price/stock, and MUST set `parent_product_id` to a `variant` row. Listings expose variant children nested under the parent (never top-level).

Sale flow: when a cart line includes `presentation_id`, the sale is priced against `product_presentations` and stock is deducted using `unit_factor`. When a cart line omits `presentation_id`, the base `products` row is sold directly (no "default presentation" lookup). `variant` and `variant_child` are sold exactly like `unit` — each row has its own independent stock.

## Canonical RPCs (product domain)
- `product/create_product.sql`: defines `public.create_product_secure(...)` — creates a `product_kind = 'unit'` product. Reused internally as the base insert by the packaged / bulk / variant creators.
- `product/create_packaged_product.sql`: defines `public.create_packaged_product_secure(...)` — creates a `product_kind = 'presentation'` product. Accepts an optional `p_presentations jsonb` array; never inserts synthetic defaults. Base row is sellable as the default unit.
- `product/create_bulk_product.sql`: defines `public.create_bulk_product_secure(...)` — creates a `product_kind = 'bulk'` product plus a row in `product_bulk_configs`. Requires `p_measure_unit_code text` from the fixed catalog.
- `product/create_variant_product.sql`: defines `public.create_variant_product_secure(...)` — creates a sellable `variant` parent plus optional `variant_child` rows. Parent and children have independent stock.
- `product/update_product.sql`: defines `public.update_product_secure(...)` — updates a `unit` product's scalar fields. Fails with `PRODUCT_KIND_MISMATCH` for other kinds.
- `product/update_packaged_product.sql`: defines `public.update_packaged_product_secure(...)` — updates a `presentation` product and manages its presentations (create/update by id, soft-delete via `p_presentations_to_delete`).
- `product/update_bulk_product.sql`: defines `public.update_bulk_product_secure(...)` — updates a `bulk` product and its `product_bulk_configs` row, including the `measure_unit_code`.
- `product/update_variant_product.sql`: defines `public.update_variant_product_secure(...)` — updates a `variant` parent and manages its children (create/update by id, soft-delete via `p_children_to_delete`).
- `product/restore_variant_child.sql`: defines `public.restore_variant_child_secure(p_product_id, p_child_id, p_employee_id)` — explicitly restores one soft-deleted `variant_child` under a `variant` parent.
- `product/set_variant_child_active_status.sql`: defines `public.set_variant_child_active_status_secure(p_product_id, p_child_id, p_active, p_employee_id)` — activates/deactivates one non-deleted `variant_child` without soft-deleting it.
- `product/get_store_products.sql`: defines `public.get_store_products(...)` auth protected (owner/admin only), scoped by environment. Returns top-level rows only (filters out `variant_child`) with nested `presentations[]`, `bulk_config`, and `variant_children[]` per row.
- `product/search_products.sql`: defines `public.search_products(p_store_id, p_environment, p_term, p_mode)` protected by authenticated store-context helper (no role gate). Returns one row per top-level product (filters out `variant_child`) with nested `presentations[]`, `bulk_config`, and `variant_children[]`, matching the `get_store_products` response shape. Matches a product when the product, any non-deleted sellable presentation, or any non-deleted variant_child matches the term (or exact barcode in scan mode).
- `product/set_product_data.sql`: defines `public.set_product_data` with actor-context validation (`p_employee_id`) for product updates.
- `product/set_product_active_status.sql`: defines `public.set_product_active_status` with actor-context validation (`p_employee_id`) for product status updates.
- `product/set_product_deleted_status.sql`: defines `public.set_product_deleted_status(p_product_id, p_is_deleted, p_employee_id)` for product soft-delete toggling.
- `product/set_product_public_visibility.sql`: defines `public.set_product_public_visibility(p_product_id, p_visible, p_employee_id)` to toggle whether a product is visible on the public store page (owner/admin only).
- `product/stock_movements.sql`: defines stock movement RPCs (`create_product_stock_in`, `create_product_stock_in_with_expiration`, `create_product_stock_out`, `create_product_stock_out_from_batch`) with actor-context validation (`p_employee_id`) and mandatory `p_environment`.
- `product/get_stock_movements.sql`: defines `public.get_stock_movements(...)` for paginated stock movement history by store/environment with admin/owner access control.
- `cash_register/create_cash_register.sql`: defines `public.create_cash_register` using actor context + plan usage helpers.
- `cash_register/open_cash_session.sql`: defines `public.open_cash_session(p_cash_register_id, p_environment, p_opening_cash, p_pin, p_actor_employee_id)` with actor-context validation and register PIN checks.
- `cash_register/close_cash_session.sql`: defines `public.close_cash_session(p_session_id, p_environment, p_closing_cash, p_pin, p_actor_employee_id)` with actor-context validation and register PIN checks.
- `cash_register/get_pos_context.sql`: defines `public.get_pos_context(p_store_id, p_cash_register_id, p_environment)` protected by authenticated store-context helper and includes `session.opened_at`.
- `cash_register/get_cash_register_session.sql`: defines `public.get_cash_register_session(p_store_id, p_cash_register_id, p_environment)` protected by authenticated store-context helper, returning `session_id`, `status`, and `opened_at`.
- `cash_register/get_cash_sessions_history.sql`: defines `public.get_cash_sessions_history(p_store_id, p_environment, p_actor_employee_id, ...)` for paginated cash-session history with sales totals, payment breakdowns, expected cash, variance, and optional register/status/search filters (owner/admin only).
- `cash_register/set_cash_register_data.sql`: defines `public.set_cash_register_data` with actor-context validation (`p_employee_id`) for cash-register data updates.
- `cash_register/set_cash_register_status.sql`: defines `public.set_cash_register_status` using actor context + plan usage helpers.
- `cash_register/change_cash_register_pin.sql`: defines `public.change_cash_register_pin` using actor context helper.
- `cash_register/get_store_cash_registers.sql`: defines `public.get_store_cash_registers(p_store_id)` auth protected (owner/admin only).
- `employee/create_invitation_employee.sql`: defines `public.create_invitation_employee` with actor-context validation (`p_employee_id`) and employee plan-limit checks.
- `employee/get_store_employees.sql`: defines `public.get_store_employees(p_store_id)` auth protected (owner/admin only).
- `employee/delete_pending_invitation_employee.sql`: defines `public.delete_pending_invitation_employee` with actor-context validation (`p_actor_employee_id`) to remove pending invitations.
- `employee/update_employee_role.sql`: defines `public.update_employee_role` with actor-context validation (`p_actor_employee_id`) and role-change guardrails.
- `employee/change_employee_pin.sql`: defines `public.change_employee_pin` with actor-context validation (`p_actor_employee_id`) and employee status checks.
- `employee/set_employee_status.sql`: defines `public.set_employee_status` with actor/plan helper validation and employee-limit checks on activation.
- `employee/set_employee_data.sql`: defines `public.set_employee_data` with actor-context validation (`p_actor_employee_id`) for employee profile updates.
- `employee/accept_employee_invitation.sql`: defines `public.accept_employee_invitation` for invited users to accept pending invitations.
- `customer/create_customer.sql`: defines `public.create_customer(..., p_actor_employee_id, p_environment, ...)` with actor-context validation, using the multi-country fiscal contract scoped by environment.
- `customer/get_customers.sql`: defines `public.get_customers(p_store_id, p_environment, ..., p_actor_employee_id)` with actor-context validation and environment-scoped listing.
- `customer/get_customer_by_id.sql`: defines `public.get_customer_by_id(p_customer_id, p_environment, p_actor_employee_id)` with actor-context validation and environment-scoped lookup.
- `customer/set_customer_data.sql`: defines `public.set_customer_data(p_customer_id, p_actor_employee_id, p_environment, ...)` with actor-context validation and environment-scoped updates.
- `customer/set_customer_status.sql`: defines `public.set_customer_status(p_customer_id, p_environment, p_is_active, p_actor_employee_id)` with actor-context validation (owner/admin).
- `sale/create_sale.sql`: defines `public.create_sale_pos(...)` as the canonical sale-creation RPC, using actor-context validation and monthly sales-plan limit enforcement while resolving simple, packaged, bulk, and variant-child items into stock-unit deductions and snapshotting the store timezone into `sales.sale_timezone`.
- `sale/get_sale_by_id_or_number.sql`: defines `public.get_sale_by_id_or_number(p_store_id, p_environment, p_sale_id, p_sale_number, p_actor_employee_id)` to fetch one sale detail inside one environment, including `sale_timezone`.
- `sale/get_sales_by_register.sql`: defines `public.get_sales_by_register(p_cash_register_id, p_environment, p_cash_session_id, p_invoice_id, p_limit, p_offset, p_actor_employee_id)` protected by actor-context helper (owner/admin only), including `sale_timezone`.
- `sale/get_sales_history.sql`: defines `public.get_sales_history(p_store_id, p_environment, ..., p_employee_id, p_actor_employee_id, p_limit, p_offset, p_sale_id, p_search)` ensuring all history queries stay within one environment and returning `sale_timezone`.
- `sale/get_sales_trend.sql`: defines `public.get_sales_trend(p_store_id, p_environment, p_range, p_employee_id)` protected by actor-context helper (owner/admin only).
- `sale/get_monthly_sales_comparison.sql`: defines `public.get_monthly_sales_comparison(p_store_id, p_environment, p_employee_id)` protected by actor-context helper (owner/admin only).
- `store/create_business_account.sql`: defines `public.create_business_account(...)` to create the owner business, primary store, owner employee, and main cash register, including store locale/location fields (`timezone`, `locale`, `postal_code`, `continent`, `region`, `latitude`, `longitude`).
- `store/check_store_public_slug_available.sql`: defines `public.check_store_public_slug_available(p_slug, p_store_id)` to validate whether a public storefront slug is available, optionally excluding the current store.
- `store/get_my_store_public_profile.sql`: defines `public.get_my_store_public_profile(p_store_id)` to fetch the authenticated store's public profile draft/settings for owner-admin management flows.
- `store/get_public_store_by_slug.sql`: defines `public.get_public_store_by_slug(p_slug)` for anon/public storefront lookup by slug, returning public business/store profile data.
- `store/get_public_store_products.sql`: defines `public.get_public_store_products(p_slug, p_search, p_category_id, p_limit, p_offset)` for public storefront product listing with pagination and public visibility filters.
- `store/get_user_stores.sql`: defines `public.get_user_stores` with authenticated authorization for owner or any active employee role, plus employee-state checks.
- `store/get_store_by_id.sql`: defines `public.get_store_by_id(p_store_id)` with authenticated store-user authorization (owner/admin/cashier active and accepted), returning store profile fields including `city`.
- `store/get_store_business_overview.sql`: defines `public.get_store_business_overview(p_store_id)` to return onboarding/business overview metrics for `sandbox` and `live`, plus `recommended_environment` and `can_switch_to_live`.
- `store/update_store.sql`: defines `public.update_store(p_store_id, p_employee_id, ..., p_city, p_currency_code)` using actor-context helper (owner only).
- `store/get_plan_usage.sql`: defines `public.get_plan_usage(p_employee_id)` to return billing usage/limits/overages for the authenticated employee scope, including `usage.customers`.
- `store/upsert_store_public_profile.sql`: defines `public.upsert_store_public_profile(...)` to create or update the public storefront profile, contact data, location copy, social links, and business hours for one store.
- `fiscal/fiscal_get_active_numbering_range.sql`: defines `public.fiscal_get_active_numbering_range(p_store_id, p_environment, p_document_type_code, p_provider)` to resolve the active numbering range for a store/provider/environment scope.
- `fiscal/fiscal_create_invoice_draft.sql`: defines `public.fiscal_create_invoice_draft(p_store_id, p_sale_id, p_environment, p_provider)` to create fiscal invoice draft and freeze provider-neutral customer/company snapshots.
- `fiscal/fiscal_mark_invoice_submitted.sql`: defines `public.fiscal_mark_invoice_submitted(p_invoice_id, p_request_payload)` to mark invoice submission.
- `fiscal/fiscal_mark_invoice_validated.sql`: defines `public.fiscal_mark_invoice_validated(...)` to persist successful Factus invoice validation response.
- `fiscal/fiscal_mark_invoice_failed.sql`: defines `public.fiscal_mark_invoice_failed(...)` to persist invoice submission failure.
- `fiscal/fiscal_create_credit_note_draft.sql`: defines `public.fiscal_create_credit_note_draft(...)` to create draft credit note from a validated invoice.
- `fiscal/fiscal_mark_credit_note_submitted.sql`: defines `public.fiscal_mark_credit_note_submitted(p_credit_note_id, p_request_payload)` to mark credit-note submission.
- `fiscal/fiscal_mark_credit_note_validated.sql`: defines `public.fiscal_mark_credit_note_validated(...)` to persist successful credit-note validation response.
- `fiscal/fiscal_mark_credit_note_failed.sql`: defines `public.fiscal_mark_credit_note_failed(...)` to persist credit-note submission failure.
- `fiscal/get_store_fiscal_profile.sql`: defines `public.get_store_fiscal_profile(p_store_id, p_environment, p_provider)` to fetch one store fiscal profile per environment/provider and actor context (owner/admin).
- `fiscal/get_public_sale_by_number_or_cufe.sql`: defines `public.get_public_sale_by_number_or_cufe(p_query)` for public invoice lookup against production sales only, returning public sale data including `sale_timezone`, items, DIAN readiness flags, and public action booleans.
- `fiscal/create_store_fiscal_profile.sql`: defines `public.create_store_fiscal_profile(...)` to create a store fiscal profile with the multi-country core contract (`country_code`, `tax_id`, `country_fiscal_data`) plus provider/environment scope (owner/admin only).
- `fiscal/set_store_fiscal_profile_data.sql`: defines `public.set_store_fiscal_profile_data(...)` to update a store fiscal profile and its country-specific fiscal data without country-specific legacy fields (owner/admin only).
- `fiscal/set_store_fiscal_provider_account.sql`: defines `public.set_store_fiscal_provider_account(...)` to upsert per-store/provider/environment provider accounts without returning secrets.
- `fiscal/get_store_fiscal_provider_account.sql`: defines `public.get_store_fiscal_provider_account(...)` to fetch masked provider-account metadata for owner/admin settings flows.
- `fiscal/clear_store_fiscal_provider_account.sql`: defines `public.clear_store_fiscal_provider_account(...)` to remove one provider account scope and clear its token cache.
- `fiscal/resolve_store_fiscal_provider_context.sql`: defines `public.resolve_store_fiscal_provider_context(...)` for server-only resolution of store/provider/environment fiscal credentials, profile, and token cache.
- `fiscal/get_fiscal_setup_status.sql`: defines `public.get_fiscal_setup_status(p_store_id, p_environment, p_provider)` to return a readiness summary for fiscal operations, including profile, credentials, numbering ranges, and computed `is_ready`.
- `fiscal/get_fe_tributes.sql`: defines `public.get_fe_tributes(p_country_code, p_search, p_limit, p_offset)` for paginated tribute catalog lookups in UI.
- `fiscal/get_fe_measure_units.sql`: defines `public.get_fe_measure_units(p_country_code, p_search, p_limit, p_offset)` for paginated measure-unit catalog lookups in UI.
- `fiscal/get_fe_reference_codes.sql`: defines `public.get_fe_reference_codes(p_country_code, p_category, p_search, p_limit, p_offset)` for paginated generic reference-code catalog lookups in UI.
- `fiscal/upsert_fe_tributes.sql`: defines `public.upsert_fe_tributes(p_country_code, p_rows)` to bulk upsert tribute reference catalogs per country.
- `fiscal/upsert_fe_measure_units.sql`: defines `public.upsert_fe_measure_units(p_country_code, p_rows)` to bulk upsert measure-unit reference catalogs per country.
- `fiscal/upsert_fe_reference_codes.sql`: defines `public.upsert_fe_reference_codes(p_country_code, p_category, p_rows)` to bulk upsert generic reference-code catalogs per country/category.
- `fiscal/upsert_fe_municipalities.sql`: defines `public.upsert_fe_municipalities(p_country_code, p_rows)` to bulk upsert municipalities catalog by country.
- `fiscal/get_fe_municipalities.sql`: defines `public.get_fe_municipalities(p_country_code, p_search, p_limit, p_offset)` for paginated municipality lookups in UI.
- `fiscal/upsert_store_numbering_ranges.sql`: defines `public.upsert_store_numbering_ranges(p_store_id, p_environment, p_ranges, p_provider)` to persist numbering ranges per store/provider/environment.
- `fiscal/get_store_numbering_ranges.sql`: defines `public.get_store_numbering_ranges(...)` for paginated range listing by store/provider/environment/document status.
- `fiscal/get_electronic_invoices.sql`: defines `public.get_electronic_invoices(...)` for paginated electronic-invoice listing with status/environment filters and search by invoice/CUFE/sale/error/customer/cashier (including `sale_number`) plus sale context (employee, payment method, totals, `sale_timezone`, register name, item quantity sum).
- `fiscal/set_store_numbering_range_active.sql`: defines `public.set_store_numbering_range_active(...)` to activate one range and deactivate others for same store/provider/environment/document type.
- `fiscal/upsert_store_provider_token.sql`: defines `public.upsert_store_provider_token(...)` to persist provider tokens per store/provider/environment (service-role only).
- `fiscal/get_store_provider_token.sql`: defines `public.get_store_provider_token(...)` to fetch token metadata/content for backend orchestration (service-role only).
- `fiscal/clear_store_provider_token.sql`: defines `public.clear_store_provider_token(...)` to clear token values after revocation/errors (service-role only).
- `support/submit_report.sql`: defines `public.submit_report(p_type, p_title, p_description, p_store_id, p_mood, p_metadata)` for authenticated users to submit bug reports or feedback.
- `support/get_my_reports.sql`: defines `public.get_my_reports(p_cursor, p_limit)` to list the authenticated user's own reports with keyset pagination.
- `support/update_report_status.sql`: defines `public.update_report_status(p_report_id, p_status)` to update a user report status (service-role only).
