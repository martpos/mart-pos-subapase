-- Add store onboarding/business overview RPC across sandbox and live environments.

drop function if exists public.get_store_business_overview(uuid);

create or replace function public.get_store_business_overview(
  p_store_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_store public.stores;
  v_env_stats jsonb := '{}'::jsonb;
  v_sandbox jsonb := '{}'::jsonb;
  v_live jsonb := '{}'::jsonb;
  v_basic_profile_completed boolean := false;
  v_can_switch_to_live boolean := false;
  v_recommended_environment text := 'sandbox';
begin
  if p_store_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  select *
    into v_store
  from public.stores s
  where s.id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  v_basic_profile_completed := (
    nullif(btrim(v_store.name), '') is not null
    and nullif(btrim(v_store.phone), '') is not null
    and nullif(btrim(v_store.address), '') is not null
  );

  with environments as (
    select 'sandbox'::public.fiscal_env as environment
    union all
    select 'production'::public.fiscal_env as environment
  ),
  product_stats as (
    select
      p.environment,
      count(*)::int as product_count,
      max(p.created_at) as last_product_at
    from public.products p
    where p.store_id = p_store_id
      and p.is_deleted = false
      and p.environment in ('sandbox', 'production')
    group by p.environment
  ),
  sale_stats as (
    select
      s.environment,
      count(*) filter (where s.status = 'completed')::int as sale_count,
      max(s.created_at) filter (where s.status = 'completed') as last_sale_at
    from public.sales s
    where s.store_id = p_store_id
      and s.environment in ('sandbox', 'production')
    group by s.environment
  ),
  customer_stats as (
    select
      c.environment,
      count(*) filter (where c.is_active = true)::int as customer_count
    from public.customers c
    where c.store_id = p_store_id
      and c.environment in ('sandbox', 'production')
    group by c.environment
  ),
  cash_session_stats as (
    select
      cs.environment,
      count(*) filter (where cs.status = 'open')::int as open_cash_session_count
    from public.cash_sessions cs
    where cs.store_id = p_store_id
      and cs.environment in ('sandbox', 'production')
    group by cs.environment
  ),
  cash_register_stats as (
    select count(*)::int as cash_register_count
    from public.cash_registers cr
    where cr.store_id = p_store_id
  )
  select jsonb_object_agg(
    case
      when e.environment = 'production' then 'live'
      else e.environment::text
    end,
    jsonb_build_object(
      'product_count', coalesce(ps.product_count, 0),
      'sale_count', coalesce(ss.sale_count, 0),
      'customer_count', coalesce(cs.customer_count, 0),
      'cash_register_count', coalesce(crs.cash_register_count, 0),
      'open_cash_session_count', coalesce(css.open_cash_session_count, 0),
      'last_product_at', ps.last_product_at,
      'last_sale_at', ss.last_sale_at,
      'has_created_product', coalesce(ps.product_count, 0) > 0,
      'has_completed_sale', coalesce(ss.sale_count, 0) > 0,
      'team_setup_unlocked',
        coalesce(ps.product_count, 0) > 0
        and coalesce(ss.sale_count, 0) > 0
        and v_basic_profile_completed,
      'sales_history_unlocked', coalesce(ss.sale_count, 0) > 0
    )
  )
    into v_env_stats
  from environments e
  left join product_stats ps
    on ps.environment = e.environment
  left join sale_stats ss
    on ss.environment = e.environment
  left join customer_stats cs
    on cs.environment = e.environment
  left join cash_session_stats css
    on css.environment = e.environment
  cross join cash_register_stats crs;

  v_sandbox := coalesce(v_env_stats -> 'sandbox', '{}'::jsonb);
  v_live := coalesce(v_env_stats -> 'live', '{}'::jsonb);

  v_can_switch_to_live := (
    coalesce((v_sandbox ->> 'product_count')::int, 0) > 0
    and coalesce((v_sandbox ->> 'sale_count')::int, 0) > 0
  );

  v_recommended_environment := case
    when coalesce((v_sandbox ->> 'product_count')::int, 0) = 0 then 'sandbox'
    when coalesce((v_sandbox ->> 'sale_count')::int, 0) = 0 then 'sandbox'
    else 'live'
  end;

  return jsonb_build_object(
    'store_id', p_store_id,
    'basic_profile_completed', v_basic_profile_completed,
    'recommended_environment', v_recommended_environment,
    'can_switch_to_live', v_can_switch_to_live,
    'sandbox', v_sandbox,
    'live', v_live
  );
end;
$$;

revoke all on function public.get_store_business_overview(uuid) from public;
grant execute on function public.get_store_business_overview(uuid) to authenticated, service_role;
