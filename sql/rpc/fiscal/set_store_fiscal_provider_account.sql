-- Canonical RPC: upsert provider account credentials per store/provider/environment.

drop function if exists public.set_store_fiscal_provider_account(uuid, public.fiscal_provider, public.fiscal_env, jsonb, jsonb, boolean);

create or replace function public.set_store_fiscal_provider_account(
  p_store_id uuid,
  p_provider public.fiscal_provider,
  p_environment public.fiscal_env,
  p_credential_data jsonb,
  p_technical_metadata jsonb default '{}'::jsonb,
  p_is_active boolean default true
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
     or p_provider is null
     or p_environment is null
     or p_credential_data is null then
    raise exception 'BAD_REQUEST';
  end if;

  if jsonb_typeof(p_credential_data) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_technical_metadata is not null and jsonb_typeof(p_technical_metadata) <> 'object' then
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
    last_validated_at,
    last_error_code,
    last_error_message
  )
  values (
    p_store_id,
    p_provider,
    p_environment,
    p_credential_data,
    coalesce(p_technical_metadata, '{}'::jsonb),
    case when coalesce(p_is_active, true) then 'active' else 'inactive' end,
    coalesce(p_is_active, true),
    null,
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
    'exists', true,
    'is_active', v_row.is_active,
    'account_status', v_row.account_status,
    'credential_keys', (
      select coalesce(jsonb_agg(key order by key), '[]'::jsonb)
      from jsonb_object_keys(v_row.credential_data) key
    ),
    'has_credentials', (v_row.credential_data <> '{}'::jsonb),
    'last_validated_at', v_row.last_validated_at,
    'last_error_code', v_row.last_error_code,
    'last_error_message', v_row.last_error_message,
    'updated_at', v_row.updated_at
  );
end;
$$;

revoke all on function public.set_store_fiscal_provider_account(uuid, public.fiscal_provider, public.fiscal_env, jsonb, jsonb, boolean) from public;
grant execute on function public.set_store_fiscal_provider_account(uuid, public.fiscal_provider, public.fiscal_env, jsonb, jsonb, boolean) to authenticated, service_role;
