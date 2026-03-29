-- Canonical RPC: clear provider token cache per store/provider/environment.

drop function if exists public.clear_store_provider_token(uuid, public.fiscal_provider, public.fiscal_env);

create or replace function public.clear_store_provider_token(
  p_store_id uuid,
  p_provider public.fiscal_provider,
  p_environment public.fiscal_env
) returns void
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
begin
  if p_store_id is null or p_provider is null or p_environment is null then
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
end;
$$;

revoke all on function public.clear_store_provider_token(uuid, public.fiscal_provider, public.fiscal_env) from public;
grant execute on function public.clear_store_provider_token(uuid, public.fiscal_provider, public.fiscal_env) to service_role;
