-- Canonical RPC: upsert provider credentials per store/environment without exposing secrets back to clients.

drop function if exists public.set_store_fiscal_credentials(
  uuid,
  public.fiscal_env,
  jsonb,
  jsonb,
  boolean,
  public.fiscal_provider
);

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
  v_row public.store_fiscal_provider_accounts;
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

  insert into public.store_fiscal_provider_accounts (
    store_id,
    provider,
    environment,
    credential_data,
    technical_metadata,
    account_status,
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
    case when coalesce(p_is_active, true) then 'active' else 'inactive' end,
    coalesce(p_is_active, true),
    null,
    null
  )
  on conflict (store_id, provider, environment) do update
  set
    credential_data = excluded.credential_data,
    technical_metadata = excluded.technical_metadata,
    account_status = excluded.account_status,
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
    'settings', v_row.technical_metadata,
    'technical_metadata', v_row.technical_metadata,
    'account_status', v_row.account_status,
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
