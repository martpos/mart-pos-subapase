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
