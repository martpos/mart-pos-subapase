-- Migration: add extended product models (packaged, bulk, variants)
-- Adds additive schema support and updates canonical RPCs.

alter table public.products
  add column if not exists product_kind text not null default 'simple',
  add column if not exists parent_product_id uuid,
  add column if not exists variant_attributes jsonb not null default '{}'::jsonb,
  add column if not exists is_sellable boolean not null default true,
  add column if not exists tracks_inventory boolean not null default true,
  add column if not exists inventory_unit_label text;

update public.products
set product_kind = coalesce(nullif(product_kind, ''), 'simple'),
    variant_attributes = coalesce(variant_attributes, '{}'::jsonb),
    is_sellable = coalesce(is_sellable, true),
    tracks_inventory = coalesce(tracks_inventory, true),
    inventory_unit_label = coalesce(nullif(btrim(inventory_unit_label), ''), 'unit')
where product_kind is null
   or variant_attributes is null
   or is_sellable is null
   or tracks_inventory is null
   or inventory_unit_label is null
   or btrim(coalesce(inventory_unit_label, '')) = '';

alter table public.products
  drop constraint if exists products_product_kind_check,
  drop constraint if exists products_variant_attributes_check,
  drop constraint if exists products_parent_not_self_check,
  drop constraint if exists products_variant_parent_sellable_check,
  drop constraint if exists products_variant_parent_inventory_check,
  drop constraint if exists products_variant_child_parent_check,
  drop constraint if exists products_parent_product_id_fkey;

alter table public.products
  add constraint products_product_kind_check
    check (product_kind in ('simple', 'bulk', 'variant_parent', 'variant_child')),
  add constraint products_variant_attributes_check
    check (jsonb_typeof(variant_attributes) = 'object'),
  add constraint products_parent_not_self_check
    check (parent_product_id is null or parent_product_id <> id),
  add constraint products_variant_parent_sellable_check
    check (product_kind <> 'variant_parent' or is_sellable = false),
  add constraint products_variant_parent_inventory_check
    check (product_kind <> 'variant_parent' or tracks_inventory = false),
  add constraint products_variant_child_parent_check
    check (product_kind <> 'variant_child' or parent_product_id is not null),
  add constraint products_parent_product_id_fkey
    foreign key (parent_product_id) references public.products(id) on delete set null;

alter table public.sale_items
  add column if not exists product_presentation_id uuid,
  add column if not exists quantity_in_stock_unit numeric(14,3) not null default 1,
  add column if not exists sale_unit_label text,
  add column if not exists unit_factor numeric(14,3) not null default 1,
  add column if not exists product_kind text not null default 'simple',
  add column if not exists variant_snapshot jsonb;

update public.sale_items
set product_presentation_id = product_presentation_id,
    quantity_in_stock_unit = coalesce(quantity_in_stock_unit, quantity),
    sale_unit_label = coalesce(nullif(btrim(sale_unit_label), ''), 'unit'),
    unit_factor = coalesce(unit_factor, 1),
    product_kind = coalesce(nullif(product_kind, ''), 'simple'),
    variant_snapshot = variant_snapshot
where quantity_in_stock_unit is null
   or sale_unit_label is null
   or btrim(coalesce(sale_unit_label, '')) = ''
   or unit_factor is null
   or product_kind is null
   or btrim(coalesce(product_kind, '')) = '';

alter table public.sale_items
  drop constraint if exists sale_items_quantity_in_stock_unit_check,
  drop constraint if exists sale_items_unit_factor_check,
  drop constraint if exists sale_items_product_kind_check,
  drop constraint if exists sale_items_variant_snapshot_check,
  drop constraint if exists sale_items_product_presentation_id_fkey;

alter table public.sale_items
  add constraint sale_items_quantity_in_stock_unit_check check (quantity_in_stock_unit > 0),
  add constraint sale_items_unit_factor_check check (unit_factor > 0),
  add constraint sale_items_product_kind_check check (product_kind in ('simple', 'bulk', 'variant_parent', 'variant_child')),
  add constraint sale_items_variant_snapshot_check check (variant_snapshot is null or jsonb_typeof(variant_snapshot) = 'object');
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
  is_deleted boolean not null default false,
  is_visible_public boolean not null default false,
  product_kind text not null default 'simple',
  parent_product_id uuid,
  variant_attributes jsonb not null default '{}'::jsonb,
  is_sellable boolean not null default true,
  tracks_inventory boolean not null default true,
  inventory_unit_label text,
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
    check (product_kind in ('simple', 'bulk', 'variant_parent', 'variant_child')),
  constraint products_variant_attributes_check
    check (jsonb_typeof(variant_attributes) = 'object'),
  constraint products_parent_not_self_check
    check (parent_product_id is null or parent_product_id <> id),
  constraint products_variant_parent_sellable_check
    check (product_kind <> 'variant_parent' or is_sellable = false),
  constraint products_variant_parent_inventory_check
    check (product_kind <> 'variant_parent' or tracks_inventory = false),
  constraint products_variant_child_parent_check
    check (product_kind <> 'variant_child' or parent_product_id is not null),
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
  sku text,
  barcode text,
  price numeric(12,2) not null default 0,
  secondary_price numeric(12,2),
  tertiary_price numeric(12,2),
  unit_factor numeric(14,3) not null default 1,
  is_default boolean not null default false,
  is_active boolean not null default true,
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
  measure_unit_country_code text not null default 'CO',
  measure_unit_id integer not null,
  quantity_step numeric(14,3) not null default 0.001,
  min_quantity numeric(14,3) not null default 0.001,
  stock_unit_factor numeric(14,3) not null default 1,
  allows_fraction boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint product_bulk_configs_quantity_step_positive_check
    check (quantity_step > 0),
  constraint product_bulk_configs_min_quantity_positive_check
    check (min_quantity > 0),
  constraint product_bulk_configs_stock_unit_factor_positive_check
    check (stock_unit_factor > 0),
  constraint product_bulk_configs_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade,
  constraint product_bulk_configs_product_id_fkey
    foreign key (product_id) references public.products(id) on delete cascade,
  constraint product_bulk_configs_measure_unit_fkey
    foreign key (measure_unit_country_code, measure_unit_id)
    references public.fe_measure_units(country_code, id)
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

alter table public.sale_items
  add constraint sale_items_product_presentation_id_fkey
    foreign key (product_presentation_id) references public.product_presentations(id) on delete set null;
-- Canonical table definition: sale line items.

create table if not exists public.sale_items (
  id uuid primary key default extensions.uuid_generate_v4(),
  sale_id uuid not null,
  store_id uuid not null,
  environment public.fiscal_env not null default 'production',
  product_id uuid,
  product_presentation_id uuid,
  employee_id uuid not null,
  name text not null,
  quantity numeric(14,3) not null,
  quantity_in_stock_unit numeric(14,3) not null default 1,
  sale_unit_label text,
  unit_factor numeric(14,3) not null default 1,
  product_kind text not null default 'simple',
  variant_snapshot jsonb,
  original_price numeric(14,2) not null,
  cost numeric(14,2) not null,
  unit_price numeric(14,2) not null,
  discount_amount numeric(14,2) not null default 0,
  tax_amount numeric(14,2) not null default 0,
  created_at timestamptz not null default now(),
  constraint sale_items_quantity_check check (quantity > 0),
  constraint sale_items_quantity_in_stock_unit_check check (quantity_in_stock_unit > 0),
  constraint sale_items_unit_factor_check check (unit_factor > 0),
  constraint sale_items_product_kind_check check (product_kind in ('simple', 'bulk', 'variant_parent', 'variant_child')),
  constraint sale_items_variant_snapshot_check check (variant_snapshot is null or jsonb_typeof(variant_snapshot) = 'object'),
  constraint sale_items_employee_id_fkey
    foreign key (employee_id) references public.employees(id),
  constraint sale_items_product_id_fkey
    foreign key (product_id) references public.products(id),
  constraint sale_items_product_presentation_id_fkey
    foreign key (product_presentation_id) references public.product_presentations(id) on delete set null,
  constraint sale_items_sale_id_fkey
    foreign key (sale_id) references public.sales(id) on delete cascade,
  constraint sale_items_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade
);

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
  on public.product_presentations(product_id, environment, is_active, is_default);

create unique index if not exists uq_product_presentations_default_per_product
  on public.product_presentations(product_id, environment)
  where is_default = true;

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

-- Canonical RPC: create simple product with mandatory employee session context.
-- NOTE: migration is responsible for dropping legacy overloads.

drop function if exists public.create_product_secure(
  uuid,
  uuid,
  public.fiscal_env,
  text,
  text,
  numeric,
  numeric,
  numeric,
  numeric,
  text,
  text,
  uuid,
  text,
  boolean,
  numeric,
  boolean
);

create or replace function public.create_product_secure(
  p_store_id          uuid,
  p_employee_id       uuid,
  p_environment       public.fiscal_env,
  p_name              text,
  p_sku               text    default null,
  p_price             numeric default 0,
  p_secondary_price   numeric default null,
  p_tertiary_price    numeric default null,
  p_cost_price        numeric default null,
  p_tax_code          text    default null,
  p_tax_type          text    default null,
  p_category_id       uuid    default null,
  p_barcode           text    default null,
  p_has_expiration    boolean default false,
  p_tax_rate_manual   numeric default null,
  p_is_visible_public boolean default false
) returns setof public.products
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_plan_ctx jsonb;
  v_max_products int;
  v_total_products int;
  v_sandbox_total_products int;
  v_sandbox_products_limit int;
  v_category public.categories;
  v_product_tax record;
begin
  if p_store_id is null or p_employee_id is null or p_environment is null then
    raise exception 'BAD_REQUEST';
  end if;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);
  v_plan_ctx := public.get_auth_plan_usage_context(p_store_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_CREATE_PRODUCT';
  end if;

  v_max_products := (v_plan_ctx #>> '{limits,max_products}')::int;
  v_total_products := coalesce((v_plan_ctx #>> '{usage,products}')::int, 0);

  if v_max_products < 0 then
    raise exception 'PLAN_INVALID_MAX_PRODUCTS';
  end if;

  if v_max_products is not null and v_total_products >= v_max_products then
    raise exception 'PLAN_LIMIT_REACHED_PRODUCTS';
  end if;

  if p_environment = 'sandbox' then
    v_sandbox_products_limit := case
      when coalesce(v_plan_ctx ->> 'subscription_status', 'starter') = 'active' then 500
      else 100
    end;

    select count(*)
      into v_sandbox_total_products
    from public.products p
    where p.store_id = p_store_id
      and p.environment = 'sandbox';

    if coalesce(v_sandbox_total_products, 0) >= v_sandbox_products_limit then
      raise exception 'PLAN_LIMIT_REACHED_PRODUCTS';
    end if;
  end if;

  if p_name is null or btrim(p_name) = '' then
    raise exception 'PRODUCT_NAME_REQUIRED';
  end if;

  if coalesce(p_price, 0) < 0
     or (p_secondary_price is not null and p_secondary_price < 0)
     or (p_tertiary_price is not null and p_tertiary_price < 0)
     or (p_cost_price is not null and p_cost_price < 0)
  then
    raise exception 'INVALID_NUMERIC_VALUE';
  end if;

  if p_category_id is not null then
    select *
      into v_category
    from public.categories c
    where c.id = p_category_id
    limit 1;

    if v_category.id is null then
      raise exception 'CATEGORY_NOT_FOUND';
    end if;

    if v_category.store_id is distinct from p_store_id then
      raise exception 'CATEGORY_STORE_MISMATCH';
    end if;

    if v_category.is_active is distinct from true then
      raise exception 'CATEGORY_INACTIVE';
    end if;
  end if;

  select *
    into v_product_tax
  from public.resolve_product_tax(
    p_store_id,
    p_tax_code,
    p_tax_type,
    p_tax_rate_manual
  );

  return query
  insert into public.products (
    store_id,
    category_id,
    environment,
    name,
    sku,
    barcode,
    price,
    secondary_price,
    tertiary_price,
    cost_price,
    tax,
    tax_country,
    tax_code,
    tax_name,
    tax_type,
    tax_rate,
    has_expiration,
    is_visible_public,
    status,
    product_kind,
    variant_attributes,
    is_sellable,
    tracks_inventory,
    inventory_unit_label
  )
  values (
    p_store_id,
    p_category_id,
    p_environment,
    btrim(p_name),
    nullif(btrim(p_sku), ''),
    nullif(btrim(p_barcode), ''),
    coalesce(p_price, 0),
    p_secondary_price,
    p_tertiary_price,
    p_cost_price,
    v_product_tax.tax,
    v_product_tax.tax_country,
    v_product_tax.tax_code,
    v_product_tax.tax_name,
    v_product_tax.tax_type,
    v_product_tax.tax_rate,
    coalesce(p_has_expiration, false),
    coalesce(p_is_visible_public, false),
    'active',
    'simple',
    '{}'::jsonb,
    true,
    true,
    'unit'
  )
  returning *;
end;
$$;

revoke all on function public.create_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric, boolean
) from public;

grant execute on function public.create_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric, boolean
) to authenticated, service_role;

-- Canonical RPC: create product sold by unit/package presentations.

drop function if exists public.create_packaged_product_secure(
  uuid,
  uuid,
  public.fiscal_env,
  text,
  text,
  numeric,
  numeric,
  numeric,
  numeric,
  text,
  text,
  uuid,
  text,
  boolean,
  numeric,
  boolean,
  text,
  jsonb
);

create or replace function public.create_packaged_product_secure(
  p_store_id              uuid,
  p_employee_id           uuid,
  p_environment           public.fiscal_env,
  p_name                  text,
  p_sku                   text    default null,
  p_price                 numeric default 0,
  p_secondary_price       numeric default null,
  p_tertiary_price        numeric default null,
  p_cost_price            numeric default null,
  p_tax_code              text    default null,
  p_tax_type              text    default null,
  p_category_id           uuid    default null,
  p_barcode               text    default null,
  p_has_expiration        boolean default false,
  p_tax_rate_manual       numeric default null,
  p_is_visible_public     boolean default false,
  p_inventory_unit_label  text    default 'unit',
  p_presentations         jsonb   default '[]'::jsonb
) returns jsonb
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_product public.products;
  v_row jsonb;
  v_presentations jsonb := '[]'::jsonb;
  v_inserted public.product_presentations;
  v_default_count int := 0;
  v_inventory_unit_label text := coalesce(nullif(btrim(p_inventory_unit_label), ''), 'unit');
begin
  if jsonb_typeof(coalesce(p_presentations, '[]'::jsonb)) <> 'array'
     or jsonb_array_length(coalesce(p_presentations, '[]'::jsonb)) = 0 then
    raise exception 'PRODUCT_PRESENTATIONS_REQUIRED';
  end if;

  select *
    into v_product
  from public.create_product_secure(
    p_store_id,
    p_employee_id,
    p_environment,
    p_name,
    p_sku,
    p_price,
    p_secondary_price,
    p_tertiary_price,
    p_cost_price,
    p_tax_code,
    p_tax_type,
    p_category_id,
    p_barcode,
    p_has_expiration,
    p_tax_rate_manual,
    p_is_visible_public
  )
  limit 1;

  update public.products p
     set inventory_unit_label = v_inventory_unit_label,
         updated_at = now()
   where p.id = v_product.id
   returning * into v_product;

  insert into public.product_presentations (
    store_id,
    product_id,
    environment,
    name,
    sku,
    barcode,
    price,
    secondary_price,
    tertiary_price,
    unit_factor,
    is_default,
    is_active
  )
  values (
    p_store_id,
    v_product.id,
    p_environment,
    v_inventory_unit_label,
    nullif(btrim(p_sku), ''),
    nullif(btrim(p_barcode), ''),
    coalesce(p_price, 0),
    p_secondary_price,
    p_tertiary_price,
    1,
    true,
    true
  );

  for v_row in
    select *
    from jsonb_array_elements(p_presentations)
  loop
    if coalesce((v_row ->> 'unit_factor')::numeric, 0) <= 0 then
      raise exception 'INVALID_PRESENTATION_FACTOR';
    end if;

    if nullif(btrim(coalesce(v_row ->> 'name', '')), '') is null then
      raise exception 'PRODUCT_PRESENTATIONS_REQUIRED';
    end if;

    if coalesce((v_row ->> 'is_default')::boolean, false) then
      v_default_count := v_default_count + 1;
    end if;

    insert into public.product_presentations (
      store_id,
      product_id,
      environment,
      name,
      sku,
      barcode,
      price,
      secondary_price,
      tertiary_price,
      unit_factor,
      is_default,
      is_active
    )
    values (
      p_store_id,
      v_product.id,
      p_environment,
      btrim(v_row ->> 'name'),
      nullif(btrim(v_row ->> 'sku'), ''),
      nullif(btrim(v_row ->> 'barcode'), ''),
      coalesce((v_row ->> 'price')::numeric, 0),
      (v_row ->> 'secondary_price')::numeric,
      (v_row ->> 'tertiary_price')::numeric,
      (v_row ->> 'unit_factor')::numeric,
      coalesce((v_row ->> 'is_default')::boolean, false),
      coalesce((v_row ->> 'is_active')::boolean, true)
    )
    returning * into v_inserted;

    v_presentations := v_presentations || jsonb_build_array(to_jsonb(v_inserted));
  end loop;

  if v_default_count > 1 then
    raise exception 'MULTIPLE_DEFAULT_PRESENTATIONS';
  end if;

  if v_default_count = 1 then
    update public.product_presentations pp
       set is_default = false,
           updated_at = now()
     where pp.product_id = v_product.id
       and pp.environment = p_environment
       and pp.unit_factor = 1
       and pp.name = v_inventory_unit_label;
  end if;

  return jsonb_build_object(
    'product', to_jsonb(v_product),
    'presentations', (
      select coalesce(jsonb_agg(to_jsonb(pp) order by pp.unit_factor, pp.name), '[]'::jsonb)
      from public.product_presentations pp
      where pp.product_id = v_product.id
        and pp.environment = p_environment
    )
  );
end;
$$;

revoke all on function public.create_packaged_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, jsonb
) from public;

grant execute on function public.create_packaged_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, jsonb
) to authenticated, service_role;

-- Canonical RPC: create product sold by bulk / measured quantity.

drop function if exists public.create_bulk_product_secure(
  uuid,
  uuid,
  public.fiscal_env,
  text,
  text,
  numeric,
  numeric,
  numeric,
  numeric,
  text,
  text,
  uuid,
  text,
  boolean,
  numeric,
  boolean,
  text,
  integer,
  text,
  numeric,
  numeric,
  numeric,
  boolean
);

create or replace function public.create_bulk_product_secure(
  p_store_id                 uuid,
  p_employee_id              uuid,
  p_environment              public.fiscal_env,
  p_name                     text,
  p_sku                      text    default null,
  p_price                    numeric default 0,
  p_secondary_price          numeric default null,
  p_tertiary_price           numeric default null,
  p_cost_price               numeric default null,
  p_tax_code                 text    default null,
  p_tax_type                 text    default null,
  p_category_id              uuid    default null,
  p_barcode                  text    default null,
  p_has_expiration           boolean default false,
  p_tax_rate_manual          numeric default null,
  p_is_visible_public        boolean default false,
  p_inventory_unit_label     text    default null,
  p_measure_unit_id          integer default null,
  p_measure_unit_country_code text   default 'CO',
  p_quantity_step            numeric default 0.001,
  p_min_quantity             numeric default 0.001,
  p_stock_unit_factor        numeric default 1,
  p_allows_fraction          boolean default true
) returns jsonb
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_product public.products;
  v_measure_unit record;
  v_inventory_unit_label text := nullif(btrim(p_inventory_unit_label), '');
begin
  if p_measure_unit_id is null then
    raise exception 'BULK_MEASURE_UNIT_NOT_FOUND';
  end if;

  if coalesce(p_quantity_step, 0) <= 0
     or coalesce(p_min_quantity, 0) <= 0
     or coalesce(p_stock_unit_factor, 0) <= 0 then
    raise exception 'INVALID_NUMERIC_VALUE';
  end if;

  select *
    into v_measure_unit
  from public.fe_measure_units mu
  where mu.country_code = upper(btrim(coalesce(p_measure_unit_country_code, 'CO')))
    and mu.id = p_measure_unit_id
  limit 1;

  if not found then
    raise exception 'BULK_MEASURE_UNIT_NOT_FOUND';
  end if;

  if v_inventory_unit_label is null then
    v_inventory_unit_label := coalesce(nullif(btrim(v_measure_unit.name), ''), 'bulk');
  end if;

  select *
    into v_product
  from public.create_product_secure(
    p_store_id,
    p_employee_id,
    p_environment,
    p_name,
    p_sku,
    p_price,
    p_secondary_price,
    p_tertiary_price,
    p_cost_price,
    p_tax_code,
    p_tax_type,
    p_category_id,
    p_barcode,
    p_has_expiration,
    p_tax_rate_manual,
    p_is_visible_public
  )
  limit 1;

  update public.products p
     set product_kind = 'bulk',
         inventory_unit_label = v_inventory_unit_label,
         updated_at = now()
   where p.id = v_product.id
   returning * into v_product;

  insert into public.product_bulk_configs (
    product_id,
    store_id,
    environment,
    measure_unit_country_code,
    measure_unit_id,
    quantity_step,
    min_quantity,
    stock_unit_factor,
    allows_fraction
  )
  values (
    v_product.id,
    p_store_id,
    p_environment,
    upper(btrim(coalesce(p_measure_unit_country_code, 'CO'))),
    p_measure_unit_id,
    p_quantity_step,
    p_min_quantity,
    p_stock_unit_factor,
    coalesce(p_allows_fraction, true)
  );

  return jsonb_build_object(
    'product', to_jsonb(v_product),
    'bulk_config', (
      select to_jsonb(bc)
      from public.product_bulk_configs bc
      where bc.product_id = v_product.id
    )
  );
end;
$$;

revoke all on function public.create_bulk_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, integer, text, numeric, numeric, numeric, boolean
) from public;

grant execute on function public.create_bulk_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, integer, text, numeric, numeric, numeric, boolean
) to authenticated, service_role;

-- Canonical RPC: create product parent with variant children.

drop function if exists public.create_variant_product_secure(
  uuid,
  uuid,
  public.fiscal_env,
  text,
  text,
  uuid,
  boolean,
  jsonb
);

create or replace function public.create_variant_product_secure(
  p_store_id              uuid,
  p_employee_id           uuid,
  p_environment           public.fiscal_env,
  p_name                  text,
  p_tax_code              text default null,
  p_category_id           uuid default null,
  p_is_visible_public     boolean default false,
  p_variants              jsonb default '[]'::jsonb
) returns jsonb
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_parent public.products;
  v_row jsonb;
  v_variant public.products;
  v_variants jsonb := '[]'::jsonb;
begin
  if jsonb_typeof(coalesce(p_variants, '[]'::jsonb)) <> 'array'
     or jsonb_array_length(coalesce(p_variants, '[]'::jsonb)) = 0 then
    raise exception 'VARIANTS_REQUIRED';
  end if;

  select *
    into v_parent
  from public.create_product_secure(
    p_store_id,
    p_employee_id,
    p_environment,
    p_name,
    null,
    0,
    null,
    null,
    null,
    p_tax_code,
    null,
    p_category_id,
    null,
    false,
    null,
    p_is_visible_public
  )
  limit 1;

  update public.products p
     set product_kind = 'variant_parent',
         is_sellable = false,
         tracks_inventory = false,
         inventory_unit_label = null,
         updated_at = now()
   where p.id = v_parent.id
   returning * into v_parent;

  for v_row in
    select *
    from jsonb_array_elements(p_variants)
  loop
    if coalesce(jsonb_typeof(v_row -> 'attributes'), 'null') <> 'object' then
      raise exception 'VARIANT_ATTRIBUTES_REQUIRED';
    end if;

    select *
      into v_variant
    from public.create_product_secure(
      p_store_id,
      p_employee_id,
      p_environment,
      coalesce(nullif(btrim(v_row ->> 'name'), ''), p_name || ' / ' || replace((v_row -> 'attributes')::text, '"', '')),
      v_row ->> 'sku',
      coalesce((v_row ->> 'price')::numeric, 0),
      (v_row ->> 'secondary_price')::numeric,
      (v_row ->> 'tertiary_price')::numeric,
      (v_row ->> 'cost_price')::numeric,
      coalesce(v_row ->> 'tax_code', p_tax_code),
      v_row ->> 'tax_type',
      p_category_id,
      v_row ->> 'barcode',
      coalesce((v_row ->> 'has_expiration')::boolean, false),
      (v_row ->> 'tax_rate_manual')::numeric,
      coalesce((v_row ->> 'is_visible_public')::boolean, p_is_visible_public)
    )
    limit 1;

    update public.products p
       set product_kind = 'variant_child',
           parent_product_id = v_parent.id,
           variant_attributes = coalesce(v_row -> 'attributes', '{}'::jsonb),
           inventory_unit_label = 'unit',
           updated_at = now()
     where p.id = v_variant.id
     returning * into v_variant;

    v_variants := v_variants || jsonb_build_array(to_jsonb(v_variant));
  end loop;

  return jsonb_build_object(
    'product', to_jsonb(v_parent),
    'variants', v_variants
  );
end;
$$;

revoke all on function public.create_variant_product_secure(
  uuid, uuid, public.fiscal_env, text, text, uuid, boolean, jsonb
) from public;

grant execute on function public.create_variant_product_secure(
  uuid, uuid, public.fiscal_env, text, text, uuid, boolean, jsonb
) to authenticated, service_role;

-- Canonical RPC: list store products with keyset pagination and extension metadata.

drop function if exists public.get_store_products(
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  public.product_status,
  boolean,
  integer,
  timestamptz,
  uuid
);

create or replace function public.get_store_products(
  p_store_id          uuid,
  p_environment       public.fiscal_env,
  p_search            text                   default null,
  p_product_id        text                   default null,
  p_sku               text                   default null,
  p_status            public.product_status  default null,
  p_is_deleted        boolean                default null,
  p_limit             integer                default 20,
  p_cursor_created_at timestamptz            default null,
  p_cursor_id         uuid                   default null
) returns table(
  id                  uuid,
  store_id            uuid,
  environment         public.fiscal_env,
  name                text,
  sku                 text,
  barcode             text,
  image_url           text,
  price               numeric,
  secondary_price     numeric,
  tertiary_price      numeric,
  cost_price          numeric,
  tax                 numeric,
  status              public.product_status,
  category_id         uuid,
  category_name       text,
  on_hand             numeric,
  has_expiration      boolean,
  is_deleted          boolean,
  is_visible_public   boolean,
  product_kind        text,
  parent_product_id   uuid,
  parent_product_name text,
  variant_attributes  jsonb,
  is_sellable         boolean,
  tracks_inventory    boolean,
  inventory_unit_label text,
  presentations       jsonb,
  bulk_config         jsonb,
  variant_count       bigint,
  created_at          timestamptz,
  updated_at          timestamptz,
  total_count         bigint
)
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx             jsonb;
  v_search          text := nullif(btrim(p_search), '');
  v_product_id_text text := nullif(btrim(p_product_id), '');
  v_sku             text := nullif(btrim(p_sku), '');
  v_total_count     bigint := 0;
begin
  if p_store_id is null or p_environment is null then
    raise exception 'BAD_REQUEST';
  end if;

  if coalesce(p_limit, 0) <= 0 then
    raise exception 'BAD_REQUEST';
  end if;

  if p_cursor_created_at is null and p_cursor_id is not null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_cursor_created_at is not null and p_cursor_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select count(*)
    into v_total_count
  from public.products p
  left join public.products pp
    on pp.id = p.parent_product_id
  where p.store_id = p_store_id
    and p.environment = p_environment
    and (p_is_deleted is null or p.is_deleted = p_is_deleted)
    and (v_product_id_text is null or p.id = v_product_id_text::uuid)
    and (v_sku is null or p.sku ilike '%' || v_sku || '%')
    and (
      v_search is null
      or (coalesce(p.name, '') || ' ' || coalesce(p.sku, '') || ' ' || coalesce(p.barcode, '') || ' ' || coalesce(pp.name, ''))
           ilike '%' || v_search || '%'
    )
    and (p_status is null or p.status = p_status);

  return query
  with page as (
    select
      p.id,
      p.store_id,
      p.environment,
      p.name,
      p.sku,
      p.barcode,
      p.image_url,
      p.price,
      p.secondary_price,
      p.tertiary_price,
      p.cost_price,
      p.tax,
      p.status,
      p.category_id,
      p.has_expiration,
      p.is_deleted,
      p.is_visible_public,
      p.product_kind,
      p.parent_product_id,
      p.variant_attributes,
      p.is_sellable,
      p.tracks_inventory,
      p.inventory_unit_label,
      p.created_at,
      p.updated_at
    from public.products p
    left join public.products pp
      on pp.id = p.parent_product_id
    where p.store_id = p_store_id
      and p.environment = p_environment
      and (p_is_deleted is null or p.is_deleted = p_is_deleted)
      and (v_product_id_text is null or p.id = v_product_id_text::uuid)
      and (v_sku is null or p.sku ilike '%' || v_sku || '%')
      and (
        v_search is null
        or (coalesce(p.name, '') || ' ' || coalesce(p.sku, '') || ' ' || coalesce(p.barcode, '') || ' ' || coalesce(pp.name, ''))
             ilike '%' || v_search || '%'
      )
      and (p_status is null or p.status = p_status)
      and (
        p_cursor_created_at is null
        or (p.created_at, p.id) < (p_cursor_created_at, p_cursor_id)
      )
    order by p.created_at desc, p.id desc
    limit p_limit
  ),
  presentation_agg as (
    select
      pp.product_id,
      jsonb_agg(
        jsonb_build_object(
          'id', pp.id,
          'name', pp.name,
          'sku', pp.sku,
          'barcode', pp.barcode,
          'price', pp.price,
          'secondary_price', pp.secondary_price,
          'tertiary_price', pp.tertiary_price,
          'unit_factor', pp.unit_factor,
          'is_default', pp.is_default,
          'is_active', pp.is_active
        )
        order by pp.unit_factor asc, pp.name asc
      ) as presentations
    from public.product_presentations pp
    join page on page.id = pp.product_id
    where pp.environment = p_environment
      and pp.is_active = true
    group by pp.product_id
  ),
  bulk_agg as (
    select
      bc.product_id,
      jsonb_build_object(
        'measure_unit_country_code', bc.measure_unit_country_code,
        'measure_unit_id', bc.measure_unit_id,
        'measure_unit_name', mu.name,
        'quantity_step', bc.quantity_step,
        'min_quantity', bc.min_quantity,
        'stock_unit_factor', bc.stock_unit_factor,
        'allows_fraction', bc.allows_fraction
      ) as bulk_config
    from public.product_bulk_configs bc
    join page on page.id = bc.product_id
    left join public.fe_measure_units mu
      on mu.country_code = bc.measure_unit_country_code
     and mu.id = bc.measure_unit_id
  ),
  variant_stats as (
    select
      child.parent_product_id,
      count(*)::bigint as variant_count,
      coalesce(sum(si.on_hand), 0) as variant_on_hand
    from public.products child
    left join public.stock_items si
      on si.product_id = child.id
     and si.store_id = child.store_id
     and si.environment = child.environment
    where child.store_id = p_store_id
      and child.environment = p_environment
      and child.parent_product_id in (select page.id from page)
      and child.product_kind = 'variant_child'
      and child.is_deleted = false
    group by child.parent_product_id
  )
  select
    page.id,
    page.store_id,
    page.environment,
    page.name,
    page.sku,
    page.barcode,
    page.image_url,
    page.price,
    page.secondary_price,
    page.tertiary_price,
    page.cost_price,
    page.tax,
    page.status,
    page.category_id,
    c.name as category_name,
    case
      when page.product_kind = 'variant_parent' then coalesce(vs.variant_on_hand, 0)
      else coalesce(si.on_hand, 0)
    end as on_hand,
    page.has_expiration,
    page.is_deleted,
    page.is_visible_public,
    page.product_kind,
    page.parent_product_id,
    parent.name as parent_product_name,
    page.variant_attributes,
    page.is_sellable,
    page.tracks_inventory,
    page.inventory_unit_label,
    coalesce(pa.presentations, '[]'::jsonb) as presentations,
    ba.bulk_config,
    coalesce(vs.variant_count, 0) as variant_count,
    page.created_at,
    page.updated_at,
    v_total_count as total_count
  from page
  left join public.categories c
    on c.id = page.category_id
  left join public.products parent
    on parent.id = page.parent_product_id
  left join public.stock_items si
    on si.store_id = page.store_id
   and si.environment = page.environment
   and si.product_id = page.id
  left join presentation_agg pa
    on pa.product_id = page.id
  left join bulk_agg ba
    on ba.product_id = page.id
  left join variant_stats vs
    on vs.parent_product_id = page.id
  order by page.created_at desc, page.id desc;
end;
$$;

revoke all on function public.get_store_products(
  uuid, public.fiscal_env, text, text, text, public.product_status,
  boolean, integer, timestamptz, uuid
) from public;

grant execute on function public.get_store_products(
  uuid, public.fiscal_env, text, text, text, public.product_status,
  boolean, integer, timestamptz, uuid
) to authenticated, service_role;

-- Canonical RPC: search sellable product options with authenticated store-context validation.
-- No role gate: any authenticated user in store context can search.

drop function if exists public.search_products(uuid, public.fiscal_env, text, text);

create or replace function public.search_products(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_term text,
  p_mode text default 'search'
) returns table(
  id uuid,
  sellable_id uuid,
  sellable_type text,
  presentation_id uuid,
  environment public.fiscal_env,
  name text,
  sku text,
  price numeric,
  secondary_price numeric,
  tertiary_price numeric,
  cost_price numeric,
  tax numeric,
  barcode text,
  image_url text,
  category text,
  on_hand numeric,
  has_expiration boolean,
  has_expired_stock boolean,
  is_deleted boolean,
  is_visible_public boolean,
  product_kind text,
  parent_product_id uuid,
  variant_attributes jsonb,
  sale_unit_label text,
  unit_factor numeric,
  tracks_inventory boolean
)
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_plan_ctx jsonb;
  v_max_products int := 100;
  v_term text;
  v_mode text;
begin
  if p_store_id is null or p_environment is null then
    raise exception 'BAD_REQUEST';
  end if;

  v_term := btrim(coalesce(p_term, ''));
  if v_term = '' then
    raise exception 'BAD_REQUEST';
  end if;

  v_mode := lower(btrim(coalesce(p_mode, 'search')));
  if v_mode not in ('search', 'scan') then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);
  v_plan_ctx := public.get_auth_plan_usage_context((v_ctx ->> 'store_id')::uuid);
  v_max_products := coalesce(nullif(v_plan_ctx #>> '{limits,max_products}', '')::int, 100);

  if v_max_products <= 0 then
    v_max_products := 100;
  end if;

  return query
  with base_products as (
    select
      p.id,
      p.environment,
      p.name,
      p.sku,
      p.price,
      p.secondary_price,
      p.tertiary_price,
      p.cost_price,
      p.tax,
      p.barcode,
      p.image_url,
      p.has_expiration,
      p.is_deleted,
      p.is_visible_public,
      p.product_kind,
      p.parent_product_id,
      p.variant_attributes,
      p.tracks_inventory,
      p.inventory_unit_label,
      c.name as category
    from public.products p
    left join public.categories c
      on c.id = p.category_id
    where p.store_id = p_store_id
      and p.environment = p_environment
      and p.status = 'active'
      and p.is_sellable = true
      and (
        (v_mode = 'scan' and (
          p.barcode = v_term
          or exists (
            select 1
            from public.product_presentations pp
            where pp.product_id = p.id
              and pp.environment = p_environment
              and pp.is_active = true
              and pp.barcode = v_term
          )
        ))
        or
        (v_mode <> 'scan' and (
          p.name ilike '%' || v_term || '%'
          or p.sku ilike '%' || v_term || '%'
          or p.barcode ilike '%' || v_term || '%'
          or exists (
            select 1
            from public.product_presentations pp
            where pp.product_id = p.id
              and pp.environment = p_environment
              and pp.is_active = true
              and (
                pp.name ilike '%' || v_term || '%'
                or pp.sku ilike '%' || v_term || '%'
                or pp.barcode ilike '%' || v_term || '%'
              )
          )
        ))
      )
    order by p.created_at asc
    limit v_max_products
  ),
  stock_calc as (
    select
      bp.id as product_id,
      case
        when bp.has_expiration then (
          select coalesce(sum(b.quantity), 0)
          from public.product_batches b
          where b.store_id = p_store_id
            and b.product_id = bp.id
            and b.environment = p_environment
            and b.expiration_date::date >= current_date
        )
        else coalesce(si.on_hand, 0)
      end as on_hand,
      case
        when bp.has_expiration then exists (
          select 1
          from public.product_batches b
          where b.store_id = p_store_id
            and b.product_id = bp.id
            and b.environment = p_environment
            and b.expiration_date::date < current_date
            and b.quantity > 0
        )
        else false
      end as has_expired_stock
    from base_products bp
    left join public.stock_items si
      on si.product_id = bp.id
     and si.store_id = p_store_id
     and si.environment = p_environment
  ),
  active_presentations as (
    select
      pp.product_id,
      pp.id as presentation_id,
      pp.name as presentation_name,
      pp.sku as presentation_sku,
      pp.barcode as presentation_barcode,
      pp.price as presentation_price,
      pp.secondary_price as presentation_secondary_price,
      pp.tertiary_price as presentation_tertiary_price,
      pp.unit_factor,
      pp.is_default
    from public.product_presentations pp
    join base_products bp
      on bp.id = pp.product_id
    where pp.environment = p_environment
      and pp.is_active = true
  ),
  sellable_rows as (
    select
      bp.id,
      case when exists (select 1 from active_presentations ap where ap.product_id = bp.id) then ap.presentation_id else bp.id end as sellable_id,
      case when ap.presentation_id is null then 'product' else 'presentation' end as sellable_type,
      ap.presentation_id,
      bp.environment,
      case when ap.presentation_id is null then bp.name else bp.name || ' / ' || ap.presentation_name end as name,
      coalesce(ap.presentation_sku, bp.sku) as sku,
      coalesce(ap.presentation_price, bp.price) as price,
      coalesce(ap.presentation_secondary_price, bp.secondary_price) as secondary_price,
      coalesce(ap.presentation_tertiary_price, bp.tertiary_price) as tertiary_price,
      case when ap.presentation_id is null then bp.cost_price else coalesce(bp.cost_price, 0) * ap.unit_factor end as cost_price,
      bp.tax,
      coalesce(ap.presentation_barcode, bp.barcode) as barcode,
      bp.image_url,
      bp.category,
      sc.on_hand,
      bp.has_expiration,
      sc.has_expired_stock,
      bp.is_deleted,
      bp.is_visible_public,
      bp.product_kind,
      bp.parent_product_id,
      bp.variant_attributes,
      coalesce(ap.presentation_name, bp.inventory_unit_label, 'unit') as sale_unit_label,
      coalesce(ap.unit_factor, 1) as unit_factor,
      bp.tracks_inventory
    from base_products bp
    join stock_calc sc
      on sc.product_id = bp.id
    left join active_presentations ap
      on ap.product_id = bp.id
  )
  select
    sr.id,
    sr.sellable_id,
    sr.sellable_type,
    sr.presentation_id,
    sr.environment,
    sr.name,
    sr.sku,
    sr.price,
    sr.secondary_price,
    sr.tertiary_price,
    sr.cost_price,
    sr.tax,
    sr.barcode,
    sr.image_url,
    sr.category,
    sr.on_hand,
    sr.has_expiration,
    sr.has_expired_stock,
    sr.is_deleted,
    sr.is_visible_public,
    sr.product_kind,
    sr.parent_product_id,
    sr.variant_attributes,
    sr.sale_unit_label,
    sr.unit_factor,
    sr.tracks_inventory
  from sellable_rows sr
  order by sr.name;
end;
$$;

revoke all on function public.search_products(uuid, public.fiscal_env, text, text) from public;
grant execute on function public.search_products(uuid, public.fiscal_env, text, text) to authenticated, service_role;

-- Canonical RPC: low stock alert — products at or below a given threshold.

drop function if exists public.get_low_stock_products(uuid, public.fiscal_env, uuid, numeric);

create or replace function public.get_low_stock_products(
  p_store_id    uuid,
  p_environment public.fiscal_env,
  p_employee_id uuid,
  p_threshold   numeric default 10
) returns table(
  product_id   uuid,
  product_name text,
  sku          text,
  on_hand      numeric,
  threshold    numeric
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
begin
  if p_store_id is null or p_environment is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if coalesce(p_threshold, -1) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  return query
  select
    p.id    as product_id,
    p.name  as product_name,
    p.sku,
    coalesce(si.on_hand, 0) as on_hand,
    p_threshold             as threshold
  from public.products p
  left join public.stock_items si
    on  si.product_id  = p.id
    and si.store_id    = p_store_id
    and si.environment = p_environment
  where p.store_id    = p_store_id
    and p.environment = p_environment
    and p.status      = 'active'
    and p.tracks_inventory = true
    and p.is_deleted  = false
    and coalesce(si.on_hand, 0) <= p_threshold
  order by coalesce(si.on_hand, 0) asc, p.name asc;
end;
$$;

revoke all on function public.get_low_stock_products(uuid, public.fiscal_env, uuid, numeric) from public;
grant execute on function public.get_low_stock_products(uuid, public.fiscal_env, uuid, numeric) to authenticated, service_role;

-- Canonical RPCs: product stock movements with mandatory actor-context validation.
-- Cashier: allowed to add stock (stock_in) but limited to max 10 units per operation.

drop function if exists public.create_product_stock_in(
  uuid,
  uuid,
  public.fiscal_env,
  numeric,
  uuid,
  numeric
);

create or replace function public.create_product_stock_in(
  p_store_id uuid,
  p_product_id uuid,
  p_environment public.fiscal_env,
  p_qty numeric,
  p_employee_id uuid,
  p_cost numeric default null
) returns uuid
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx               jsonb;
  v_role              text;
  v_prod              public.products;
  v_movement_id       uuid;
  v_movement_timezone text := 'UTC';
begin
  if p_store_id is null or p_product_id is null or p_environment is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_qty is null or p_qty <= 0 then
    raise exception 'INVALID_QUANTITY';
  end if;

  set local row_security = off;

  select *
    into v_prod
  from public.products p
  where p.id = p_product_id
    and p.store_id = p_store_id
    and p.environment = p_environment
    and p.is_deleted = false
  limit 1;

  if not found then
    raise exception 'PRODUCT_NOT_FOUND';
  end if;

  if coalesce(v_prod.tracks_inventory, true) is distinct from true then
    raise exception 'PRODUCT_INVENTORY_DISABLED';
  end if;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);
  v_role := coalesce(v_ctx ->> 'target_employee_role', '');

  if v_role not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_STOCK_IN';
  end if;

  if v_role = 'cashier' and p_qty > 10 then
    raise exception 'CASHIER_STOCK_IN_LIMIT_EXCEEDED';
  end if;

  select coalesce(nullif(btrim(s.timezone), ''), 'UTC')
    into v_movement_timezone
  from public.stores s
  where s.id = p_store_id
  limit 1;

  insert into public.stock_movements (
    store_id,
    product_id,
    environment,
    type,
    quantity,
    unit_cost,
    reason,
    created_by,
    movement_timezone
  )
  values (
    p_store_id,
    p_product_id,
    p_environment,
    'in',
    p_qty,
    p_cost,
    'manual_add',
    p_employee_id,
    v_movement_timezone
  )
  returning id into v_movement_id;

  return v_movement_id;
end;
$$;

revoke all on function public.create_product_stock_in(
  uuid,
  uuid,
  public.fiscal_env,
  numeric,
  uuid,
  numeric
) from public;

grant execute on function public.create_product_stock_in(
  uuid,
  uuid,
  public.fiscal_env,
  numeric,
  uuid,
  numeric
) to authenticated, service_role;

drop function if exists public.create_product_stock_in_with_expiration(
  uuid,
  uuid,
  public.fiscal_env,
  numeric,
  timestamp with time zone,
  uuid,
  numeric
);

create or replace function public.create_product_stock_in_with_expiration(
  p_store_id uuid,
  p_product_id uuid,
  p_environment public.fiscal_env,
  p_qty numeric,
  p_expiration_date timestamp with time zone,
  p_employee_id uuid,
  p_cost numeric default null
) returns uuid
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx               jsonb;
  v_role              text;
  v_prod              public.products;
  v_batch_id          uuid;
  v_movement_id       uuid;
  v_movement_timezone text := 'UTC';
begin
  if p_store_id is null or p_product_id is null or p_environment is null or p_employee_id is null or p_expiration_date is null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_qty is null or p_qty <= 0 then
    raise exception 'INVALID_QUANTITY';
  end if;

  set local row_security = off;

  select *
    into v_prod
  from public.products p
  where p.id = p_product_id
    and p.store_id = p_store_id
    and p.environment = p_environment
    and p.is_deleted = false
  limit 1;

  if not found then
    raise exception 'PRODUCT_NOT_FOUND';
  end if;

  if coalesce(v_prod.tracks_inventory, true) is distinct from true then
    raise exception 'PRODUCT_INVENTORY_DISABLED';
  end if;

  if coalesce(v_prod.has_expiration, false) is distinct from true then
    raise exception 'BAD_REQUEST';
  end if;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);
  v_role := coalesce(v_ctx ->> 'target_employee_role', '');

  if v_role not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_STOCK_IN';
  end if;

  if v_role = 'cashier' and p_qty > 10 then
    raise exception 'CASHIER_STOCK_IN_LIMIT_EXCEEDED';
  end if;

  select coalesce(nullif(btrim(s.timezone), ''), 'UTC')
    into v_movement_timezone
  from public.stores s
  where s.id = p_store_id
  limit 1;

  insert into public.product_batches (
    store_id,
    product_id,
    environment,
    expiration_date,
    quantity,
    created_by
  )
  values (
    p_store_id,
    p_product_id,
    p_environment,
    p_expiration_date,
    p_qty,
    p_employee_id
  )
  on conflict (store_id, product_id, environment, expiration_date)
  do update set
    quantity = public.product_batches.quantity + excluded.quantity,
    updated_at = now()
  returning id into v_batch_id;

  insert into public.stock_movements (
    store_id,
    product_id,
    environment,
    batch_id,
    type,
    quantity,
    unit_cost,
    reason,
    ref_table,
    ref_id,
    created_by,
    movement_timezone
  )
  values (
    p_store_id,
    p_product_id,
    p_environment,
    v_batch_id,
    'in',
    p_qty,
    p_cost,
    'manual_add_exp',
    'product_batches',
    v_batch_id,
    p_employee_id,
    v_movement_timezone
  )
  returning id into v_movement_id;

  return v_movement_id;
end;
$$;

revoke all on function public.create_product_stock_in_with_expiration(
  uuid,
  uuid,
  public.fiscal_env,
  numeric,
  timestamp with time zone,
  uuid,
  numeric
) from public;

grant execute on function public.create_product_stock_in_with_expiration(
  uuid,
  uuid,
  public.fiscal_env,
  numeric,
  timestamp with time zone,
  uuid,
  numeric
) to authenticated, service_role;

drop function if exists public.create_product_stock_out(
  uuid,
  uuid,
  public.fiscal_env,
  numeric,
  uuid,
  text
);

create or replace function public.create_product_stock_out(
  p_store_id uuid,
  p_product_id uuid,
  p_environment public.fiscal_env,
  p_qty numeric,
  p_employee_id uuid,
  p_reason text default null
) returns uuid
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx               jsonb;
  v_prod              public.products;
  v_movement_id       uuid;
  v_movement_timezone text := 'UTC';
begin
  if p_store_id is null or p_product_id is null or p_environment is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_qty is null or p_qty <= 0 then
    raise exception 'INVALID_QUANTITY';
  end if;

  set local row_security = off;

  select *
    into v_prod
  from public.products p
  where p.id = p_product_id
    and p.store_id = p_store_id
    and p.environment = p_environment
    and p.is_deleted = false
  limit 1;

  if not found then
    raise exception 'PRODUCT_NOT_FOUND';
  end if;

  if coalesce(v_prod.tracks_inventory, true) is distinct from true then
    raise exception 'PRODUCT_INVENTORY_DISABLED';
  end if;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);
  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_STOCK_OUT';
  end if;

  select coalesce(nullif(btrim(s.timezone), ''), 'UTC')
    into v_movement_timezone
  from public.stores s
  where s.id = p_store_id
  limit 1;

  insert into public.stock_movements (
    store_id,
    product_id,
    environment,
    type,
    quantity,
    unit_cost,
    reason,
    created_by,
    movement_timezone
  )
  values (
    p_store_id,
    p_product_id,
    p_environment,
    'out',
    p_qty,
    null,
    coalesce(p_reason, 'manual_remove'),
    p_employee_id,
    v_movement_timezone
  )
  returning id into v_movement_id;

  return v_movement_id;
end;
$$;

revoke all on function public.create_product_stock_out(
  uuid,
  uuid,
  public.fiscal_env,
  numeric,
  uuid,
  text
) from public;

grant execute on function public.create_product_stock_out(
  uuid,
  uuid,
  public.fiscal_env,
  numeric,
  uuid,
  text
) to authenticated, service_role;

drop function if exists public.create_product_stock_out_from_batch(
  uuid,
  uuid,
  public.fiscal_env,
  numeric,
  uuid,
  text
);

create or replace function public.create_product_stock_out_from_batch(
  p_store_id uuid,
  p_batch_id uuid,
  p_environment public.fiscal_env,
  p_qty numeric,
  p_employee_id uuid,
  p_reason text default 'manual_adjust'
) returns uuid
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx               jsonb;
  v_batch             public.product_batches;
  v_movement_id       uuid;
  v_movement_timezone text := 'UTC';
begin
  if p_store_id is null or p_batch_id is null or p_environment is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_qty is null or p_qty <= 0 then
    raise exception 'INVALID_QUANTITY';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);
  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_STOCK_OUT';
  end if;

  select *
    into v_batch
  from public.product_batches pb
  where pb.id = p_batch_id
    and pb.store_id = p_store_id
    and pb.environment = p_environment
  for update;

  if not found then
    raise exception 'BATCH_NOT_FOUND';
  end if;

  if v_batch.quantity < p_qty then
    raise exception 'INSUFFICIENT_BATCH_STOCK';
  end if;

  update public.product_batches pb
  set quantity = quantity - p_qty,
      updated_at = now()
  where pb.id = v_batch.id;

  select coalesce(nullif(btrim(s.timezone), ''), 'UTC')
    into v_movement_timezone
  from public.stores s
  where s.id = p_store_id
  limit 1;

  insert into public.stock_movements (
    store_id,
    product_id,
    environment,
    batch_id,
    type,
    quantity,
    reason,
    ref_table,
    ref_id,
    created_by,
    movement_timezone
  )
  values (
    p_store_id,
    v_batch.product_id,
    p_environment,
    v_batch.id,
    'out',
    p_qty,
    p_reason,
    'product_batches',
    v_batch.id,
    p_employee_id,
    v_movement_timezone
  )
  returning id into v_movement_id;

  return v_movement_id;
end;
$$;

revoke all on function public.create_product_stock_out_from_batch(
  uuid,
  uuid,
  public.fiscal_env,
  numeric,
  uuid,
  text
) from public;

grant execute on function public.create_product_stock_out_from_batch(
  uuid,
  uuid,
  public.fiscal_env,
  numeric,
  uuid,
  text
) to authenticated, service_role;

-- Canonical RPC: paginated public product catalog for a store page.
-- No auth required — accessible by anon. Only returns active + is_visible_public products.
-- Default order: most sold first (internal only, not exposed). Falls back to name.

drop function if exists public.get_public_store_products(text, text, uuid, int, int);

create or replace function public.get_public_store_products(
  p_slug        text,
  p_search      text    default null,
  p_category_id uuid    default null,
  p_limit       int     default 20,
  p_offset      int     default 0
) returns table (
  id           uuid,
  name         text,
  price        numeric,
  image_url    text,
  category_id  uuid
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_slug     text := lower(btrim(p_slug));
  v_store_id uuid;
  v_search   text;
  v_limit    int  := least(coalesce(p_limit, 20), 100);
begin
  if nullif(v_slug, '') is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select s.id
    into v_store_id
  from public.store_public_profiles spp
  join public.stores s on s.id = spp.store_id
  where spp.slug = v_slug
    and spp.is_public = true
    and s.is_active = true
  limit 1;

  if v_store_id is null then
    raise exception 'NOT_FOUND';
  end if;

  v_search := nullif(btrim(coalesce(p_search, '')), '');

  return query
  with product_sales as (
    select si.product_id, sum(si.quantity)::bigint as total_sold
    from public.sale_items si
    join public.sales s
      on s.id = si.sale_id
     and s.status = 'completed'
     and s.is_refund = false
    where si.store_id = v_store_id
    group by si.product_id
  )
  select
    p.id,
    p.name,
    p.price,
    p.image_url,
    p.category_id
  from public.products p
  left join product_sales ps on ps.product_id = p.id
  where p.store_id = v_store_id
    and p.status = 'active'
    and p.is_sellable = true
    and p.is_visible_public = true
    and (p_category_id is null or p.category_id = p_category_id)
    and (
      v_search is null
      or p.name    ilike '%' || v_search || '%'
      or p.sku     ilike '%' || v_search || '%'
      or p.barcode ilike '%' || v_search || '%'
    )
  order by coalesce(ps.total_sold, 0) desc, p.name
  limit v_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_public_store_products(text, text, uuid, int, int) from public;
grant execute on function public.get_public_store_products(text, text, uuid, int, int) to anon, authenticated, service_role;

-- Canonical RPC: create sale with mandatory actor-context helper validation.
-- Supports simple, packaged, bulk, and variant-child products.

drop function if exists public.create_sale_pos(
  uuid,
  uuid,
  public.fiscal_env,
  jsonb,
  public.payment_method,
  numeric,
  bigint,
  numeric,
  timestamptz,
  boolean,
  numeric,
  uuid,
  uuid
);

create or replace function public.create_sale_pos(
  p_store_id uuid,
  p_cash_session_id uuid,
  p_environment public.fiscal_env,
  p_items jsonb,
  p_method public.payment_method,
  p_amount numeric,
  p_invoice_id bigint default null,
  p_money_received numeric default null,
  p_sale_date timestamptz default null,
  p_is_offline boolean default false,
  p_change_amount numeric default 0,
  p_employee_id uuid default null,
  p_customer_id uuid default null
) returns public.sales
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_plan_ctx jsonb;
  v_actor_employee_id uuid;
  v_sess record;
  v_sale public.sales;
  v_business uuid;
  v_sale_timezone text := 'UTC';
  v_max_sales_per_month int;
  v_sales_current_month int;
  v_subtotal numeric := 0;
  v_discount numeric := 0;
  v_tax numeric := 0;
  v_total numeric := 0;
  v_item jsonb;
  v_resolved_item jsonb;
  v_resolved_items jsonb := '[]'::jsonb;
  v_pid uuid;
  v_presentation_id uuid;
  v_qty numeric;
  v_qty_in_stock_unit numeric;
  v_price numeric;
  v_disc numeric;
  v_taxamount numeric;
  v_pname text;
  v_line_name text;
  v_product public.products;
  v_presentation public.product_presentations;
  v_bulk record;
  v_original_price numeric(14,2);
  v_cost numeric(14,2);
  v_has_exp boolean;
  v_sale_date timestamptz;
  v_customer public.customers;
  v_unit_factor numeric(14,3);
  v_sale_unit_label text;
  v_available_stock numeric(14,3);
begin
  if p_store_id is null
     or p_cash_session_id is null
     or p_environment is null
     or p_method is null
     or p_amount is null
     or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);
  v_plan_ctx := public.get_auth_plan_usage_context(p_store_id);
  v_actor_employee_id := (v_ctx ->> 'target_employee_id')::uuid;

  select *
    into v_sess
  from public.cash_sessions cs
  where cs.id = p_cash_session_id
    and cs.environment = p_environment
    and cs.status = 'open'
  limit 1;

  if not found then
    raise exception 'BAD_REQUEST';
  end if;

  if v_sess.store_id is distinct from p_store_id then
    raise exception 'BAD_REQUEST';
  end if;

  select
    s.business_id,
    coalesce(nullif(btrim(s.timezone), ''), 'UTC')
    into v_business,
         v_sale_timezone
  from public.stores s
  where s.id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  v_max_sales_per_month := nullif(v_plan_ctx #>> '{limits,max_sales_per_month}', '')::int;
  v_sales_current_month := coalesce((v_plan_ctx #>> '{usage,sales_current_month}')::int, 0);

  if v_max_sales_per_month is not null and v_sales_current_month >= v_max_sales_per_month then
    raise exception 'PLAN_LIMIT_REACHED';
  end if;

  v_sale_date := coalesce(p_sale_date, now());

  if p_customer_id is not null then
    select *
      into v_customer
    from public.customers c
    where c.id = p_customer_id
      and c.store_id = p_store_id
      and c.environment = p_environment
    limit 1;

    if not found then
      raise exception 'CUSTOMER_NOT_FOUND';
    end if;

    if v_customer.is_active is distinct from true then
      raise exception 'CUSTOMER_INACTIVE';
    end if;
  end if;

  for v_item in
    select * from jsonb_array_elements(coalesce(p_items, '[]'::jsonb))
  loop
    v_pid := (v_item ->> 'product_id')::uuid;
    v_presentation_id := nullif(v_item ->> 'presentation_id', '')::uuid;
    v_qty := coalesce((v_item ->> 'qty')::numeric, 0);
    v_disc := coalesce((v_item ->> 'discount')::numeric, 0);
    v_taxamount := coalesce((v_item ->> 'tax')::numeric, 0);
    v_pname := nullif(v_item ->> 'name', '');
    v_available_stock := 0;

    if v_qty <= 0 then
      raise exception 'INVALID_QUANTITY';
    end if;

    select *
      into v_product
    from public.products p
    where p.id = v_pid
      and p.store_id = p_store_id
      and p.environment = p_environment
      and p.is_deleted = false
    limit 1;

    if not found then
      raise exception 'PRODUCT_NOT_FOUND';
    end if;

    if v_product.is_sellable is distinct from true then
      raise exception 'PRODUCT_NOT_SELLABLE';
    end if;

    v_unit_factor := 1;
    v_qty_in_stock_unit := v_qty;
    v_sale_unit_label := coalesce(nullif(btrim(v_product.inventory_unit_label), ''), 'unit');
    v_original_price := coalesce(v_product.price, 0);
    v_cost := coalesce(v_product.cost_price, 0);
    v_has_exp := coalesce(v_product.has_expiration, false);
    v_line_name := coalesce(v_pname, v_product.name);
    v_presentation := null;
    v_bulk := null;

    if v_presentation_id is not null then
      select *
        into v_presentation
      from public.product_presentations pp
      where pp.id = v_presentation_id
        and pp.product_id = v_product.id
        and pp.environment = p_environment
        and pp.is_active = true
      limit 1;

      if not found then
        raise exception 'PRODUCT_PRESENTATION_NOT_FOUND';
      end if;

      v_unit_factor := v_presentation.unit_factor;
      v_qty_in_stock_unit := v_qty * v_unit_factor;
      v_sale_unit_label := v_presentation.name;
      v_original_price := coalesce(v_presentation.price, v_product.price, 0);
      v_cost := coalesce(v_product.cost_price, 0) * v_unit_factor;
      v_line_name := coalesce(v_pname, v_product.name || ' / ' || v_presentation.name);
    elsif v_product.product_kind = 'bulk' then
      select
        bc.product_id,
        bc.quantity_step,
        bc.min_quantity,
        bc.stock_unit_factor,
        bc.allows_fraction,
        mu.name as measure_unit_name
        into v_bulk
      from public.product_bulk_configs bc
      left join public.fe_measure_units mu
        on mu.country_code = bc.measure_unit_country_code
       and mu.id = bc.measure_unit_id
      where bc.product_id = v_product.id
        and bc.store_id = p_store_id
        and bc.environment = p_environment
      limit 1;

      if not found then
        raise exception 'PRODUCT_BULK_CONFIG_NOT_FOUND';
      end if;

      if coalesce(v_bulk.allows_fraction, true) = false and trunc(v_qty) <> v_qty then
        raise exception 'INVALID_QUANTITY';
      end if;

      if v_qty < v_bulk.min_quantity then
        raise exception 'INVALID_QUANTITY';
      end if;

      if round(v_qty / v_bulk.quantity_step, 6) <> round(round(v_qty / v_bulk.quantity_step), 6) then
        raise exception 'INVALID_QUANTITY';
      end if;

      v_unit_factor := v_bulk.stock_unit_factor;
      v_qty_in_stock_unit := v_qty * v_unit_factor;
      v_sale_unit_label := coalesce(nullif(btrim(v_product.inventory_unit_label), ''), nullif(btrim(v_bulk.measure_unit_name), ''), 'bulk');
      v_original_price := coalesce(v_product.price, 0);
      v_cost := coalesce(v_product.cost_price, 0) * v_unit_factor;
      v_line_name := coalesce(v_pname, v_product.name);
    end if;

    v_price := coalesce((v_item ->> 'unit_price')::numeric, v_original_price, 0);

    if coalesce(v_product.tracks_inventory, true) then
      if v_has_exp then
        select coalesce(sum(pb.quantity), 0)
          into v_available_stock
        from public.product_batches pb
        where pb.store_id = p_store_id
          and pb.product_id = v_product.id
          and pb.environment = p_environment
          and pb.expiration_date::date >= current_date;
      else
        select coalesce(si.on_hand, 0)
          into v_available_stock
        from public.stock_items si
        where si.store_id = p_store_id
          and si.product_id = v_product.id
          and si.environment = p_environment
        limit 1;
      end if;

      if coalesce(v_available_stock, 0) < v_qty_in_stock_unit then
        raise exception 'INSUFFICIENT_STOCK';
      end if;
    end if;

    v_subtotal := v_subtotal + (v_qty * v_price);
    v_discount := v_discount + v_disc;
    v_tax := v_tax + v_taxamount;

    v_resolved_item := jsonb_build_object(
      'product_id', v_product.id,
      'presentation_id', v_presentation_id,
      'qty', v_qty,
      'qty_in_stock_unit', v_qty_in_stock_unit,
      'sale_unit_label', v_sale_unit_label,
      'unit_factor', v_unit_factor,
      'product_kind', v_product.product_kind,
      'variant_snapshot', case when v_product.product_kind = 'variant_child' then v_product.variant_attributes else null end,
      'name', v_line_name,
      'unit_price', v_price,
      'discount', v_disc,
      'tax', v_taxamount,
      'original_price', v_original_price,
      'cost', v_cost,
      'has_expiration', v_has_exp,
      'tracks_inventory', coalesce(v_product.tracks_inventory, true)
    );

    v_resolved_items := v_resolved_items || jsonb_build_array(v_resolved_item);
  end loop;

  v_total := v_subtotal - v_discount + v_tax;

  insert into public.sales (
    business_id,
    store_id,
    environment,
    cash_register_id,
    cash_session_id,
    employee_id,
    status,
    subtotal,
    discount_total,
    tax_total,
    grand_total,
    currency_code,
    sale_timezone,
    payment_method,
    payment_amount,
    money_received,
    change_amount,
    customer_id,
    is_offline,
    paid_at,
    invoice_id,
    sale_date
  )
  values (
    v_business,
    p_store_id,
    p_environment,
    v_sess.cash_register_id,
    p_cash_session_id,
    v_actor_employee_id,
    'completed',
    v_subtotal,
    v_discount,
    v_tax,
    v_total,
    'USD',
    v_sale_timezone,
    p_method,
    p_amount,
    p_money_received,
    coalesce(p_change_amount, 0),
    p_customer_id,
    coalesce(p_is_offline, false),
    v_sale_date,
    p_invoice_id,
    v_sale_date
  )
  returning *
    into v_sale;

  for v_item in
    select * from jsonb_array_elements(v_resolved_items)
  loop
    insert into public.sale_items (
      sale_id,
      store_id,
      environment,
      product_id,
      product_presentation_id,
      employee_id,
      name,
      quantity,
      quantity_in_stock_unit,
      sale_unit_label,
      unit_factor,
      product_kind,
      variant_snapshot,
      original_price,
      cost,
      unit_price,
      discount_amount,
      tax_amount
    )
    values (
      v_sale.id,
      p_store_id,
      p_environment,
      (v_item ->> 'product_id')::uuid,
      nullif(v_item ->> 'presentation_id', '')::uuid,
      v_actor_employee_id,
      v_item ->> 'name',
      (v_item ->> 'qty')::numeric,
      (v_item ->> 'qty_in_stock_unit')::numeric,
      v_item ->> 'sale_unit_label',
      (v_item ->> 'unit_factor')::numeric,
      v_item ->> 'product_kind',
      nullif(v_item -> 'variant_snapshot', 'null'::jsonb),
      (v_item ->> 'original_price')::numeric,
      (v_item ->> 'cost')::numeric,
      (v_item ->> 'unit_price')::numeric,
      coalesce((v_item ->> 'discount')::numeric, 0),
      coalesce((v_item ->> 'tax')::numeric, 0)
    );

    if coalesce((v_item ->> 'tracks_inventory')::boolean, true) then
      if coalesce((v_item ->> 'has_expiration')::boolean, false) then
        perform public.consume_stock_fefo(
          p_store_id,
          (v_item ->> 'product_id')::uuid,
          p_environment,
          (v_item ->> 'qty_in_stock_unit')::numeric,
          v_sale.id,
          v_actor_employee_id
        );
      else
        insert into public.stock_movements (
          store_id,
          product_id,
          environment,
          type,
          quantity,
          reason,
          ref_table,
          ref_id,
          created_by,
          movement_timezone
        )
        values (
          p_store_id,
          (v_item ->> 'product_id')::uuid,
          p_environment,
          'out',
          (v_item ->> 'qty_in_stock_unit')::numeric,
          'sale',
          'sales',
          v_sale.id,
          v_actor_employee_id,
          v_sale_timezone
        );
      end if;
    end if;
  end loop;

  return v_sale;
end;
$$;

revoke all on function public.create_sale_pos(
  uuid,
  uuid,
  public.fiscal_env,
  jsonb,
  public.payment_method,
  numeric,
  bigint,
  numeric,
  timestamptz,
  boolean,
  numeric,
  uuid,
  uuid
) from public;

grant execute on function public.create_sale_pos(
  uuid,
  uuid,
  public.fiscal_env,
  jsonb,
  public.payment_method,
  numeric,
  bigint,
  numeric,
  timestamptz,
  boolean,
  numeric,
  uuid,
  uuid
) to authenticated, service_role;
