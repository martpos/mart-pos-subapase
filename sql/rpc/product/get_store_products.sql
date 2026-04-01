-- Canonical RPC: list store products for authenticated owner/admin context.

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
  v_search text := nullif(btrim(p_search), '');
  v_product_id_text text := nullif(btrim(p_product_id), '');
  v_sku text := nullif(btrim(p_sku), '');
  v_total_count bigint := 0;
begin
  if p_store_id is null or p_environment is null then
    raise exception 'BAD_REQUEST';
  end if;

  if coalesce(p_limit, 0) <= 0 or coalesce(p_offset, -1) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  if v_search is not null or v_sku is not null or v_product_id_text is not null then
    return query
    with page as (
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
        p.has_expiration,
        p.is_deleted,
        p.created_at,
        p.updated_at,
        count(*) over() as total_count
      from public.products p
      where p.store_id = p_store_id
        and p.environment = p_environment
        and (p_is_deleted is null or p.is_deleted = p_is_deleted)
        and (v_product_id_text is null or p.id = v_product_id_text::uuid)
        and (v_sku is null or p.sku ilike '%' || v_sku || '%')
        and (
          v_search is null
          or (
            (coalesce(p.name, '') || ' ' || coalesce(p.sku, '') || ' ' || coalesce(p.barcode, ''))
              ilike '%' || v_search || '%'
          )
        )
        and (p_status is null or p.status = p_status)
      order by p.created_at desc, p.id desc
      limit p_limit
      offset p_offset
    )
    select
      page.id,
      page.store_id,
      page.environment,
      page.name,
      page.sku,
      page.barcode,
      page.image_url,
      page.price,
      page.secondary_price,
      page.tertiary_price,
      page.cost_price,
      page.tax,
      page.status,
      page.category_id,
      c.name as category_name,
      coalesce(si.on_hand, 0) as on_hand,
      page.has_expiration,
      page.is_deleted,
      page.created_at,
      page.updated_at,
      page.total_count
    from page
    left join public.categories c
      on c.id = page.category_id
    left join public.stock_items si
      on si.store_id = page.store_id
     and si.environment = page.environment
     and si.product_id = page.id
    order by page.created_at desc, page.id desc;

    return;
  end if;

  select count(*)
    into v_total_count
  from public.products p
  where p.store_id = p_store_id
    and p.environment = p_environment
    and (p_is_deleted is null or p.is_deleted = p_is_deleted)
    and (p_status is null or p.status = p_status);

  return query
  with page as (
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
      p.has_expiration,
      p.is_deleted,
      p.created_at,
      p.updated_at
    from public.products p
    where p.store_id = p_store_id
      and p.environment = p_environment
      and (p_is_deleted is null or p.is_deleted = p_is_deleted)
      and (p_status is null or p.status = p_status)
    order by p.created_at desc, p.id desc
    limit p_limit
    offset p_offset
  )
  select
    page.id,
    page.store_id,
    page.environment,
    page.name,
    page.sku,
    page.barcode,
    page.image_url,
    page.price,
    page.secondary_price,
    page.tertiary_price,
    page.cost_price,
    page.tax,
    page.status,
    page.category_id,
    c.name as category_name,
    coalesce(si.on_hand, 0) as on_hand,
    page.has_expiration,
    page.is_deleted,
    page.created_at,
    page.updated_at,
    v_total_count as total_count
  from page
  left join public.categories c
    on c.id = page.category_id
  left join public.stock_items si
    on si.store_id = page.store_id
   and si.environment = page.environment
   and si.product_id = page.id
  order by page.created_at desc, page.id desc;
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
