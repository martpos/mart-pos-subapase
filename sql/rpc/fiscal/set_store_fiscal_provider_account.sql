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
language sql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
  select public.set_store_fiscal_credentials(
    p_store_id,
    p_environment,
    p_credential_data,
    p_technical_metadata,
    p_is_active,
    p_provider
  );
$$;

revoke all on function public.set_store_fiscal_provider_account(uuid, public.fiscal_provider, public.fiscal_env, jsonb, jsonb, boolean) from public;
grant execute on function public.set_store_fiscal_provider_account(uuid, public.fiscal_provider, public.fiscal_env, jsonb, jsonb, boolean) to authenticated, service_role;
