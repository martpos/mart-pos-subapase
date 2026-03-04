-- Protect sales analytics RPCs with actor context helper.
-- Replace legacy signatures without p_employee_id.

drop function if exists public.get_sales_trend(uuid, text);
drop function if exists public.get_sales_trend(uuid, text, uuid);

drop function if exists public.get_monthly_sales_comparison(uuid);
drop function if exists public.get_monthly_sales_comparison(uuid, uuid);

create or replace function public.get_sales_trend(
  p_store_id uuid,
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
      and s.status = 'completed'
      and s.created_at between v_start and v_end
    group by 1
    order by period;
  end if;
end;
$$;

create or replace function public.get_monthly_sales_comparison(
  p_store_id uuid,
  p_employee_id uuid
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_current_start timestamptz := date_trunc('month', now());
  v_current_end timestamptz := (date_trunc('month', now()) + interval '1 month') - interval '1 second';
  v_prev_start timestamptz := date_trunc('month', now() - interval '1 month');
  v_prev_end timestamptz := date_trunc('month', now()) - interval '1 second';

  v_total_sales numeric := 0;
  v_products_sold numeric := 0;
  v_profit numeric := 0;
  v_best record;

  v_prev_total_sales numeric := 0;
  v_prev_products_sold numeric := 0;
  v_prev_profit numeric := 0;

  v_sales_change numeric := 0;
  v_products_change numeric := 0;
  v_profit_change numeric := 0;
begin
  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select coalesce(sum(s.grand_total), 0)
    into v_total_sales
  from public.sales s
  where s.store_id = p_store_id
    and s.status = 'completed'
    and s.created_at between v_current_start and v_current_end;

  select coalesce(sum(s.grand_total), 0)
    into v_prev_total_sales
  from public.sales s
  where s.store_id = p_store_id
    and s.status = 'completed'
    and s.created_at between v_prev_start and v_prev_end;

  select coalesce(sum(si.quantity), 0)
    into v_products_sold
  from public.sale_items si
  join public.sales s on s.id = si.sale_id
  where s.store_id = p_store_id
    and s.status = 'completed'
    and s.created_at between v_current_start and v_current_end;

  select coalesce(sum(si.quantity), 0)
    into v_prev_products_sold
  from public.sale_items si
  join public.sales s on s.id = si.sale_id
  where s.store_id = p_store_id
    and s.status = 'completed'
    and s.created_at between v_prev_start and v_prev_end;

  select p.name as product_name,
         sum(si.quantity) as total_qty
    into v_best
  from public.sale_items si
  join public.products p on p.id = si.product_id
  join public.sales s on s.id = si.sale_id
  where s.store_id = p_store_id
    and s.status = 'completed'
    and s.created_at between v_current_start and v_current_end
  group by p.name
  order by total_qty desc
  limit 1;

  select coalesce(sum((si.unit_price - coalesce(si.cost, 0)) * si.quantity), 0)
    into v_profit
  from public.sale_items si
  join public.sales s on s.id = si.sale_id
  where s.store_id = p_store_id
    and s.status = 'completed'
    and s.created_at between v_current_start and v_current_end;

  select coalesce(sum((si.unit_price - coalesce(si.cost, 0)) * si.quantity), 0)
    into v_prev_profit
  from public.sale_items si
  join public.sales s on s.id = si.sale_id
  where s.store_id = p_store_id
    and s.status = 'completed'
    and s.created_at between v_prev_start and v_prev_end;

  v_sales_change := case when v_prev_total_sales > 0 then ((v_total_sales - v_prev_total_sales) / v_prev_total_sales) * 100 else 0 end;
  v_products_change := case when v_prev_products_sold > 0 then ((v_products_sold - v_prev_products_sold) / v_prev_products_sold) * 100 else 0 end;
  v_profit_change := case when v_prev_profit > 0 then ((v_profit - v_prev_profit) / v_prev_profit) * 100 else 0 end;

  return json_build_object(
    'total_sales', json_build_object(
      'value', v_total_sales,
      'change_percent', round(v_sales_change, 1),
      'trend', case when v_sales_change >= 0 then 'SALES_UP' else 'SALES_DOWN' end,
      'description', 'MONTH_COMPARISON'
    ),
    'products_sold', json_build_object(
      'value', v_products_sold,
      'change_percent', round(v_products_change, 1),
      'trend', case when v_products_change >= 0 then 'PRODUCTS_UP' else 'PRODUCTS_DOWN' end,
      'description', 'MONTH_COMPARISON'
    ),
    'best_selling_product', json_build_object(
      'name', coalesce(v_best.product_name, 'NO_SALES'),
      'quantity', coalesce(v_best.total_qty, 0),
      'trend', 'BEST_SELLING_THIS_MONTH',
      'description', 'HIGHEST_INVENTORY_TURNOVER'
    ),
    'total_profit', json_build_object(
      'value', v_profit,
      'change_percent', round(v_profit_change, 1),
      'trend', case when v_profit_change >= 0 then 'PROFIT_UP' else 'PROFIT_DOWN' end,
      'description', 'PROFIT_MARGIN_COMPARISON'
    ),
    'period', to_char(v_current_start, 'YYYY-MM')
  );
end;
$$;

alter function public.get_sales_trend(uuid, text, uuid) owner to postgres;
alter function public.get_monthly_sales_comparison(uuid, uuid) owner to postgres;

revoke all on function public.get_sales_trend(uuid, text, uuid) from public;
revoke all on function public.get_monthly_sales_comparison(uuid, uuid) from public;

grant execute on function public.get_sales_trend(uuid, text, uuid) to authenticated, service_role;
grant execute on function public.get_monthly_sales_comparison(uuid, uuid) to authenticated, service_role;
