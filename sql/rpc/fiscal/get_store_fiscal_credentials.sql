-- Canonical RPC: fetch masked credential metadata for a store/provider/environment.

drop function if exists public.get_store_fiscal_credentials(uuid, public.fiscal_env, public.fiscal_provider);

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
  v_row public.store_fiscal_provider_accounts;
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
  from public.store_fiscal_provider_accounts sfc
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
