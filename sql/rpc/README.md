# rpc

Store canonical RPC function definitions exposed to clients.

## Canonical RPCs
- `rpc_noop.sql`: minimal test RPC.
- `create_product.sql`: defines `public.create_product_secure`, protected product creation RPC requiring `p_store_id` and `p_employee_id`.
- `create_cash_register.sql`: defines `public.create_cash_register` using actor context + plan usage helpers.
- `set_cash_register_status.sql`: defines `public.set_cash_register_status` using actor context + plan usage helpers.
- `change_cash_register_pin.sql`: defines `public.change_cash_register_pin` using actor context helper.
