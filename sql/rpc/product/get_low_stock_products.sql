-- Canonical RPC: low stock alert — products at or below a given threshold.

drop function if exists public.get_low_stock_products(uuid, public.fiscal_env, uuid, numeric);

create or replace function public.get_low_stock_products(
  p_store_id    uuid,
  p_environment public.fiscal_env,
  p_employee_id uuid,
  p_threshold   numeric default 10
) returns table(
  product_id   uuid,
  product_name text,
  sku          text,
  on_hand      numeric,
  threshold    numeric
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
begin
  if p_store_id is null or p_environment is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if coalesce(p_threshold, -1) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  return query
  select
    p.id    as product_id,
    p.name  as product_name,
    p.sku,
    coalesce(si.on_hand, 0) as on_hand,
    p_threshold             as threshold
  from public.products p
  left join public.stock_items si
    on  si.product_id  = p.id
    and si.store_id    = p_store_id
    and si.environment = p_environment
  where p.store_id    = p_store_id
    and p.environment = p_environment
    and p.status      = 'active'
    and p.tracks_inventory = true
    and p.is_deleted  = false
    and coalesce(si.on_hand, 0) <= p_threshold
  order by coalesce(si.on_hand, 0) asc, p.name asc;
end;
$$;

revoke all on function public.get_low_stock_products(uuid, public.fiscal_env, uuid, numeric) from public;
grant execute on function public.get_low_stock_products(uuid, public.fiscal_env, uuid, numeric) to authenticated, service_role;
