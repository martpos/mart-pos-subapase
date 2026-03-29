-- Canonical RPC: resolve the complete fiscal provider context for backend/server-only operations.

drop function if exists public.resolve_store_fiscal_provider_context(uuid, public.fiscal_env, public.fiscal_provider);

create or replace function public.resolve_store_fiscal_provider_context(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_provider public.fiscal_provider
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_account public.store_fiscal_provider_accounts;
  v_profile public.store_fiscal_profiles;
  v_token public.fiscal_provider_tokens;
begin
  if p_store_id is null or p_environment is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_account
  from public.store_fiscal_provider_accounts sfc
  where sfc.store_id = p_store_id
    and sfc.environment = p_environment
    and sfc.provider = p_provider
    and sfc.is_active = true
  limit 1;

  if not found or v_account.credential_data = '{}'::jsonb then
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
  from public.fiscal_provider_tokens fat
  where fat.store_id = p_store_id
    and fat.environment = p_environment
    and fat.provider = p_provider
  limit 1;

  return json_build_object(
    'store_id', p_store_id,
    'provider', p_provider,
    'environment', p_environment,
    'fallback_to_env', false,
    'provider_account', jsonb_build_object(
      'id', v_account.id,
      'credential_data', v_account.credential_data,
      'technical_metadata', v_account.technical_metadata,
      'account_status', v_account.account_status,
      'is_active', v_account.is_active,
      'last_validated_at', v_account.last_validated_at,
      'last_error_code', v_account.last_error_code,
      'last_error_message', v_account.last_error_message,
      'updated_at', v_account.updated_at
    ),
    'credentials', jsonb_build_object(
      'id', v_account.id,
      'credential_data', v_account.credential_data,
      'settings', v_account.technical_metadata,
      'is_active', v_account.is_active,
      'last_validated_at', v_account.last_validated_at,
      'last_error_code', v_account.last_error_code,
      'last_error_message', v_account.last_error_message,
      'updated_at', v_account.updated_at
    ),
    'profile', case
      when v_profile.id is null then null
      else jsonb_build_object(
        'id', v_profile.id,
        'provider', v_profile.provider,
        'country_code', v_profile.country_code,
        'environment', v_profile.environment,
        'legal_name', v_profile.legal_name,
        'commercial_name', v_profile.commercial_name,
        'tax_id', v_profile.tax_id,
        'country_fiscal_data', v_profile.country_fiscal_data,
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
