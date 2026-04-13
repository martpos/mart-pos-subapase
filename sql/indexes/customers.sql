-- Canonical indexes: customers.

create index if not exists idx_customers_store_created_at
  on public.customers(store_id, environment, created_at desc);

create index if not exists idx_customers_store_is_active
  on public.customers(store_id, environment, is_active);

create index if not exists idx_customers_store_full_name
  on public.customers(store_id, environment, lower(full_name));

create index if not exists idx_customers_store_is_fiscal_complete
  on public.customers(store_id, environment, is_fiscal_complete);

create index if not exists idx_customers_store_fiscal_name
  on public.customers(store_id, environment, lower(coalesce(legal_name, full_name)));
