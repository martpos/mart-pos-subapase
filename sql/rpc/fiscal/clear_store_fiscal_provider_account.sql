-- Canonical RPC: delete provider account credentials and clear provider token cache for the same scope.

drop function if exists public.clear_store_fiscal_provider_account(uuid, public.fiscal_provider, public.fiscal_env);

create or replace function public.clear_store_fiscal_provider_account(
  p_store_id uuid,
  p_provider public.fiscal_provider,
  p_environment public.fiscal_env
) returns void
language sql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
  select public.clear_store_fiscal_credentials(
    p_store_id,
    p_environment,
    p_provider
  );
$$;

revoke all on function public.clear_store_fiscal_provider_account(uuid, public.fiscal_provider, public.fiscal_env) from public;
grant execute on function public.clear_store_fiscal_provider_account(uuid, public.fiscal_provider, public.fiscal_env) to authenticated, service_role;
