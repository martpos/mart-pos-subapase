-- Add store public profile feature: business page, hours, verifications, reserved slugs.
-- Also adds is_visible_public to products.
-- Rollback guidance:
--   1) drop function public.get_public_store_by_slug(text);
--   2) drop function public.get_my_store_public_profile(uuid, uuid);
--   3) drop function public.upsert_store_public_profile(uuid, uuid, text, boolean, text, text, text, text, text, boolean, text, jsonb);
--   4) drop function public.check_store_public_slug_available(text, uuid);
--   5) drop table public.store_verifications;
--   6) drop table public.store_business_hours;
--   7) drop table public.store_public_profiles;
--   8) drop table public.reserved_store_slugs;
--   9) alter table public.products drop column is_visible_public;

begin;

-- ─── is_visible_public on products ───────────────────────────────────────────

alter table public.products
  add column if not exists is_visible_public boolean not null default false;

-- ─── reserved_store_slugs ────────────────────────────────────────────────────

create table public.reserved_store_slugs (
  slug        text        primary key,
  reason      text,
  created_at  timestamptz not null default now(),

  constraint reserved_store_slugs_slug_len_check
    check (char_length(slug) between 3 and 60),

  constraint reserved_store_slugs_slug_format_check
    check (slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$')
);

insert into public.reserved_store_slugs (slug, reason) values
  ('admin',    'system'),
  ('support',  'system'),
  ('martpos',  'brand'),
  ('app',      'system'),
  ('api',      'system'),
  ('www',      'system'),
  ('help',     'system'),
  ('blog',     'system'),
  ('login',    'system'),
  ('signup',   'system'),
  ('settings', 'system'),
  ('store',    'system'),
  ('tienda',   'system');

-- ─── store_public_profiles ───────────────────────────────────────────────────

create table public.store_public_profiles (
  store_id                 uuid        primary key
    references public.stores(id) on delete cascade,

  slug                     text        not null unique,
  is_public                boolean     not null default false,

  description              text,
  public_phone             text,
  public_email             text,
  whatsapp_url             text,
  website_url              text,
  show_address             boolean     not null default true,
  business_type            text,

  is_verified              boolean     not null default false,
  verification_status      text        not null default 'unverified',
  verification_method      text,
  verified_at              timestamptz,
  verification_expires_at  timestamptz,

  created_at               timestamptz not null default now(),
  updated_at               timestamptz not null default now(),

  constraint store_public_profiles_slug_len_check
    check (char_length(slug) between 3 and 60),

  constraint store_public_profiles_slug_format_check
    check (slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'),

  constraint store_public_profiles_verification_status_check
    check (verification_status in (
      'unverified', 'pending', 'under_review', 'registry_checked',
      'document_verified', 'verified', 'rejected', 'expired'
    ))
);

create index idx_store_public_profiles_is_public
  on public.store_public_profiles(is_public);

create index idx_store_public_profiles_verification_status
  on public.store_public_profiles(verification_status);

create trigger tg_touch_store_public_profiles
  before update on public.store_public_profiles
  for each row execute function app.touch_updated_at();

-- RLS
alter table public.store_public_profiles enable row level security;

create policy anon_read_public_profiles
  on public.store_public_profiles for select
  to anon, authenticated
  using (is_public = true);

create policy service_role_manage_store_public_profiles
  on public.store_public_profiles for all
  to service_role
  using (true) with check (true);

-- ─── store_business_hours ────────────────────────────────────────────────────

create table public.store_business_hours (
  id           uuid        primary key default extensions.uuid_generate_v4(),
  store_id     uuid        not null
    references public.stores(id) on delete cascade,

  day_of_week  int         not null,
  open_time    time,
  close_time   time,
  is_closed    boolean     not null default false,

  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),

  constraint store_business_hours_day_check
    check (day_of_week between 0 and 6),

  constraint store_business_hours_time_check
    check (
      (is_closed = true  and open_time is null  and close_time is null)
      or
      (is_closed = false and open_time is not null and close_time is not null and open_time < close_time)
    )
);

create unique index idx_store_business_hours_store_day
  on public.store_business_hours(store_id, day_of_week);

create index idx_store_business_hours_store_id
  on public.store_business_hours(store_id);

create trigger tg_touch_store_business_hours
  before update on public.store_business_hours
  for each row execute function app.touch_updated_at();

alter table public.store_business_hours enable row level security;

create policy anon_read_public_business_hours
  on public.store_business_hours for select
  to anon, authenticated
  using (
    exists (
      select 1 from public.store_public_profiles spp
      where spp.store_id = store_business_hours.store_id
        and spp.is_public = true
    )
  );

create policy service_role_manage_store_business_hours
  on public.store_business_hours for all
  to service_role
  using (true) with check (true);

-- ─── store_verifications ─────────────────────────────────────────────────────

create table public.store_verifications (
  id                       uuid        primary key default extensions.uuid_generate_v4(),
  store_id                 uuid        not null
    references public.stores(id) on delete cascade,

  profile_store_id         uuid
    references public.store_public_profiles(store_id) on delete set null,

  status                   text        not null default 'pending',
  verification_type        text        not null default 'business_identity',
  method                   text        not null default 'manual',

  provider                 text,
  provider_reference       text,
  provider_payload         jsonb       not null default '{}'::jsonb,

  legal_name               text,
  trade_name               text,
  tax_id                   text,
  country_code             text        not null default 'CO',
  jurisdiction             text,
  city                     text,

  account_control_status   text        not null default 'unknown',
  business_exists_status   text        not null default 'unknown',

  submitted_at             timestamptz not null default now(),
  reviewed_at              timestamptz,
  approved_at              timestamptz,
  rejected_at              timestamptz,
  expires_at               timestamptz,

  reviewed_by              uuid,
  rejection_reason         text,
  internal_notes           text,
  evidence                 jsonb       not null default '[]'::jsonb,

  created_at               timestamptz not null default now(),
  updated_at               timestamptz not null default now(),

  constraint store_verifications_status_check
    check (status in ('pending','under_review','approved','rejected','expired','canceled')),

  constraint store_verifications_type_check
    check (verification_type in (
      'business_identity','document_review','registry_lookup',
      'account_control','brand_risk_review'
    )),

  constraint store_verifications_method_check
    check (method in ('manual','semi_automatic','automatic')),

  constraint store_verifications_account_control_status_check
    check (account_control_status in ('unknown','unverified','partial','verified','rejected')),

  constraint store_verifications_business_exists_status_check
    check (business_exists_status in ('unknown','not_found','matched','verified','rejected'))
);

create index idx_store_verifications_store_id
  on public.store_verifications(store_id);

create index idx_store_verifications_status
  on public.store_verifications(status);

create index idx_store_verifications_tax_id
  on public.store_verifications(tax_id);

create index idx_store_verifications_submitted_at
  on public.store_verifications(submitted_at desc);

create trigger tg_touch_store_verifications
  before update on public.store_verifications
  for each row execute function app.touch_updated_at();

alter table public.store_verifications enable row level security;

create policy service_role_manage_store_verifications
  on public.store_verifications for all
  to service_role
  using (true) with check (true);

-- ─── check_store_public_slug_available ───────────────────────────────────────

create or replace function public.check_store_public_slug_available(
  p_slug      text,
  p_store_id  uuid default null
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_slug text := lower(btrim(p_slug));
begin
  if nullif(v_slug, '') is null then
    raise exception 'BAD_REQUEST';
  end if;

  if char_length(v_slug) < 3 or char_length(v_slug) > 60 then
    return json_build_object('available', false, 'reason', 'INVALID_LENGTH');
  end if;

  if v_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' then
    return json_build_object('available', false, 'reason', 'INVALID_FORMAT');
  end if;

  set local row_security = off;

  if exists (
    select 1 from public.reserved_store_slugs where slug = v_slug
  ) then
    return json_build_object('available', false, 'reason', 'RESERVED');
  end if;

  if exists (
    select 1 from public.store_public_profiles
    where slug = v_slug
      and (p_store_id is null or store_id <> p_store_id)
  ) then
    return json_build_object('available', false, 'reason', 'TAKEN');
  end if;

  return json_build_object('available', true, 'reason', null);
end;
$$;

revoke all on function public.check_store_public_slug_available(text, uuid) from public;
grant execute on function public.check_store_public_slug_available(text, uuid) to anon, authenticated, service_role;

-- ─── upsert_store_public_profile ─────────────────────────────────────────────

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

  if char_length(v_slug) < 3 or char_length(v_slug) > 60 then
    raise exception 'INVALID_SLUG_LENGTH';
  end if;

  if v_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' then
    raise exception 'INVALID_SLUG_FORMAT';
  end if;

  if exists (
    select 1 from public.reserved_store_slugs where slug = v_slug
  ) then
    raise exception 'SLUG_RESERVED';
  end if;

  if exists (
    select 1 from public.store_public_profiles
    where slug = v_slug and store_id <> p_store_id
  ) then
    raise exception 'SLUG_TAKEN';
  end if;

  insert into public.store_public_profiles (
    store_id, slug, is_public, description,
    public_phone, public_email, whatsapp_url, website_url,
    show_address, business_type
  ) values (
    p_store_id, v_slug, p_is_public,
    nullif(btrim(coalesce(p_description,   '')), ''),
    nullif(btrim(coalesce(p_public_phone,  '')), ''),
    nullif(btrim(coalesce(p_public_email,  '')), ''),
    nullif(btrim(coalesce(p_whatsapp_url,  '')), ''),
    nullif(btrim(coalesce(p_website_url,   '')), ''),
    p_show_address,
    nullif(btrim(coalesce(p_business_type, '')), '')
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

-- ─── get_my_store_public_profile ─────────────────────────────────────────────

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

-- ─── get_public_store_by_slug ─────────────────────────────────────────────────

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
    ),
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

commit;
