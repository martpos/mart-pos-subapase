-- Migration: add_fiscal_reference_sync_and_setup_status_rpcs
-- Created at: 20260308141145

begin;

-- Canonical RPC: bulk upsert tributes reference catalog from Factus.

drop function if exists public.upsert_fe_tributes(jsonb);

create or replace function public.upsert_fe_tributes(
  p_rows jsonb
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_row jsonb;
  v_id integer;
  v_code text;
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
    v_code := nullif(btrim(v_row ->> 'code'), '');
    v_name := nullif(btrim(v_row ->> 'name'), '');

    if v_id is null or v_code is null or v_name is null then
      raise exception 'BAD_REQUEST';
    end if;

    insert into public.fe_tributes (
      id,
      code,
      name,
      raw_data,
      updated_at
    )
    values (
      v_id,
      v_code,
      v_name,
      v_row,
      now()
    )
    on conflict (id) do update
    set
      code = excluded.code,
      name = excluded.name,
      raw_data = excluded.raw_data,
      updated_at = now();

    v_processed := v_processed + 1;
  end loop;

  return json_build_object('processed', v_processed);
end;
$$;

revoke all on function public.upsert_fe_tributes(jsonb) from public;
grant execute on function public.upsert_fe_tributes(jsonb) to service_role;

-- Canonical RPC: list tributes reference catalog for UI selectors.

drop function if exists public.get_fe_tributes(text, integer, integer);

create or replace function public.get_fe_tributes(
  p_search text default null,
  p_limit integer default 100,
  p_offset integer default 0
) returns table(
  id integer,
  code text,
  name text,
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
    t.id,
    t.code,
    t.name,
    count(*) over() as total_count
  from public.fe_tributes t
  where p_search is null
    or t.name ilike '%' || btrim(p_search) || '%'
    or t.code ilike '%' || btrim(p_search) || '%'
  order by t.name asc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_fe_tributes(text, integer, integer) from public;
grant execute on function public.get_fe_tributes(text, integer, integer) to authenticated, service_role;

-- Canonical RPC: bulk upsert measure units reference catalog from Factus.

drop function if exists public.upsert_fe_measure_units(jsonb);

create or replace function public.upsert_fe_measure_units(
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

    insert into public.fe_measure_units (
      id,
      code,
      name,
      raw_data,
      updated_at
    )
    values (
      v_id,
      nullif(btrim(v_row ->> 'code'), ''),
      v_name,
      v_row,
      now()
    )
    on conflict (id) do update
    set
      code = excluded.code,
      name = excluded.name,
      raw_data = excluded.raw_data,
      updated_at = now();

    v_processed := v_processed + 1;
  end loop;

  return json_build_object('processed', v_processed);
end;
$$;

revoke all on function public.upsert_fe_measure_units(jsonb) from public;
grant execute on function public.upsert_fe_measure_units(jsonb) to service_role;

-- Canonical RPC: list measure units reference catalog for UI selectors.

drop function if exists public.get_fe_measure_units(text, integer, integer);

create or replace function public.get_fe_measure_units(
  p_search text default null,
  p_limit integer default 100,
  p_offset integer default 0
) returns table(
  id integer,
  code text,
  name text,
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
    u.id,
    u.code,
    u.name,
    count(*) over() as total_count
  from public.fe_measure_units u
  where p_search is null
    or u.name ilike '%' || btrim(p_search) || '%'
    or coalesce(u.code, '') ilike '%' || btrim(p_search) || '%'
  order by u.name asc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_fe_measure_units(text, integer, integer) from public;
grant execute on function public.get_fe_measure_units(text, integer, integer) to authenticated, service_role;

-- Canonical RPC: bulk upsert generic reference codes catalog from Factus.

drop function if exists public.upsert_fe_reference_codes(text, jsonb);

create or replace function public.upsert_fe_reference_codes(
  p_category text,
  p_rows jsonb
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_row jsonb;
  v_code text;
  v_name text;
  v_processed integer := 0;
begin
  if p_category is null or btrim(p_category) = '' or p_rows is null or jsonb_typeof(p_rows) <> 'array' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  for v_row in
    select value
    from jsonb_array_elements(p_rows)
  loop
    v_code := coalesce(
      nullif(btrim(v_row ->> 'code'), ''),
      nullif(btrim(v_row ->> 'id'), '')
    );
    v_name := nullif(btrim(v_row ->> 'name'), '');

    if v_code is null or v_name is null then
      raise exception 'BAD_REQUEST';
    end if;

    insert into public.fe_reference_codes (
      category,
      code,
      name,
      raw_data,
      updated_at
    )
    values (
      btrim(p_category),
      v_code,
      v_name,
      v_row,
      now()
    )
    on conflict (category, code) do update
    set
      name = excluded.name,
      raw_data = excluded.raw_data,
      updated_at = now();

    v_processed := v_processed + 1;
  end loop;

  return json_build_object(
    'category', btrim(p_category),
    'processed', v_processed
  );
end;
$$;

revoke all on function public.upsert_fe_reference_codes(text, jsonb) from public;
grant execute on function public.upsert_fe_reference_codes(text, jsonb) to service_role;

-- Canonical RPC: list reference codes by category for UI selectors.

drop function if exists public.get_fe_reference_codes(text, text, integer, integer);

create or replace function public.get_fe_reference_codes(
  p_category text,
  p_search text default null,
  p_limit integer default 100,
  p_offset integer default 0
) returns table(
  category text,
  code text,
  name text,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
begin
  if p_category is null or btrim(p_category) = '' or coalesce(p_limit, 0) <= 0 or coalesce(p_offset, -1) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  return query
  select
    r.category,
    r.code,
    r.name,
    count(*) over() as total_count
  from public.fe_reference_codes r
  where r.category = btrim(p_category)
    and (
      p_search is null
      or r.name ilike '%' || btrim(p_search) || '%'
      or r.code ilike '%' || btrim(p_search) || '%'
    )
  order by r.code asc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_fe_reference_codes(text, text, integer, integer) from public;
grant execute on function public.get_fe_reference_codes(text, text, integer, integer) to authenticated, service_role;

-- Canonical RPC: setup readiness summary for store fiscal operations.

drop function if exists public.get_fiscal_setup_status(uuid, public.fiscal_env);

create or replace function public.get_fiscal_setup_status(
  p_store_id uuid,
  p_environment public.fiscal_env default 'sandbox'
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_has_profile boolean := false;
  v_has_invoice_range boolean := false;
  v_has_credit_note_range boolean := false;
begin
  if p_store_id is null or p_environment is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select exists(
    select 1
    from public.store_fiscal_profiles sfp
    where sfp.store_id = p_store_id
      and sfp.environment = p_environment
      and sfp.enabled = true
  ) into v_has_profile;

  select exists(
    select 1
    from public.store_numbering_ranges snr
    where snr.store_id = p_store_id
      and snr.environment = p_environment
      and snr.document_type_code = '21'
      and snr.is_active = true
  ) into v_has_invoice_range;

  select exists(
    select 1
    from public.store_numbering_ranges snr
    where snr.store_id = p_store_id
      and snr.environment = p_environment
      and snr.document_type_code = '22'
      and snr.is_active = true
  ) into v_has_credit_note_range;

  return json_build_object(
    'store_id', p_store_id,
    'environment', p_environment,
    'has_profile', v_has_profile,
    'has_invoice_range', v_has_invoice_range,
    'has_credit_note_range', v_has_credit_note_range,
    'is_ready', (v_has_profile and v_has_invoice_range and v_has_credit_note_range),
    'current_user_role', v_ctx ->> 'auth_actor_role',
    'current_employee_id', (v_ctx ->> 'auth_employee_id')::uuid
  );
end;
$$;

revoke all on function public.get_fiscal_setup_status(uuid, public.fiscal_env) from public;
grant execute on function public.get_fiscal_setup_status(uuid, public.fiscal_env) to authenticated, service_role;

-- Canonical RPC: set one active numbering range per document type and environment.

drop function if exists public.set_store_numbering_range_active(uuid, public.fiscal_env, bigint, text);

create or replace function public.set_store_numbering_range_active(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_factus_numbering_range_id bigint,
  p_document_type_code text
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_target public.store_numbering_ranges;
begin
  if p_store_id is null
     or p_environment is null
     or p_factus_numbering_range_id is null
     or p_document_type_code is null
     or btrim(p_document_type_code) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select *
    into v_target
  from public.store_numbering_ranges snr
  where snr.store_id = p_store_id
    and snr.environment = p_environment
    and snr.factus_numbering_range_id = p_factus_numbering_range_id
    and snr.document_type_code = btrim(p_document_type_code)
  limit 1;

  if not found then
    raise exception 'FISCAL_NUMBERING_RANGE_NOT_FOUND';
  end if;

  update public.store_numbering_ranges
  set
    is_active = false,
    updated_at = now()
  where store_id = p_store_id
    and environment = p_environment
    and document_type_code = btrim(p_document_type_code);

  update public.store_numbering_ranges
  set
    is_active = true,
    updated_at = now()
  where store_id = p_store_id
    and environment = p_environment
    and factus_numbering_range_id = p_factus_numbering_range_id
    and document_type_code = btrim(p_document_type_code)
  returning * into v_target;

  return json_build_object(
    'id', v_target.id,
    'store_id', v_target.store_id,
    'environment', v_target.environment,
    'factus_numbering_range_id', v_target.factus_numbering_range_id,
    'document_type_code', v_target.document_type_code,
    'is_active', v_target.is_active,
    'updated_at', v_target.updated_at
  );
end;
$$;

revoke all on function public.set_store_numbering_range_active(uuid, public.fiscal_env, bigint, text) from public;
grant execute on function public.set_store_numbering_range_active(uuid, public.fiscal_env, bigint, text) to authenticated, service_role;

commit;
