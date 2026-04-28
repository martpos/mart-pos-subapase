-- Canonical table definitions: products and inventory scoped by environment.

create table if not exists public.products (
  id uuid primary key default extensions.uuid_generate_v4(),
  store_id uuid not null,
  category_id uuid,
  environment public.fiscal_env not null default 'production',
  name text not null,
  description text,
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
  is_deleted boolean not null default false,
  is_visible_public boolean not null default false,
  product_kind text not null default 'unit',
  parent_product_id uuid,
  variant_attributes jsonb not null default '{}'::jsonb,
  is_sellable boolean not null default true,
  tracks_inventory boolean not null default true,
  inventory_unit_label public.inventory_unit_label,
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
  constraint products_product_kind_check
    check (product_kind in ('unit', 'presentation', 'bulk', 'variant', 'variant_child')),
  constraint products_variant_attributes_check
    check (jsonb_typeof(variant_attributes) = 'object'),
  constraint products_parent_not_self_check
    check (parent_product_id is null or parent_product_id <> id),
  constraint products_variant_child_parent_consistency_check
    check (
      (product_kind = 'variant_child' and parent_product_id is not null)
      or (product_kind <> 'variant_child' and parent_product_id is null)
    ),
  constraint products_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade,
  constraint products_category_id_fkey
    foreign key (category_id) references public.categories(id) on delete set null,
  constraint products_parent_product_id_fkey
    foreign key (parent_product_id) references public.products(id) on delete set null
);

create table if not exists public.product_presentations (
  id uuid primary key default extensions.uuid_generate_v4(),
  store_id uuid not null,
  product_id uuid not null,
  environment public.fiscal_env not null default 'production',
  name text not null,
  description text,
  image_url text,
  sku text,
  barcode text,
  price numeric(12,2) not null default 0,
  secondary_price numeric(12,2),
  tertiary_price numeric(12,2),
  unit_factor numeric(14,3) not null default 1,
  is_sellable boolean not null default true,
  is_active boolean not null default true,
  is_deleted boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint product_presentations_name_not_empty_check
    check (btrim(name) <> ''),
  constraint product_presentations_price_positive_check
    check (price >= 0),
  constraint product_presentations_secondary_price_positive_check
    check (secondary_price is null or secondary_price >= 0),
  constraint product_presentations_tertiary_price_positive_check
    check (tertiary_price is null or tertiary_price >= 0),
  constraint product_presentations_unit_factor_positive_check
    check (unit_factor > 0),
  constraint uq_product_presentations_product_environment_name
    unique (product_id, environment, name),
  constraint product_presentations_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade,
  constraint product_presentations_product_id_fkey
    foreign key (product_id) references public.products(id) on delete cascade
);

create table if not exists public.product_bulk_configs (
  product_id uuid primary key,
  store_id uuid not null,
  environment public.fiscal_env not null default 'production',
  measure_unit_code text not null default 'unit',
  quantity_step numeric(14,3) not null default 0.001,
  min_quantity numeric(14,3) not null default 0.001,
  stock_unit_factor numeric(14,3) not null default 1,
  allows_fraction boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint product_bulk_configs_measure_unit_code_check
    check (measure_unit_code in ('unit', 'g', 'kg', 'lb', 'oz', 'ml', 'l', 'gal', 'cm', 'm')),
  constraint product_bulk_configs_quantity_step_positive_check
    check (quantity_step > 0),
  constraint product_bulk_configs_min_quantity_positive_check
    check (min_quantity > 0),
  constraint product_bulk_configs_stock_unit_factor_positive_check
    check (stock_unit_factor > 0),
  constraint product_bulk_configs_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade,
  constraint product_bulk_configs_product_id_fkey
    foreign key (product_id) references public.products(id) on delete cascade
);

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

-- RLS

alter table public.product_presentations enable row level security;

drop policy if exists tenant_read_product_presentations on public.product_presentations;
create policy tenant_read_product_presentations
on public.product_presentations
for select
to authenticated
using (public.can_access_store_scope(store_id));

drop policy if exists service_role_manage_product_presentations on public.product_presentations;
create policy service_role_manage_product_presentations
on public.product_presentations
for all
to service_role
using (true)
with check (true);

alter table public.product_bulk_configs enable row level security;

drop policy if exists tenant_read_product_bulk_configs on public.product_bulk_configs;
create policy tenant_read_product_bulk_configs
on public.product_bulk_configs
for select
to authenticated
using (public.can_access_store_scope(store_id));

drop policy if exists service_role_manage_product_bulk_configs on public.product_bulk_configs;
create policy service_role_manage_product_bulk_configs
on public.product_bulk_configs
for all
to service_role
using (true)
with check (true);
