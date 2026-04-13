-- Canonical indexes: employees.

create unique index if not exists uq_employee_user_store_not_null
  on public.employees(auth_user_id, store_id)
  where auth_user_id is not null;
