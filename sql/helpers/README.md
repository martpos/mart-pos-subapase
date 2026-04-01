# helpers

Store internal functions used by triggers, views, or RPC.

## Canonical helpers
- `require_rpc_actor_context.sql`: validates auth actor (`auth.uid()`) and target POS employee (`p_employee_id`) in a store.
- `require_rpc_auth_store_context.sql`: validates authenticated auth context in a store without requiring dynamic `p_employee_id`.
- `get_auth_plan_usage_context.sql`: returns subscription limits/usage/remaining for the store business scope.
- `resolve_product_tax.sql`: resolves normalized retail product tax using `stores.country` and `fe_tributes`.
