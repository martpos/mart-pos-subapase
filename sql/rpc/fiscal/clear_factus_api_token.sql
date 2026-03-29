-- Canonical RPC: clear Factus OAuth token values by store/environment (server-only).

drop function if exists public.clear_factus_api_token(uuid, public.fiscal_env, public.fiscal_provider);

create or replace function public.clear_factus_api_token(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_provider public.fiscal_provider default 'factus'
) returns void
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
begin
  if p_store_id is null or p_environment is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  update public.fiscal_provider_tokens
  set
    access_token = null,
    refresh_token = null,
    expires_at = null,
    raw_data = '{}'::jsonb,
    updated_at = now()
  where store_id = p_store_id
    and provider = p_provider
    and environment = p_environment;

  update public.factus_api_tokens
  set
    access_token = null,
    refresh_token = null,
    expires_at = null,
    updated_at = now()
  where store_id = p_store_id
    and provider = p_provider
    and environment = p_environment;
end;
$$;

revoke all on function public.clear_factus_api_token(uuid, public.fiscal_env, public.fiscal_provider) from public;
grant execute on function public.clear_factus_api_token(uuid, public.fiscal_env, public.fiscal_provider) to service_role;
