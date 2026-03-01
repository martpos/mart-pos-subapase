-- Migration: secure_create_product_with_actor_context
-- Purpose:
-- 1) Introduce reusable RPC actor/context helper that separates auth.uid() and POS employee session.
-- 2) Introduce reusable subscription usage helper (limits + usage + remaining) at auth/business scope.
-- 3) Replace create_product with mandatory (p_store_id, p_employee_id) and enforce plan/role guards.

drop function if exists public.require_rpc_actor_context(uuid, uuid);

create or replace function public.require_rpc_actor_context(
  p_store_id uuid,
  p_employee_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_uid uuid := auth.uid();
  v_store public.stores;
  v_auth_emp public.employees;
  v_target_emp public.employees;
  v_is_owner_auth boolean := false;
  v_auth_role text;
  v_auth_employee_id uuid;
  v_is_owner_auth_target boolean := false;
begin
  if v_uid is null then
    raise exception 'AUTH_NOT_AUTHENTICATED';
  end if;

  if p_store_id is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  -- Validate store and active status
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

  -- Validate auth actor (owner of business OR owner/admin employee in this store)
  select *
    into v_auth_emp
  from public.employees e
  where e.auth_user_id = v_uid
    and e.store_id = p_store_id
    and e.is_active = true
    and e.is_fired = false
  limit 1;

  if found then
    if v_auth_emp.role::text not in ('owner', 'admin') then
      raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
    end if;

    v_auth_role := v_auth_emp.role::text;
    v_auth_employee_id := v_auth_emp.id;
  else
    select exists(
      select 1
      from public.business b
      where b.id = v_store.business_id
        and b.auth_user_id = v_uid
    )
    into v_is_owner_auth;

    if not v_is_owner_auth then
      raise exception 'ACCESS_DENIED_NOT_ALLOWED_AUTH_USER';
    end if;

    v_auth_role := 'owner';
    v_auth_employee_id := null;
  end if;

  -- Validate target POS employee
  select *
    into v_target_emp
  from public.employees e
  where e.id = p_employee_id
    and e.store_id = p_store_id
  limit 1;

  if v_target_emp.id is null then
    raise exception 'EMPLOYEE_NOT_FOUND';
  end if;

  if v_target_emp.business_id is distinct from v_store.business_id then
    raise exception 'EMPLOYEE_STORE_MISMATCH';
  end if;

  if v_target_emp.is_active is distinct from true then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  if v_target_emp.is_fired is distinct from false then
    raise exception 'EMPLOYEE_FIRED';
  end if;

  if coalesce(v_target_emp.invitation_status::text, 'pending') <> 'accepted' then
    raise exception 'EMPLOYEE_NOT_APPROVED';
  end if;

  v_is_owner_auth_target := coalesce(v_target_emp.auth_user_id = v_uid, false);

  return jsonb_build_object(
    'auth_uid', v_uid,
    'store_id', v_store.id,
    'business_id', v_store.business_id,
    'auth_actor_role', v_auth_role,
    'auth_employee_id', v_auth_employee_id,
    'target_employee_id', v_target_emp.id,
    'target_employee_role', v_target_emp.role::text,
    'is_owner_auth', v_is_owner_auth_target
  );
end;
$$;

alter function public.require_rpc_actor_context(uuid, uuid) owner to postgres;

revoke all on function public.require_rpc_actor_context(uuid, uuid) from public;

grant execute on function public.require_rpc_actor_context(uuid, uuid) to authenticated;
grant execute on function public.require_rpc_actor_context(uuid, uuid) to service_role;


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
  u_sales_current_month int := 0;

  v_limits jsonb := '{}'::jsonb;

  v_max_stores int;
  v_max_employees int;
  v_max_registers int;
  v_max_categories int;
  v_max_products int;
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
  v_max_sales_per_month := nullif(v_limits ->> 'sales_per_month', '')::int;

  -- usage counters (business scope)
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
  where s.business_id = v_store.business_id
    and cr.is_active = true;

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
  where s.business_id = v_store.business_id;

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
      'sales_per_month', v_max_sales_per_month,
      -- Compatibility aliases for existing limit readers.
      'max_stores', v_max_stores,
      'max_employees', v_max_employees,
      'max_cash_registers', v_max_registers,
      'max_categories', v_max_categories,
      'max_products', v_max_products,
      'max_sales_per_month', v_max_sales_per_month
    ),
    'usage', jsonb_build_object(
      'stores', u_stores,
      'employees', u_employees,
      'cash_registers', u_registers,
      'categories', u_categories,
      'products', u_products,
      'sales_current_month', u_sales_current_month
    ),
    'remaining', jsonb_build_object(
      'stores', case when v_max_stores is null then null else v_max_stores - u_stores end,
      'employees', case when v_max_employees is null then null else v_max_employees - u_employees end,
      'registers', case when v_max_registers is null then null else v_max_registers - u_registers end,
      'categories', case when v_max_categories is null then null else v_max_categories - u_categories end,
      'products', case when v_max_products is null then null else v_max_products - u_products end,
      'sales_per_month', case when v_max_sales_per_month is null then null else v_max_sales_per_month - u_sales_current_month end
    )
  );
end;
$$;

alter function public.get_auth_plan_usage_context(uuid) owner to postgres;

revoke all on function public.get_auth_plan_usage_context(uuid) from public;

grant execute on function public.get_auth_plan_usage_context(uuid) to authenticated;
grant execute on function public.get_auth_plan_usage_context(uuid) to service_role;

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


create or replace function public.create_product_secure(
  p_store_id uuid,
  p_employee_id uuid,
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
  -- Validate auth actor + target employee + store state
  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);

  -- Subscription limits/usage at auth/business scope
  v_plan_ctx := public.get_auth_plan_usage_context(p_store_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_CREATE_PRODUCT';
  end if;

  v_max_products := nullif((v_plan_ctx #>> '{limits,max_products}')::int, 0);
  v_total_products := coalesce((v_plan_ctx #>> '{usage,products}')::int, 0);

  if v_max_products is null or v_max_products < 0 then
    raise exception 'PLAN_INVALID_MAX_PRODUCTS';
  end if;

  if v_total_products >= v_max_products then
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

alter function public.create_product_secure(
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
) owner to postgres;

revoke all on function public.create_product_secure(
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
) from public;

grant execute on function public.create_product_secure(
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
) to authenticated;

grant execute on function public.create_product_secure(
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
) to service_role;
