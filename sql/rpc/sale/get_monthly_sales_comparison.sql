-- Canonical RPC: monthly sales comparison protected by actor context.
-- NOTE: migration is responsible for dropping legacy overloads.

drop function if exists public.get_monthly_sales_comparison(uuid, public.fiscal_env, uuid);

create or replace function public.get_monthly_sales_comparison(
  p_store_id uuid,
  p_environment public.fiscal_env,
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
  if p_store_id is null or p_environment is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select coalesce(sum(s.grand_total), 0)
    into v_total_sales
  from public.sales s
  where s.store_id = p_store_id
    and s.environment = p_environment
    and s.status = 'completed'
    and s.created_at between v_current_start and v_current_end;

  select coalesce(sum(s.grand_total), 0)
    into v_prev_total_sales
  from public.sales s
  where s.store_id = p_store_id
    and s.environment = p_environment
    and s.status = 'completed'
    and s.created_at between v_prev_start and v_prev_end;

  select coalesce(sum(si.quantity), 0)
    into v_products_sold
  from public.sale_items si
  join public.sales s on s.id = si.sale_id
  where s.store_id = p_store_id
    and s.environment = p_environment
    and s.status = 'completed'
    and s.created_at between v_current_start and v_current_end;

  select coalesce(sum(si.quantity), 0)
    into v_prev_products_sold
  from public.sale_items si
  join public.sales s on s.id = si.sale_id
  where s.store_id = p_store_id
    and s.environment = p_environment
    and s.status = 'completed'
    and s.created_at between v_prev_start and v_prev_end;

  select p.name as product_name,
         sum(si.quantity) as total_qty
    into v_best
  from public.sale_items si
  join public.products p
    on p.id = si.product_id
   and p.environment = p_environment
  join public.sales s on s.id = si.sale_id
  where s.store_id = p_store_id
    and s.environment = p_environment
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
    and s.environment = p_environment
    and s.status = 'completed'
    and s.created_at between v_current_start and v_current_end;

  select coalesce(sum((si.unit_price - coalesce(si.cost, 0)) * si.quantity), 0)
    into v_prev_profit
  from public.sale_items si
  join public.sales s on s.id = si.sale_id
  where s.store_id = p_store_id
    and s.environment = p_environment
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

revoke all on function public.get_monthly_sales_comparison(uuid, public.fiscal_env, uuid) from public;
grant execute on function public.get_monthly_sales_comparison(uuid, public.fiscal_env, uuid) to authenticated, service_role;
