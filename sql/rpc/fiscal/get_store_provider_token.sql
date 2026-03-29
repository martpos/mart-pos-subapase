-- Canonical RPC: get provider token cache per store/provider/environment.

drop function if exists public.get_store_provider_token(uuid, public.fiscal_provider, public.fiscal_env);

create or replace function public.get_store_provider_token(
  p_store_id uuid,
  p_provider public.fiscal_provider,
  p_environment public.fiscal_env
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_row public.fiscal_provider_tokens;
begin
  if p_store_id is null or p_provider is null or p_environment is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_row
  from public.fiscal_provider_tokens t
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
    'raw_data', v_row.raw_data,
    'updated_at', v_row.updated_at,
    'exists', true
  );
end;
$$;

revoke all on function public.get_store_provider_token(uuid, public.fiscal_provider, public.fiscal_env) from public;
grant execute on function public.get_store_provider_token(uuid, public.fiscal_provider, public.fiscal_env) to service_role;
