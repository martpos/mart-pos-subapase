-- Canonical indexes: sales.

create index if not exists idx_sales_customer_id
  on public.sales(customer_id)
  where customer_id is not null;

create index if not exists idx_sales_store_environment_created_at
  on public.sales(store_id, environment, created_at desc);
