-- Canonical RPC: delete provider account credentials and clear provider token cache for the same scope.

drop function if exists public.clear_store_fiscal_provider_account(uuid, public.fiscal_provider, public.fiscal_env);

create or replace function public.clear_store_fiscal_provider_account(
  p_store_id uuid,
  p_provider public.fiscal_provider,
  p_environment public.fiscal_env
) returns void
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
begin
  if p_store_id is null or p_provider is null or p_environment is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  delete from public.store_fiscal_provider_accounts
  where store_id = p_store_id
    and provider = p_provider
    and environment = p_environment;

  perform public.clear_store_provider_token(
    p_store_id,
    p_provider,
    p_environment
  );
end;
$$;

revoke all on function public.clear_store_fiscal_provider_account(uuid, public.fiscal_provider, public.fiscal_env) from public;
grant execute on function public.clear_store_fiscal_provider_account(uuid, public.fiscal_provider, public.fiscal_env) to authenticated, service_role;
