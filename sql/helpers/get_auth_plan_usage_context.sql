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
