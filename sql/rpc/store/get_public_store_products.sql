-- Canonical RPC: paginated public product catalog for a store page.
-- No auth required — accessible by anon. Only returns active + is_visible_public
-- products. Variant children do NOT appear as top-level results (they live
-- under their parent via parent_product_id in the listing/search flows).

drop function if exists public.get_public_store_products(text, text, uuid, int, int);

create or replace function public.get_public_store_products(
  p_slug        text,
  p_search      text    default null,
  p_category_id uuid    default null,
  p_limit       int     default 20,
  p_offset      int     default 0
) returns table (
  id           uuid,
  name         text,
  price        numeric,
  image_url    text,
  category_id  uuid
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_slug     text := lower(btrim(p_slug));
  v_store_id uuid;
  v_search   text;
  v_limit    int  := least(coalesce(p_limit, 20), 100);
begin
  if nullif(v_slug, '') is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select s.id
    into v_store_id
  from public.store_public_profiles spp
  join public.stores s on s.id = spp.store_id
  where spp.slug = v_slug
    and spp.is_public = true
    and s.is_active = true
  limit 1;

  if v_store_id is null then
    raise exception 'NOT_FOUND';
  end if;

  v_search := nullif(btrim(coalesce(p_search, '')), '');

  return query
  with product_sales as (
    select si.product_id, sum(si.quantity)::bigint as total_sold
    from public.sale_items si
    join public.sales s
      on s.id = si.sale_id
     and s.status = 'completed'
     and s.is_refund = false
    where si.store_id = v_store_id
    group by si.product_id
  )
  select
    p.id,
    p.name,
    p.price,
    p.image_url,
    p.category_id
  from public.products p
  left join product_sales ps on ps.product_id = p.id
  where p.store_id = v_store_id
    and p.status = 'active'
    and p.is_sellable = true
    and p.is_visible_public = true
    and p.is_deleted = false
    and p.product_kind <> 'variant_child'
    and (p_category_id is null or p.category_id = p_category_id)
    and (
      v_search is null
      or p.name    ilike '%' || v_search || '%'
      or p.sku     ilike '%' || v_search || '%'
      or p.barcode ilike '%' || v_search || '%'
    )
  order by coalesce(ps.total_sold, 0) desc, p.name
  limit v_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_public_store_products(text, text, uuid, int, int) from public;
grant execute on function public.get_public_store_products(text, text, uuid, int, int) to anon, authenticated, service_role;
