-- Canonical indexes: sale items.

create index if not exists idx_sale_items_sale_environment
  on public.sale_items(sale_id, environment);

create index if not exists idx_sale_items_store_environment_product_created_at
  on public.sale_items(store_id, environment, product_id, created_at desc)
  where product_id is not null;

create index if not exists idx_sale_items_store_environment_employee_created_at
  on public.sale_items(store_id, environment, employee_id, created_at desc);
