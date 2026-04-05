-- Canonical RPC: search products with authenticated store-context validation.
-- No role gate: any authenticated user in store context can search.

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
