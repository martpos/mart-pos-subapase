# Performance Review

This inventory defines the minimum performance review for a production-ready MartPOS database.

## Review Rules

- Run reviews against staging or a safe production-like clone.
- Use `EXPLAIN (ANALYZE, BUFFERS)` for heavy reads and write paths when safe.
- Record table sizes or estimated row counts when interpreting query plans.
- Review supporting indexes in canonical SQL, not only in migrations.

## Critical RPC / Query Inventory

| Priority | Domain | RPC / Query | Why critical | Review status | Index review |
|---|---|---|---|---|---|
| P0 | Sales | `public.create_sale(...)` | Revenue path, inventory mutation, fiscal coupling | pending | pending |
| P0 | Sales | `public.get_sales_history(...)` | Main reporting surface | pending | pending |
| P0 | Sales | `public.get_sale_by_id_or_number(...)` | Operator lookup path | pending | pending |
| P0 | POS | `public.get_pos_context(...)` | POS session bootstrap | pending | pending |
| P0 | POS | `public.get_cash_register_session(...)` | Active register/session checks | pending | pending |
| P1 | Inventory | `public.search_products(...)` | High-frequency POS lookup | pending | pending |
| P1 | Inventory | `public.get_store_products(...)` | Catalog management listing | pending | pending |
| P1 | Inventory | `public.get_stock_movements(...)` | Stock auditability | pending | pending |
| P1 | Analytics | `public.get_sales_trend_events(...)` | Dashboard chart source | pending | pending |
| P1 | Analytics | `public.get_top_selling_products(...)` | Dashboard summary | pending | pending |
| P1 | Analytics | `public.get_employee_sales_comparison(...)` | Dashboard / staff analytics | pending | pending |
| P1 | Analytics | `public.get_low_stock_products(...)` | Inventory alerts | pending | pending |
| P1 | Fiscal | `public.get_electronic_invoices(...)` | Fiscal ops visibility | pending | pending |
| P1 | Fiscal | draft/mark invoice RPCs | Document lifecycle | pending | pending |

## Expected Index Families

These are the first index families that should be reviewed and made canonical where needed:

- `sales(store_id, environment, status, created_at)`
- `sales(store_id, environment, employee_id, created_at)`
- `sale_items(sale_id)`
- `sale_items(product_id)`
- `products(store_id, environment, status, is_deleted)`
- `stock_items(store_id, environment, product_id)` if the table exists in schema
- `stock_movements(store_id, environment, product_id, created_at)`
- fiscal document tables by `store_id`, status, provider identifiers, and timestamps

## Output Required Per Review

For each high-priority RPC:
- representative query plan
- identified bottleneck
- decision: add index / rewrite query / accept current shape
- linked migration and canonical index file if changed

## Evidence Log

| Date | Reviewer | Scope | Result | Evidence |
|---|---|---|---|---|
| 2026-04-12 | Codex | Inventory baseline only | Pending execution review | This file |
