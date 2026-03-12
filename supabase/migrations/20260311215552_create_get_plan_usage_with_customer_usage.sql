-- Migration: create_get_plan_usage_with_customer_usage
-- Created at: 20260311215552

begin;

drop function if exists public.get_plan_usage(uuid);

create or replace function public.get_plan_usage(
  p_employee_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_uid uuid := auth.uid();
  v_emp public.employees;
  v_business_id uuid;
  v_plan_ctx jsonb;
  v_limits jsonb := '{}'::jsonb;

  u_stores int := 0;
  u_registers int := 0;
  u_employees int := 0;
  u_categories int := 0;
  u_products int := 0;
  u_customers int := 0;
  u_sales_month int := 0;

  v_max_stores int;
  v_max_registers int;
  v_max_employees int;
  v_max_categories int;
  v_max_products int;
  v_max_customers int;
  v_max_sales_per_month int;

  v_month_start timestamptz := date_trunc('month', now());
  v_month_end timestamptz := (date_trunc('month', now()) + interval '1 month');
begin
  if v_uid is null then
    raise exception 'AUTH_NOT_AUTHENTICATED';
  end if;

  if p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_emp
  from public.employees e
  where e.id = p_employee_id
    and e.auth_user_id = v_uid
    and e.is_active = true
    and e.is_fired = false
  limit 1;

  if not found then
    raise exception 'ACCESS_DENIED_NOT_ALLOWED_AUTH_USER';
  end if;

  v_business_id := v_emp.business_id;
  v_plan_ctx := public.get_auth_plan_usage_context(v_emp.store_id);
  v_limits := coalesce(v_plan_ctx -> 'limits', '{}'::jsonb);

  v_max_stores := nullif(v_limits ->> 'stores', '')::int;
  v_max_registers := nullif(v_limits ->> 'registers', '')::int;
  v_max_employees := nullif(v_limits ->> 'employees', '')::int;
  v_max_categories := nullif(v_limits ->> 'categories', '')::int;
  v_max_products := nullif(v_limits ->> 'products', '')::int;
  v_max_customers := nullif(v_limits ->> 'customers', '')::int;
  v_max_sales_per_month := nullif(v_limits ->> 'sales_per_month', '')::int;

  u_stores := coalesce((v_plan_ctx #>> '{usage,stores}')::int, 0);
  u_registers := coalesce((v_plan_ctx #>> '{usage,cash_registers}')::int, 0);
  u_employees := coalesce((v_plan_ctx #>> '{usage,employees}')::int, 0);
  u_categories := coalesce((v_plan_ctx #>> '{usage,categories}')::int, 0);
  u_products := coalesce((v_plan_ctx #>> '{usage,products}')::int, 0);
  u_sales_month := coalesce((v_plan_ctx #>> '{usage,sales_current_month}')::int, 0);

  select count(*)
    into u_customers
  from public.customers c
  join public.stores s on s.id = c.store_id
  where s.business_id = v_business_id
    and c.is_active = true;

  return jsonb_build_object(
    'business_id', v_business_id,
    'month_start', v_month_start,
    'month_end', v_month_end,
    'tier', jsonb_build_object(
      'id', (v_plan_ctx ->> 'billing_tier_id')::uuid,
      'code', v_plan_ctx ->> 'billing_tier_code',
      'status', v_plan_ctx ->> 'subscription_status'
    ),
    'usage', jsonb_build_object(
      'stores', u_stores,
      'registers', u_registers,
      'employees', u_employees,
      'categories', u_categories,
      'products', u_products,
      'customers', u_customers,
      'sales_per_month', u_sales_month
    ),
    'limits', v_limits,
    'overages', jsonb_build_object(
      'stores', case when v_max_stores is null then false else u_stores > v_max_stores end,
      'registers', case when v_max_registers is null then false else u_registers > v_max_registers end,
      'employees', case when v_max_employees is null then false else u_employees > v_max_employees end,
      'categories', case when v_max_categories is null then false else u_categories > v_max_categories end,
      'products', case when v_max_products is null then false else u_products > v_max_products end,
      'customers', case when v_max_customers is null then false else u_customers > v_max_customers end,
      'sales_per_month', case when v_max_sales_per_month is null then false else u_sales_month > v_max_sales_per_month end
    )
  );
end;
$$;

revoke all on function public.get_plan_usage(uuid) from public;
grant execute on function public.get_plan_usage(uuid) to authenticated, service_role;

commit;
