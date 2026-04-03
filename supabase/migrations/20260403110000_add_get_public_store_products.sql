-- Split public products out of get_public_store_by_slug into its own paginated RPC.
-- Rollback guidance:
--   1) drop function public.get_public_store_products(text, text, uuid, int, int);
--   2) Re-add products subquery inside get_public_store_by_slug.

begin;

-- remove products from get_public_store_by_slug
create or replace function public.get_public_store_by_slug(
  p_slug text
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_slug   text := lower(btrim(p_slug));
  v_result json;
begin
  if nullif(v_slug, '') is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select json_build_object(
    'store_id',             s.id,
    'store_name',           s.name,
    'logo_url',             s.logo_url,
    'address',              case when spp.show_address then s.address else null end,
    'phone',                s.phone,
    'country',              s.country,
    'city',                 s.city,
    'currency_code',        s.currency_code,
    'store_type',           s.store_type,
    'slug',                 spp.slug,
    'description',          spp.description,
    'public_phone',         spp.public_phone,
    'public_email',         spp.public_email,
    'whatsapp_url',         spp.whatsapp_url,
    'website_url',          spp.website_url,
    'business_type',        spp.business_type,
    'is_verified',          spp.is_verified,
    'verification_status',  spp.verification_status,
    'hours', (
      select coalesce(json_agg(
        json_build_object(
          'day_of_week', sbh.day_of_week,
          'open_time',   sbh.open_time,
          'close_time',  sbh.close_time,
          'is_closed',   sbh.is_closed
        ) order by sbh.day_of_week
      ), '[]'::json)
      from public.store_business_hours sbh
      where sbh.store_id = s.id
    )
  )
  into v_result
  from public.store_public_profiles spp
  join public.stores s on s.id = spp.store_id
  where spp.slug = v_slug
    and spp.is_public = true
    and s.is_active = true;

  if v_result is null then
    raise exception 'NOT_FOUND';
  end if;

  return v_result;
end;
$$;

revoke all on function public.get_public_store_by_slug(text) from public;
grant execute on function public.get_public_store_by_slug(text) to anon, authenticated, service_role;

-- new dedicated RPC for public products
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
  category_id  uuid,
  total_count  bigint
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
  select
    p.id,
    p.name,
    p.price,
    p.image_url,
    p.category_id,
    count(*) over() as total_count
  from public.products p
  where p.store_id = v_store_id
    and p.status = 'active'
    and p.is_visible_public = true
    and (p_category_id is null or p.category_id = p_category_id)
    and (
      v_search is null
      or p.name    ilike '%' || v_search || '%'
      or p.sku     ilike '%' || v_search || '%'
      or p.barcode ilike '%' || v_search || '%'
    )
  order by p.name
  limit v_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_public_store_products(text, text, uuid, int, int) from public;
grant execute on function public.get_public_store_products(text, text, uuid, int, int) to anon, authenticated, service_role;

commit;
