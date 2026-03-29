-- Canonical RPC: upsert provider token cache per store/provider/environment.

drop function if exists public.upsert_store_provider_token(uuid, public.fiscal_provider, public.fiscal_env, text, text, timestamptz, jsonb);

create or replace function public.upsert_store_provider_token(
  p_store_id uuid,
  p_provider public.fiscal_provider,
  p_environment public.fiscal_env,
  p_access_token text,
  p_refresh_token text default null,
  p_expires_at timestamptz default null,
  p_raw_data jsonb default '{}'::jsonb
) returns public.fiscal_provider_tokens
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_row public.fiscal_provider_tokens;
begin
  if p_store_id is null
     or p_provider is null
     or p_environment is null
     or p_access_token is null
     or btrim(p_access_token) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_raw_data is not null and jsonb_typeof(p_raw_data) <> 'object' then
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
    coalesce(p_raw_data, '{}'::jsonb)
  )
  on conflict (store_id, provider, environment) do update
  set
    access_token = excluded.access_token,
    refresh_token = excluded.refresh_token,
    expires_at = excluded.expires_at,
    raw_data = excluded.raw_data,
    updated_at = now()
  returning *
    into v_row;

  return v_row;
end;
$$;

revoke all on function public.upsert_store_provider_token(uuid, public.fiscal_provider, public.fiscal_env, text, text, timestamptz, jsonb) from public;
grant execute on function public.upsert_store_provider_token(uuid, public.fiscal_provider, public.fiscal_env, text, text, timestamptz, jsonb) to service_role;
