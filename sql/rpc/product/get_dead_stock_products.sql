-- Canonical RPC: products with stock and no recent sales.

drop function if exists public.get_dead_stock_products(uuid, public.fiscal_env, uuid, integer, integer);

create or replace function public.get_dead_stock_products(
  p_store_id             uuid,
  p_environment          public.fiscal_env,
  p_actor_employee_id    uuid,
  p_days_without_sales   integer default 30,
  p_limit                integer default 50
) returns table(
  product_id             uuid,
  product_name           text,
  sku                    text,
  on_hand                numeric,
  cost_price             numeric,
  inventory_cost_value   numeric,
  last_sale_at           timestamptz,
  days_without_sales     integer,
  created_at             timestamptz
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
begin
  if p_store_id is null or p_environment is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if coalesce(p_days_without_sales, 0) < 0 or coalesce(p_limit, 0) <= 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  return query
  with product_sales as (
    select
      si.product_id,
      max(s.created_at) filter (where s.status = 'completed' and not s.is_refund) as last_sale_at
    from public.sale_items si
    join public.sales s
      on s.id = si.sale_id
    where si.store_id = p_store_id
      and si.environment = p_environment
      and s.store_id = p_store_id
      and s.environment = p_environment
      and si.product_id is not null
    group by si.product_id
  )
  select
    p.id                                                                                           as product_id,
    p.name                                                                                         as product_name,
    p.sku,
    coalesce(st.on_hand, 0)                                                                        as on_hand,
    p.cost_price,
    coalesce(st.on_hand, 0) * coalesce(p.cost_price, 0)                                            as inventory_cost_value,
    ps.last_sale_at,
    floor(extract(epoch from now() - coalesce(ps.last_sale_at, p.created_at)) / 86400)::integer    as days_without_sales,
    p.created_at
  from public.products p
  join public.stock_items st
    on st.store_id = p.store_id
   and st.product_id = p.id
   and st.environment = p.environment
  left join product_sales ps
    on ps.product_id = p.id
  where p.store_id = p_store_id
    and p.environment = p_environment
    and p.is_deleted = false
    and p.tracks_inventory = true
    and coalesce(st.on_hand, 0) > 0
    and floor(extract(epoch from now() - coalesce(ps.last_sale_at, p.created_at)) / 86400)::integer >= p_days_without_sales
  order by days_without_sales desc, on_hand desc, p.created_at asc
  limit p_limit;
end;
$$;

revoke all on function public.get_dead_stock_products(uuid, public.fiscal_env, uuid, integer, integer) from public;
grant execute on function public.get_dead_stock_products(uuid, public.fiscal_env, uuid, integer, integer) to authenticated, service_role;
