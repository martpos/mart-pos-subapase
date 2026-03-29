-- Canonical RPC: update fiscal profile for a store (owner/admin).

drop function if exists public.set_store_fiscal_profile_data(
  uuid,
  public.fiscal_env,
  public.fiscal_provider,
  text,
  text,
  text,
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
  p_environment public.fiscal_env,
  p_provider public.fiscal_provider,
  p_country_code text default null,
  p_legal_name text default null,
  p_tax_id text default null,
  p_address text default null,
  p_commercial_name text default null,
  p_email text default null,
  p_phone text default null,
  p_country_fiscal_data jsonb default null,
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
  if p_store_id is null or p_environment is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_settings is not null and jsonb_typeof(p_settings) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_country_fiscal_data is not null and jsonb_typeof(p_country_fiscal_data) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_legal_name is not null and btrim(p_legal_name) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_tax_id is not null and btrim(p_tax_id) = '' then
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
    country_code = coalesce(nullif(upper(btrim(p_country_code)), ''), sfp.country_code),
    legal_name = coalesce(nullif(btrim(p_legal_name), ''), sfp.legal_name),
    commercial_name = case when p_commercial_name is null then sfp.commercial_name else nullif(btrim(p_commercial_name), '') end,
    tax_id = coalesce(nullif(btrim(p_tax_id), ''), sfp.tax_id),
    country_fiscal_data = coalesce(sfp.country_fiscal_data, '{}'::jsonb) || coalesce(p_country_fiscal_data, '{}'::jsonb),
    email = case when p_email is null then sfp.email else nullif(btrim(p_email), '') end,
    phone = case when p_phone is null then sfp.phone else nullif(btrim(p_phone), '') end,
    address = coalesce(nullif(btrim(p_address), ''), sfp.address),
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
    'tax_id', v_profile.tax_id,
    'country_fiscal_data', v_profile.country_fiscal_data,
    'email', v_profile.email,
    'phone', v_profile.phone,
    'address', v_profile.address,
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
  public.fiscal_provider,
  text,
  text,
  text,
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
  public.fiscal_provider,
  text,
  text,
  text,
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
