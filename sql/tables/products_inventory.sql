-- Canonical table definitions: products and inventory scoped by environment.

create table if not exists public.products (
  id uuid primary key default extensions.uuid_generate_v4(),
  store_id uuid not null,
  category_id uuid,
  environment public.fiscal_env not null default 'production',
  name text not null,
  sku text,
  price numeric(12,2) not null default 0,
  cost_price numeric(12,2),
  tax numeric(8,2) not null default 0,
  tax_country text,
  tax_code text,
  tax_name text,
  tax_type text,
  tax_rate numeric(8,2),
  status public.product_status not null default 'active',
  barcode text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  has_expiration boolean not null default false,
  secondary_price numeric(12,2),
  tertiary_price numeric(12,2),
  image_url text,
  is_deleted          boolean not null default false,
  is_visible_public   boolean not null default false,
  constraint chk_secondary_price_positive
    check (secondary_price is null or secondary_price >= 0),
  constraint chk_tertiary_price_positive
    check (tertiary_price is null or tertiary_price >= 0),
  constraint products_tax_country_check
    check (tax_country is null or btrim(tax_country) <> ''),
  constraint products_tax_code_check
    check (tax_code is null or btrim(tax_code) <> ''),
  constraint products_tax_type_check
    check (tax_type is null or tax_type in ('vat', 'exempt', 'excluded')),
  constraint products_tax_rate_range_check
    check (tax_rate is null or (tax_rate >= 0 and tax_rate <= 100)),
  constraint products_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade,
  constraint products_category_id_fkey
    foreign key (category_id) references public.categories(id) on delete set null
);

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

create table if not exists public.product_batches (
  id uuid primary key default extensions.uuid_generate_v4(),
  product_id uuid not null,
  store_id uuid not null,
  environment public.fiscal_env not null default 'production',
  quantity numeric(14,3) not null default 0,
  expiration_date timestamptz not null,
  created_at timestamptz not null default now(),
  created_by uuid not null,
  updated_at timestamptz not null default now(),
  constraint uq_product_batches_environment
    unique (product_id, store_id, environment, expiration_date),
  constraint product_batches_created_by_fkey
    foreign key (created_by) references public.employees(id),
  constraint product_batches_product_id_fkey
    foreign key (product_id) references public.products(id) on delete cascade,
  constraint product_batches_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade
);

create index if not exists idx_product_batches_store_environment_product
  on public.product_batches(store_id, environment, product_id, expiration_date);

create table if not exists public.stock_items (
  id uuid primary key default extensions.uuid_generate_v4(),
  store_id uuid not null,
  product_id uuid not null,
  environment public.fiscal_env not null default 'production',
  on_hand numeric(14,3) not null default 0,
  updated_at timestamptz not null default now(),
  constraint uq_stock_environment unique (store_id, product_id, environment),
  constraint stock_items_product_id_fkey
    foreign key (product_id) references public.products(id) on delete cascade,
  constraint stock_items_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade
);

create index if not exists idx_stock_items_store_environment_product
  on public.stock_items(store_id, environment, product_id);

create table if not exists public.stock_movements (
  id uuid primary key default extensions.uuid_generate_v4(),
  store_id uuid not null,
  product_id uuid not null,
  environment public.fiscal_env not null default 'production',
  date timestamptz not null default now(),
  type public.movement_type not null,
  quantity numeric(14,3) not null,
  unit_cost numeric(14,3),
  reason text,
  ref_table text,
  ref_id uuid,
  created_by uuid not null,
  created_at timestamptz not null default now(),
  batch_id uuid,
  constraint stock_movements_created_by_fkey
    foreign key (created_by) references public.employees(id),
  constraint stock_movements_product_id_fkey
    foreign key (product_id) references public.products(id) on delete cascade,
  constraint stock_movements_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade,
  constraint stock_movements_batch_id_fkey
    foreign key (batch_id) references public.product_batches(id) on delete set null
);

create index if not exists idx_stock_movements_store_environment_date
  on public.stock_movements(store_id, environment, date desc);

create index if not exists idx_stock_movements_store_environment_product
  on public.stock_movements(store_id, environment, product_id, date desc);
