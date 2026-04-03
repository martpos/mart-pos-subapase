-- Canonical RPC: render the public business page by slug.
-- No auth required — accessible by anon.

drop function if exists public.get_public_store_by_slug(text);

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
    -- store base data
    'store_id',             s.id,
    'store_name',           s.name,
    'logo_url',             s.logo_url,
    'address',              case when spp.show_address then s.address else null end,
    'phone',                s.phone,
    'country',              s.country,
    'city',                 s.city,
    'currency_code',        s.currency_code,
    'store_type',           s.store_type,
    -- public profile
    'slug',                 spp.slug,
    'description',          spp.description,
    'public_phone',         spp.public_phone,
    'public_email',         spp.public_email,
    'whatsapp_url',         spp.whatsapp_url,
    'website_url',          spp.website_url,
    'business_type',        spp.business_type,
    'is_verified',          spp.is_verified,
    'verification_status',  spp.verification_status,
    -- hours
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
    ),
    -- public products (active + visible)
    'products', (
      select coalesce(json_agg(
        json_build_object(
          'id',          p.id,
          'name',        p.name,
          'price',       p.price,
          'image_url',   p.image_url,
          'category_id', p.category_id
        ) order by p.name
      ), '[]'::json)
      from public.products p
      where p.store_id = s.id
        and p.status = 'active'
        and p.is_visible_public = true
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
