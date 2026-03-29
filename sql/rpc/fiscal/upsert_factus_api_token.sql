-- Canonical RPC: upsert Factus OAuth tokens per store/environment (server-only).

drop function if exists public.upsert_factus_api_token(uuid, public.fiscal_env, text, text, timestamptz, public.fiscal_provider);

create or replace function public.upsert_factus_api_token(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_access_token text,
  p_refresh_token text default null,
  p_expires_at timestamptz default null,
  p_provider public.fiscal_provider default 'factus'
) returns public.factus_api_tokens
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_row public.fiscal_provider_tokens;
begin
  if p_store_id is null
     or p_environment is null
     or p_provider is null
     or p_access_token is null
     or btrim(p_access_token) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  insert into public.fiscal_provider_tokens (
    store_id,
    provider,
    environment,
    access_token,
    refresh_token,
    expires_at,
    raw_data
  )
  values (
    p_store_id,
    p_provider,
    p_environment,
    p_access_token,
    p_refresh_token,
    p_expires_at,
    '{}'::jsonb
  )
  on conflict (store_id, provider, environment) do update
  set
    access_token = excluded.access_token,
    refresh_token = excluded.refresh_token,
    expires_at = excluded.expires_at,
    updated_at = now()
  returning *
    into v_row;

  insert into public.factus_api_tokens (
    store_id,
    provider,
    environment,
    access_token,
    refresh_token,
    expires_at
  )
  values (
    p_store_id,
    p_provider,
    p_environment,
    p_access_token,
    p_refresh_token,
    p_expires_at
  )
  on conflict (store_id, provider, environment) do update
  set
    access_token = excluded.access_token,
    refresh_token = excluded.refresh_token,
    expires_at = excluded.expires_at,
    updated_at = now();

  return (
    select t
    from public.factus_api_tokens t
    where t.store_id = p_store_id
      and t.provider = p_provider
      and t.environment = p_environment
    limit 1
  );
end;
$$;

revoke all on function public.upsert_factus_api_token(uuid, public.fiscal_env, text, text, timestamptz, public.fiscal_provider) from public;
grant execute on function public.upsert_factus_api_token(uuid, public.fiscal_env, text, text, timestamptz, public.fiscal_provider) to service_role;
