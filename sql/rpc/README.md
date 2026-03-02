# rpc

Store canonical RPC function definitions exposed to clients.

## Canonical RPCs
- `rpc_noop.sql`: minimal test RPC.
- `create_product.sql`: defines `public.create_product_secure`, protected product creation RPC requiring `p_store_id` and `p_employee_id`.
- `create_cash_register.sql`: defines `public.create_cash_register` using actor context + plan usage helpers.
- `set_cash_register_status.sql`: defines `public.set_cash_register_status` using actor context + plan usage helpers.
- `change_cash_register_pin.sql`: defines `public.change_cash_register_pin` using actor context helper.
- `create_invitation_employee.sql`: defines `public.create_invitation_employee` with actor-context validation (`p_employee_id`) and employee plan-limit checks.
- `delete_pending_invitation_employee.sql`: defines `public.delete_pending_invitation_employee` with actor-context validation (`p_actor_employee_id`) to remove pending invitations.
- `update_employee_role.sql`: defines `public.update_employee_role` with actor-context validation (`p_actor_employee_id`) and role-change guardrails.
- `change_employee_pin.sql`: defines `public.change_employee_pin` with actor-context validation (`p_actor_employee_id`) and employee status checks.
- `set_employee_data.sql`: defines `public.set_employee_data` with actor-context validation (`p_actor_employee_id`) for employee profile updates.
- `accept_employee_invitation.sql`: defines `public.accept_employee_invitation` for invited users to accept pending invitations.
