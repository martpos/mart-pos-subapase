-- Canonical RPC: paginated stock movements scoped by environment.

drop function if exists public.get_stock_movements(
  uuid,
  public.fiscal_env,
  text,
  timestamptz,
  timestamptz,
  uuid,
  numeric,
  numeric,
  integer,
  integer
);

create or replace function public.get_stock_movements(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_type text default null,
  p_from_date timestamptz default null,
  p_to_date timestamptz default null,
  p_product_id uuid default null,
  p_min_qty numeric default null,
  p_max_qty numeric default null,
  p_limit integer default 10,
  p_offset integer default 0
) returns table(
  id uuid,
  store_id uuid,
  product_id uuid,
  environment public.fiscal_env,
  date timestamptz,
  type public.movement_type,
  quantity numeric,
  unit_cost numeric,
  reason text,
  ref_table text,
  ref_id uuid,
  created_by uuid,
  created_at timestamptz,
  movement_timezone text,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx  jsonb;
  v_from timestamptz;
  v_to   timestamptz;
begin
  if p_store_id is null or p_environment is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  v_to := coalesce(p_to_date, now());
  v_from := coalesce(p_from_date, v_to - interval '360 days');

  return query
  with filtered as (
    select
      sm.id,
      sm.store_id,
      sm.product_id,
      sm.environment,
      sm.date,
      sm.type,
      sm.quantity,
      sm.unit_cost,
      sm.reason,
      sm.ref_table,
      sm.ref_id,
      sm.created_by,
      sm.created_at,
      sm.movement_timezone
    from public.stock_movements sm
    where sm.store_id = p_store_id
      and sm.environment = p_environment
      and (p_type is null or sm.type = p_type::public.movement_type)
      and sm.date >= v_from
      and sm.date <= v_to
      and (p_product_id is null or sm.product_id = p_product_id)
      and (p_min_qty is null or sm.quantity >= p_min_qty)
      and (p_max_qty is null or sm.quantity <= p_max_qty)
  ),
  counted as (
    select count(*) as total from filtered
  )
  select
    f.id,
    f.store_id,
    f.product_id,
    f.environment,
    f.date,
    f.type,
    f.quantity,
    f.unit_cost,
    f.reason,
    f.ref_table,
    f.ref_id,
    f.created_by,
    f.created_at,
    f.movement_timezone,
    c.total as total_count
  from filtered f, counted c
  order by f.date desc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_stock_movements(
  uuid,
  public.fiscal_env,
  text,
  timestamptz,
  timestamptz,
  uuid,
  numeric,
  numeric,
  integer,
  integer
) from public;

grant execute on function public.get_stock_movements(
  uuid,
  public.fiscal_env,
  text,
  timestamptz,
  timestamptz,
  uuid,
  numeric,
  numeric,
  integer,
  integer
) to authenticated, service_role;
