-- Canonical RPC: bulk upsert store numbering ranges from a provider sync payload.

drop function if exists public.upsert_store_numbering_ranges(uuid, public.fiscal_env, jsonb, text);

create or replace function public.upsert_store_numbering_ranges(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_ranges jsonb,
  p_provider text
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_row jsonb;
  v_provider_range_id bigint;
  v_doc_type text;
  v_valid_from date;
  v_valid_until date;
  v_is_active boolean;
  v_inserted integer := 0;
  v_updated integer := 0;
  v_exists boolean;
begin
  if p_store_id is null or p_environment is null or p_ranges is null or jsonb_typeof(p_ranges) <> 'array' or p_provider is null then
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
    v_provider_range_id := coalesce(
      nullif(btrim(v_row ->> 'id'), '')::bigint,
      nullif(btrim(v_row ->> 'numbering_range_id'), '')::bigint,
      nullif(btrim(v_row ->> 'provider_numbering_range_id'), '')::bigint
    );

    v_doc_type := coalesce(
      nullif(btrim(v_row ->> 'document_type_code'), ''),
      nullif(btrim(v_row ->> 'document'), ''),
      nullif(btrim(v_row ->> 'document_type'), '')
    );

    if v_provider_range_id is null or v_doc_type is null then
      raise exception 'BAD_REQUEST';
    end if;

    v_valid_from := nullif(btrim(v_row ->> 'valid_from'), '')::date;
    v_valid_until := nullif(btrim(v_row ->> 'valid_until'), '')::date;
    v_is_active := coalesce(
      (v_row ->> 'is_active')::boolean,
      (
        (v_valid_from is null or v_valid_from <= current_date)
        and (v_valid_until is null or v_valid_until >= current_date)
      )
    );

    select exists(
      select 1
      from public.store_numbering_ranges snr
      where snr.store_id = p_store_id
        and snr.provider = p_provider
        and snr.environment = p_environment
        and snr.provider_numbering_range_id = v_provider_range_id
    )
    into v_exists;

    insert into public.store_numbering_ranges (
      store_id,
      provider,
      environment,
      provider_numbering_range_id,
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
      p_provider,
      p_environment,
      v_provider_range_id,
      v_doc_type,
      nullif(btrim(v_row ->> 'prefix'), ''),
      nullif(btrim(v_row ->> 'from_number'), '')::bigint,
      nullif(btrim(v_row ->> 'to_number'), '')::bigint,
      nullif(btrim(v_row ->> 'current_number'), '')::bigint,
      nullif(btrim(v_row ->> 'resolution_number'), ''),
      nullif(btrim(v_row ->> 'technical_key'), ''),
      v_valid_from,
      v_valid_until,
      v_is_active,
      v_row
    )
    on conflict (store_id, provider, environment, provider_numbering_range_id) do update
    set
      document_type_code = excluded.document_type_code,
      provider_numbering_range_id = excluded.provider_numbering_range_id,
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

revoke all on function public.upsert_store_numbering_ranges(uuid, public.fiscal_env, jsonb, text) from public;
grant execute on function public.upsert_store_numbering_ranges(uuid, public.fiscal_env, jsonb, text) to authenticated, service_role;
