-- Canonical RPC: fetch masked provider account metadata for a store/provider/environment.

drop function if exists public.get_store_fiscal_provider_account(uuid, public.fiscal_provider, public.fiscal_env);

create or replace function public.get_store_fiscal_provider_account(
  p_store_id uuid,
  p_provider public.fiscal_provider,
  p_environment public.fiscal_env
) returns json
language sql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
  select public.get_store_fiscal_credentials(
    p_store_id,
    p_environment,
    p_provider
  );
$$;

revoke all on function public.get_store_fiscal_provider_account(uuid, public.fiscal_provider, public.fiscal_env) from public;
grant execute on function public.get_store_fiscal_provider_account(uuid, public.fiscal_provider, public.fiscal_env) to authenticated, service_role;
