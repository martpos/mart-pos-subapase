-- Canonical RPC: sales overview for a store/environment/range.

drop function if exists public.get_sales_overview(uuid, public.fiscal_env, uuid, text);

create or replace function public.get_sales_overview(
  p_store_id          uuid,
  p_environment       public.fiscal_env,
  p_actor_employee_id uuid,
  p_range             text default '30d'
) returns table(
  sales_count                 bigint,
  gross_sales                 numeric,
  net_sales                   numeric,
  avg_ticket                  numeric,
  items_sold                  numeric,
  refund_count                bigint,
  refund_amount               numeric,
  best_sale_hour              integer,
  comparison_previous_period  jsonb
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_start timestamptz;
  v_end timestamptz := now();
  v_prev_start timestamptz;
  v_prev_end timestamptz;
begin
  if p_store_id is null or p_environment is null or p_actor_employee_id is null then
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

  v_prev_end := v_start;
  v_prev_start := v_start - (v_end - v_start);

  return query
  with current_sales as (
    select *
    from public.sales s
    where s.store_id = p_store_id
      and s.environment = p_environment
      and s.status = 'completed'
      and s.created_at between v_start and v_end
  ),
  previous_sales as (
    select *
    from public.sales s
    where s.store_id = p_store_id
      and s.environment = p_environment
      and s.status = 'completed'
      and s.created_at between v_prev_start and v_prev_end
  ),
  current_items as (
    select coalesce(sum(si.quantity), 0) as items_sold
    from public.sale_items si
    join current_sales s
      on s.id = si.sale_id
  ),
  previous_items as (
    select coalesce(sum(si.quantity), 0) as items_sold
    from public.sale_items si
    join previous_sales s
      on s.id = si.sale_id
  ),
  best_hour as (
    select extract(hour from s.created_at)::integer as sale_hour
    from current_sales s
    where not s.is_refund
    group by extract(hour from s.created_at)
    order by count(*) desc, sum(s.grand_total) desc, sale_hour asc
    limit 1
  ),
  current_metrics as (
    select
      count(*) filter (where not is_refund)::bigint                        as sales_count,
      coalesce(sum(grand_total) filter (where not is_refund), 0)           as gross_sales,
      count(*) filter (where is_refund)::bigint                            as refund_count,
      coalesce(sum(grand_total) filter (where is_refund), 0)               as refund_amount
    from current_sales
  ),
  previous_metrics as (
    select
      count(*) filter (where not is_refund)::bigint                        as sales_count,
      coalesce(sum(grand_total) filter (where not is_refund), 0)           as gross_sales,
      count(*) filter (where is_refund)::bigint                            as refund_count,
      coalesce(sum(grand_total) filter (where is_refund), 0)               as refund_amount
    from previous_sales
  )
  select
    cm.sales_count,
    cm.gross_sales,
    cm.gross_sales - cm.refund_amount                                      as net_sales,
    round(coalesce(cm.gross_sales / nullif(cm.sales_count, 0), 0), 2)      as avg_ticket,
    ci.items_sold,
    cm.refund_count,
    cm.refund_amount,
    (select sale_hour from best_hour)                                      as best_sale_hour,
    jsonb_build_object(
      'range_start', v_prev_start,
      'range_end', v_prev_end,
      'sales_count', pm.sales_count,
      'gross_sales', pm.gross_sales,
      'net_sales', pm.gross_sales - pm.refund_amount,
      'avg_ticket', round(coalesce(pm.gross_sales / nullif(pm.sales_count, 0), 0), 2),
      'items_sold', pi.items_sold,
      'refund_count', pm.refund_count,
      'refund_amount', pm.refund_amount
    )                                                                       as comparison_previous_period
  from current_metrics cm
  cross join previous_metrics pm
  cross join current_items ci
  cross join previous_items pi;
end;
$$;

revoke all on function public.get_sales_overview(uuid, public.fiscal_env, uuid, text) from public;
grant execute on function public.get_sales_overview(uuid, public.fiscal_env, uuid, text) to authenticated, service_role;
