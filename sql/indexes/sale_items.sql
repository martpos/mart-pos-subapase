-- Canonical indexes: sale items.

create index if not exists idx_sale_items_sale_environment
  on public.sale_items(sale_id, environment);
