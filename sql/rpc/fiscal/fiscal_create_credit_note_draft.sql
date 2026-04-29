-- Canonical RPC: create credit-note draft from a validated invoice.
-- document_type_code and customization_id are read from store_fiscal_profiles.country_fiscal_data
-- with Colombia (CO) fallbacks so existing profiles work without changes.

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
