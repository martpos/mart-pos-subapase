-- Add is_visible_public to search_products and get_store_products_keyset return types.
-- Rollback guidance:
--   Re-run previous versions of both functions without is_visible_public.

begin;

drop function if exists public.search_products(uuid, public.fiscal_env, text, text);

create or replace function public.search_products(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_term text,
  p_mode text default 'search'
) returns table(
  id uuid,
  environment public.fiscal_env,
  name text,
  sku text,
  price numeric,
  secondary_price numeric,
  tertiary_price numeric,
  cost_price numeric,
  tax numeric,
  barcode text,
  image_url text,
  category text,
  on_hand numeric,
  has_expiration boolean,
  has_expired_stock boolean,
  is_deleted boolean,
  is_visible_public boolean
)
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_plan_ctx jsonb;
  v_max_products int := 100;
  v_term text;
  v_mode text;
begin
  if p_store_id is null or p_environment is null then
    raise exception 'BAD_REQUEST';
  end if;

  v_term := btrim(coalesce(p_term, ''));
  if v_term = '' then
    raise exception 'BAD_REQUEST';
  end if;

  v_mode := lower(btrim(coalesce(p_mode, 'search')));
  if v_mode not in ('search', 'scan') then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);
  v_plan_ctx := public.get_auth_plan_usage_context((v_ctx ->> 'store_id')::uuid);
  v_max_products := coalesce(nullif(v_plan_ctx #>> '{limits,max_products}', '')::int, 100);

  if v_max_products <= 0 then
    v_max_products := 100;
  end if;

  return query
  with base_products as (
    select
      p.id,
      p.environment,
      p.name,
      p.sku,
      p.price,
      p.secondary_price,
      p.tertiary_price,
      p.cost_price,
      p.tax,
      p.barcode,
      p.image_url,
      p.has_expiration,
      p.is_deleted,
      p.is_visible_public,
      c.name as category
    from public.products p
    left join public.categories c
      on c.id = p.category_id
    where p.store_id = p_store_id
      and p.environment = p_environment
      and p.status = 'active'
      and (
        (v_mode = 'scan' and p.barcode = v_term)
        or
        (v_mode <> 'scan' and (
          p.name ilike '%' || v_term || '%'
          or p.sku ilike '%' || v_term || '%'
          or p.barcode ilike '%' || v_term || '%'
        ))
      )
    order by p.created_at asc
    limit v_max_products
  ),
  stock_calc as (
    select
      bp.id as product_id,
      case
        when bp.has_expiration then (
          select coalesce(sum(b.quantity), 0)
          from public.product_batches b
          where b.store_id = p_store_id
            and b.product_id = bp.id
            and b.environment = p_environment
            and b.expiration_date::date >= current_date
        )
        else coalesce(si.on_hand, 0)
      end as on_hand,
      case
        when bp.has_expiration then exists (
          select 1
          from public.product_batches b
          where b.store_id = p_store_id
            and b.product_id = bp.id
            and b.environment = p_environment
            and b.expiration_date::date < current_date
            and b.quantity > 0
        )
        else false
      end as has_expired_stock
    from base_products bp
    left join public.stock_items si
      on si.product_id = bp.id
     and si.store_id = p_store_id
     and si.environment = p_environment
  )
  select
    bp.id,
    bp.environment,
    bp.name,
    bp.sku,
    bp.price,
    bp.secondary_price,
    bp.tertiary_price,
    bp.cost_price,
    bp.tax,
    bp.barcode,
    bp.image_url,
    bp.category,
    sc.on_hand,
    bp.has_expiration,
    sc.has_expired_stock,
    bp.is_deleted,
    bp.is_visible_public
  from base_products bp
  join stock_calc sc
    on sc.product_id = bp.id
  order by bp.name;
end;
$$;

revoke all on function public.search_products(uuid, public.fiscal_env, text, text) from public;
grant execute on function public.search_products(uuid, public.fiscal_env, text, text) to authenticated, service_role;

-- get_store_products_keyset
drop function if exists public.get_store_products_keyset(
  uuid, public.fiscal_env, text, text, text, public.product_status,
  boolean, integer, timestamptz, uuid
);

create or replace function public.get_store_products_keyset(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_search text default null,
  p_product_id text default null,
  p_sku text default null,
  p_status public.product_status default null,
  p_is_deleted boolean default null,
  p_limit integer default 20,
  p_cursor_created_at timestamptz default null,
  p_cursor_id uuid default null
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
  is_visible_public boolean,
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

  if coalesce(p_limit, 0) <= 0 then
    raise exception 'BAD_REQUEST';
  end if;

  if p_cursor_created_at is null and p_cursor_id is not null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_cursor_created_at is not null and p_cursor_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select count(*)
    into v_total_count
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
      p.is_visible_public,
      p.created_at,
      p.updated_at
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
      and (
        p_cursor_created_at is null
        or (p.created_at, p.id) < (p_cursor_created_at, p_cursor_id)
      )
    order by p.created_at desc, p.id desc
    limit p_limit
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
    page.is_visible_public,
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

revoke all on function public.get_store_products_keyset(
  uuid, public.fiscal_env, text, text, text, public.product_status,
  boolean, integer, timestamptz, uuid
) from public;

grant execute on function public.get_store_products_keyset(
  uuid, public.fiscal_env, text, text, text, public.product_status,
  boolean, integer, timestamptz, uuid
) to authenticated, service_role;

commit;
