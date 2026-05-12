-- Canonical RPC: operational overview for assistant/home dashboards.

drop function if exists public.get_store_operational_overview(uuid, public.fiscal_env, uuid);

create or replace function public.get_store_operational_overview(
  p_store_id          uuid,
  p_environment       public.fiscal_env,
  p_actor_employee_id uuid
) returns table(
  store_id                  uuid,
  store_name                text,
  environment               public.fiscal_env,
  currency_code             text,
  timezone                  text,
  product_count             bigint,
  customer_count            bigint,
  employee_count            bigint,
  open_cash_session_count   bigint,
  today_sales_count         bigint,
  today_sales_total         numeric
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_store public.stores;
  v_today_start timestamptz;
  v_today_end timestamptz;
begin
  if p_store_id is null or p_environment is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select *
    into v_store
  from public.stores s
  where s.id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  v_today_start := date_trunc('day', now() at time zone v_store.timezone) at time zone v_store.timezone;
  v_today_end := v_today_start + interval '1 day';

  return query
  select
    v_store.id                                                                                as store_id,
    v_store.name                                                                              as store_name,
    p_environment                                                                             as environment,
    v_store.currency_code,
    v_store.timezone,
    (
      select count(*)::bigint
      from public.products p
      where p.store_id = p_store_id
        and p.environment = p_environment
        and p.is_deleted = false
    )                                                                                         as product_count,
    (
      select count(*)::bigint
      from public.customers c
      where c.store_id = p_store_id
        and c.environment = p_environment
    )                                                                                         as customer_count,
    (
      select count(*)::bigint
      from public.employees e
      where e.store_id = p_store_id
        and e.is_active = true
        and e.is_fired = false
    )                                                                                         as employee_count,
    (
      select count(*)::bigint
      from public.cash_sessions cs
      where cs.store_id = p_store_id
        and cs.environment = p_environment
        and cs.status = 'open'
    )                                                                                         as open_cash_session_count,
    (
      select count(*)::bigint
      from public.sales s
      where s.store_id = p_store_id
        and s.environment = p_environment
        and s.status = 'completed'
        and not s.is_refund
        and s.created_at >= v_today_start
        and s.created_at < v_today_end
    )                                                                                         as today_sales_count,
    (
      select coalesce(sum(s.grand_total), 0)
      from public.sales s
      where s.store_id = p_store_id
        and s.environment = p_environment
        and s.status = 'completed'
        and not s.is_refund
        and s.created_at >= v_today_start
        and s.created_at < v_today_end
    )                                                                                         as today_sales_total;
end;
$$;

revoke all on function public.get_store_operational_overview(uuid, public.fiscal_env, uuid) from public;
grant execute on function public.get_store_operational_overview(uuid, public.fiscal_env, uuid) to authenticated, service_role;
