-- Migration: add get_sales_trend_events RPC
--
-- Replaces the aggregated-bucket approach of get_sales_trend with a
-- row-per-sale model.  get_sales_trend is kept intact so existing clients
-- are not broken; it can be dropped in a later migration once all callers
-- have migrated.

drop function if exists public.get_sales_trend_events(uuid, public.fiscal_env, uuid, text);

create or replace function public.get_sales_trend_events(
  p_store_id    uuid,
  p_environment public.fiscal_env,
  p_employee_id uuid,
  p_range       text default '30d'
) returns table(
  sale_id               uuid,
  sale_number           bigint,
  sale_date             timestamptz,
  sale_timezone         text,
  effective_timezone    text,
  sale_local_date       text,
  sale_local_time       text,
  sale_local_hour_key   text,
  sale_local_minute_key text,
  total_sales           numeric,
  employee_id           uuid,
  employee_name         text,
  cash_register_id      uuid,
  cash_session_id       uuid
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx       jsonb;
  v_store_tz  text;
  v_now_local timestamp;
  v_start     timestamptz;
  v_end       timestamptz := now();
begin
  if p_store_id is null or p_environment is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select coalesce(nullif(btrim(st.timezone), ''), 'UTC')
    into v_store_tz
  from public.stores st
  where st.id = p_store_id;

  v_now_local := now() AT TIME ZONE v_store_tz;

  case p_range
    when '3m' then
      v_start := (date_trunc('day',    v_now_local) - interval '3 months')   AT TIME ZONE v_store_tz;
    when '7d' then
      v_start := (date_trunc('day',    v_now_local) - interval '7 days')     AT TIME ZONE v_store_tz;
    when '1d' then
      v_start := (date_trunc('hour',   v_now_local) - interval '24 hours')   AT TIME ZONE v_store_tz;
    when '1h' then
      v_start := (date_trunc('minute', v_now_local) - interval '60 minutes') AT TIME ZONE v_store_tz;
    else
      v_start := (date_trunc('day',    v_now_local) - interval '30 days')    AT TIME ZONE v_store_tz;
  end case;

  return query
  select
    s.id                 as sale_id,
    s.invoice_id         as sale_number,
    s.created_at         as sale_date,
    s.sale_timezone,
    eff.tz               as effective_timezone,
    to_char(s.created_at AT TIME ZONE eff.tz, 'YYYY-MM-DD')         as sale_local_date,
    to_char(s.created_at AT TIME ZONE eff.tz, 'HH24:MI:SS')         as sale_local_time,
    to_char(s.created_at AT TIME ZONE eff.tz, 'YYYY-MM-DD HH24')    as sale_local_hour_key,
    to_char(s.created_at AT TIME ZONE eff.tz, 'YYYY-MM-DD HH24:MI') as sale_local_minute_key,
    s.grand_total        as total_sales,
    s.employee_id,
    coalesce(e.full_name, 'Unknown') as employee_name,
    s.cash_register_id,
    s.cash_session_id
  from public.sales s
  cross join lateral (
    select coalesce(nullif(s.sale_timezone, 'UTC'), v_store_tz) as tz
  ) eff
  left join public.employees e on e.id = s.employee_id
  where s.store_id    = p_store_id
    and s.environment = p_environment
    and s.status      = 'completed'
    and s.created_at >= v_start
    and s.created_at <= v_end
  order by s.created_at desc;
end;
$$;

revoke all on function public.get_sales_trend_events(uuid, public.fiscal_env, uuid, text) from public;
grant execute on function public.get_sales_trend_events(uuid, public.fiscal_env, uuid, text) to authenticated, service_role;
