# Team Rules (DB / RPC)

## 1) Canonical + Migration Sync
- Every object changed in `supabase/migrations/**` must also exist in canonical SQL under `sql/**`.
- If canonical file is missing, create it in the same change.
- Mapping:
  - Tables -> `sql/tables/**`
  - RPCs -> `sql/rpc/**`
  - Helpers -> `sql/helpers/**`
  - RLS -> `sql/rls/**`
  - Views -> `sql/views/**`
  - Indexes -> `sql/indexes/**`
  - Triggers -> `sql/triggers/**`

## 2) Canonical RPC Drop Rule
- In `sql/rpc/**`, each RPC file can include only its own canonical `drop function if exists` signature.
- Do not keep legacy/old-signature drops in canonical files.
- Legacy cleanup drops belong only in `supabase/migrations/**`.

## 3) No Destructive Schema Rewrite for Live Data
- For production data changes, use additive migrations (`alter table`, backfill updates, constraints).
- Do not drop/recreate tables to evolve columns when data must be preserved.

## 4) Actor Model (Auth vs POS Employee)
- `auth.uid()` validates account-level permission (who authenticated in Supabase Auth).
- POS actions are attributed to employee actor fields (for example `sales.employee_id`, `sale_items.employee_id`, `stock_movements.created_by`).
- Never attribute sale actor data to `auth.uid()` directly in sale records.

## 5) Permission Baseline for Sensitive RPCs
- Use `public.require_rpc_actor_context(...)` for actor/store validation.
- If authenticated role is `cashier`, RPCs requiring owner/admin must fail with insufficient-role error.
- RPC logic must validate store scope and active states.

## 6) Sales Limits
- Sales creation must enforce monthly plan limit from `public.get_auth_plan_usage_context(...)`.
- Limit is by number of completed sales per month, not by money amount.
- If limit is `null`, it means unlimited.

## 7) `create_sale` Contract
- Use the new flow backed by `create_sale_pos` and canonical helpers.
- Persist pricing snapshots in `sale_items`:
  - `original_price` from product list price
  - `cost` from product cost price
- Return full `public.sales` row from create sale RPCs.

## 8) `get_sales_history` Contract
- Keep only the paginated overload.
- Parameters for frontend compatibility:
  - `p_store_id`, `p_start_date`, `p_end_date`, `p_status`, `p_employee_id`, `p_limit`, `p_offset`, `p_sale_id`
- `employee_name` must resolve from `sales.employee_id` (sale actor), not from `auth.uid()`.

## 9) Semantic Errors
- Any new semantic error code added in canonical SQL must be registered in `docs/db/semantic-codes.json` in the same change.
- Do not register codes from historical snapshots in `supabase/migrations/**`.
