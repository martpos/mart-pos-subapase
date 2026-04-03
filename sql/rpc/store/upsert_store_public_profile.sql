-- Canonical RPC: create or update a store's public business page profile.
-- Owner/admin only. Optionally upserts business hours in the same call.

drop function if exists public.upsert_store_public_profile(uuid, uuid, text, boolean, text, text, text, text, text, boolean, text, jsonb);

create or replace function public.upsert_store_public_profile(
  p_store_id          uuid,
  p_actor_employee_id uuid,
  p_slug              text,
  p_is_public         boolean  default false,
  p_description       text     default null,
  p_public_phone      text     default null,
  p_public_email      text     default null,
  p_whatsapp_url      text     default null,
  p_website_url       text     default null,
  p_show_address      boolean  default true,
  p_business_type     text     default null,
  -- array of {day_of_week, open_time, close_time, is_closed}
  p_hours             jsonb    default null
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx      jsonb;
  v_slug     text := lower(btrim(p_slug));
  v_profile  public.store_public_profiles;
  v_hour     jsonb;
begin
  if p_store_id is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if nullif(v_slug, '') is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  -- validate slug format
  if char_length(v_slug) < 3 or char_length(v_slug) > 60 then
    raise exception 'INVALID_SLUG_LENGTH';
  end if;

  if v_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' then
    raise exception 'INVALID_SLUG_FORMAT';
  end if;

  -- check reserved
  if exists (
    select 1 from public.reserved_store_slugs where slug = v_slug
  ) then
    raise exception 'SLUG_RESERVED';
  end if;

  -- check taken by another store
  if exists (
    select 1 from public.store_public_profiles
    where slug = v_slug and store_id <> p_store_id
  ) then
    raise exception 'SLUG_TAKEN';
  end if;

  -- upsert profile
  insert into public.store_public_profiles (
    store_id, slug, is_public, description,
    public_phone, public_email, whatsapp_url, website_url,
    show_address, business_type
  ) values (
    p_store_id, v_slug, p_is_public, nullif(btrim(coalesce(p_description, '')), ''),
    nullif(btrim(coalesce(p_public_phone, '')), ''),
    nullif(btrim(coalesce(p_public_email, '')), ''),
    nullif(btrim(coalesce(p_whatsapp_url, '')), ''),
    nullif(btrim(coalesce(p_website_url, '')), ''),
    p_show_address, nullif(btrim(coalesce(p_business_type, '')), '')
  )
  on conflict (store_id) do update set
    slug          = excluded.slug,
    is_public     = excluded.is_public,
    description   = excluded.description,
    public_phone  = excluded.public_phone,
    public_email  = excluded.public_email,
    whatsapp_url  = excluded.whatsapp_url,
    website_url   = excluded.website_url,
    show_address  = excluded.show_address,
    business_type = excluded.business_type
  returning * into v_profile;

  -- upsert business hours if provided
  if p_hours is not null and jsonb_array_length(p_hours) > 0 then
    for v_hour in select * from jsonb_array_elements(p_hours)
    loop
      insert into public.store_business_hours (
        store_id, day_of_week, open_time, close_time, is_closed
      ) values (
        p_store_id,
        (v_hour ->> 'day_of_week')::int,
        case when (v_hour ->> 'is_closed')::boolean then null else (v_hour ->> 'open_time')::time end,
        case when (v_hour ->> 'is_closed')::boolean then null else (v_hour ->> 'close_time')::time end,
        coalesce((v_hour ->> 'is_closed')::boolean, false)
      )
      on conflict (store_id, day_of_week) do update set
        open_time  = excluded.open_time,
        close_time = excluded.close_time,
        is_closed  = excluded.is_closed;
    end loop;
  end if;

  return json_build_object(
    'store_id',  v_profile.store_id,
    'slug',      v_profile.slug,
    'is_public', v_profile.is_public
  );
end;
$$;

revoke all on function public.upsert_store_public_profile(uuid, uuid, text, boolean, text, text, text, text, text, boolean, text, jsonb) from public;
grant execute on function public.upsert_store_public_profile(uuid, uuid, text, boolean, text, text, text, text, text, boolean, text, jsonb) to authenticated, service_role;
