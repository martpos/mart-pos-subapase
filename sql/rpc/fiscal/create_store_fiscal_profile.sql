-- Canonical RPC: create fiscal profile for a store (owner/admin).

drop function if exists public.create_store_fiscal_profile(
  uuid,
  public.fiscal_env,
  text,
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
  text,
  jsonb,
  jsonb,
  boolean,
  boolean,
  boolean,
  jsonb,
  public.fiscal_provider
);

create or replace function public.create_store_fiscal_profile(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_country_code text,
  p_legal_name text,
  p_tax_id text,
  p_address text,
  p_municipality_id integer default null,
  p_tribute_id integer default null,
  p_organization_type_id integer default null,
  p_identification_document_id integer default null,
  p_commercial_name text default null,
  p_dv text default null,
  p_email text default null,
  p_phone text default null,
  p_nit text default null,
  p_responsibilities jsonb default '[]'::jsonb,
  p_country_fiscal_data jsonb default '{}'::jsonb,
  p_enabled boolean default true,
  p_sandbox_enabled boolean default true,
  p_production_enabled boolean default false,
  p_settings jsonb default '{}'::jsonb,
  p_provider public.fiscal_provider default null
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
     or p_country_code is null
     or btrim(p_country_code) = ''
     or p_legal_name is null
     or btrim(p_legal_name) = ''
     or p_tax_id is null
     or btrim(p_tax_id) = ''
     or p_address is null
     or btrim(p_address) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_responsibilities is not null and jsonb_typeof(p_responsibilities) <> 'array' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_settings is not null and jsonb_typeof(p_settings) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_country_fiscal_data is not null and jsonb_typeof(p_country_fiscal_data) <> 'object' then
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
    tax_id,
    country_fiscal_data,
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
    upper(btrim(p_country_code)),
    p_environment,
    btrim(p_legal_name),
    nullif(btrim(p_commercial_name), ''),
    btrim(p_tax_id),
    coalesce(
      p_country_fiscal_data,
      '{}'::jsonb
    ) || jsonb_build_object(
      'municipality_id', p_municipality_id,
      'tribute_id', p_tribute_id,
      'organization_type_id', p_organization_type_id,
      'identification_document_id', p_identification_document_id,
      'responsibilities', coalesce(p_responsibilities, '[]'::jsonb),
      'dv', nullif(btrim(p_dv), ''),
      'nit', nullif(btrim(p_nit), '')
    ),
    coalesce(nullif(btrim(p_nit), ''), btrim(p_tax_id)),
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
  text,
  integer,
  integer,
  integer,
  integer,
  text,
  text,
  text,
  text,
  text,
  jsonb,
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
  text,
  integer,
  integer,
  integer,
  integer,
  text,
  text,
  text,
  text,
  text,
  jsonb,
  jsonb,
  boolean,
  boolean,
  boolean,
  jsonb,
  public.fiscal_provider
) to authenticated, service_role;
