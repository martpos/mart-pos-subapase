-- Extend get_store_products with nullable is_deleted filter and expose deletion state.

drop function if exists public.get_store_products(
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  public.product_status,
  integer,
  integer
);

drop function if exists public.get_store_products(
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  public.product_status,
  boolean,
  integer,
  integer
);

create or replace function public.get_store_products(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_search text default null,
  p_product_id text default null,
  p_sku text default null,
  p_status public.product_status default null,
  p_is_deleted boolean default null,
  p_limit integer default 20,
  p_offset integer default 0
) returns table(
  id uuid,
  store_id uuid,
  environment public.fiscal_env,
  name text,
  sku text,
  barcode text,
  image_url text,
  price numeric,
  secondary_price numeric,
  tertiary_price numeric,
  cost_price numeric,
  tax numeric,
  status public.product_status,
  category_id uuid,
  category_name text,
  on_hand numeric,
  has_expiration boolean,
  is_deleted boolean,
  created_at timestamptz,
  updated_at timestamptz,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
begin
  if p_store_id is null or p_environment is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  return query
  select
    p.id,
    p.store_id,
    p.environment,
    p.name,
    p.sku,
    p.barcode,
    p.image_url,
    p.price,
    p.secondary_price,
    p.tertiary_price,
    p.cost_price,
    p.tax,
    p.status,
    p.category_id,
    c.name as category_name,
    coalesce(si.on_hand, 0) as on_hand,
    p.has_expiration,
    p.is_deleted,
    p.created_at,
    p.updated_at,
    count(p.id) over() as total_count
  from public.products p
  left join public.categories c
    on c.id = p.category_id
  left join public.stock_items si
    on si.product_id = p.id
   and si.store_id = p_store_id
   and si.environment = p_environment
  where p.store_id = p_store_id
    and p.environment = p_environment
    and (p_is_deleted is null or p.is_deleted = p_is_deleted)
    and (p_product_id is null or p.id::text = trim(p_product_id))
    and (p_sku is null or p.sku ilike '%' || trim(p_sku) || '%')
    and (
      p_search is null
      or (
        p.name ilike '%' || trim(p_search) || '%'
        or p.sku ilike '%' || trim(p_search) || '%'
        or p.barcode ilike '%' || trim(p_search) || '%'
      )
    )
    and (p_status is null or p.status = p_status)
  order by p.created_at desc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_store_products(
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  public.product_status,
  boolean,
  integer,
  integer
) from public;

grant execute on function public.get_store_products(
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  public.product_status,
  boolean,
  integer,
  integer
) to authenticated, service_role;
