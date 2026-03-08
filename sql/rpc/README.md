# rpc

Store canonical RPC function definitions exposed to clients.

## Canonical RPCs
- `rpc_noop.sql`: minimal test RPC.
- `product/create_product.sql`: defines `public.create_product_secure`, protected product creation RPC requiring `p_store_id` and `p_employee_id`.
- `product/get_store_products.sql`: defines `public.get_store_products(p_store_id, p_search, p_product_id, p_sku, p_status, p_limit, p_offset)` auth protected (owner/admin only).
- `product/search_products.sql`: defines `public.search_products(p_store_id, p_term, p_mode)` protected by authenticated store-context helper (no role gate).
- `product/set_product_data.sql`: defines `public.set_product_data` with actor-context validation (`p_employee_id`) for product updates.
- `product/set_product_active_status.sql`: defines `public.set_product_active_status` with actor-context validation (`p_employee_id`) for product status updates.
- `product/stock_movements.sql`: defines stock movement RPCs (`create_product_stock_in`, `create_product_stock_in_with_expiration`, `create_product_stock_out`, `create_product_stock_out_from_batch`) with actor-context validation (`p_employee_id`).
- `cash_register/create_cash_register.sql`: defines `public.create_cash_register` using actor context + plan usage helpers.
- `cash_register/open_cash_session.sql`: defines `public.open_cash_session(p_cash_register_id, p_opening_cash, p_pin, p_actor_employee_id)` with actor-context validation and register PIN checks.
- `cash_register/close_cash_session.sql`: defines `public.close_cash_session(p_session_id, p_closing_cash, p_pin, p_actor_employee_id)` with actor-context validation and register PIN checks.
- `cash_register/get_pos_context.sql`: defines `public.get_pos_context(p_store_id, p_cash_register_id)` protected by authenticated store-context helper and includes `session.opened_at`.
- `cash_register/get_cash_register_session.sql`: defines `public.get_cash_register_session(p_store_id, p_cash_register_id)` protected by authenticated store-context helper, returning `session_id`, `status`, and `opened_at`.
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
- `customer/create_customer.sql`: defines `public.create_customer(..., p_actor_employee_id)` with actor-context validation.
- `customer/get_customers.sql`: defines `public.get_customers(..., p_actor_employee_id)` with actor-context validation.
- `customer/get_customer_by_id.sql`: defines `public.get_customer_by_id(p_customer_id, p_actor_employee_id)` with actor-context validation.
- `customer/set_customer_data.sql`: defines `public.set_customer_data(..., p_actor_employee_id)` with actor-context validation.
- `customer/set_customer_status.sql`: defines `public.set_customer_status(p_customer_id, p_is_active, p_actor_employee_id)` with actor-context validation (owner/admin).
- `sale/create_sale.sql`: defines `public.create_sale` overloads (requiring `p_employee_id`, optional `p_customer_id`) backed by `public.create_sale_pos`, using actor-context validation and monthly sales-plan limit enforcement.
- `sale/get_sales_by_register.sql`: defines `public.get_sales_by_register(p_cash_register_id, p_cash_session_id, p_invoice_id, p_limit, p_offset, p_actor_employee_id)` protected by actor-context helper (owner/admin only).
- `sale/get_sales_history.sql`: defines `public.get_sales_history(..., p_employee_id, p_actor_employee_id, p_limit, p_offset, p_sale_id)` ensuring `employee_name` resolves from `sales.employee_id` (sale actor), with actor-context owner/admin checks.
- `sale/get_sales_trend.sql`: defines `public.get_sales_trend(p_store_id, p_range, p_employee_id)` protected by actor-context helper (owner/admin only).
- `sale/get_monthly_sales_comparison.sql`: defines `public.get_monthly_sales_comparison(p_store_id, p_employee_id)` protected by actor-context helper (owner/admin only).
- `store/get_user_stores.sql`: defines `public.get_user_stores` with authenticated authorization for owner or any active employee role, plus employee-state checks.
- `store/get_store_by_id.sql`: defines `public.get_store_by_id(p_store_id)` with authenticated store-user authorization (owner/admin/cashier active and accepted).
- `store/update_store.sql`: defines `public.update_store(p_store_id, p_employee_id, ...)` using actor-context helper (owner only).
