# rpc

Store canonical RPC function definitions exposed to clients.

## Canonical RPCs
- `rpc_noop.sql`: minimal test RPC.
- `product/create_product.sql`: defines `public.create_product_secure`, protected product creation RPC requiring `p_store_id` and `p_employee_id`.
- `product/set_product_data.sql`: defines `public.set_product_data` with actor-context validation (`p_employee_id`) for product updates.
- `product/set_product_active_status.sql`: defines `public.set_product_active_status` with actor-context validation (`p_employee_id`) for product status updates.
- `product/stock_movements.sql`: defines stock movement RPCs (`create_product_stock_in`, `create_product_stock_in_with_expiration`, `create_product_stock_out`, `create_product_stock_out_from_batch`) with actor-context validation (`p_employee_id`).
- `cash_register/create_cash_register.sql`: defines `public.create_cash_register` using actor context + plan usage helpers.
- `cash_register/set_cash_register_data.sql`: defines `public.set_cash_register_data` with actor-context validation (`p_employee_id`) for cash-register data updates.
- `cash_register/set_cash_register_status.sql`: defines `public.set_cash_register_status` using actor context + plan usage helpers.
- `cash_register/change_cash_register_pin.sql`: defines `public.change_cash_register_pin` using actor context helper.
- `employee/create_invitation_employee.sql`: defines `public.create_invitation_employee` with actor-context validation (`p_employee_id`) and employee plan-limit checks.
- `employee/delete_pending_invitation_employee.sql`: defines `public.delete_pending_invitation_employee` with actor-context validation (`p_actor_employee_id`) to remove pending invitations.
- `employee/update_employee_role.sql`: defines `public.update_employee_role` with actor-context validation (`p_actor_employee_id`) and role-change guardrails.
- `employee/change_employee_pin.sql`: defines `public.change_employee_pin` with actor-context validation (`p_actor_employee_id`) and employee status checks.
- `employee/set_employee_status.sql`: defines `public.set_employee_status` with actor/plan helper validation and employee-limit checks on activation.
- `employee/set_employee_data.sql`: defines `public.set_employee_data` with actor-context validation (`p_actor_employee_id`) for employee profile updates.
- `employee/accept_employee_invitation.sql`: defines `public.accept_employee_invitation` for invited users to accept pending invitations.
- `sale/create_sale.sql`: defines `public.create_sale` overloads (all requiring `p_employee_id`) backed by `public.create_sale_pos`, using actor-context validation and monthly sales-plan limit enforcement.
- `sale/get_sales_history.sql`: defines `public.get_sales_history` overloads ensuring `employee_name` resolves from `sales.employee_id` (sale actor), with owner/admin access checks.
