-- Add fixed sandbox-only creation limits for products and customers.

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
  v_sandbox_total_products int;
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

  if p_environment = 'sandbox' then
    select count(*)
      into v_sandbox_total_products
    from public.products p
    where p.store_id = p_store_id
      and p.environment = 'sandbox';

    if coalesce(v_sandbox_total_products, 0) >= 10 then
      raise exception 'PLAN_LIMIT_REACHED_PRODUCTS';
    end if;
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

drop function if exists public.create_customer(
  uuid,
  text,
  text,
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  jsonb
);

create or replace function public.create_customer(
  p_store_id uuid,
  p_full_name text,
  p_phone text,
  p_actor_employee_id uuid,
  p_environment public.fiscal_env,
  p_country_code text default 'CO',
  p_email text default null,
  p_address text default null,
  p_notes text default null,
  p_legal_name text default null,
  p_trade_name text default null,
  p_billing_email text default null,
  p_billing_phone text default null,
  p_tax_id text default null,
  p_country_fiscal_data jsonb default null
) returns public.customers
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_store public.stores;
  v_new public.customers;
  v_sandbox_total_customers int;
begin
  if p_store_id is null or p_actor_employee_id is null or p_environment is null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_full_name is null or btrim(p_full_name) = '' then
    raise exception 'CUSTOMER_NAME_REQUIRED';
  end if;

  if p_phone is null or btrim(p_phone) = '' then
    raise exception 'CUSTOMER_PHONE_REQUIRED';
  end if;

  if p_country_fiscal_data is not null and jsonb_typeof(p_country_fiscal_data) <> 'object' then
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

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  if p_environment = 'sandbox' then
    select count(*)
      into v_sandbox_total_customers
    from public.customers c
    where c.store_id = p_store_id
      and c.environment = 'sandbox';

    if coalesce(v_sandbox_total_customers, 0) >= 3 then
      raise exception 'PLAN_LIMIT_REACHED';
    end if;
  end if;

  insert into public.customers (
    store_id,
    business_id,
    environment,
    country_code,
    full_name,
    legal_name,
    phone,
    billing_phone,
    email,
    billing_email,
    tax_id,
    country_fiscal_data,
    trade_name,
    address,
    notes,
    is_active,
    created_by_employee_id,
    updated_by_employee_id
  )
  values (
    p_store_id,
    v_store.business_id,
    p_environment,
    upper(coalesce(nullif(btrim(p_country_code), ''), 'CO')),
    btrim(p_full_name),
    coalesce(nullif(btrim(p_legal_name), ''), btrim(p_full_name)),
    btrim(p_phone),
    coalesce(nullif(btrim(p_billing_phone), ''), btrim(p_phone)),
    nullif(btrim(coalesce(p_email, '')), ''),
    coalesce(nullif(btrim(p_billing_email), ''), nullif(btrim(coalesce(p_email, '')), '')),
    nullif(btrim(p_tax_id), ''),
    coalesce(p_country_fiscal_data, '{}'::jsonb),
    nullif(btrim(p_trade_name), ''),
    nullif(btrim(p_address), ''),
    nullif(btrim(p_notes), ''),
    true,
    (v_ctx ->> 'target_employee_id')::uuid,
    (v_ctx ->> 'target_employee_id')::uuid
  )
  returning *
    into v_new;

  return v_new;
exception
  when unique_violation then
    if p_email is not null and btrim(p_email) <> '' then
      raise exception 'CUSTOMER_ALREADY_EXISTS_EMAIL';
    end if;
    raise exception 'CUSTOMER_ALREADY_EXISTS_PHONE';
end;
$$;

revoke all on function public.create_customer(
  uuid,
  text,
  text,
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  jsonb
) from public;

grant execute on function public.create_customer(
  uuid,
  text,
  text,
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  jsonb
) to authenticated, service_role;
