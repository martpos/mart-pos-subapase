-- Canonical RPC: delete stored provider credentials and clear cached tokens for the same scope.

drop function if exists public.clear_store_fiscal_credentials(uuid, public.fiscal_env, public.fiscal_provider);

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

  delete from public.store_fiscal_provider_accounts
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
