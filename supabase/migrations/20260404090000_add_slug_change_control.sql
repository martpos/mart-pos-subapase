-- Add slug change cooldown (60 days) and auto-slug generation from store name.
-- Adds slug_changed_at to store_public_profiles.
-- Updates upsert_store_public_profile and get_my_store_public_profile.
-- Rollback guidance:
--   1) Recreate previous versions of upsert_store_public_profile and get_my_store_public_profile.
--   2) alter table public.store_public_profiles drop column slug_changed_at;

begin;

alter table public.store_public_profiles
  add column if not exists slug_changed_at timestamptz;

-- updated upsert_store_public_profile
create or replace function public.upsert_store_public_profile(
  p_store_id          uuid,
  p_actor_employee_id uuid,
  p_slug              text     default null,
  p_is_public         boolean  default false,
  p_description       text     default null,
  p_public_phone      text     default null,
  p_public_email      text     default null,
  p_whatsapp_url      text     default null,
  p_website_url       text     default null,
  p_show_address      boolean  default true,
  p_business_type     text     default null,
  p_hours             jsonb    default null
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx                 jsonb;
  v_slug                text;
  v_existing            public.store_public_profiles;
  v_profile             public.store_public_profiles;
  v_hour                jsonb;
  v_slug_changing       boolean := false;
  v_store_name          text;
  v_base_slug           text;
  v_auto_slug           text;
  v_counter             int;
  v_new_slug_changed_at timestamptz;
begin
  if p_store_id is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  -- load existing profile if any
  select * into v_existing
  from public.store_public_profiles
  where store_id = p_store_id;

  -- resolve slug
  if p_slug is not null then
    v_slug := lower(btrim(p_slug));
  elsif v_existing.store_id is not null then
    v_slug := v_existing.slug;
  else
    -- auto-generate from store name
    select name into v_store_name from public.stores where id = p_store_id;

    v_base_slug := lower(
      regexp_replace(
        regexp_replace(
          extensions.unaccent(coalesce(v_store_name, 'tienda')),
          '[^a-zA-Z0-9]+', '-', 'g'
        ),
        '^-+|-+$', '', 'g'
      )
    );
    v_base_slug := left(v_base_slug, 50);

    if nullif(v_base_slug, '') is null then
      v_base_slug := 'tienda';
    end if;

    v_auto_slug := v_base_slug;
    v_counter   := 1;
    while (
      exists (select 1 from public.store_public_profiles where slug = v_auto_slug)
      or exists (select 1 from public.reserved_store_slugs where slug = v_auto_slug)
    ) loop
      v_counter   := v_counter + 1;
      v_auto_slug := v_base_slug || '-' || v_counter;
    end loop;

    v_slug := v_auto_slug;
  end if;

  -- validate slug format
  if char_length(v_slug) < 3 or char_length(v_slug) > 60 then
    raise exception 'INVALID_SLUG_LENGTH';
  end if;

  if v_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' then
    raise exception 'INVALID_SLUG_FORMAT';
  end if;

  -- detect slug change
  if v_existing.store_id is not null and v_existing.slug <> v_slug then
    v_slug_changing := true;
  end if;

  -- enforce 60-day cooldown
  if v_slug_changing then
    if v_existing.slug_changed_at is not null
       and now() < v_existing.slug_changed_at + interval '60 days' then
      raise exception using
        message = 'SLUG_CHANGE_TOO_SOON',
        detail  = (v_existing.slug_changed_at + interval '60 days')::text;
    end if;
  end if;

  -- check reserved
  if exists (select 1 from public.reserved_store_slugs where slug = v_slug) then
    raise exception 'SLUG_RESERVED';
  end if;

  -- check taken
  if exists (
    select 1 from public.store_public_profiles
    where slug = v_slug and store_id <> p_store_id
  ) then
    raise exception 'SLUG_TAKEN';
  end if;

  v_new_slug_changed_at := case
    when v_slug_changing then now()
    else v_existing.slug_changed_at
  end;

  insert into public.store_public_profiles (
    store_id, slug, slug_changed_at, is_public, description,
    public_phone, public_email, whatsapp_url, website_url,
    show_address, business_type
  ) values (
    p_store_id, v_slug, v_new_slug_changed_at, p_is_public,
    nullif(btrim(coalesce(p_description,   '')), ''),
    nullif(btrim(coalesce(p_public_phone,  '')), ''),
    nullif(btrim(coalesce(p_public_email,  '')), ''),
    nullif(btrim(coalesce(p_whatsapp_url,  '')), ''),
    nullif(btrim(coalesce(p_website_url,   '')), ''),
    p_show_address,
    nullif(btrim(coalesce(p_business_type, '')), '')
  )
  on conflict (store_id) do update set
    slug            = excluded.slug,
    slug_changed_at = excluded.slug_changed_at,
    is_public       = excluded.is_public,
    description     = excluded.description,
    public_phone    = excluded.public_phone,
    public_email    = excluded.public_email,
    whatsapp_url    = excluded.whatsapp_url,
    website_url     = excluded.website_url,
    show_address    = excluded.show_address,
    business_type   = excluded.business_type
  returning * into v_profile;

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
    'store_id',            v_profile.store_id,
    'slug',                v_profile.slug,
    'is_public',           v_profile.is_public,
    'slug_changed_at',     v_profile.slug_changed_at,
    'can_change_slug',     v_profile.slug_changed_at is null
                             or now() >= v_profile.slug_changed_at + interval '60 days',
    'slug_next_change_at', case
                             when v_profile.slug_changed_at is null
                               or now() >= v_profile.slug_changed_at + interval '60 days'
                             then null
                             else v_profile.slug_changed_at + interval '60 days'
                           end
  );
end;
$$;

revoke all on function public.upsert_store_public_profile(uuid, uuid, text, boolean, text, text, text, text, text, boolean, text, jsonb) from public;
grant execute on function public.upsert_store_public_profile(uuid, uuid, text, boolean, text, text, text, text, text, boolean, text, jsonb) to authenticated, service_role;

-- updated get_my_store_public_profile
create or replace function public.get_my_store_public_profile(
  p_store_id          uuid,
  p_actor_employee_id uuid
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx    jsonb;
  v_result json;
begin
  if p_store_id is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select json_build_object(
    'store_id',                 spp.store_id,
    'slug',                     spp.slug,
    'is_public',                spp.is_public,
    'description',              spp.description,
    'public_phone',             spp.public_phone,
    'public_email',             spp.public_email,
    'whatsapp_url',             spp.whatsapp_url,
    'website_url',              spp.website_url,
    'show_address',             spp.show_address,
    'business_type',            spp.business_type,
    'is_verified',              spp.is_verified,
    'verification_status',      spp.verification_status,
    'verification_method',      spp.verification_method,
    'verified_at',              spp.verified_at,
    'verification_expires_at',  spp.verification_expires_at,
    'can_change_slug',          spp.slug_changed_at is null
                                  or now() >= spp.slug_changed_at + interval '60 days',
    'slug_next_change_at',      case
                                  when spp.slug_changed_at is null
                                    or now() >= spp.slug_changed_at + interval '60 days'
                                  then null
                                  else spp.slug_changed_at + interval '60 days'
                                end,
    'created_at',               spp.created_at,
    'updated_at',               spp.updated_at,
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
      where sbh.store_id = p_store_id
    )
  )
  into v_result
  from public.store_public_profiles spp
  where spp.store_id = p_store_id;

  return v_result;
end;
$$;

revoke all on function public.get_my_store_public_profile(uuid, uuid) from public;
grant execute on function public.get_my_store_public_profile(uuid, uuid) to authenticated, service_role;

commit;
