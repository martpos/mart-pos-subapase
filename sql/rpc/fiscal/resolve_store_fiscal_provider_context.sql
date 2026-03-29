-- Canonical RPC: resolve the complete fiscal provider context for backend/server-only operations.

drop function if exists public.resolve_store_fiscal_provider_context(uuid, public.fiscal_env, public.fiscal_provider);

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
