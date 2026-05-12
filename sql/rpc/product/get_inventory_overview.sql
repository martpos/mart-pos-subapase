-- Canonical RPC: inventory overview by store/environment.

drop function if exists public.get_inventory_overview(uuid, public.fiscal_env, uuid, numeric);

create or replace function public.get_inventory_overview(
  p_store_id            uuid,
  p_environment         public.fiscal_env,
  p_actor_employee_id   uuid,
  p_low_stock_threshold numeric default 10
) returns table(
  total_products           bigint,
  active_products          bigint,
  inactive_products        bigint,
  public_products          bigint,
  products_with_stock      bigint,
  products_low_stock       bigint,
  total_stock_units        numeric,
  inventory_cost_value     numeric,
  inventory_retail_value   numeric,
  potential_margin_value   numeric,
  last_product_created_at  timestamptz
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

  if coalesce(p_low_stock_threshold, -1) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  return query
  select
    count(*)::bigint                                                                 as total_products,
    count(*) filter (where p.status = 'active')::bigint                              as active_products,
    count(*) filter (where p.status = 'inactive')::bigint                            as inactive_products,
    count(*) filter (where p.is_visible_public = true)::bigint                       as public_products,
    count(*) filter (
      where p.tracks_inventory = true and coalesce(si.on_hand, 0) > 0
    )::bigint                                                                        as products_with_stock,
    count(*) filter (
      where p.tracks_inventory = true and coalesce(si.on_hand, 0) <= p_low_stock_threshold
    )::bigint                                                                        as products_low_stock,
    coalesce(sum(case when p.tracks_inventory then coalesce(si.on_hand, 0) else 0 end), 0)
                                                                                    as total_stock_units,
    coalesce(sum(case when p.tracks_inventory then coalesce(si.on_hand, 0) * coalesce(p.cost_price, 0) else 0 end), 0)
                                                                                    as inventory_cost_value,
    coalesce(sum(case when p.tracks_inventory then coalesce(si.on_hand, 0) * coalesce(p.price, 0) else 0 end), 0)
                                                                                    as inventory_retail_value,
    coalesce(sum(case when p.tracks_inventory then coalesce(si.on_hand, 0) * (coalesce(p.price, 0) - coalesce(p.cost_price, 0)) else 0 end), 0)
                                                                                    as potential_margin_value,
    max(p.created_at)                                                                as last_product_created_at
  from public.products p
  left join public.stock_items si
    on si.store_id = p.store_id
   and si.product_id = p.id
   and si.environment = p.environment
  where p.store_id = p_store_id
    and p.environment = p_environment
    and p.is_deleted = false;
end;
$$;

revoke all on function public.get_inventory_overview(uuid, public.fiscal_env, uuid, numeric) from public;
grant execute on function public.get_inventory_overview(uuid, public.fiscal_env, uuid, numeric) to authenticated, service_role;
