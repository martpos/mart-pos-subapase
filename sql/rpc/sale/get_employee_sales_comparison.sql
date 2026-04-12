-- Canonical RPC: per-employee sales comparison protected by actor context.

drop function if exists public.get_employee_sales_comparison(uuid, public.fiscal_env, uuid, text);

create or replace function public.get_employee_sales_comparison(
  p_store_id    uuid,
  p_environment public.fiscal_env,
  p_employee_id uuid,
  p_range       text default '30d'
) returns table(
  employee_id   uuid,
  employee_name text,
  sales_count   bigint,
  total_sales   numeric,
  products_sold numeric,
  total_profit  numeric
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx   jsonb;
  v_start timestamptz;
  v_end   timestamptz := now();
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
  elsif p_range = '7d' then
    v_start := date_trunc('day', now() - interval '7 days');
  elsif p_range = '1d' then
    v_start := date_trunc('hour', now() - interval '24 hours');
  else
    v_start := date_trunc('day', now() - interval '30 days');
  end if;

  return query
  select
    e.id                                                                          as employee_id,
    e.full_name                                                                   as employee_name,
    count(distinct s.id)                                                          as sales_count,
    coalesce(sum(s.grand_total), 0)                                               as total_sales,
    coalesce(sum(si_agg.qty), 0)           as products_sold,
    coalesce(sum(si_agg.profit), 0)        as total_profit
  from public.employees e
  join public.sales s
    on  s.employee_id  = e.id
    and s.store_id     = p_store_id
    and s.environment  = p_environment
    and s.status       = 'completed'
    and s.created_at between v_start and v_end
  left join lateral (
    select
      sum(si.quantity)                                            as qty,
      sum((si.unit_price - coalesce(si.cost, 0)) * si.quantity)  as profit
    from public.sale_items si
    where si.sale_id = s.id
  ) si_agg on true
  where e.store_id  = p_store_id
    and e.is_active = true
    and e.is_fired  = false
  group by e.id, e.full_name
  order by total_sales desc;
end;
$$;

revoke all on function public.get_employee_sales_comparison(uuid, public.fiscal_env, uuid, text) from public;
grant execute on function public.get_employee_sales_comparison(uuid, public.fiscal_env, uuid, text) to authenticated, service_role;
