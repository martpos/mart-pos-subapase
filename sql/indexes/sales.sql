-- Canonical indexes: sales.

create index if not exists idx_sales_customer_id
  on public.sales(customer_id)
  where customer_id is not null;

create index if not exists idx_sales_store_environment_created_at
  on public.sales(store_id, environment, created_at desc);

create index if not exists idx_sales_store_environment_status_created_at
  on public.sales(store_id, environment, status, created_at desc);

create index if not exists idx_sales_store_environment_customer_created_at
  on public.sales(store_id, environment, customer_id, created_at desc)
  where customer_id is not null;

create index if not exists idx_sales_store_environment_employee_created_at
  on public.sales(store_id, environment, employee_id, created_at desc);

create index if not exists idx_sales_store_environment_cash_session_created_at
  on public.sales(store_id, environment, cash_session_id, created_at desc);
