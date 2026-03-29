-- Migration: add_store_scoped_fiscal_credentials_phase1
-- Goal: phase 1 of store-scoped fiscal multi-tenancy for Factus-backed e-invoicing.

alter table public.store_fiscal_profiles
  drop constraint if exists store_fiscal_profiles_store_id_key;

alter table public.store_fiscal_profiles
  drop constraint if exists store_fiscal_profiles_store_provider_environment_key;

alter table public.store_fiscal_profiles
  add constraint store_fiscal_profiles_store_provider_environment_key
  unique (store_id, provider, environment);

create index if not exists idx_store_fiscal_profiles_store_provider_environment
  on public.store_fiscal_profiles(store_id, provider, environment);

alter table public.store_numbering_ranges
  drop constraint if exists store_numbering_ranges_store_env_range_key;

alter table public.store_numbering_ranges
  drop constraint if exists store_numbering_ranges_store_provider_env_range_key;

alter table public.store_numbering_ranges
  add constraint store_numbering_ranges_store_provider_env_range_key
  unique (store_id, provider, environment, factus_numbering_range_id);

drop index if exists idx_store_numbering_ranges_store_doc;
create index if not exists idx_store_numbering_ranges_store_doc
  on public.store_numbering_ranges(store_id, provider, environment, document_type_code, is_active);

alter table public.factus_api_tokens
  add column if not exists provider public.fiscal_provider;

update public.factus_api_tokens
set provider = 'factus'
where provider is null;

alter table public.factus_api_tokens
  alter column provider set default 'factus';

alter table public.factus_api_tokens
  alter column provider set not null;

alter table public.factus_api_tokens
  drop constraint if exists factus_api_tokens_store_environment_key;

alter table public.factus_api_tokens
  drop constraint if exists factus_api_tokens_store_provider_environment_key;

alter table public.factus_api_tokens
  add constraint factus_api_tokens_store_provider_environment_key
  unique (store_id, provider, environment);

create index if not exists idx_factus_api_tokens_store_provider_environment
  on public.factus_api_tokens(store_id, provider, environment);

create table if not exists public.store_fiscal_credentials (
  id uuid primary key default extensions.uuid_generate_v4(),
  store_id uuid not null,
  provider public.fiscal_provider not null default 'factus',
  environment public.fiscal_env not null,
  credential_data jsonb not null default '{}'::jsonb,
  settings jsonb not null default '{}'::jsonb,
  is_active boolean not null default true,
  last_validated_at timestamptz,
  last_error_code text,
  last_error_message text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint store_fiscal_credentials_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade,
  constraint store_fiscal_credentials_store_provider_environment_key
    unique (store_id, provider, environment),
  constraint store_fiscal_credentials_credential_data_object_check
    check (jsonb_typeof(credential_data) = 'object'),
  constraint store_fiscal_credentials_settings_object_check
    check (jsonb_typeof(settings) = 'object')
);

create index if not exists idx_store_fiscal_credentials_store_provider_environment
  on public.store_fiscal_credentials(store_id, provider, environment);

alter table public.store_fiscal_credentials enable row level security;

drop policy if exists service_role_manage_store_fiscal_credentials on public.store_fiscal_credentials;
create policy service_role_manage_store_fiscal_credentials
on public.store_fiscal_credentials
for all
to service_role
using (true)
with check (true);

drop trigger if exists trg_store_fiscal_credentials_updated_at on public.store_fiscal_credentials;
create trigger trg_store_fiscal_credentials_updated_at
before update on public.store_fiscal_credentials
for each row execute function public.set_updated_at();

drop function if exists public.create_store_fiscal_profile(
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  integer,
  integer,
  integer,
  integer,
  text,
  text,
  text,
  text,
  jsonb,
  boolean,
  boolean,
  boolean,
  jsonb
);

create or replace function public.create_store_fiscal_profile(
  p_store_id uuid,
  p_environment public.fiscal_env default 'sandbox',
  p_legal_name text,
  p_nit text,
  p_address text,
  p_municipality_id integer,
  p_tribute_id integer,
  p_organization_type_id integer,
  p_identification_document_id integer,
  p_commercial_name text default null,
  p_dv text default null,
  p_email text default null,
  p_phone text default null,
  p_responsibilities jsonb default '[]'::jsonb,
  p_enabled boolean default true,
  p_sandbox_enabled boolean default true,
  p_production_enabled boolean default false,
  p_settings jsonb default '{}'::jsonb,
  p_provider public.fiscal_provider default 'factus'
) returns public.store_fiscal_profiles
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_new public.store_fiscal_profiles;
begin
  if p_store_id is null
     or p_provider is null
     or p_environment is null
     or p_legal_name is null
     or btrim(p_legal_name) = ''
     or p_nit is null
     or btrim(p_nit) = ''
     or p_address is null
     or btrim(p_address) = ''
     or p_municipality_id is null
     or p_tribute_id is null
     or p_organization_type_id is null
     or p_identification_document_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_responsibilities is not null and jsonb_typeof(p_responsibilities) <> 'array' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_settings is not null and jsonb_typeof(p_settings) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  if exists (
    select 1
    from public.store_fiscal_profiles sfp
    where sfp.store_id = p_store_id
      and sfp.provider = p_provider
      and sfp.environment = p_environment
  ) then
    raise exception 'FISCAL_PROFILE_ALREADY_EXISTS';
  end if;

  insert into public.store_fiscal_profiles (
    store_id,
    provider,
    country_code,
    environment,
    legal_name,
    commercial_name,
    nit,
    dv,
    email,
    phone,
    address,
    municipality_id,
    tribute_id,
    organization_type_id,
    identification_document_id,
    responsibilities,
    enabled,
    sandbox_enabled,
    production_enabled,
    settings
  )
  values (
    p_store_id,
    p_provider,
    'CO',
    p_environment,
    btrim(p_legal_name),
    nullif(btrim(p_commercial_name), ''),
    btrim(p_nit),
    nullif(btrim(p_dv), ''),
    nullif(btrim(p_email), ''),
    nullif(btrim(p_phone), ''),
    btrim(p_address),
    p_municipality_id,
    p_tribute_id,
    p_organization_type_id,
    p_identification_document_id,
    coalesce(p_responsibilities, '[]'::jsonb),
    coalesce(p_enabled, true),
    coalesce(p_sandbox_enabled, true),
    coalesce(p_production_enabled, false),
    coalesce(p_settings, '{}'::jsonb)
  )
  returning *
    into v_new;

  return v_new;
end;
$$;

revoke all on function public.create_store_fiscal_profile(
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  integer,
  integer,
  integer,
  integer,
  text,
  text,
  text,
  text,
  jsonb,
  boolean,
  boolean,
  boolean,
  jsonb,
  public.fiscal_provider
) from public;

grant execute on function public.create_store_fiscal_profile(
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  integer,
  integer,
  integer,
  integer,
  text,
  text,
  text,
  text,
  jsonb,
  boolean,
  boolean,
  boolean,
  jsonb,
  public.fiscal_provider
) to authenticated, service_role;

drop function if exists public.get_store_fiscal_profile(uuid);

create or replace function public.get_store_fiscal_profile(
  p_store_id uuid,
  p_environment public.fiscal_env default 'sandbox',
  p_provider public.fiscal_provider default 'factus'
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_profile public.store_fiscal_profiles;
begin
  if p_store_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select *
    into v_profile
  from public.store_fiscal_profiles sfp
  where sfp.store_id = p_store_id
    and sfp.environment = p_environment
    and sfp.provider = p_provider
  limit 1;

  if not found then
    return json_build_object(
      'store_id', p_store_id,
      'provider', p_provider,
      'environment', p_environment,
      'exists', false,
      'current_user_role', v_ctx ->> 'auth_actor_role',
      'current_employee_id', (v_ctx ->> 'auth_employee_id')::uuid
    );
  end if;

  return json_build_object(
    'id', v_profile.id,
    'store_id', v_profile.store_id,
    'provider', v_profile.provider,
    'country_code', v_profile.country_code,
    'environment', v_profile.environment,
    'legal_name', v_profile.legal_name,
    'commercial_name', v_profile.commercial_name,
    'nit', v_profile.nit,
    'dv', v_profile.dv,
    'email', v_profile.email,
    'phone', v_profile.phone,
    'address', v_profile.address,
    'municipality_id', v_profile.municipality_id,
    'tribute_id', v_profile.tribute_id,
    'organization_type_id', v_profile.organization_type_id,
    'identification_document_id', v_profile.identification_document_id,
    'responsibilities', v_profile.responsibilities,
    'enabled', v_profile.enabled,
    'sandbox_enabled', v_profile.sandbox_enabled,
    'production_enabled', v_profile.production_enabled,
    'settings', v_profile.settings,
    'created_at', v_profile.created_at,
    'updated_at', v_profile.updated_at,
    'exists', true,
    'current_user_role', v_ctx ->> 'auth_actor_role',
    'current_employee_id', (v_ctx ->> 'auth_employee_id')::uuid
  );
end;
$$;

revoke all on function public.get_store_fiscal_profile(uuid, public.fiscal_env, public.fiscal_provider) from public;
grant execute on function public.get_store_fiscal_profile(uuid, public.fiscal_env, public.fiscal_provider) to authenticated, service_role;

drop function if exists public.set_store_fiscal_profile_data(
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  integer,
  integer,
  integer,
  integer,
  text,
  text,
  text,
  text,
  jsonb,
  boolean,
  boolean,
  boolean,
  jsonb
);

create or replace function public.set_store_fiscal_profile_data(
  p_store_id uuid,
  p_environment public.fiscal_env default 'sandbox',
  p_legal_name text default null,
  p_nit text default null,
  p_address text default null,
  p_municipality_id integer default null,
  p_tribute_id integer default null,
  p_organization_type_id integer default null,
  p_identification_document_id integer default null,
  p_commercial_name text default null,
  p_dv text default null,
  p_email text default null,
  p_phone text default null,
  p_responsibilities jsonb default null,
  p_enabled boolean default null,
  p_sandbox_enabled boolean default null,
  p_production_enabled boolean default null,
  p_settings jsonb default null,
  p_provider public.fiscal_provider default 'factus'
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_profile public.store_fiscal_profiles;
begin
  if p_store_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_responsibilities is not null and jsonb_typeof(p_responsibilities) <> 'array' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_settings is not null and jsonb_typeof(p_settings) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_legal_name is not null and btrim(p_legal_name) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_nit is not null and btrim(p_nit) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_address is not null and btrim(p_address) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  update public.store_fiscal_profiles sfp
  set
    legal_name = coalesce(nullif(btrim(p_legal_name), ''), sfp.legal_name),
    commercial_name = case when p_commercial_name is null then sfp.commercial_name else nullif(btrim(p_commercial_name), '') end,
    nit = coalesce(nullif(btrim(p_nit), ''), sfp.nit),
    dv = case when p_dv is null then sfp.dv else nullif(btrim(p_dv), '') end,
    email = case when p_email is null then sfp.email else nullif(btrim(p_email), '') end,
    phone = case when p_phone is null then sfp.phone else nullif(btrim(p_phone), '') end,
    address = coalesce(nullif(btrim(p_address), ''), sfp.address),
    municipality_id = coalesce(p_municipality_id, sfp.municipality_id),
    tribute_id = coalesce(p_tribute_id, sfp.tribute_id),
    organization_type_id = coalesce(p_organization_type_id, sfp.organization_type_id),
    identification_document_id = coalesce(p_identification_document_id, sfp.identification_document_id),
    responsibilities = coalesce(p_responsibilities, sfp.responsibilities),
    enabled = coalesce(p_enabled, sfp.enabled),
    sandbox_enabled = coalesce(p_sandbox_enabled, sfp.sandbox_enabled),
    production_enabled = coalesce(p_production_enabled, sfp.production_enabled),
    settings = coalesce(p_settings, sfp.settings)
  where sfp.store_id = p_store_id
    and sfp.environment = p_environment
    and sfp.provider = p_provider
  returning *
    into v_profile;

  if not found then
    raise exception 'FISCAL_PROFILE_NOT_FOUND';
  end if;

  return json_build_object(
    'id', v_profile.id,
    'store_id', v_profile.store_id,
    'provider', v_profile.provider,
    'country_code', v_profile.country_code,
    'environment', v_profile.environment,
    'legal_name', v_profile.legal_name,
    'commercial_name', v_profile.commercial_name,
    'nit', v_profile.nit,
    'dv', v_profile.dv,
    'email', v_profile.email,
    'phone', v_profile.phone,
    'address', v_profile.address,
    'municipality_id', v_profile.municipality_id,
    'tribute_id', v_profile.tribute_id,
    'organization_type_id', v_profile.organization_type_id,
    'identification_document_id', v_profile.identification_document_id,
    'responsibilities', v_profile.responsibilities,
    'enabled', v_profile.enabled,
    'sandbox_enabled', v_profile.sandbox_enabled,
    'production_enabled', v_profile.production_enabled,
    'settings', v_profile.settings,
    'updated_at', v_profile.updated_at,
    'current_user_role', v_ctx ->> 'auth_actor_role',
    'current_employee_id', (v_ctx ->> 'auth_employee_id')::uuid
  );
end;
$$;

revoke all on function public.set_store_fiscal_profile_data(
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  integer,
  integer,
  integer,
  integer,
  text,
  text,
  text,
  text,
  jsonb,
  boolean,
  boolean,
  boolean,
  jsonb,
  public.fiscal_provider
) from public;

grant execute on function public.set_store_fiscal_profile_data(
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  integer,
  integer,
  integer,
  integer,
  text,
  text,
  text,
  text,
  jsonb,
  boolean,
  boolean,
  boolean,
  jsonb,
  public.fiscal_provider
) to authenticated, service_role;

drop function if exists public.get_fiscal_setup_status(uuid, public.fiscal_env);

create or replace function public.get_fiscal_setup_status(
  p_store_id uuid,
  p_environment public.fiscal_env default 'sandbox',
  p_provider public.fiscal_provider default 'factus'
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_has_profile boolean := false;
  v_has_credentials boolean := false;
  v_has_invoice_range boolean := false;
  v_has_credit_note_range boolean := false;
begin
  if p_store_id is null or p_environment is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select exists(
    select 1
    from public.store_fiscal_profiles sfp
    where sfp.store_id = p_store_id
      and sfp.environment = p_environment
      and sfp.provider = p_provider
      and sfp.enabled = true
  ) into v_has_profile;

  select exists(
    select 1
    from public.store_fiscal_credentials sfc
    where sfc.store_id = p_store_id
      and sfc.environment = p_environment
      and sfc.provider = p_provider
      and sfc.is_active = true
  ) into v_has_credentials;

  select exists(
    select 1
    from public.store_numbering_ranges snr
    where snr.store_id = p_store_id
      and snr.environment = p_environment
      and snr.provider = p_provider
      and snr.document_type_code = '21'
      and snr.is_active = true
  ) into v_has_invoice_range;

  select exists(
    select 1
    from public.store_numbering_ranges snr
    where snr.store_id = p_store_id
      and snr.environment = p_environment
      and snr.provider = p_provider
      and snr.document_type_code = '22'
      and snr.is_active = true
  ) into v_has_credit_note_range;

  return json_build_object(
    'store_id', p_store_id,
    'provider', p_provider,
    'environment', p_environment,
    'has_profile', v_has_profile,
    'has_credentials', v_has_credentials,
    'has_invoice_range', v_has_invoice_range,
    'has_credit_note_range', v_has_credit_note_range,
    'is_ready', (v_has_profile and v_has_credentials and v_has_invoice_range and v_has_credit_note_range),
    'current_user_role', v_ctx ->> 'auth_actor_role',
    'current_employee_id', (v_ctx ->> 'auth_employee_id')::uuid
  );
end;
$$;

revoke all on function public.get_fiscal_setup_status(uuid, public.fiscal_env, public.fiscal_provider) from public;
grant execute on function public.get_fiscal_setup_status(uuid, public.fiscal_env, public.fiscal_provider) to authenticated, service_role;

drop function if exists public.fiscal_get_active_numbering_range(uuid, public.fiscal_env, text);

create or replace function public.fiscal_get_active_numbering_range(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_document_type_code text,
  p_provider public.fiscal_provider default 'factus'
) returns public.store_numbering_ranges
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_row public.store_numbering_ranges;
begin
  if p_store_id is null or p_environment is null or p_document_type_code is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_row
  from public.store_numbering_ranges
  where store_id = p_store_id
    and provider = p_provider
    and environment = p_environment
    and document_type_code = p_document_type_code
    and is_active = true
  order by valid_until nulls last, created_at desc
  limit 1;

  if not found then
    raise exception 'FISCAL_NUMBERING_RANGE_NOT_FOUND';
  end if;

  return v_row;
end;
$$;

revoke all on function public.fiscal_get_active_numbering_range(uuid, public.fiscal_env, text, public.fiscal_provider) from public;
grant execute on function public.fiscal_get_active_numbering_range(uuid, public.fiscal_env, text, public.fiscal_provider) to service_role;

drop function if exists public.upsert_store_numbering_ranges(uuid, public.fiscal_env, jsonb);

create or replace function public.upsert_store_numbering_ranges(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_ranges jsonb,
  p_provider public.fiscal_provider default 'factus'
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_row jsonb;
  v_factus_id bigint;
  v_doc_type text;
  v_inserted integer := 0;
  v_updated integer := 0;
  v_exists boolean;
begin
  if p_store_id is null or p_environment is null or p_ranges is null or jsonb_typeof(p_ranges) <> 'array' or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  for v_row in
    select value
    from jsonb_array_elements(p_ranges)
  loop
    v_factus_id := coalesce(
      nullif(btrim(v_row ->> 'id'), '')::bigint,
      nullif(btrim(v_row ->> 'numbering_range_id'), '')::bigint,
      nullif(btrim(v_row ->> 'factus_numbering_range_id'), '')::bigint
    );

    v_doc_type := coalesce(
      nullif(btrim(v_row ->> 'document_type_code'), ''),
      nullif(btrim(v_row ->> 'document'), ''),
      nullif(btrim(v_row ->> 'document_type'), '')
    );

    if v_factus_id is null or v_doc_type is null then
      raise exception 'BAD_REQUEST';
    end if;

    select exists(
      select 1
      from public.store_numbering_ranges snr
      where snr.store_id = p_store_id
        and snr.provider = p_provider
        and snr.environment = p_environment
        and snr.factus_numbering_range_id = v_factus_id
    )
    into v_exists;

    insert into public.store_numbering_ranges (
      store_id,
      provider,
      environment,
      factus_numbering_range_id,
      document_type_code,
      prefix,
      from_number,
      to_number,
      current_number,
      resolution_number,
      technical_key,
      valid_from,
      valid_until,
      is_active,
      raw_data
    )
    values (
      p_store_id,
      p_provider,
      p_environment,
      v_factus_id,
      v_doc_type,
      nullif(btrim(v_row ->> 'prefix'), ''),
      nullif(btrim(v_row ->> 'from_number'), '')::bigint,
      nullif(btrim(v_row ->> 'to_number'), '')::bigint,
      nullif(btrim(v_row ->> 'current_number'), '')::bigint,
      nullif(btrim(v_row ->> 'resolution_number'), ''),
      nullif(btrim(v_row ->> 'technical_key'), ''),
      nullif(btrim(v_row ->> 'valid_from'), '')::date,
      nullif(btrim(v_row ->> 'valid_until'), '')::date,
      coalesce((v_row ->> 'is_active')::boolean, true),
      v_row
    )
    on conflict (store_id, provider, environment, factus_numbering_range_id) do update
    set
      document_type_code = excluded.document_type_code,
      prefix = excluded.prefix,
      from_number = excluded.from_number,
      to_number = excluded.to_number,
      current_number = excluded.current_number,
      resolution_number = excluded.resolution_number,
      technical_key = excluded.technical_key,
      valid_from = excluded.valid_from,
      valid_until = excluded.valid_until,
      is_active = excluded.is_active,
      raw_data = excluded.raw_data,
      updated_at = now();

    if v_exists then
      v_updated := v_updated + 1;
    else
      v_inserted := v_inserted + 1;
    end if;
  end loop;

  return json_build_object(
    'inserted', v_inserted,
    'updated', v_updated
  );
end;
$$;

revoke all on function public.upsert_store_numbering_ranges(uuid, public.fiscal_env, jsonb, public.fiscal_provider) from public;
grant execute on function public.upsert_store_numbering_ranges(uuid, public.fiscal_env, jsonb, public.fiscal_provider) to authenticated, service_role;

drop function if exists public.get_store_numbering_ranges(uuid, public.fiscal_env, text, boolean, integer, integer);

create or replace function public.get_store_numbering_ranges(
  p_store_id uuid,
  p_environment public.fiscal_env default null,
  p_document_type_code text default null,
  p_is_active boolean default null,
  p_limit integer default 100,
  p_offset integer default 0,
  p_provider public.fiscal_provider default 'factus'
) returns table(
  id uuid,
  store_id uuid,
  environment public.fiscal_env,
  factus_numbering_range_id bigint,
  document_type_code text,
  prefix text,
  from_number bigint,
  to_number bigint,
  current_number bigint,
  resolution_number text,
  technical_key text,
  valid_from date,
  valid_until date,
  is_active boolean,
  updated_at timestamptz,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
begin
  if p_store_id is null or coalesce(p_limit, 0) <= 0 or coalesce(p_offset, -1) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  return query
  select
    snr.id,
    snr.store_id,
    snr.environment,
    snr.factus_numbering_range_id,
    snr.document_type_code,
    snr.prefix,
    snr.from_number,
    snr.to_number,
    snr.current_number,
    snr.resolution_number,
    snr.technical_key,
    snr.valid_from,
    snr.valid_until,
    snr.is_active,
    snr.updated_at,
    count(*) over() as total_count
  from public.store_numbering_ranges snr
  where snr.store_id = p_store_id
    and snr.provider = p_provider
    and (p_environment is null or snr.environment = p_environment)
    and (p_document_type_code is null or snr.document_type_code = p_document_type_code)
    and (p_is_active is null or snr.is_active = p_is_active)
  order by snr.updated_at desc, snr.created_at desc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_store_numbering_ranges(uuid, public.fiscal_env, text, boolean, integer, integer, public.fiscal_provider) from public;
grant execute on function public.get_store_numbering_ranges(uuid, public.fiscal_env, text, boolean, integer, integer, public.fiscal_provider) to authenticated, service_role;

drop function if exists public.set_store_numbering_range_active(uuid, public.fiscal_env, bigint, text);

create or replace function public.set_store_numbering_range_active(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_factus_numbering_range_id bigint,
  p_document_type_code text,
  p_provider public.fiscal_provider default 'factus'
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_target public.store_numbering_ranges;
begin
  if p_store_id is null
     or p_environment is null
     or p_factus_numbering_range_id is null
     or p_document_type_code is null
     or p_provider is null
     or btrim(p_document_type_code) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select *
    into v_target
  from public.store_numbering_ranges snr
  where snr.store_id = p_store_id
    and snr.provider = p_provider
    and snr.environment = p_environment
    and snr.factus_numbering_range_id = p_factus_numbering_range_id
    and snr.document_type_code = btrim(p_document_type_code)
  limit 1;

  if not found then
    raise exception 'FISCAL_NUMBERING_RANGE_NOT_FOUND';
  end if;

  update public.store_numbering_ranges
  set
    is_active = false,
    updated_at = now()
  where store_id = p_store_id
    and provider = p_provider
    and environment = p_environment
    and document_type_code = btrim(p_document_type_code);

  update public.store_numbering_ranges
  set
    is_active = true,
    updated_at = now()
  where store_id = p_store_id
    and provider = p_provider
    and environment = p_environment
    and factus_numbering_range_id = p_factus_numbering_range_id
    and document_type_code = btrim(p_document_type_code)
  returning * into v_target;

  return json_build_object(
    'id', v_target.id,
    'store_id', v_target.store_id,
    'environment', v_target.environment,
    'factus_numbering_range_id', v_target.factus_numbering_range_id,
    'document_type_code', v_target.document_type_code,
    'is_active', v_target.is_active,
    'updated_at', v_target.updated_at
  );
end;
$$;

revoke all on function public.set_store_numbering_range_active(uuid, public.fiscal_env, bigint, text, public.fiscal_provider) from public;
grant execute on function public.set_store_numbering_range_active(uuid, public.fiscal_env, bigint, text, public.fiscal_provider) to authenticated, service_role;

drop function if exists public.get_factus_api_token(uuid, public.fiscal_env);

create or replace function public.get_factus_api_token(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_provider public.fiscal_provider default 'factus'
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_row public.factus_api_tokens;
begin
  if p_store_id is null or p_environment is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_row
  from public.factus_api_tokens t
  where t.store_id = p_store_id
    and t.provider = p_provider
    and t.environment = p_environment
  limit 1;

  if not found then
    return json_build_object(
      'store_id', p_store_id,
      'provider', p_provider,
      'environment', p_environment,
      'exists', false
    );
  end if;

  return json_build_object(
    'id', v_row.id,
    'store_id', v_row.store_id,
    'provider', v_row.provider,
    'environment', v_row.environment,
    'access_token', v_row.access_token,
    'refresh_token', v_row.refresh_token,
    'expires_at', v_row.expires_at,
    'updated_at', v_row.updated_at,
    'exists', true
  );
end;
$$;

revoke all on function public.get_factus_api_token(uuid, public.fiscal_env, public.fiscal_provider) from public;
grant execute on function public.get_factus_api_token(uuid, public.fiscal_env, public.fiscal_provider) to service_role;

drop function if exists public.upsert_factus_api_token(uuid, public.fiscal_env, text, text, timestamptz);

create or replace function public.upsert_factus_api_token(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_access_token text,
  p_refresh_token text default null,
  p_expires_at timestamptz default null,
  p_provider public.fiscal_provider default 'factus'
) returns public.factus_api_tokens
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_row public.factus_api_tokens;
begin
  if p_store_id is null
     or p_environment is null
     or p_provider is null
     or p_access_token is null
     or btrim(p_access_token) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  insert into public.factus_api_tokens (
    store_id,
    provider,
    environment,
    access_token,
    refresh_token,
    expires_at
  )
  values (
    p_store_id,
    p_provider,
    p_environment,
    p_access_token,
    p_refresh_token,
    p_expires_at
  )
  on conflict (store_id, provider, environment) do update
  set
    access_token = excluded.access_token,
    refresh_token = excluded.refresh_token,
    expires_at = excluded.expires_at,
    updated_at = now()
  returning *
    into v_row;

  return v_row;
end;
$$;

revoke all on function public.upsert_factus_api_token(uuid, public.fiscal_env, text, text, timestamptz, public.fiscal_provider) from public;
grant execute on function public.upsert_factus_api_token(uuid, public.fiscal_env, text, text, timestamptz, public.fiscal_provider) to service_role;

drop function if exists public.clear_factus_api_token(uuid, public.fiscal_env);

create or replace function public.clear_factus_api_token(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_provider public.fiscal_provider default 'factus'
) returns void
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
begin
  if p_store_id is null or p_environment is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  update public.factus_api_tokens
  set
    access_token = null,
    refresh_token = null,
    expires_at = null,
    updated_at = now()
  where store_id = p_store_id
    and provider = p_provider
    and environment = p_environment;
end;
$$;

revoke all on function public.clear_factus_api_token(uuid, public.fiscal_env, public.fiscal_provider) from public;
grant execute on function public.clear_factus_api_token(uuid, public.fiscal_env, public.fiscal_provider) to service_role;

create or replace function public.set_store_fiscal_credentials(
  p_store_id uuid,
  p_environment public.fiscal_env default 'sandbox',
  p_credential_data jsonb default null,
  p_settings jsonb default null,
  p_is_active boolean default true,
  p_provider public.fiscal_provider default 'factus'
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_row public.store_fiscal_credentials;
begin
  if p_store_id is null
     or p_environment is null
     or p_provider is null
     or p_credential_data is null
     or jsonb_typeof(p_credential_data) <> 'object'
     or p_credential_data = '{}'::jsonb then
    raise exception 'BAD_REQUEST';
  end if;

  if p_settings is not null and jsonb_typeof(p_settings) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  insert into public.store_fiscal_credentials (
    store_id,
    provider,
    environment,
    credential_data,
    settings,
    is_active,
    last_error_code,
    last_error_message
  )
  values (
    p_store_id,
    p_provider,
    p_environment,
    p_credential_data,
    coalesce(p_settings, '{}'::jsonb),
    coalesce(p_is_active, true),
    null,
    null
  )
  on conflict (store_id, provider, environment) do update
  set
    credential_data = excluded.credential_data,
    settings = excluded.settings,
    is_active = excluded.is_active,
    last_error_code = null,
    last_error_message = null,
    updated_at = now()
  returning *
    into v_row;

  return json_build_object(
    'id', v_row.id,
    'store_id', v_row.store_id,
    'provider', v_row.provider,
    'environment', v_row.environment,
    'is_active', v_row.is_active,
    'settings', v_row.settings,
    'credential_keys', coalesce(
      (
        select jsonb_agg(key order by key)
        from jsonb_object_keys(v_row.credential_data) as key
      ),
      '[]'::jsonb
    ),
    'has_credentials', (v_row.credential_data <> '{}'::jsonb),
    'last_validated_at', v_row.last_validated_at,
    'last_error_code', v_row.last_error_code,
    'last_error_message', v_row.last_error_message,
    'updated_at', v_row.updated_at,
    'current_user_role', v_ctx ->> 'auth_actor_role',
    'current_employee_id', (v_ctx ->> 'auth_employee_id')::uuid
  );
end;
$$;

revoke all on function public.set_store_fiscal_credentials(
  uuid,
  public.fiscal_env,
  jsonb,
  jsonb,
  boolean,
  public.fiscal_provider
) from public;

grant execute on function public.set_store_fiscal_credentials(
  uuid,
  public.fiscal_env,
  jsonb,
  jsonb,
  boolean,
  public.fiscal_provider
) to authenticated, service_role;

create or replace function public.get_store_fiscal_credentials(
  p_store_id uuid,
  p_environment public.fiscal_env default 'sandbox',
  p_provider public.fiscal_provider default 'factus'
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_row public.store_fiscal_credentials;
begin
  if p_store_id is null or p_environment is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select *
    into v_row
  from public.store_fiscal_credentials sfc
  where sfc.store_id = p_store_id
    and sfc.environment = p_environment
    and sfc.provider = p_provider
  limit 1;

  if not found then
    return json_build_object(
      'store_id', p_store_id,
      'provider', p_provider,
      'environment', p_environment,
      'exists', false,
      'current_user_role', v_ctx ->> 'auth_actor_role',
      'current_employee_id', (v_ctx ->> 'auth_employee_id')::uuid
    );
  end if;

  return json_build_object(
    'id', v_row.id,
    'store_id', v_row.store_id,
    'provider', v_row.provider,
    'environment', v_row.environment,
    'is_active', v_row.is_active,
    'settings', v_row.settings,
    'credential_keys', coalesce(
      (
        select jsonb_agg(key order by key)
        from jsonb_object_keys(v_row.credential_data) as key
      ),
      '[]'::jsonb
    ),
    'has_credentials', (v_row.credential_data <> '{}'::jsonb),
    'last_validated_at', v_row.last_validated_at,
    'last_error_code', v_row.last_error_code,
    'last_error_message', v_row.last_error_message,
    'created_at', v_row.created_at,
    'updated_at', v_row.updated_at,
    'exists', true,
    'current_user_role', v_ctx ->> 'auth_actor_role',
    'current_employee_id', (v_ctx ->> 'auth_employee_id')::uuid
  );
end;
$$;

revoke all on function public.get_store_fiscal_credentials(uuid, public.fiscal_env, public.fiscal_provider) from public;
grant execute on function public.get_store_fiscal_credentials(uuid, public.fiscal_env, public.fiscal_provider) to authenticated, service_role;

create or replace function public.clear_store_fiscal_credentials(
  p_store_id uuid,
  p_environment public.fiscal_env default 'sandbox',
  p_provider public.fiscal_provider default 'factus'
) returns void
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
begin
  if p_store_id is null or p_environment is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  delete from public.store_fiscal_credentials
  where store_id = p_store_id
    and environment = p_environment
    and provider = p_provider;

  perform public.clear_factus_api_token(
    p_store_id,
    p_environment,
    p_provider
  );
end;
$$;

revoke all on function public.clear_store_fiscal_credentials(uuid, public.fiscal_env, public.fiscal_provider) from public;
grant execute on function public.clear_store_fiscal_credentials(uuid, public.fiscal_env, public.fiscal_provider) to authenticated, service_role;

create or replace function public.resolve_store_fiscal_provider_context(
  p_store_id uuid,
  p_environment public.fiscal_env default 'sandbox',
  p_provider public.fiscal_provider default 'factus'
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_credentials public.store_fiscal_credentials;
  v_profile public.store_fiscal_profiles;
  v_token public.factus_api_tokens;
begin
  if p_store_id is null or p_environment is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_credentials
  from public.store_fiscal_credentials sfc
  where sfc.store_id = p_store_id
    and sfc.environment = p_environment
    and sfc.provider = p_provider
    and sfc.is_active = true
  limit 1;

  if not found or v_credentials.credential_data = '{}'::jsonb then
    raise exception 'FISCAL_CREDENTIALS_NOT_FOUND';
  end if;

  select *
    into v_profile
  from public.store_fiscal_profiles sfp
  where sfp.store_id = p_store_id
    and sfp.environment = p_environment
    and sfp.provider = p_provider
    and sfp.enabled = true
  limit 1;

  select *
    into v_token
  from public.factus_api_tokens fat
  where fat.store_id = p_store_id
    and fat.environment = p_environment
    and fat.provider = p_provider
  limit 1;

  return json_build_object(
    'store_id', p_store_id,
    'provider', p_provider,
    'environment', p_environment,
    'fallback_to_env', false,
    'credentials', jsonb_build_object(
      'id', v_credentials.id,
      'credential_data', v_credentials.credential_data,
      'settings', v_credentials.settings,
      'is_active', v_credentials.is_active,
      'last_validated_at', v_credentials.last_validated_at,
      'last_error_code', v_credentials.last_error_code,
      'last_error_message', v_credentials.last_error_message,
      'updated_at', v_credentials.updated_at
    ),
    'profile', case
      when v_profile.id is null then null
      else jsonb_build_object(
        'id', v_profile.id,
        'provider', v_profile.provider,
        'environment', v_profile.environment,
        'legal_name', v_profile.legal_name,
        'commercial_name', v_profile.commercial_name,
        'nit', v_profile.nit,
        'dv', v_profile.dv,
        'email', v_profile.email,
        'phone', v_profile.phone,
        'address', v_profile.address,
        'municipality_id', v_profile.municipality_id,
        'tribute_id', v_profile.tribute_id,
        'organization_type_id', v_profile.organization_type_id,
        'identification_document_id', v_profile.identification_document_id,
        'responsibilities', v_profile.responsibilities,
        'settings', v_profile.settings
      )
    end,
    'token_cache', case
      when v_token.id is null then null
      else jsonb_build_object(
        'id', v_token.id,
        'access_token', v_token.access_token,
        'refresh_token', v_token.refresh_token,
        'expires_at', v_token.expires_at,
        'updated_at', v_token.updated_at
      )
    end
  );
end;
$$;

revoke all on function public.resolve_store_fiscal_provider_context(uuid, public.fiscal_env, public.fiscal_provider) from public;
grant execute on function public.resolve_store_fiscal_provider_context(uuid, public.fiscal_env, public.fiscal_provider) to service_role;
