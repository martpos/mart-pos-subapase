-- Add sandbox/production environment scope to POS operational tables
-- and product soft delete, then align affected helper/RPC signatures.

alter table public.products
  add column if not exists environment public.fiscal_env not null default 'production',
  add column if not exists is_deleted boolean not null default false;

alter table public.product_batches
  add column if not exists environment public.fiscal_env not null default 'production';

alter table public.stock_items
  add column if not exists environment public.fiscal_env not null default 'production';

alter table public.stock_movements
  add column if not exists environment public.fiscal_env not null default 'production';

alter table public.sales
  add column if not exists environment public.fiscal_env not null default 'production';

alter table public.sale_items
  add column if not exists environment public.fiscal_env not null default 'production';

drop index if exists public.idx_products_store_created_at;
drop index if exists public.idx_products_store_status;
create index if not exists idx_products_store_environment_created_at
  on public.products(store_id, environment, created_at desc);
create index if not exists idx_products_store_environment_status
  on public.products(store_id, environment, status, is_deleted);

alter table public.product_batches
  drop constraint if exists uq_product_batches;
alter table public.product_batches
  drop constraint if exists uq_product_batches_environment;
alter table public.product_batches
  add constraint uq_product_batches_environment
  unique (product_id, store_id, environment, expiration_date);
create index if not exists idx_product_batches_store_environment_product
  on public.product_batches(store_id, environment, product_id, expiration_date);

alter table public.stock_items
  drop constraint if exists uq_stock;
alter table public.stock_items
  drop constraint if exists uq_stock_environment;
alter table public.stock_items
  add constraint uq_stock_environment unique (store_id, product_id, environment);
create index if not exists idx_stock_items_store_environment_product
  on public.stock_items(store_id, environment, product_id);

create index if not exists idx_stock_movements_store_environment_date
  on public.stock_movements(store_id, environment, date desc);
create index if not exists idx_stock_movements_store_environment_product
  on public.stock_movements(store_id, environment, product_id, date desc);

alter table public.sales
  drop constraint if exists sales_invoice_id_key;
alter table public.sales
  drop constraint if exists sales_store_environment_invoice_id_key;
alter table public.sales
  add constraint sales_store_environment_invoice_id_key
  unique nulls distinct (store_id, environment, invoice_id);
create index if not exists idx_sales_store_environment_created_at
  on public.sales(store_id, environment, created_at desc);

create index if not exists idx_sale_items_sale_environment
  on public.sale_items(sale_id, environment);

-- Drop legacy overloads/signatures that would otherwise remain callable.
drop function if exists public.consume_stock_fefo(uuid, uuid, numeric, uuid);

drop function if exists public.create_product_secure(
  uuid,
  uuid,
  text,
  text,
  numeric,
  numeric,
  numeric,
  numeric,
  numeric,
  uuid,
  text,
  boolean
);
drop function if exists public.get_store_products(
  uuid,
  text,
  text,
  text,
  public.product_status,
  integer,
  integer
);
drop function if exists public.search_products(uuid, text, text);
drop function if exists public.create_product_stock_in(uuid, uuid, numeric, uuid, numeric);
drop function if exists public.create_product_stock_in_with_expiration(uuid, uuid, numeric, timestamptz, uuid, numeric);
drop function if exists public.create_product_stock_out(uuid, uuid, numeric, uuid, text);
drop function if exists public.create_product_stock_out_from_batch(uuid, uuid, uuid, numeric, uuid, text);
drop function if exists public.get_stock_movements(uuid, text, timestamptz, timestamptz, uuid, numeric, numeric);
drop function if exists public.get_stock_movements(uuid, text, timestamptz, timestamptz, uuid, numeric, numeric, integer, integer);

drop function if exists public.create_sale_pos(
  uuid,
  uuid,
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
drop function if exists public.create_sale_pos(
  uuid,
  uuid,
  jsonb,
  public.payment_method,
  numeric,
  bigint,
  numeric,
  timestamptz,
  boolean,
  numeric,
  uuid
);
drop function if exists public.create_sale(uuid, uuid, jsonb, public.payment_method, numeric, uuid);
drop function if exists public.create_sale(uuid, uuid, jsonb, public.payment_method, numeric, bigint, numeric, timestamptz, uuid);
drop function if exists public.create_sale(uuid, uuid, jsonb, public.payment_method, numeric, bigint, numeric, timestamptz, boolean, numeric, uuid);
drop function if exists public.create_sale(uuid, uuid, jsonb, public.payment_method, numeric, uuid, uuid);
drop function if exists public.create_sale(uuid, uuid, jsonb, public.payment_method, numeric, bigint, numeric, timestamptz, uuid, uuid);
drop function if exists public.create_sale(uuid, uuid, jsonb, public.payment_method, numeric, bigint, numeric, timestamptz, boolean, numeric, uuid, uuid);
drop function if exists public.get_sales_history(uuid, timestamptz, timestamptz, public.sale_status, uuid, uuid, int, int, uuid, text);
drop function if exists public.get_sale_by_id_or_number(uuid, uuid, bigint, uuid);
drop function if exists public.get_sales_by_register(uuid, uuid, bigint, integer, integer, uuid);
drop function if exists public.get_sales_trend(uuid, text, uuid);
drop function if exists public.get_monthly_sales_comparison(uuid, uuid);
-- Canonical helper: returns plan limits/usage/remaining for store business scope
drop function if exists public.get_auth_plan_usage_context(uuid);

create or replace function public.get_auth_plan_usage_context(
  p_store_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_uid uuid := auth.uid();
  v_store public.stores;
  v_sub public.account_subscriptions;
  v_tier public.billing_tiers;
  v_auth_allowed boolean := false;

  u_stores int := 0;
  u_employees int := 0;
  u_registers int := 0;
  u_categories int := 0;
  u_products int := 0;
  u_customers int := 0;
  u_sales_current_month int := 0;

  v_limits jsonb := '{}'::jsonb;

  v_max_stores int;
  v_max_employees int;
  v_max_registers int;
  v_max_categories int;
  v_max_products int;
  v_max_customers int;
  v_max_sales_per_month int;
begin
  if v_uid is null then
    raise exception 'AUTH_NOT_AUTHENTICATED';
  end if;

  if p_store_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_store
  from public.stores s
  where s.id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  if v_store.is_active is distinct from true then
    raise exception 'STORE_INACTIVE';
  end if;

  select (
    exists (
      select 1
      from public.business b
      where b.id = v_store.business_id
        and b.auth_user_id = v_uid
    )
    or exists (
      select 1
      from public.employees e
      where e.auth_user_id = v_uid
        and e.store_id = p_store_id
        and e.is_active = true
        and e.is_fired = false
        and e.role in ('owner', 'admin')
    )
  )
  into v_auth_allowed;

  if not v_auth_allowed then
    raise exception 'ACCESS_DENIED_NOT_ALLOWED_AUTH_USER';
  end if;

  -- Prefer live subscription; fallback to latest environment.
  select s.*
    into v_sub
  from public.account_subscriptions s
  where s.account_id = v_uid
    and s.environment = 'live'
  order by s.updated_at desc
  limit 1;

  if v_sub.id is null then
    select s.*
      into v_sub
    from public.account_subscriptions s
    where s.account_id = v_uid
    order by s.updated_at desc
    limit 1;
  end if;

  if v_sub.id is null then
    -- Virtual starter when no subscription row exists yet.
    select t.*
      into v_tier
    from public.billing_tiers t
    where t.code = 'starter'
      and t.is_active = true
    limit 1;
  else
    select t.*
      into v_tier
    from public.billing_tiers t
    where t.id = v_sub.billing_tier_id
      and t.is_active = true
    limit 1;
  end if;

  if v_tier.id is null then
    raise exception 'BILLING_TIER_NOT_FOUND';
  end if;

  v_limits := coalesce(v_tier.entitlements -> 'limits', '{}'::jsonb);

  v_max_stores := nullif(v_limits ->> 'stores', '')::int;
  v_max_employees := nullif(v_limits ->> 'employees', '')::int;
  v_max_registers := nullif(v_limits ->> 'registers', '')::int;
  v_max_categories := nullif(v_limits ->> 'categories', '')::int;
  v_max_products := nullif(v_limits ->> 'products', '')::int;
  v_max_customers := nullif(v_limits ->> 'customers', '')::int;
  v_max_sales_per_month := nullif(v_limits ->> 'sales_per_month', '')::int;

  select count(*)
    into u_stores
  from public.stores s
  where s.business_id = v_store.business_id
    and s.is_active = true;

  select count(*)
    into u_employees
  from public.employees e
  join public.stores s on s.id = e.store_id
  where s.business_id = v_store.business_id
    and e.is_active = true
    and e.is_fired = false;

  select count(*)
    into u_registers
  from public.cash_registers cr
  join public.stores s on s.id = cr.store_id
  where s.business_id = v_store.business_id;

  select count(*)
    into u_categories
  from public.categories c
  join public.stores s on s.id = c.store_id
  where s.business_id = v_store.business_id
    and c.is_active = true;

  select count(*)
    into u_products
  from public.products p
  join public.stores s on s.id = p.store_id
  where s.business_id = v_store.business_id
    and p.is_deleted = false;

  select count(*)
    into u_customers
  from public.customers c
  join public.stores s on s.id = c.store_id
  where s.business_id = v_store.business_id
    and c.is_active = true;

  select count(*)
    into u_sales_current_month
  from public.sales sa
  where sa.business_id = v_store.business_id
    and sa.status = 'completed'
    and sa.created_at >= date_trunc('month', now())
    and sa.created_at < (date_trunc('month', now()) + interval '1 month');

  return jsonb_build_object(
    'business_id', v_store.business_id,
    'store_id', v_store.id,
    'subscription_status', coalesce(v_sub.status, 'starter'),
    'billing_tier_id', v_tier.id,
    'billing_tier_code', v_tier.code,
    'limits', jsonb_build_object(
      'stores', v_max_stores,
      'employees', v_max_employees,
      'registers', v_max_registers,
      'categories', v_max_categories,
      'products', v_max_products,
      'customers', v_max_customers,
      'sales_per_month', v_max_sales_per_month,
      -- Compatibility aliases for existing limit readers.
      'max_stores', v_max_stores,
      'max_employees', v_max_employees,
      'max_cash_registers', v_max_registers,
      'max_categories', v_max_categories,
      'max_products', v_max_products,
      'max_customers', v_max_customers,
      'max_sales_per_month', v_max_sales_per_month
    ),
    'usage', jsonb_build_object(
      'stores', u_stores,
      'employees', u_employees,
      'cash_registers', u_registers,
      'categories', u_categories,
      'products', u_products,
      'customers', u_customers,
      'sales_current_month', u_sales_current_month
    ),
    'remaining', jsonb_build_object(
      'stores', case when v_max_stores is null then null else v_max_stores - u_stores end,
      'employees', case when v_max_employees is null then null else v_max_employees - u_employees end,
      'registers', case when v_max_registers is null then null else v_max_registers - u_registers end,
      'categories', case when v_max_categories is null then null else v_max_categories - u_categories end,
      'products', case when v_max_products is null then null else v_max_products - u_products end,
      'customers', case when v_max_customers is null then null else v_max_customers - u_customers end,
      'sales_per_month', case when v_max_sales_per_month is null then null else v_max_sales_per_month - u_sales_current_month end
    )
  );
end;
$$;

revoke all on function public.get_auth_plan_usage_context(uuid) from public;
grant execute on function public.get_auth_plan_usage_context(uuid) to authenticated, service_role;

-- Canonical helper: apply stock movement into stock_items scoped by environment.

create or replace function app.apply_stock_movement()
returns trigger
language plpgsql
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
begin
  insert into public.stock_items (
    store_id,
    product_id,
    environment,
    on_hand
  )
  values (
    new.store_id,
    new.product_id,
    new.environment,
    0
  )
  on conflict (store_id, product_id, environment) do nothing;

  if new.type = 'in' then
    update public.stock_items
      set on_hand = on_hand + new.quantity,
          updated_at = now()
    where store_id = new.store_id
      and product_id = new.product_id
      and environment = new.environment;
  elsif new.type = 'out' then
    update public.stock_items
      set on_hand = on_hand - new.quantity,
          updated_at = now()
    where store_id = new.store_id
      and product_id = new.product_id
      and environment = new.environment;
  elsif new.type = 'adjust' then
    update public.stock_items
      set on_hand = on_hand + new.quantity,
          updated_at = now()
    where store_id = new.store_id
      and product_id = new.product_id
      and environment = new.environment;
  end if;

  return new;
end;
$$;

-- Canonical helper: consume FEFO stock scoped by environment.

create or replace function public.consume_stock_fefo(
  p_store_id uuid,
  p_product_id uuid,
  p_environment public.fiscal_env,
  p_quantity numeric,
  p_ref_sale_id uuid,
  p_employee_id uuid
) returns void
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_remaining numeric := p_quantity;
  v_batch record;
begin
  if p_store_id is null
     or p_product_id is null
     or p_environment is null
     or p_quantity is null
     or p_quantity <= 0
     or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  for v_batch in
    select *
    from public.product_batches
    where store_id = p_store_id
      and product_id = p_product_id
      and environment = p_environment
      and quantity > 0
      and expiration_date >= current_date
    order by expiration_date asc
    for update
  loop
    exit when v_remaining <= 0;

    if v_batch.quantity >= v_remaining then
      update public.product_batches
      set quantity = quantity - v_remaining,
          updated_at = now()
      where id = v_batch.id;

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
        created_by
      ) values (
        p_store_id,
        p_product_id,
        p_environment,
        v_batch.id,
        'out',
        v_remaining,
        'sale_fefo',
        'sales',
        p_ref_sale_id,
        p_employee_id
      );

      v_remaining := 0;
    else
      update public.product_batches
      set quantity = 0,
          updated_at = now()
      where id = v_batch.id;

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
        created_by
      ) values (
        p_store_id,
        p_product_id,
        p_environment,
        v_batch.id,
        'out',
        v_batch.quantity,
        'sale_fefo',
        'sales',
        p_ref_sale_id,
        p_employee_id
      );

      v_remaining := v_remaining - v_batch.quantity;
    end if;
  end loop;

  if v_remaining > 0 then
    insert into public.stock_movements (
      store_id,
      product_id,
      environment,
      type,
      quantity,
      reason,
      ref_table,
      ref_id,
      created_by
    ) values (
      p_store_id,
      p_product_id,
      p_environment,
      'out',
      v_remaining,
      'emergency_sale_fefo',
      'sales',
      p_ref_sale_id,
      p_employee_id
    );
  end if;
end;
$$;

-- Canonical RPC: create product with mandatory employee session context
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
  numeric,
  uuid,
  text,
  boolean
);

create or replace function public.create_product_secure(
  p_store_id uuid,
  p_employee_id uuid,
  p_environment public.fiscal_env,
  p_name text,
  p_sku text default null,
  p_price numeric default 0,
  p_secondary_price numeric default null,
  p_tertiary_price numeric default null,
  p_cost_price numeric default null,
  p_tax numeric default 0,
  p_category_id uuid default null,
  p_barcode text default null,
  p_has_expiration boolean default false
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
  v_category public.categories;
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

  if p_name is null or btrim(p_name) = '' then
    raise exception 'PRODUCT_NAME_REQUIRED';
  end if;

  if coalesce(p_price, 0) < 0
     or coalesce(p_tax, 0) < 0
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
    has_expiration,
    status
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
    coalesce(p_tax, 0),
    coalesce(p_has_expiration, false),
    'active'
  )
  returning *;
end;
$$;

revoke all on function public.create_product_secure(
  uuid,
  uuid,
  public.fiscal_env,
  text,
  text,
  numeric,
  numeric,
  numeric,
  numeric,
  numeric,
  uuid,
  text,
  boolean
) from public;

grant execute on function public.create_product_secure(
  uuid,
  uuid,
  public.fiscal_env,
  text,
  text,
  numeric,
  numeric,
  numeric,
  numeric,
  numeric,
  uuid,
  text,
  boolean
) to authenticated, service_role;

-- Canonical RPC: list store products for authenticated owner/admin context.

drop function if exists public.get_store_products(
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  public.product_status,
  integer,
  integer
);

create or replace function public.get_store_products(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_search text default null,
  p_product_id text default null,
  p_sku text default null,
  p_status public.product_status default null,
  p_limit integer default 20,
  p_offset integer default 0
) returns table(
  id uuid,
  store_id uuid,
  environment public.fiscal_env,
  name text,
  sku text,
  barcode text,
  image_url text,
  price numeric,
  secondary_price numeric,
  tertiary_price numeric,
  cost_price numeric,
  tax numeric,
  status public.product_status,
  category_id uuid,
  category_name text,
  on_hand numeric,
  has_expiration boolean,
  created_at timestamptz,
  updated_at timestamptz,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
begin
  if p_store_id is null or p_environment is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  return query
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
    c.name as category_name,
    coalesce(si.on_hand, 0) as on_hand,
    p.has_expiration,
    p.created_at,
    p.updated_at,
    count(p.id) over() as total_count
  from public.products p
  left join public.categories c
    on c.id = p.category_id
  left join public.stock_items si
    on si.product_id = p.id
   and si.store_id = p_store_id
   and si.environment = p_environment
  where p.store_id = p_store_id
    and p.environment = p_environment
    and p.is_deleted = false
    and (p_product_id is null or p.id::text = trim(p_product_id))
    and (p_sku is null or p.sku ilike '%' || trim(p_sku) || '%')
    and (
      p_search is null
      or (
        p.name ilike '%' || trim(p_search) || '%'
        or p.sku ilike '%' || trim(p_search) || '%'
        or p.barcode ilike '%' || trim(p_search) || '%'
      )
    )
    and (p_status is null or p.status = p_status)
  order by p.created_at desc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_store_products(
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  public.product_status,
  integer,
  integer
) from public;

grant execute on function public.get_store_products(
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  public.product_status,
  integer,
  integer
) to authenticated, service_role;

-- Canonical RPC: search products with authenticated store-context validation.
-- No role gate: any authenticated user in store context can search.

drop function if exists public.search_products(uuid, public.fiscal_env, text, text);

create or replace function public.search_products(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_term text,
  p_mode text default 'search'
) returns table(
  id uuid,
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
  has_expired_stock boolean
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
      c.name as category
    from public.products p
    left join public.categories c
      on c.id = p.category_id
    where p.store_id = p_store_id
      and p.environment = p_environment
      and p.is_deleted = false
      and p.status = 'active'
      and (
        (v_mode = 'scan' and p.barcode = v_term)
        or
        (v_mode <> 'scan' and (
          p.name ilike '%' || v_term || '%'
          or p.sku ilike '%' || v_term || '%'
          or p.barcode ilike '%' || v_term || '%'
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
  )
  select
    bp.id,
    bp.environment,
    bp.name,
    bp.sku,
    bp.price,
    bp.secondary_price,
    bp.tertiary_price,
    bp.cost_price,
    bp.tax,
    bp.barcode,
    bp.image_url,
    bp.category,
    sc.on_hand,
    bp.has_expiration,
    sc.has_expired_stock
  from base_products bp
  join stock_calc sc
    on sc.product_id = bp.id
  order by bp.name;
end;
$$;

revoke all on function public.search_products(uuid, public.fiscal_env, text, text) from public;
grant execute on function public.search_products(uuid, public.fiscal_env, text, text) to authenticated, service_role;

-- Canonical RPC: set product data with mandatory actor context helper

drop function if exists public.set_product_data(
  uuid,
  uuid,
  text,
  text,
  uuid,
  numeric,
  numeric,
  numeric,
  numeric,
  text,
  numeric
);

create or replace function public.set_product_data(
  p_product_id uuid,
  p_employee_id uuid,
  p_name text default null,
  p_sku text default null,
  p_category_id uuid default null,
  p_price numeric default null,
  p_secondary_price numeric default null,
  p_tertiary_price numeric default null,
  p_cost_price numeric default null,
  p_barcode text default null,
  p_tax numeric default null
) returns public.products
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_prod public.products;
  v_updated public.products;
begin
  if p_product_id is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_prod
  from public.products p
  where p.id = p_product_id
  limit 1;

  if not found then
    raise exception 'PRODUCT_NOT_FOUND';
  end if;

  if v_prod.is_deleted then
    raise exception 'PRODUCT_DELETED';
  end if;

  v_ctx := public.require_rpc_actor_context(v_prod.store_id, p_employee_id);
  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_SET_PRODUCT_DATA';
  end if;

  update public.products p
  set name = coalesce(p_name, p.name),
      sku = p_sku,
      barcode = p_barcode,
      category_id = p_category_id,
      price = coalesce(p_price, p.price),
      secondary_price = p_secondary_price,
      tertiary_price = p_tertiary_price,
      cost_price = p_cost_price,
      tax = coalesce(p_tax, p.tax),
      updated_at = now()
  where p.id = p_product_id
  returning *
    into v_updated;

  return v_updated;
end;
$$;

revoke all on function public.set_product_data(
  uuid,
  uuid,
  text,
  text,
  uuid,
  numeric,
  numeric,
  numeric,
  numeric,
  text,
  numeric
) from public;

grant execute on function public.set_product_data(
  uuid,
  uuid,
  text,
  text,
  uuid,
  numeric,
  numeric,
  numeric,
  numeric,
  text,
  numeric
) to authenticated, service_role;

-- Canonical RPC: set product active status with mandatory actor context helper

drop function if exists public.set_product_status(
  uuid,
  boolean,
  uuid
);

drop function if exists public.set_product_active_status(
  uuid,
  boolean,
  uuid
);

create or replace function public.set_product_active_status(
  p_product_id uuid,
  p_active boolean,
  p_employee_id uuid
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_prod public.products;
  v_current_status text;
  v_new_status public.product_status;
begin
  if p_product_id is null or p_active is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_prod
  from public.products p
  where p.id = p_product_id
  limit 1;

  if not found then
    raise exception 'PRODUCT_NOT_FOUND';
  end if;

  v_ctx := public.require_rpc_actor_context(v_prod.store_id, p_employee_id);
  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_SET_PRODUCT_ACTIVE_STATUS';
  end if;

  if v_prod.store_id is distinct from (v_ctx ->> 'store_id')::uuid then
    raise exception 'PRODUCT_STORE_MISMATCH';
  end if;

  if v_prod.is_deleted then
    raise exception 'PRODUCT_DELETED';
  end if;

  v_current_status := coalesce(v_prod.status::text, 'inactive');
  v_new_status := case when p_active then 'active'::public.product_status else 'inactive'::public.product_status end;

  if v_current_status = v_new_status::text then
    return json_build_object(
      'product_id', v_prod.id,
      'new_status', v_prod.status,
      'updated_at', v_prod.updated_at
    );
  end if;

  update public.products p
  set status = v_new_status,
      updated_at = now()
  where p.id = p_product_id
  returning *
    into v_prod;

  return json_build_object(
    'product_id', v_prod.id,
    'new_status', v_prod.status,
    'updated_at', v_prod.updated_at
  );
end;
$$;

revoke all on function public.set_product_active_status(
  uuid,
  boolean,
  uuid
) from public;

grant execute on function public.set_product_active_status(
  uuid,
  boolean,
  uuid
) to authenticated, service_role;

-- Canonical RPC: soft delete or restore product with actor-context validation.

drop function if exists public.set_product_deleted_status(uuid, boolean, uuid);

create or replace function public.set_product_deleted_status(
  p_product_id uuid,
  p_is_deleted boolean,
  p_employee_id uuid
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_prod public.products;
begin
  if p_product_id is null or p_is_deleted is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_prod
  from public.products p
  where p.id = p_product_id
  limit 1;

  if not found then
    raise exception 'PRODUCT_NOT_FOUND';
  end if;

  v_ctx := public.require_rpc_actor_context(v_prod.store_id, p_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_SET_PRODUCT_ACTIVE_STATUS';
  end if;

  update public.products p
  set is_deleted = p_is_deleted,
      updated_at = now()
  where p.id = p_product_id
  returning *
    into v_prod;

  return json_build_object(
    'product_id', v_prod.id,
    'is_deleted', v_prod.is_deleted,
    'updated_at', v_prod.updated_at
  );
end;
$$;

revoke all on function public.set_product_deleted_status(uuid, boolean, uuid) from public;
grant execute on function public.set_product_deleted_status(uuid, boolean, uuid) to authenticated, service_role;

-- Canonical RPCs: product stock movements with mandatory actor-context validation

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
  v_ctx jsonb;
  v_prod public.products;
  v_movement_id uuid;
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

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);
  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_STOCK_IN';
  end if;

  insert into public.stock_movements (
    store_id,
    product_id,
    environment,
    type,
    quantity,
    unit_cost,
    reason,
    created_by
  )
  values (
    p_store_id,
    p_product_id,
    p_environment,
    'in',
    p_qty,
    p_cost,
    'manual_add',
    p_employee_id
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
  v_ctx jsonb;
  v_prod public.products;
  v_batch_id uuid;
  v_movement_id uuid;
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

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);
  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_STOCK_IN';
  end if;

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
    created_by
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
    p_employee_id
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
  v_ctx jsonb;
  v_prod public.products;
  v_movement_id uuid;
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

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);
  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_STOCK_OUT';
  end if;

  insert into public.stock_movements (
    store_id,
    product_id,
    environment,
    type,
    quantity,
    unit_cost,
    reason,
    created_by
  )
  values (
    p_store_id,
    p_product_id,
    p_environment,
    'out',
    p_qty,
    null,
    coalesce(p_reason, 'manual_remove'),
    p_employee_id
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
  v_ctx jsonb;
  v_batch public.product_batches;
  v_movement_id uuid;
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
    created_by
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
    p_employee_id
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

-- Canonical RPC: paginated stock movements scoped by environment.

drop function if exists public.get_stock_movements(
  uuid,
  public.fiscal_env,
  text,
  timestamptz,
  timestamptz,
  uuid,
  numeric,
  numeric,
  integer,
  integer
);

create or replace function public.get_stock_movements(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_type text default null,
  p_from_date timestamptz default null,
  p_to_date timestamptz default null,
  p_product_id uuid default null,
  p_min_qty numeric default null,
  p_max_qty numeric default null,
  p_limit integer default 10,
  p_offset integer default 0
) returns table(
  id uuid,
  store_id uuid,
  product_id uuid,
  environment public.fiscal_env,
  date timestamptz,
  type public.movement_type,
  quantity numeric,
  unit_cost numeric,
  reason text,
  ref_table text,
  ref_id uuid,
  created_by uuid,
  created_at timestamptz,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_from timestamptz;
  v_to timestamptz;
begin
  if p_store_id is null or p_environment is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  v_to := coalesce(p_to_date, now());
  v_from := coalesce(p_from_date, v_to - interval '360 days');

  return query
  with filtered as (
    select
      sm.id,
      sm.store_id,
      sm.product_id,
      sm.environment,
      sm.date,
      sm.type,
      sm.quantity,
      sm.unit_cost,
      sm.reason,
      sm.ref_table,
      sm.ref_id,
      sm.created_by,
      sm.created_at
    from public.stock_movements sm
    where sm.store_id = p_store_id
      and sm.environment = p_environment
      and (p_type is null or sm.type = p_type::public.movement_type)
      and sm.date >= v_from
      and sm.date <= v_to
      and (p_product_id is null or sm.product_id = p_product_id)
      and (p_min_qty is null or sm.quantity >= p_min_qty)
      and (p_max_qty is null or sm.quantity <= p_max_qty)
  ),
  counted as (
    select count(*) as total from filtered
  )
  select
    f.id,
    f.store_id,
    f.product_id,
    f.environment,
    f.date,
    f.type,
    f.quantity,
    f.unit_cost,
    f.reason,
    f.ref_table,
    f.ref_id,
    f.created_by,
    f.created_at,
    c.total as total_count
  from filtered f, counted c
  order by f.date desc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_stock_movements(
  uuid,
  public.fiscal_env,
  text,
  timestamptz,
  timestamptz,
  uuid,
  numeric,
  numeric,
  integer,
  integer
) from public;

grant execute on function public.get_stock_movements(
  uuid,
  public.fiscal_env,
  text,
  timestamptz,
  timestamptz,
  uuid,
  numeric,
  numeric,
  integer,
  integer
) to authenticated, service_role;

-- Canonical RPC: create sale with mandatory actor-context helper validation.
-- NOTE: migration is responsible for dropping legacy overloads.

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
  v_max_sales_per_month int;
  v_sales_current_month int;
  v_subtotal numeric := 0;
  v_discount numeric := 0;
  v_tax numeric := 0;
  v_total numeric := 0;
  v_item jsonb;
  v_pid uuid;
  v_qty numeric;
  v_price numeric;
  v_disc numeric;
  v_taxamount numeric;
  v_pname text;
  v_product_name text;
  v_original_price numeric(14,2);
  v_cost numeric(14,2);
  v_has_exp boolean;
  v_sale_date timestamptz;
  v_customer public.customers;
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
    and cs.status = 'open'
  limit 1;

  if not found then
    raise exception 'BAD_REQUEST';
  end if;

  if v_sess.store_id is distinct from p_store_id then
    raise exception 'BAD_REQUEST';
  end if;

  select s.business_id
    into v_business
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
    v_qty := coalesce((v_item ->> 'qty')::numeric, 0);
    v_price := coalesce((v_item ->> 'unit_price')::numeric, 0);
    v_disc := coalesce((v_item ->> 'discount')::numeric, 0);
    v_taxamount := coalesce((v_item ->> 'tax')::numeric, 0);

    if v_qty <= 0 then
      raise exception 'INVALID_QUANTITY';
    end if;

    v_subtotal := v_subtotal + (v_qty * v_price);
    v_discount := v_discount + v_disc;
    v_tax := v_tax + v_taxamount;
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
    select * from jsonb_array_elements(coalesce(p_items, '[]'::jsonb))
  loop
    v_pid := (v_item ->> 'product_id')::uuid;
    v_qty := coalesce((v_item ->> 'qty')::numeric, 0);
    v_price := coalesce((v_item ->> 'unit_price')::numeric, 0);
    v_disc := coalesce((v_item ->> 'discount')::numeric, 0);
    v_taxamount := coalesce((v_item ->> 'tax')::numeric, 0);
    v_pname := nullif(v_item ->> 'name', '');

    select
      p.name,
      p.price,
      p.cost_price,
      p.has_expiration
      into v_product_name,
           v_original_price,
           v_cost,
           v_has_exp
    from public.products p
    where p.id = v_pid
      and p.store_id = p_store_id
      and p.environment = p_environment
      and p.is_deleted = false
    limit 1;

    if not found then
      raise exception 'PRODUCT_NOT_FOUND';
    end if;

    insert into public.sale_items (
      sale_id,
      store_id,
      environment,
      product_id,
      employee_id,
      name,
      quantity,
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
      v_pid,
      v_actor_employee_id,
      coalesce(v_pname, v_product_name),
      v_qty,
      coalesce(v_original_price, v_price),
      coalesce(v_cost, 0),
      v_price,
      v_disc,
      v_taxamount
    );

    if v_has_exp then
      perform public.consume_stock_fefo(
        p_store_id,
        v_pid,
        p_environment,
        v_qty,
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
        created_by
      )
      values (
        p_store_id,
        v_pid,
        p_environment,
        'out',
        v_qty,
        'sale',
        'sales',
        v_sale.id,
        v_actor_employee_id
      );
    end if;
  end loop;

  return v_sale;
end;
$$;

create or replace function public.create_sale(
  p_store_id uuid,
  p_cash_session_id uuid,
  p_environment public.fiscal_env,
  p_items jsonb,
  p_method public.payment_method,
  p_amount numeric,
  p_employee_id uuid
) returns public.sales
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
begin
  return public.create_sale_pos(
    p_store_id,
    p_cash_session_id,
    p_environment,
    p_items,
    p_method,
    p_amount,
    null,
    null,
    null,
    false,
    0,
    p_employee_id
  );
end;
$$;

create or replace function public.create_sale(
  p_store_id uuid,
  p_cash_session_id uuid,
  p_environment public.fiscal_env,
  p_items jsonb,
  p_method public.payment_method,
  p_amount numeric,
  p_invoice_id bigint,
  p_money_received numeric,
  p_sale_date timestamptz,
  p_employee_id uuid
) returns public.sales
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
begin
  return public.create_sale_pos(
    p_store_id,
    p_cash_session_id,
    p_environment,
    p_items,
    p_method,
    p_amount,
    p_invoice_id,
    p_money_received,
    p_sale_date,
    false,
    0,
    p_employee_id
  );
end;
$$;

create or replace function public.create_sale(
  p_store_id uuid,
  p_cash_session_id uuid,
  p_environment public.fiscal_env,
  p_items jsonb,
  p_method public.payment_method,
  p_amount numeric,
  p_invoice_id bigint,
  p_money_received numeric,
  p_sale_date timestamptz,
  p_is_offline boolean,
  p_change_amount numeric,
  p_employee_id uuid
) returns public.sales
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
begin
  return public.create_sale_pos(
    p_store_id,
    p_cash_session_id,
    p_environment,
    p_items,
    p_method,
    p_amount,
    p_invoice_id,
    p_money_received,
    p_sale_date,
    p_is_offline,
    p_change_amount,
    p_employee_id
  );
end;
$$;

create or replace function public.create_sale(
  p_store_id uuid,
  p_cash_session_id uuid,
  p_environment public.fiscal_env,
  p_items jsonb,
  p_method public.payment_method,
  p_amount numeric,
  p_employee_id uuid,
  p_customer_id uuid
) returns public.sales
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
begin
  return public.create_sale_pos(
    p_store_id,
    p_cash_session_id,
    p_environment,
    p_items,
    p_method,
    p_amount,
    null,
    null,
    null,
    false,
    0,
    p_employee_id,
    p_customer_id
  );
end;
$$;

create or replace function public.create_sale(
  p_store_id uuid,
  p_cash_session_id uuid,
  p_environment public.fiscal_env,
  p_items jsonb,
  p_method public.payment_method,
  p_amount numeric,
  p_invoice_id bigint,
  p_money_received numeric,
  p_sale_date timestamptz,
  p_employee_id uuid,
  p_customer_id uuid
) returns public.sales
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
begin
  return public.create_sale_pos(
    p_store_id,
    p_cash_session_id,
    p_environment,
    p_items,
    p_method,
    p_amount,
    p_invoice_id,
    p_money_received,
    p_sale_date,
    false,
    0,
    p_employee_id,
    p_customer_id
  );
end;
$$;

create or replace function public.create_sale(
  p_store_id uuid,
  p_cash_session_id uuid,
  p_environment public.fiscal_env,
  p_items jsonb,
  p_method public.payment_method,
  p_amount numeric,
  p_invoice_id bigint,
  p_money_received numeric,
  p_sale_date timestamptz,
  p_is_offline boolean,
  p_change_amount numeric,
  p_employee_id uuid,
  p_customer_id uuid
) returns public.sales
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
begin
  return public.create_sale_pos(
    p_store_id,
    p_cash_session_id,
    p_environment,
    p_items,
    p_method,
    p_amount,
    p_invoice_id,
    p_money_received,
    p_sale_date,
    p_is_offline,
    p_change_amount,
    p_employee_id,
    p_customer_id
  );
end;
$$;

revoke all on function public.create_sale(
  uuid, uuid, public.fiscal_env, jsonb, public.payment_method, numeric, uuid
) from public;
revoke all on function public.create_sale(
  uuid, uuid, public.fiscal_env, jsonb, public.payment_method, numeric, uuid, uuid
) from public;
revoke all on function public.create_sale(
  uuid, uuid, public.fiscal_env, jsonb, public.payment_method, numeric, bigint, numeric, timestamptz, uuid, uuid
) from public;
revoke all on function public.create_sale(
  uuid, uuid, public.fiscal_env, jsonb, public.payment_method, numeric, bigint, numeric, timestamptz, boolean, numeric, uuid, uuid
) from public;
revoke all on function public.create_sale(
  uuid, uuid, public.fiscal_env, jsonb, public.payment_method, numeric, bigint, numeric, timestamptz, uuid
) from public;
revoke all on function public.create_sale(
  uuid, uuid, public.fiscal_env, jsonb, public.payment_method, numeric, bigint, numeric, timestamptz, boolean, numeric, uuid
) from public;

grant execute on function public.create_sale(
  uuid, uuid, public.fiscal_env, jsonb, public.payment_method, numeric, uuid
) to authenticated, service_role;
grant execute on function public.create_sale(
  uuid, uuid, public.fiscal_env, jsonb, public.payment_method, numeric, uuid, uuid
) to authenticated, service_role;
grant execute on function public.create_sale(
  uuid, uuid, public.fiscal_env, jsonb, public.payment_method, numeric, bigint, numeric, timestamptz, uuid, uuid
) to authenticated, service_role;
grant execute on function public.create_sale(
  uuid, uuid, public.fiscal_env, jsonb, public.payment_method, numeric, bigint, numeric, timestamptz, boolean, numeric, uuid, uuid
) to authenticated, service_role;
grant execute on function public.create_sale(
  uuid, uuid, public.fiscal_env, jsonb, public.payment_method, numeric, bigint, numeric, timestamptz, uuid
) to authenticated, service_role;
grant execute on function public.create_sale(
  uuid, uuid, public.fiscal_env, jsonb, public.payment_method, numeric, bigint, numeric, timestamptz, boolean, numeric, uuid
) to authenticated, service_role;

-- Canonical RPC: paginated sales history.
-- Employee display name resolves from sales.employee_id (actor of sale).

drop function if exists public.get_sales_history(
  uuid,
  public.fiscal_env,
  timestamptz,
  timestamptz,
  public.sale_status,
  uuid,
  uuid,
  int,
  int,
  uuid,
  text
);

create or replace function public.get_sales_history(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_start_date timestamptz default null,
  p_end_date timestamptz default null,
  p_status public.sale_status default null,
  p_employee_id uuid default null,
  p_actor_employee_id uuid default null,
  p_limit int default 20,
  p_offset int default 0,
  p_sale_id uuid default null,
  p_search text default null
) returns table (
  id uuid,
  sale_id uuid,
  sale_number bigint,
  store_id uuid,
  environment public.fiscal_env,
  cash_register_id uuid,
  cash_register_name text,
  cash_session_id uuid,
  created_at timestamptz,
  sale_date timestamptz,
  customer_id uuid,
  customer_name text,
  customer_email text,
  employee_name text,
  payment_method public.payment_method,
  payment_amount numeric,
  money_received numeric,
  change_amount numeric,
  currency_code text,
  subtotal numeric,
  total_items_quantity numeric,
  discount numeric,
  tax numeric,
  total numeric,
  status public.sale_status,
  has_electronic_invoice boolean,
  electronic_invoice_status public.fiscal_doc_status,
  cufe text,
  is_refund boolean,
  is_offline boolean,
  notes text,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_search text;
begin
  if p_store_id is null or p_environment is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  v_search := nullif(btrim(p_search), '');

  return query
  select
    s.id as id,
    s.id as sale_id,
    s.invoice_id as sale_number,
    s.store_id,
    s.environment,
    s.cash_register_id,
    cr.name as cash_register_name,
    s.cash_session_id,
    s.created_at,
    s.sale_date,
    s.customer_id,
    c.full_name as customer_name,
    c.email as customer_email,
    coalesce(e.full_name, 'Unknown Employee') as employee_name,
    s.payment_method,
    s.payment_amount,
    s.money_received,
    s.change_amount,
    s.currency_code,
    s.subtotal,
    coalesce(items.total_items_quantity, 0::numeric) as total_items_quantity,
    s.discount_total as discount,
    s.tax_total as tax,
    s.grand_total as total,
    s.status,
    (ei.id is not null) as has_electronic_invoice,
    ei.status as electronic_invoice_status,
    ei.cufe,
    s.is_refund,
    s.is_offline,
    s.notes,
    count(*) over() as total_count
  from public.sales s
  left join public.employees e
    on e.id = s.employee_id
  left join public.cash_registers cr
    on cr.id = s.cash_register_id
  left join public.customers c
    on c.id = s.customer_id
  left join public.electronic_invoices ei
    on ei.sale_id = s.id
   and ei.environment = p_environment
  left join lateral (
    select coalesce(sum(si.quantity), 0::numeric) as total_items_quantity
    from public.sale_items si
    where si.sale_id = s.id
      and si.environment = p_environment
  ) items on true
  where s.store_id = p_store_id
    and s.environment = p_environment
    and (p_start_date is null or s.created_at >= p_start_date)
    and (p_end_date is null or s.created_at <= p_end_date)
    and (p_sale_id is null or s.id = p_sale_id)
    and (
      v_search is null
      or s.id::text ilike '%' || v_search || '%'
      or coalesce(s.invoice_id::text, '') ilike '%' || v_search || '%'
      or coalesce(ei.invoice_number, '') ilike '%' || v_search || '%'
      or coalesce(ei.reference_code, '') ilike '%' || v_search || '%'
      or coalesce(ei.cufe, '') ilike '%' || v_search || '%'
      or coalesce(c.full_name, '') ilike '%' || v_search || '%'
      or coalesce(c.email, '') ilike '%' || v_search || '%'
      or coalesce(e.full_name, '') ilike '%' || v_search || '%'
    )
    and (p_sale_id is not null or (
      (p_status is null or s.status = p_status)
      and (p_employee_id is null or s.employee_id = p_employee_id)
    ))
  order by s.created_at desc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_sales_history(
  uuid,
  public.fiscal_env,
  timestamptz,
  timestamptz,
  public.sale_status,
  uuid,
  uuid,
  int,
  int,
  uuid,
  text
) from public;

grant execute on function public.get_sales_history(
  uuid,
  public.fiscal_env,
  timestamptz,
  timestamptz,
  public.sale_status,
  uuid,
  uuid,
  int,
  int,
  uuid,
  text
) to authenticated, service_role;

-- Canonical RPC: get sale detail by sale id or sale number (invoice_id) with actor-context validation.

drop function if exists public.get_sale_by_id_or_number(uuid, public.fiscal_env, uuid, bigint, uuid);

create or replace function public.get_sale_by_id_or_number(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_sale_id uuid default null,
  p_sale_number bigint default null,
  p_actor_employee_id uuid default null
) returns json
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_sale record;
  v_items jsonb;
  v_fiscal jsonb;
  v_has_electronic_invoice boolean := false;
begin
  if p_store_id is null or p_environment is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_sale_id is null and p_sale_number is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select
    s.id,
    s.invoice_id as sale_number,
    s.store_id,
    s.cash_register_id,
    cr.name as cash_register_name,
    s.cash_session_id,
    s.employee_id,
    coalesce(e.full_name, 'Unknown Employee') as employee_name,
    s.customer_id,
    c.full_name as customer_name,
    s.status,
    s.payment_method,
    s.payment_amount,
    s.money_received,
    s.change_amount,
    s.subtotal,
    s.discount_total,
    s.tax_total,
    s.grand_total,
    s.currency_code,
    s.is_refund,
    s.is_offline,
    s.notes,
    s.sale_date,
    s.created_at,
    s.updated_at
  into v_sale
  from public.sales s
  left join public.employees e on e.id = s.employee_id
  left join public.customers c on c.id = s.customer_id
  left join public.cash_registers cr on cr.id = s.cash_register_id
  where s.store_id = p_store_id
    and s.environment = p_environment
    and (
      (p_sale_id is not null and s.id = p_sale_id)
      or (p_sale_number is not null and s.invoice_id = p_sale_number)
    )
  order by s.created_at desc
  limit 1;

  if not found then
    return json_build_object('found', false);
  end if;

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', si.id,
        'product_id', si.product_id,
        'employee_id', si.employee_id,
        'name', si.name,
        'quantity', si.quantity,
        'unit_price', si.unit_price,
        'discount_amount', si.discount_amount,
        'tax_amount', si.tax_amount,
        'line_total', ((si.quantity * si.unit_price) - si.discount_amount + si.tax_amount),
        'created_at', si.created_at
      )
      order by si.created_at asc, si.id asc
    ),
    '[]'::jsonb
  )
  into v_items
  from public.sale_items si
  where si.sale_id = v_sale.id
    and si.environment = p_environment;

  select jsonb_build_object(
    'electronic_invoice_id', ei.id,
    'status', ei.status,
    'reference_code', ei.reference_code,
    'invoice_number', ei.invoice_number,
    'cufe', ei.cufe,
    'created_at', ei.created_at,
    'validated_at', ei.validated_at
  )
  into v_fiscal
  from public.electronic_invoices ei
  where ei.sale_id = v_sale.id
    and ei.environment = p_environment
  limit 1;
  v_has_electronic_invoice := found;

  return json_build_object(
    'found', true,
    'has_electronic_invoice', v_has_electronic_invoice,
    'sale', jsonb_build_object(
      'id', v_sale.id,
      'sale_number', v_sale.sale_number,
      'store_id', v_sale.store_id,
      'cash_register_id', v_sale.cash_register_id,
      'cash_register_name', v_sale.cash_register_name,
      'cash_session_id', v_sale.cash_session_id,
      'employee_id', v_sale.employee_id,
      'employee_name', v_sale.employee_name,
      'customer_id', v_sale.customer_id,
      'customer_name', v_sale.customer_name,
      'status', v_sale.status,
      'payment_method', v_sale.payment_method,
      'payment_amount', v_sale.payment_amount,
      'money_received', v_sale.money_received,
      'change_amount', v_sale.change_amount,
      'subtotal', v_sale.subtotal,
      'discount_total', v_sale.discount_total,
      'tax_total', v_sale.tax_total,
      'grand_total', v_sale.grand_total,
      'currency_code', v_sale.currency_code,
      'is_refund', v_sale.is_refund,
      'is_offline', v_sale.is_offline,
      'notes', v_sale.notes,
      'sale_date', v_sale.sale_date,
      'created_at', v_sale.created_at,
      'updated_at', v_sale.updated_at
    ),
    'items', v_items,
    'fiscal', coalesce(v_fiscal, '{}'::jsonb)
  );
end;
$$;

revoke all on function public.get_sale_by_id_or_number(uuid, public.fiscal_env, uuid, bigint, uuid) from public;
grant execute on function public.get_sale_by_id_or_number(uuid, public.fiscal_env, uuid, bigint, uuid) to authenticated, service_role;

-- Canonical RPC: list register sales with mandatory actor-context validation.
-- NOTE: migration is responsible for dropping legacy overloads.

drop function if exists public.get_sales_by_register(uuid, public.fiscal_env, uuid, bigint, integer, integer, uuid);

create or replace function public.get_sales_by_register(
  p_cash_register_id uuid,
  p_environment public.fiscal_env,
  p_cash_session_id uuid default null,
  p_invoice_id bigint default null,
  p_limit integer default 20,
  p_offset integer default 0,
  p_actor_employee_id uuid default null
) returns table(
  id uuid,
  invoice_id bigint,
  environment public.fiscal_env,
  sale_date timestamptz,
  grand_total numeric,
  money_received numeric,
  change_amount numeric,
  payment_method public.payment_method,
  status public.sale_status,
  is_refund boolean,
  is_offline boolean,
  employee_id uuid,
  employee_name text,
  cash_register_id uuid,
  cash_register_name text,
  cash_session_id uuid,
  items jsonb,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_register public.cash_registers;
begin
  if p_cash_register_id is null or p_environment is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if coalesce(p_limit, 0) <= 0 or coalesce(p_offset, -1) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_register
  from public.cash_registers cr
  where cr.id = p_cash_register_id
  limit 1;

  if not found then
    raise exception 'CASH_REGISTER_NOT_FOUND';
  end if;

  v_ctx := public.require_rpc_actor_context(v_register.store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  return query
  with filtered as (
    select s.*
    from public.sales s
    where s.store_id = v_register.store_id
      and s.environment = p_environment
      and s.cash_register_id = p_cash_register_id
      and (p_cash_session_id is null or s.cash_session_id = p_cash_session_id)
      and (p_invoice_id is null or s.invoice_id = p_invoice_id)
  ),
  enriched as (
    select
      f.*,
      e.full_name as employee_name,
      cr.name as cash_register_name,
      (
        select jsonb_agg(
          jsonb_build_object(
            'id', si.id,
            'product_id', si.product_id,
            'employee_id', si.employee_id,
            'name', si.name,
            'quantity', si.quantity,
            'unit_price', si.unit_price,
            'discount', si.discount_amount,
            'tax', si.tax_amount,
            'total',
              (si.quantity * si.unit_price)
              - si.discount_amount
              + si.tax_amount
          )
        )
        from public.sale_items si
        where si.sale_id = f.id
          and si.environment = p_environment
      ) as items
    from filtered f
    left join public.employees e
      on e.id = f.employee_id
    left join public.cash_registers cr
      on cr.id = f.cash_register_id
  )
  select
    en.id,
    en.invoice_id,
    en.environment,
    en.sale_date,
    en.grand_total,
    en.money_received,
    en.change_amount,
    en.payment_method,
    en.status,
    en.is_refund,
    en.is_offline,
    en.employee_id,
    en.employee_name,
    en.cash_register_id,
    en.cash_register_name,
    en.cash_session_id,
    coalesce(en.items, '[]'::jsonb),
    count(*) over() as total_count
  from enriched en
  order by en.sale_date desc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_sales_by_register(uuid, public.fiscal_env, uuid, bigint, integer, integer, uuid) from public;
grant execute on function public.get_sales_by_register(uuid, public.fiscal_env, uuid, bigint, integer, integer, uuid) to authenticated, service_role;

-- Canonical RPC: sales trend protected by actor context.
-- NOTE: migration is responsible for dropping legacy overloads.

drop function if exists public.get_sales_trend(uuid, public.fiscal_env, text, uuid);

create or replace function public.get_sales_trend(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_range text default '30d',
  p_employee_id uuid default null
) returns table(
  period text,
  total_sales numeric
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_start timestamptz;
  v_end timestamptz := now();
  v_group_by text;
begin
  if p_store_id is null or p_environment is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  if p_range = '3m' then
    v_start := date_trunc('day', now() - interval '3 months');
    v_group_by := 'day';
  elsif p_range = '30d' then
    v_start := date_trunc('day', now() - interval '30 days');
    v_group_by := 'day';
  elsif p_range = '7d' then
    v_start := date_trunc('day', now() - interval '7 days');
    v_group_by := 'day';
  elsif p_range = '1d' then
    v_start := date_trunc('hour', now() - interval '24 hours');
    v_group_by := 'hour';
  elsif p_range = '1h' then
    v_start := date_trunc('minute', now() - interval '60 minutes');
    v_group_by := 'minute';
  else
    v_start := date_trunc('day', now() - interval '30 days');
    v_group_by := 'day';
  end if;

  if v_group_by = 'day' then
    return query
    select
      to_char(date_trunc('day', s.created_at), 'YYYY-MM-DD') as period,
      coalesce(sum(s.grand_total), 0) as total_sales
    from public.sales s
    where s.store_id = p_store_id
      and s.environment = p_environment
      and s.status = 'completed'
      and s.created_at between v_start and v_end
    group by 1
    order by period;
  elsif v_group_by = 'hour' then
    return query
    select
      to_char(date_trunc('hour', s.created_at), 'YYYY-MM-DD HH24:00') as period,
      coalesce(sum(s.grand_total), 0) as total_sales
    from public.sales s
    where s.store_id = p_store_id
      and s.environment = p_environment
      and s.status = 'completed'
      and s.created_at between v_start and v_end
    group by 1
    order by period;
  else
    return query
    select
      to_char(date_trunc('minute', s.created_at), 'HH24:MI') as period,
      coalesce(sum(s.grand_total), 0) as total_sales
    from public.sales s
    where s.store_id = p_store_id
      and s.environment = p_environment
      and s.status = 'completed'
      and s.created_at between v_start and v_end
    group by 1
    order by period;
  end if;
end;
$$;

revoke all on function public.get_sales_trend(uuid, public.fiscal_env, text, uuid) from public;
grant execute on function public.get_sales_trend(uuid, public.fiscal_env, text, uuid) to authenticated, service_role;

-- Canonical RPC: monthly sales comparison protected by actor context.
-- NOTE: migration is responsible for dropping legacy overloads.

drop function if exists public.get_monthly_sales_comparison(uuid, public.fiscal_env, uuid);

create or replace function public.get_monthly_sales_comparison(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_employee_id uuid
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_current_start timestamptz := date_trunc('month', now());
  v_current_end timestamptz := (date_trunc('month', now()) + interval '1 month') - interval '1 second';
  v_prev_start timestamptz := date_trunc('month', now() - interval '1 month');
  v_prev_end timestamptz := date_trunc('month', now()) - interval '1 second';

  v_total_sales numeric := 0;
  v_products_sold numeric := 0;
  v_profit numeric := 0;
  v_best record;

  v_prev_total_sales numeric := 0;
  v_prev_products_sold numeric := 0;
  v_prev_profit numeric := 0;

  v_sales_change numeric := 0;
  v_products_change numeric := 0;
  v_profit_change numeric := 0;
begin
  if p_store_id is null or p_environment is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select coalesce(sum(s.grand_total), 0)
    into v_total_sales
  from public.sales s
  where s.store_id = p_store_id
    and s.environment = p_environment
    and s.status = 'completed'
    and s.created_at between v_current_start and v_current_end;

  select coalesce(sum(s.grand_total), 0)
    into v_prev_total_sales
  from public.sales s
  where s.store_id = p_store_id
    and s.environment = p_environment
    and s.status = 'completed'
    and s.created_at between v_prev_start and v_prev_end;

  select coalesce(sum(si.quantity), 0)
    into v_products_sold
  from public.sale_items si
  join public.sales s on s.id = si.sale_id
  where s.store_id = p_store_id
    and s.environment = p_environment
    and s.status = 'completed'
    and s.created_at between v_current_start and v_current_end;

  select coalesce(sum(si.quantity), 0)
    into v_prev_products_sold
  from public.sale_items si
  join public.sales s on s.id = si.sale_id
  where s.store_id = p_store_id
    and s.environment = p_environment
    and s.status = 'completed'
    and s.created_at between v_prev_start and v_prev_end;

  select p.name as product_name,
         sum(si.quantity) as total_qty
    into v_best
  from public.sale_items si
  join public.products p
    on p.id = si.product_id
   and p.environment = p_environment
  join public.sales s on s.id = si.sale_id
  where s.store_id = p_store_id
    and s.environment = p_environment
    and s.status = 'completed'
    and s.created_at between v_current_start and v_current_end
  group by p.name
  order by total_qty desc
  limit 1;

  select coalesce(sum((si.unit_price - coalesce(si.cost, 0)) * si.quantity), 0)
    into v_profit
  from public.sale_items si
  join public.sales s on s.id = si.sale_id
  where s.store_id = p_store_id
    and s.environment = p_environment
    and s.status = 'completed'
    and s.created_at between v_current_start and v_current_end;

  select coalesce(sum((si.unit_price - coalesce(si.cost, 0)) * si.quantity), 0)
    into v_prev_profit
  from public.sale_items si
  join public.sales s on s.id = si.sale_id
  where s.store_id = p_store_id
    and s.environment = p_environment
    and s.status = 'completed'
    and s.created_at between v_prev_start and v_prev_end;

  v_sales_change := case when v_prev_total_sales > 0 then ((v_total_sales - v_prev_total_sales) / v_prev_total_sales) * 100 else 0 end;
  v_products_change := case when v_prev_products_sold > 0 then ((v_products_sold - v_prev_products_sold) / v_prev_products_sold) * 100 else 0 end;
  v_profit_change := case when v_prev_profit > 0 then ((v_profit - v_prev_profit) / v_prev_profit) * 100 else 0 end;

  return json_build_object(
    'total_sales', json_build_object(
      'value', v_total_sales,
      'change_percent', round(v_sales_change, 1),
      'trend', case when v_sales_change >= 0 then 'SALES_UP' else 'SALES_DOWN' end,
      'description', 'MONTH_COMPARISON'
    ),
    'products_sold', json_build_object(
      'value', v_products_sold,
      'change_percent', round(v_products_change, 1),
      'trend', case when v_products_change >= 0 then 'PRODUCTS_UP' else 'PRODUCTS_DOWN' end,
      'description', 'MONTH_COMPARISON'
    ),
    'best_selling_product', json_build_object(
      'name', coalesce(v_best.product_name, 'NO_SALES'),
      'quantity', coalesce(v_best.total_qty, 0),
      'trend', 'BEST_SELLING_THIS_MONTH',
      'description', 'HIGHEST_INVENTORY_TURNOVER'
    ),
    'total_profit', json_build_object(
      'value', v_profit,
      'change_percent', round(v_profit_change, 1),
      'trend', case when v_profit_change >= 0 then 'PROFIT_UP' else 'PROFIT_DOWN' end,
      'description', 'PROFIT_MARGIN_COMPARISON'
    ),
    'period', to_char(v_current_start, 'YYYY-MM')
  );
end;
$$;

revoke all on function public.get_monthly_sales_comparison(uuid, public.fiscal_env, uuid) from public;
grant execute on function public.get_monthly_sales_comparison(uuid, public.fiscal_env, uuid) to authenticated, service_role;

-- Canonical RPC: create invoice draft from an existing sale and freeze invoice lines.

drop function if exists public.fiscal_create_invoice_draft(uuid, uuid, public.fiscal_env, public.fiscal_provider);

create or replace function public.fiscal_create_invoice_draft(
  p_store_id uuid,
  p_sale_id uuid,
  p_environment public.fiscal_env,
  p_provider public.fiscal_provider
) returns uuid
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_sale public.sales;
  v_customer public.customers;
  v_profile public.store_fiscal_profiles;
  v_range public.store_numbering_ranges;
  v_invoice_id uuid;
  v_reference_code text;
  v_idx integer := 0;
  v_line_extension_amount numeric(14,4);
  v_total_amount numeric(14,4);
  r_item record;
begin
  if p_store_id is null or p_sale_id is null or p_environment is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select s.*
    into v_sale
  from public.sales s
  where s.id = p_sale_id
    and s.store_id = p_store_id
    and s.environment = p_environment
  limit 1;

  if not found then
    raise exception 'FISCAL_SALE_NOT_FOUND';
  end if;

  if exists (
    select 1
    from public.electronic_invoices ei
    where ei.sale_id = p_sale_id
  ) then
    raise exception 'FISCAL_INVOICE_ALREADY_EXISTS_FOR_SALE';
  end if;

  select *
    into v_profile
  from public.store_fiscal_profiles
  where store_id = p_store_id
    and provider = p_provider
    and environment = p_environment
    and enabled = true
  limit 1;

  if not found then
    raise exception 'FISCAL_PROFILE_NOT_FOUND';
  end if;

  if v_sale.customer_id is not null then
    select *
      into v_customer
    from public.customers c
    where c.id = v_sale.customer_id
      and c.store_id = p_store_id
    limit 1;
  end if;

  v_range := public.fiscal_get_active_numbering_range(
    p_store_id,
    p_environment,
    '21',
    p_provider
  );

  v_reference_code := 'SALE-' || p_sale_id::text;

  insert into public.electronic_invoices (
    store_id,
    sale_id,
    sale_number,
    provider,
    environment,
    status,
    provider_numbering_range_id,
    numbering_range_id,
    document_code,
    operation_type,
    reference_code,
    issue_date,
    payment_form,
    payment_method_code,
    customer_snapshot,
    company_snapshot,
    totals_snapshot,
    sale_snapshot
  )
  values (
    p_store_id,
    p_sale_id,
    v_sale.invoice_id,
    p_provider,
    p_environment,
    'draft',
    v_range.provider_numbering_range_id,
    v_range.provider_numbering_range_id,
    '01',
    '10',
    v_reference_code,
    current_date,
    '1',
    '10',
    jsonb_build_object(
      'id', v_customer.id,
      'country_code', coalesce(v_customer.country_code, v_profile.country_code),
      'tax_id', coalesce(v_customer.tax_id, '222222222222'),
      'company', coalesce(v_customer.legal_name, v_customer.full_name, ''),
      'trade_name', coalesce(v_customer.trade_name, ''),
      'legal_name', coalesce(v_customer.legal_name, v_customer.full_name, 'Consumidor final'),
      'full_name', coalesce(v_customer.full_name, v_customer.legal_name, 'Consumidor final'),
      'address', coalesce(v_customer.address, v_profile.address, 'NA'),
      'email', coalesce(v_customer.billing_email, v_customer.email, v_profile.email, 'na@example.com'),
      'phone', coalesce(v_customer.billing_phone, v_customer.phone, v_profile.phone, '0000000000'),
      'country_fiscal_data', coalesce(v_customer.country_fiscal_data, '{}'::jsonb)
    ),
    jsonb_build_object(
      'store_id', v_profile.store_id,
      'country_code', v_profile.country_code,
      'legal_name', v_profile.legal_name,
      'commercial_name', v_profile.commercial_name,
      'tax_id', v_profile.tax_id,
      'country_fiscal_data', v_profile.country_fiscal_data,
      'email', v_profile.email,
      'phone', v_profile.phone,
      'address', v_profile.address,
      'settings', v_profile.settings
    ),
    jsonb_build_object(
      'subtotal', v_sale.subtotal,
      'tax_total', v_sale.tax_total,
      'discount_total', v_sale.discount_total,
      'total', v_sale.grand_total
    ),
    to_jsonb(v_sale)
  )
  returning id into v_invoice_id;

  for r_item in
    select
      si.*,
      p.name as product_name,
      p.sku as product_sku,
      p.tax as product_tax
    from public.sale_items si
    left join public.products p
      on p.id = si.product_id
     and p.environment = p_environment
    where si.sale_id = p_sale_id
      and si.environment = p_environment
    order by si.created_at, si.id
  loop
    v_idx := v_idx + 1;

    v_line_extension_amount := (r_item.quantity * r_item.unit_price) - coalesce(r_item.discount_amount, 0);
    v_total_amount := v_line_extension_amount + coalesce(r_item.tax_amount, 0);

    insert into public.electronic_invoice_items (
      electronic_invoice_id,
      sale_item_id,
      product_id,
      line_index,
      quantity,
      unit_measure_id,
      price,
      discount_rate,
      discount_amount,
      tax_rate,
      tax_amount,
      line_extension_amount,
      total_amount,
      description,
      code_reference,
      standard_code_id,
      standard_code,
      is_excluded,
      tribute_id,
      raw_payload
    )
    values (
      v_invoice_id,
      r_item.id,
      r_item.product_id,
      v_idx,
      r_item.quantity,
      70,
      r_item.unit_price,
      0,
      coalesce(r_item.discount_amount, 0),
      coalesce(r_item.product_tax, 0),
      coalesce(r_item.tax_amount, 0),
      coalesce(v_line_extension_amount, 0),
      coalesce(v_total_amount, 0),
      coalesce(r_item.name, r_item.product_name, 'Item'),
      coalesce(r_item.product_sku, 'SKU-' || v_idx::text),
      1,
      null,
      false,
      case when coalesce(r_item.tax_amount, 0) > 0 then 18 else 21 end,
      to_jsonb(r_item)
    );
  end loop;

  insert into public.electronic_invoice_events (
    electronic_invoice_id,
    event_type,
    status_before,
    status_after,
    message
  )
  values (
    v_invoice_id,
    'draft_created',
    null,
    'draft',
    'Invoice draft created from sale'
  );

  perform public.log_fiscal_provider_event(
    p_store_id,
    p_provider,
    p_environment,
    'invoice',
    v_invoice_id,
    'draft_created',
    null,
    null,
    null,
    null,
    jsonb_build_object('sale_id', p_sale_id)
  );

  return v_invoice_id;
end;
$$;

revoke all on function public.fiscal_create_invoice_draft(uuid, uuid, public.fiscal_env, public.fiscal_provider) from public;
grant execute on function public.fiscal_create_invoice_draft(uuid, uuid, public.fiscal_env, public.fiscal_provider) to service_role;

-- Canonical RPC: public sale/invoice lookup by sale number or CUFE.

drop function if exists public.get_public_sale_by_number_or_cufe(text);

create or replace function public.get_public_sale_by_number_or_cufe(
  p_query text
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_query text;
  v_row record;
  v_sale_items jsonb;
  v_invoice_items jsonb;
  v_has_electronic_invoice boolean := false;
  v_has_dian_data boolean := false;
begin
  v_query := nullif(btrim(p_query), '');

  if v_query is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select
    s.id as sale_id,
    s.invoice_id as sale_number,
    s.store_id,
    s.sale_date,
    s.created_at as sale_created_at,
    s.status as sale_status,
    s.payment_method,
    s.subtotal,
    s.discount_total,
    s.tax_total,
    s.grand_total,
    s.currency_code,
    coalesce(c.full_name, 'Cliente') as customer_name,
    ei.id as electronic_invoice_id,
    ei.environment,
    ei.reference_code,
    ei.invoice_number,
    ei.cufe,
    ei.dian_status,
    ei.validated_at,
    ei.pdf_url,
    ei.xml_url,
    coalesce(ei.company_snapshot ->> 'legal_name', ei.company_snapshot ->> 'commercial_name') as company_name
  into v_row
  from public.sales s
  left join public.customers c on c.id = s.customer_id
  left join public.electronic_invoices ei
    on ei.sale_id = s.id
   and ei.environment = 'production'
  where s.environment = 'production'
    and (
      s.invoice_id::text = v_query
      or lower(coalesce(ei.cufe, '')) = lower(v_query)
    )
  order by
    case when lower(coalesce(ei.cufe, '')) = lower(v_query) then 0 else 1 end,
    s.created_at desc
  limit 1;

  if not found then
    return json_build_object('found', false);
  end if;

  v_has_electronic_invoice := v_row.electronic_invoice_id is not null;
  v_has_dian_data := (
    nullif(v_row.cufe, '') is not null
    or nullif(v_row.dian_status, '') is not null
    or v_row.validated_at is not null
  );

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'description', eii.description,
        'code_reference', eii.code_reference,
        'quantity', eii.quantity,
        'price', eii.price,
        'tax_amount', eii.tax_amount,
        'total_amount', eii.total_amount
      )
      order by eii.line_index asc
    ),
    '[]'::jsonb
  )
  into v_invoice_items
  from public.electronic_invoice_items eii
  where eii.electronic_invoice_id = v_row.electronic_invoice_id;

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'description', si.name,
        'code_reference', coalesce(nullif(p.sku, ''), si.product_id::text),
        'quantity', si.quantity,
        'price', si.unit_price,
        'tax_amount', si.tax_amount,
        'total_amount', ((si.quantity * si.unit_price) - si.discount_amount + si.tax_amount)
      )
      order by si.created_at asc, si.id asc
    ),
    '[]'::jsonb
  )
  into v_sale_items
  from public.sale_items si
  left join public.products p on p.id = si.product_id
  where si.sale_id = v_row.sale_id
    and si.environment = 'production';

  return json_build_object(
    'found', true,
    'query', v_query,
    'has_electronic_invoice', v_has_electronic_invoice,
    'has_dian_data', v_has_dian_data,
    'sale', jsonb_build_object(
      'sale_id', v_row.sale_id,
      'sale_number', v_row.sale_number,
      'store_id', v_row.store_id,
      'sale_date', v_row.sale_date,
      'created_at', v_row.sale_created_at,
      'status', v_row.sale_status,
      'payment_method', v_row.payment_method,
      'subtotal', v_row.subtotal,
      'discount_total', v_row.discount_total,
      'tax_total', v_row.tax_total,
      'grand_total', v_row.grand_total,
      'currency_code', v_row.currency_code,
      'customer_name', v_row.customer_name,
      'company_name', v_row.company_name
    ),
    'invoice', jsonb_build_object(
      'electronic_invoice_id', v_row.electronic_invoice_id,
      'environment', v_row.environment,
      'reference_code', v_row.reference_code,
      'invoice_number', v_row.invoice_number,
      'cufe', v_row.cufe,
      'dian_status', v_row.dian_status,
      'validated_at', v_row.validated_at,
      'pdf_url', v_row.pdf_url,
      'xml_url', v_row.xml_url
    ),
    'actions', jsonb_build_object(
      'can_download_pdf', nullif(v_row.pdf_url, '') is not null,
      'can_copy_cufe', nullif(v_row.cufe, '') is not null,
      'can_view_dian', v_has_dian_data
    ),
    'sale_items', v_sale_items,
    'invoice_items', v_invoice_items,
    'items', case
      when v_has_electronic_invoice and jsonb_array_length(v_invoice_items) > 0 then v_invoice_items
      else v_sale_items
    end
  );
end;
$$;

revoke all on function public.get_public_sale_by_number_or_cufe(text) from public;
grant execute on function public.get_public_sale_by_number_or_cufe(text) to anon, authenticated, service_role;
