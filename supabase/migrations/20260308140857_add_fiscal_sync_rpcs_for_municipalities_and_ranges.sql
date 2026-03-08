-- Migration: add_fiscal_sync_rpcs_for_municipalities_and_ranges
-- Created at: 20260308140857

begin;

-- Canonical RPC: bulk upsert municipalities reference catalog from Factus.

drop function if exists public.upsert_fe_municipalities(jsonb);

create or replace function public.upsert_fe_municipalities(
  p_rows jsonb
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_row jsonb;
  v_id integer;
  v_name text;
  v_processed integer := 0;
begin
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  for v_row in
    select value
    from jsonb_array_elements(p_rows)
  loop
    v_id := nullif(btrim(v_row ->> 'id'), '')::integer;
    v_name := nullif(btrim(v_row ->> 'name'), '');

    if v_id is null or v_name is null then
      raise exception 'BAD_REQUEST';
    end if;

    insert into public.fe_municipalities (
      id,
      name,
      department,
      code,
      raw_data,
      updated_at
    )
    values (
      v_id,
      v_name,
      nullif(btrim(v_row ->> 'department'), ''),
      nullif(btrim(v_row ->> 'code'), ''),
      v_row,
      now()
    )
    on conflict (id) do update
    set
      name = excluded.name,
      department = excluded.department,
      code = excluded.code,
      raw_data = excluded.raw_data,
      updated_at = now();

    v_processed := v_processed + 1;
  end loop;

  return json_build_object(
    'processed', v_processed
  );
end;
$$;

revoke all on function public.upsert_fe_municipalities(jsonb) from public;
grant execute on function public.upsert_fe_municipalities(jsonb) to service_role;

-- Canonical RPC: paginated municipality lookup for UI selectors.

drop function if exists public.get_fe_municipalities(text, integer, integer);

create or replace function public.get_fe_municipalities(
  p_search text default null,
  p_limit integer default 50,
  p_offset integer default 0
) returns table(
  id integer,
  name text,
  department text,
  code text,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
begin
  if coalesce(p_limit, 0) <= 0 or coalesce(p_offset, -1) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  return query
  select
    m.id,
    m.name,
    m.department,
    m.code,
    count(*) over() as total_count
  from public.fe_municipalities m
  where p_search is null
    or (
      m.name ilike '%' || btrim(p_search) || '%'
      or coalesce(m.department, '') ilike '%' || btrim(p_search) || '%'
      or coalesce(m.code, '') ilike '%' || btrim(p_search) || '%'
    )
  order by m.name asc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_fe_municipalities(text, integer, integer) from public;
grant execute on function public.get_fe_municipalities(text, integer, integer) to authenticated, service_role;

-- Canonical RPC: bulk upsert store numbering ranges from Factus.

drop function if exists public.upsert_store_numbering_ranges(uuid, public.fiscal_env, jsonb);

create or replace function public.upsert_store_numbering_ranges(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_ranges jsonb
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_row jsonb;
  v_factus_id bigint;
  v_doc_type text;
  v_inserted integer := 0;
  v_updated integer := 0;
  v_exists boolean;
begin
  if p_store_id is null or p_environment is null or p_ranges is null or jsonb_typeof(p_ranges) <> 'array' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  for v_row in
    select value
    from jsonb_array_elements(p_ranges)
  loop
    v_factus_id := coalesce(
      nullif(btrim(v_row ->> 'id'), '')::bigint,
      nullif(btrim(v_row ->> 'numbering_range_id'), '')::bigint,
      nullif(btrim(v_row ->> 'factus_numbering_range_id'), '')::bigint
    );

    v_doc_type := coalesce(
      nullif(btrim(v_row ->> 'document_type_code'), ''),
      nullif(btrim(v_row ->> 'document'), ''),
      nullif(btrim(v_row ->> 'document_type'), '')
    );

    if v_factus_id is null or v_doc_type is null then
      raise exception 'BAD_REQUEST';
    end if;

    select exists(
      select 1
      from public.store_numbering_ranges snr
      where snr.store_id = p_store_id
        and snr.environment = p_environment
        and snr.factus_numbering_range_id = v_factus_id
    )
    into v_exists;

    insert into public.store_numbering_ranges (
      store_id,
      provider,
      environment,
      factus_numbering_range_id,
      document_type_code,
      prefix,
      from_number,
      to_number,
      current_number,
      resolution_number,
      technical_key,
      valid_from,
      valid_until,
      is_active,
      raw_data
    )
    values (
      p_store_id,
      'factus',
      p_environment,
      v_factus_id,
      v_doc_type,
      nullif(btrim(v_row ->> 'prefix'), ''),
      nullif(btrim(v_row ->> 'from_number'), '')::bigint,
      nullif(btrim(v_row ->> 'to_number'), '')::bigint,
      nullif(btrim(v_row ->> 'current_number'), '')::bigint,
      nullif(btrim(v_row ->> 'resolution_number'), ''),
      nullif(btrim(v_row ->> 'technical_key'), ''),
      nullif(btrim(v_row ->> 'valid_from'), '')::date,
      nullif(btrim(v_row ->> 'valid_until'), '')::date,
      coalesce((v_row ->> 'is_active')::boolean, true),
      v_row
    )
    on conflict (store_id, environment, factus_numbering_range_id) do update
    set
      document_type_code = excluded.document_type_code,
      prefix = excluded.prefix,
      from_number = excluded.from_number,
      to_number = excluded.to_number,
      current_number = excluded.current_number,
      resolution_number = excluded.resolution_number,
      technical_key = excluded.technical_key,
      valid_from = excluded.valid_from,
      valid_until = excluded.valid_until,
      is_active = excluded.is_active,
      raw_data = excluded.raw_data,
      updated_at = now();

    if v_exists then
      v_updated := v_updated + 1;
    else
      v_inserted := v_inserted + 1;
    end if;
  end loop;

  return json_build_object(
    'inserted', v_inserted,
    'updated', v_updated
  );
end;
$$;

revoke all on function public.upsert_store_numbering_ranges(uuid, public.fiscal_env, jsonb) from public;
grant execute on function public.upsert_store_numbering_ranges(uuid, public.fiscal_env, jsonb) to authenticated, service_role;

-- Canonical RPC: list numbering ranges by store/environment/document.

drop function if exists public.get_store_numbering_ranges(uuid, public.fiscal_env, text, boolean, integer, integer);

create or replace function public.get_store_numbering_ranges(
  p_store_id uuid,
  p_environment public.fiscal_env default null,
  p_document_type_code text default null,
  p_is_active boolean default null,
  p_limit integer default 100,
  p_offset integer default 0
) returns table(
  id uuid,
  store_id uuid,
  environment public.fiscal_env,
  factus_numbering_range_id bigint,
  document_type_code text,
  prefix text,
  from_number bigint,
  to_number bigint,
  current_number bigint,
  resolution_number text,
  technical_key text,
  valid_from date,
  valid_until date,
  is_active boolean,
  updated_at timestamptz,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
begin
  if p_store_id is null or coalesce(p_limit, 0) <= 0 or coalesce(p_offset, -1) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  return query
  select
    snr.id,
    snr.store_id,
    snr.environment,
    snr.factus_numbering_range_id,
    snr.document_type_code,
    snr.prefix,
    snr.from_number,
    snr.to_number,
    snr.current_number,
    snr.resolution_number,
    snr.technical_key,
    snr.valid_from,
    snr.valid_until,
    snr.is_active,
    snr.updated_at,
    count(*) over() as total_count
  from public.store_numbering_ranges snr
  where snr.store_id = p_store_id
    and (p_environment is null or snr.environment = p_environment)
    and (p_document_type_code is null or snr.document_type_code = p_document_type_code)
    and (p_is_active is null or snr.is_active = p_is_active)
  order by snr.updated_at desc, snr.created_at desc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_store_numbering_ranges(uuid, public.fiscal_env, text, boolean, integer, integer) from public;
grant execute on function public.get_store_numbering_ranges(uuid, public.fiscal_env, text, boolean, integer, integer) to authenticated, service_role;

-- Canonical RPC: upsert Factus OAuth tokens per store/environment (server-only).

drop function if exists public.upsert_factus_api_token(uuid, public.fiscal_env, text, text, timestamptz);

create or replace function public.upsert_factus_api_token(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_access_token text,
  p_refresh_token text default null,
  p_expires_at timestamptz default null
) returns public.factus_api_tokens
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_row public.factus_api_tokens;
begin
  if p_store_id is null
     or p_environment is null
     or p_access_token is null
     or btrim(p_access_token) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  insert into public.factus_api_tokens (
    store_id,
    environment,
    access_token,
    refresh_token,
    expires_at
  )
  values (
    p_store_id,
    p_environment,
    p_access_token,
    p_refresh_token,
    p_expires_at
  )
  on conflict (store_id, environment) do update
  set
    access_token = excluded.access_token,
    refresh_token = excluded.refresh_token,
    expires_at = excluded.expires_at,
    updated_at = now()
  returning *
    into v_row;

  return v_row;
end;
$$;

revoke all on function public.upsert_factus_api_token(uuid, public.fiscal_env, text, text, timestamptz) from public;
grant execute on function public.upsert_factus_api_token(uuid, public.fiscal_env, text, text, timestamptz) to service_role;

-- Canonical RPC: fetch Factus OAuth token by store/environment (server-only).

drop function if exists public.get_factus_api_token(uuid, public.fiscal_env);

create or replace function public.get_factus_api_token(
  p_store_id uuid,
  p_environment public.fiscal_env
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_row public.factus_api_tokens;
begin
  if p_store_id is null or p_environment is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_row
  from public.factus_api_tokens t
  where t.store_id = p_store_id
    and t.environment = p_environment
  limit 1;

  if not found then
    return json_build_object(
      'store_id', p_store_id,
      'environment', p_environment,
      'exists', false
    );
  end if;

  return json_build_object(
    'id', v_row.id,
    'store_id', v_row.store_id,
    'environment', v_row.environment,
    'access_token', v_row.access_token,
    'refresh_token', v_row.refresh_token,
    'expires_at', v_row.expires_at,
    'updated_at', v_row.updated_at,
    'exists', true
  );
end;
$$;

revoke all on function public.get_factus_api_token(uuid, public.fiscal_env) from public;
grant execute on function public.get_factus_api_token(uuid, public.fiscal_env) to service_role;

-- Canonical RPC: clear Factus OAuth token values by store/environment (server-only).

drop function if exists public.clear_factus_api_token(uuid, public.fiscal_env);

create or replace function public.clear_factus_api_token(
  p_store_id uuid,
  p_environment public.fiscal_env
) returns void
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
begin
  if p_store_id is null or p_environment is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  update public.factus_api_tokens
  set
    access_token = null,
    refresh_token = null,
    expires_at = null,
    updated_at = now()
  where store_id = p_store_id
    and environment = p_environment;
end;
$$;

revoke all on function public.clear_factus_api_token(uuid, public.fiscal_env) from public;
grant execute on function public.clear_factus_api_token(uuid, public.fiscal_env) to service_role;

commit;
