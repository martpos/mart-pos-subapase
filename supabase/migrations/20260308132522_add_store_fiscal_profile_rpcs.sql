-- Migration: add_store_fiscal_profile_rpcs
-- Created at: 20260308132522

begin;

-- Canonical RPC: get fiscal profile for a store (owner/admin).

drop function if exists public.get_store_fiscal_profile(uuid);

create or replace function public.get_store_fiscal_profile(
  p_store_id uuid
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
  limit 1;

  if not found then
    return json_build_object(
      'store_id', p_store_id,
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

revoke all on function public.get_store_fiscal_profile(uuid) from public;
grant execute on function public.get_store_fiscal_profile(uuid) to authenticated, service_role;

-- Canonical RPC: create fiscal profile for a store (owner/admin).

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
  p_environment public.fiscal_env,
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
  p_settings jsonb default '{}'::jsonb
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
    'factus',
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
  jsonb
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
  jsonb
) to authenticated, service_role;

-- Canonical RPC: update fiscal profile for a store (owner/admin).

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
  p_environment public.fiscal_env default null,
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
  p_settings jsonb default null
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
    environment = coalesce(p_environment, sfp.environment),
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
  jsonb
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
  jsonb
) to authenticated, service_role;

commit;
