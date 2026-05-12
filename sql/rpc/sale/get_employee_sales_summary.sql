-- Canonical RPC: detailed sales summary for a specific employee.

drop function if exists public.get_employee_sales_summary(uuid, uuid, public.fiscal_env, uuid, text);

create or replace function public.get_employee_sales_summary(
  p_employee_id        uuid,
  p_store_id           uuid,
  p_environment        public.fiscal_env,
  p_actor_employee_id  uuid,
  p_range              text default '30d'
) returns table(
  employee_id     uuid,
  employee_name   text,
  role            public.employee_role,
  sales_count     bigint,
  total_sales     numeric,
  products_sold   numeric,
  avg_ticket      numeric,
  total_profit    numeric,
  last_sale_at    timestamptz
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_start timestamptz;
  v_end timestamptz := now();
begin
  if p_employee_id is null or p_store_id is null or p_environment is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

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
    e.id                                                                as employee_id,
    e.full_name                                                         as employee_name,
    e.role,
    coalesce(sales_agg.sales_count, 0)                                  as sales_count,
    coalesce(sales_agg.total_sales, 0)                                  as total_sales,
    coalesce(items_agg.products_sold, 0)                                as products_sold,
    round(coalesce(sales_agg.total_sales / nullif(sales_agg.sales_count, 0), 0), 2)
                                                                        as avg_ticket,
    coalesce(items_agg.total_profit, 0)
                                                                        as total_profit,
    sales_agg.last_sale_at                                              as last_sale_at
  from public.employees e
  left join lateral (
    select
      count(*)::bigint                as sales_count,
      coalesce(sum(s.grand_total), 0) as total_sales,
      max(s.created_at)               as last_sale_at
    from public.sales s
    where s.employee_id = e.id
      and s.store_id = p_store_id
      and s.environment = p_environment
      and s.status = 'completed'
      and not s.is_refund
      and s.created_at between v_start and v_end
  ) sales_agg on true
  left join lateral (
    select
      coalesce(sum(si.quantity), 0)                                       as products_sold,
      coalesce(sum((si.unit_price - coalesce(si.cost, 0)) * si.quantity), 0)
                                                                          as total_profit
    from public.sale_items si
    join public.sales s
      on s.id = si.sale_id
    where s.employee_id = e.id
      and s.store_id = p_store_id
      and s.environment = p_environment
      and s.status = 'completed'
      and not s.is_refund
      and s.created_at between v_start and v_end
      and si.environment = p_environment
  ) items_agg on true
  where e.id = p_employee_id
    and e.store_id = p_store_id
    and e.is_fired = false;
end;
$$;

revoke all on function public.get_employee_sales_summary(uuid, uuid, public.fiscal_env, uuid, text) from public;
grant execute on function public.get_employee_sales_summary(uuid, uuid, public.fiscal_env, uuid, text) to authenticated, service_role;
