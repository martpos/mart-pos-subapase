-- Fix fiscal numbering-range resolution so drafts only use current valid ranges.
-- Also harden credit-note draft creation to require an enabled fiscal profile.

drop function if exists public.fiscal_get_active_numbering_range(uuid, public.fiscal_env, text, text);

create or replace function public.fiscal_get_active_numbering_range(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_document_type_code text,
  p_provider text
) returns public.store_numbering_ranges
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_row public.store_numbering_ranges;
begin
  if p_store_id is null or p_environment is null or p_document_type_code is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_row
  from public.store_numbering_ranges
  where store_id = p_store_id
    and provider = p_provider
    and environment = p_environment
    and document_type_code = btrim(p_document_type_code)
    and provider_numbering_range_id is not null
    and is_active = true
    and (valid_from is null or valid_from <= current_date)
    and (valid_until is null or valid_until >= current_date)
  order by updated_at desc, created_at desc
  limit 1;

  if not found then
    raise exception 'FISCAL_NUMBERING_RANGE_NOT_FOUND';
  end if;

  return v_row;
end;
$$;

revoke all on function public.fiscal_get_active_numbering_range(uuid, public.fiscal_env, text, text) from public;
grant execute on function public.fiscal_get_active_numbering_range(uuid, public.fiscal_env, text, text) to service_role;

drop function if exists public.get_fiscal_setup_status(uuid, public.fiscal_env, text);

create or replace function public.get_fiscal_setup_status(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_provider text
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_profile public.store_fiscal_profiles;
  v_invoice_doc_type text;
  v_credit_note_doc_type text;
  v_has_profile boolean := false;
  v_has_credentials boolean := false;
  v_has_invoice_range boolean := false;
  v_has_credit_note_range boolean := false;
begin
  if p_store_id is null or p_environment is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select *
    into v_profile
  from public.store_fiscal_profiles sfp
  where sfp.store_id = p_store_id
    and sfp.environment = p_environment
    and sfp.provider = p_provider
    and sfp.enabled = true
  limit 1;

  v_has_profile := found;

  v_invoice_doc_type     := coalesce(nullif(btrim(v_profile.country_fiscal_data->>'invoice_document_type_code'), ''), '21');
  v_credit_note_doc_type := coalesce(nullif(btrim(v_profile.country_fiscal_data->>'credit_note_document_type_code'), ''), '22');

  select exists(
    select 1
    from public.store_fiscal_provider_accounts sfc
    where sfc.store_id = p_store_id
      and sfc.environment = p_environment
      and sfc.provider = p_provider
      and sfc.is_active = true
  ) into v_has_credentials;

  select exists(
    select 1
    from public.store_numbering_ranges snr
    where snr.store_id = p_store_id
      and snr.environment = p_environment
      and snr.provider = p_provider
      and snr.document_type_code = v_invoice_doc_type
      and snr.provider_numbering_range_id is not null
      and snr.is_active = true
      and (snr.valid_from is null or snr.valid_from <= current_date)
      and (snr.valid_until is null or snr.valid_until >= current_date)
  ) into v_has_invoice_range;

  select exists(
    select 1
    from public.store_numbering_ranges snr
    where snr.store_id = p_store_id
      and snr.environment = p_environment
      and snr.provider = p_provider
      and snr.document_type_code = v_credit_note_doc_type
      and snr.provider_numbering_range_id is not null
      and snr.is_active = true
      and (snr.valid_from is null or snr.valid_from <= current_date)
      and (snr.valid_until is null or snr.valid_until >= current_date)
  ) into v_has_credit_note_range;

  return json_build_object(
    'store_id', p_store_id,
    'provider', p_provider,
    'environment', p_environment,
    'has_profile', v_has_profile,
    'has_credentials', v_has_credentials,
    'has_invoice_range', v_has_invoice_range,
    'has_credit_note_range', v_has_credit_note_range,
    'is_ready', (v_has_profile and v_has_credentials and v_has_invoice_range and v_has_credit_note_range),
    'current_user_role', v_ctx ->> 'auth_actor_role',
    'current_employee_id', (v_ctx ->> 'auth_employee_id')::uuid
  );
end;
$$;

revoke all on function public.get_fiscal_setup_status(uuid, public.fiscal_env, text) from public;
grant execute on function public.get_fiscal_setup_status(uuid, public.fiscal_env, text) to authenticated, service_role;

drop function if exists public.fiscal_create_credit_note_draft(uuid, uuid, text, public.fiscal_env, text);

create or replace function public.fiscal_create_credit_note_draft(
  p_store_id uuid,
  p_electronic_invoice_id uuid,
  p_correction_concept_code text,
  p_environment public.fiscal_env,
  p_provider text
) returns uuid
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_invoice public.electronic_invoices;
  v_profile public.store_fiscal_profiles;
  v_range public.store_numbering_ranges;
  v_note_id uuid;
  v_reference_code text;
  v_credit_note_doc_type text;
  v_customization_id text;
  v_idx integer := 0;
  r_item public.electronic_invoice_items;
begin
  if p_store_id is null
     or p_electronic_invoice_id is null
     or p_correction_concept_code is null
     or p_environment is null
     or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_invoice
  from public.electronic_invoices
  where id = p_electronic_invoice_id
    and store_id = p_store_id
    and provider = p_provider
    and environment = p_environment
  limit 1;

  if not found then
    raise exception 'FISCAL_INVOICE_NOT_FOUND';
  end if;

  if v_invoice.status <> 'validated' then
    raise exception 'FISCAL_INVOICE_NOT_VALIDATED';
  end if;

  select *
    into v_profile
  from public.store_fiscal_profiles
  where store_id = p_store_id
    and provider = p_provider
    and environment = p_environment
    and enabled = true
  limit 1;

  if not found then
    raise exception 'FISCAL_PROFILE_NOT_FOUND';
  end if;

  v_credit_note_doc_type := coalesce(nullif(btrim(v_profile.country_fiscal_data->>'credit_note_document_type_code'), ''), '22');
  v_customization_id     := coalesce(nullif(btrim(v_profile.country_fiscal_data->>'credit_note_customization_id'), ''), '20');

  v_range := public.fiscal_get_active_numbering_range(
    p_store_id,
    p_environment,
    v_credit_note_doc_type,
    p_provider
  );

  v_reference_code := 'NC-' || p_electronic_invoice_id::text || '-' || extract(epoch from now())::bigint::text;

  insert into public.electronic_credit_notes (
    store_id,
    electronic_invoice_id,
    provider,
    environment,
    status,
    provider_numbering_range_id,
    numbering_range_id,
    correction_concept_code,
    customization_id,
    bill_id,
    reference_code,
    payment_method_code,
    issue_date,
    customer_snapshot,
    company_snapshot,
    totals_snapshot
  )
  values (
    p_store_id,
    p_electronic_invoice_id,
    p_provider,
    p_environment,
    'draft',
    v_range.provider_numbering_range_id,
    v_range.provider_numbering_range_id,
    p_correction_concept_code,
    v_customization_id,
    v_invoice.provider_document_id,
    v_reference_code,
    coalesce(v_invoice.payment_method_code, '10'),
    current_date,
    v_invoice.customer_snapshot,
    v_invoice.company_snapshot,
    v_invoice.totals_snapshot
  )
  returning id into v_note_id;

  update public.electronic_credit_notes
  set provider_parent_document_id = v_invoice.provider_document_id
  where id = v_note_id;

  for r_item in
    select *
    from public.electronic_invoice_items
    where electronic_invoice_id = p_electronic_invoice_id
    order by line_index
  loop
    v_idx := v_idx + 1;

    insert into public.electronic_credit_note_items (
      electronic_credit_note_id,
      electronic_invoice_item_id,
      line_index,
      quantity,
      measure_unit_code,
      unit_measure_id,
      price,
      discount_rate,
      discount_amount,
      tax_rate,
      tax_amount,
      total_amount,
      description,
      code_reference,
      standard_code_id,
      standard_code,
      is_excluded,
      tribute_id,
      withholding_taxes,
      raw_payload
    )
    values (
      v_note_id,
      r_item.id,
      v_idx,
      r_item.quantity,
      r_item.measure_unit_code,
      r_item.unit_measure_id,
      r_item.price,
      r_item.discount_rate,
      r_item.discount_amount,
      r_item.tax_rate,
      r_item.tax_amount,
      r_item.total_amount,
      r_item.description,
      r_item.code_reference,
      r_item.standard_code_id,
      r_item.standard_code,
      r_item.is_excluded,
      r_item.tribute_id,
      r_item.withholding_taxes,
      r_item.raw_payload
    );
  end loop;

  perform public.log_fiscal_provider_event(
    p_store_id,
    v_invoice.provider,
    p_environment,
    'credit_note',
    v_note_id,
    'draft_created',
    null,
    null,
    null,
    null,
    jsonb_build_object('electronic_invoice_id', p_electronic_invoice_id)
  );

  return v_note_id;
end;
$$;

revoke all on function public.fiscal_create_credit_note_draft(uuid, uuid, text, public.fiscal_env, text) from public;
grant execute on function public.fiscal_create_credit_note_draft(uuid, uuid, text, public.fiscal_env, text) to service_role;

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
