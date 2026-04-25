-- Canonical indexes: products and inventory.

create index if not exists idx_products_store_environment_created_at
  on public.products(store_id, environment, created_at desc);

create index if not exists idx_products_store_environment_status
  on public.products(store_id, environment, status, is_deleted);

create index if not exists idx_products_store_env_not_deleted_created_id
  on public.products(store_id, environment, created_at desc, id desc)
  where is_deleted = false;

create index if not exists idx_products_store_env_deleted_created_id
  on public.products(store_id, environment, created_at desc, id desc)
  where is_deleted = true;

create index if not exists idx_products_store_env_status_not_deleted_created_id
  on public.products(store_id, environment, status, created_at desc, id desc)
  where is_deleted = false;

create index if not exists idx_products_store_env_status_deleted_created_id
  on public.products(store_id, environment, status, created_at desc, id desc)
  where is_deleted = true;

create index if not exists idx_products_store_env_parent
  on public.products(store_id, environment, parent_product_id);

create index if not exists idx_products_store_env_kind_sellable
  on public.products(store_id, environment, product_kind, is_sellable);

create index if not exists idx_products_search_not_deleted_trgm
  on public.products
  using gin (((coalesce(name, '') || ' ' || coalesce(sku, '') || ' ' || coalesce(barcode, ''))) extensions.gin_trgm_ops)
  where is_deleted = false;

create index if not exists idx_products_search_deleted_trgm
  on public.products
  using gin (((coalesce(name, '') || ' ' || coalesce(sku, '') || ' ' || coalesce(barcode, ''))) extensions.gin_trgm_ops)
  where is_deleted = true;

create index if not exists idx_products_sku_not_deleted_trgm
  on public.products
  using gin (sku extensions.gin_trgm_ops)
  where is_deleted = false;

create index if not exists idx_products_sku_deleted_trgm
  on public.products
  using gin (sku extensions.gin_trgm_ops)
  where is_deleted = true;

create index if not exists idx_product_presentations_product_environment_active
  on public.product_presentations(product_id, environment, is_active)
  where is_deleted = false;

create index if not exists idx_product_bulk_configs_store_environment_product
  on public.product_bulk_configs(store_id, environment, product_id);

create index if not exists idx_product_batches_store_environment_product
  on public.product_batches(store_id, environment, product_id, expiration_date);

create index if not exists idx_stock_items_store_environment_product
  on public.stock_items(store_id, environment, product_id);

create index if not exists idx_stock_movements_store_environment_date
  on public.stock_movements(store_id, environment, date desc);

create index if not exists idx_stock_movements_store_environment_product
  on public.stock_movements(store_id, environment, product_id, date desc);
