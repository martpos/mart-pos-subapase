-- Multi-country fiscal foundation:
-- 1. fiscal_provider enum → text (open to any provider string)
-- 2. electronic_invoices.cufe → fiscal_uid
-- 3. electronic_credit_notes.cude → fiscal_uid
-- 4. country_code added to fe_tributes, fe_reference_codes, fe_measure_units
-- 5. Hardcoded CO defaults parametrized via country_fiscal_data on store_fiscal_profiles

-- ─── Step 1: drop all functions that reference fiscal_provider or cufe ───────

drop function if exists public.get_public_sale_by_number_or_cufe(text);
drop function if exists public.clear_store_fiscal_provider_account(uuid, public.fiscal_provider, public.fiscal_env);
drop function if exists public.clear_store_provider_token(uuid, public.fiscal_provider, public.fiscal_env);
drop function if exists public.create_store_fiscal_profile(uuid, public.fiscal_env, public.fiscal_provider, text, text, text, text, text, text, text, jsonb, boolean, boolean, boolean, jsonb);
drop function if exists public.fiscal_create_invoice_draft(uuid, uuid, public.fiscal_env, public.fiscal_provider);
drop function if exists public.fiscal_create_credit_note_draft(uuid, uuid, text, public.fiscal_env, public.fiscal_provider);
drop function if exists public.fiscal_get_active_numbering_range(uuid, public.fiscal_env, text, public.fiscal_provider);
drop function if exists public.fiscal_mark_invoice_submitted(uuid, jsonb);
drop function if exists public.fiscal_mark_invoice_validated(uuid, jsonb, bigint, text, text, text, text);
drop function if exists public.fiscal_mark_invoice_failed(uuid, text, text, jsonb);
drop function if exists public.fiscal_mark_credit_note_submitted(uuid, jsonb);
drop function if exists public.fiscal_mark_credit_note_validated(uuid, jsonb, bigint, text, text, text, text);
drop function if exists public.fiscal_mark_credit_note_failed(uuid, text, text, jsonb);
drop function if exists public.get_fiscal_setup_status(uuid, public.fiscal_env, public.fiscal_provider);
drop function if exists public.get_store_fiscal_profile(uuid, public.fiscal_env, public.fiscal_provider);
drop function if exists public.get_store_numbering_ranges(uuid, public.fiscal_env, text, boolean, public.fiscal_provider, integer, integer);
drop function if exists public.get_store_provider_token(uuid, public.fiscal_provider, public.fiscal_env);
drop function if exists public.get_store_fiscal_provider_account(uuid, public.fiscal_provider, public.fiscal_env);
drop function if exists public.set_store_fiscal_provider_account(uuid, public.fiscal_provider, public.fiscal_env, jsonb, jsonb, boolean);
drop function if exists public.set_store_numbering_range_active(uuid, public.fiscal_env, bigint, text, public.fiscal_provider);
drop function if exists public.set_store_fiscal_profile_data(uuid, public.fiscal_env, public.fiscal_provider, text, text, text, text, text, text, text, jsonb, boolean, boolean, boolean, jsonb);
drop function if exists public.upsert_store_numbering_ranges(uuid, public.fiscal_env, jsonb, public.fiscal_provider);
drop function if exists public.upsert_store_provider_token(uuid, public.fiscal_provider, public.fiscal_env, text, text, timestamptz, jsonb);
drop function if exists public.resolve_store_fiscal_provider_context(uuid, public.fiscal_env, public.fiscal_provider);
drop function if exists public.get_electronic_invoices(uuid, public.fiscal_env, public.fiscal_doc_status, uuid, text, timestamptz, timestamptz, integer, integer);
drop function if exists public.log_fiscal_provider_event(uuid, public.fiscal_provider, public.fiscal_env, text, uuid, text, jsonb, jsonb, text, text, jsonb);

-- ─── Step 2: convert fiscal_provider enum → text ────────────────────────────

alter table public.store_fiscal_profiles alter column provider type text using provider::text;
alter table public.store_numbering_ranges alter column provider type text using provider::text;
alter table public.electronic_invoices alter column provider type text using provider::text;
alter table public.electronic_credit_notes alter column provider type text using provider::text;
alter table public.fiscal_provider_tokens alter column provider type text using provider::text;
alter table public.store_fiscal_provider_accounts alter column provider type text using provider::text;
alter table public.fiscal_provider_logs alter column provider type text using provider::text;

alter table public.store_fiscal_profiles
  add constraint store_fiscal_profiles_provider_not_empty check (btrim(provider) <> '');
alter table public.store_numbering_ranges
  add constraint store_numbering_ranges_provider_not_empty check (btrim(provider) <> '');
alter table public.electronic_invoices
  add constraint electronic_invoices_provider_not_empty check (btrim(provider) <> '');
alter table public.electronic_credit_notes
  add constraint electronic_credit_notes_provider_not_empty check (btrim(provider) <> '');
alter table public.fiscal_provider_tokens
  add constraint fiscal_provider_tokens_provider_not_empty check (btrim(provider) <> '');
alter table public.store_fiscal_provider_accounts
  add constraint store_fiscal_provider_accounts_provider_not_empty check (btrim(provider) <> '');
alter table public.fiscal_provider_logs
  add constraint fiscal_provider_logs_provider_not_empty check (btrim(provider) <> '');

drop type if exists public.fiscal_provider;

-- ─── Step 3: rename country-specific identifier fields ───────────────────────

alter table public.electronic_invoices rename column cufe to fiscal_uid;
alter table public.electronic_credit_notes rename column cude to fiscal_uid;

-- ─── Step 4: drop unused catalog tables ──────────────────────────────────────

drop table if exists public.fe_tributes cascade;
drop table if exists public.fe_reference_codes cascade;
drop table if exists public.fe_measure_units cascade;

-- ─── Step 5: recreate all functions ─────────────────────────────────────────

create or replace function public.log_fiscal_provider_event(
  p_store_id uuid,
  p_provider text,
  p_environment public.fiscal_env,
  p_document_type text,
  p_document_id uuid,
  p_event_type text,
  p_request_payload jsonb default null,
  p_response_payload jsonb default null,
  p_error_code text default null,
  p_error_message text default null,
  p_metadata jsonb default '{}'::jsonb
) returns void
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
begin
  if p_store_id is null
     or p_provider is null
     or p_environment is null
     or p_event_type is null
     or btrim(p_event_type) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_metadata is not null and jsonb_typeof(p_metadata) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  insert into public.fiscal_provider_logs (
    store_id, provider, environment, document_type, document_id,
    event_type, request_payload, response_payload, error_code, error_message, metadata
  )
  values (
    p_store_id,
    p_provider,
    p_environment,
    nullif(btrim(p_document_type), ''),
    p_document_id,
    btrim(p_event_type),
    p_request_payload,
    p_response_payload,
    nullif(btrim(p_error_code), ''),
    nullif(btrim(p_error_message), ''),
    coalesce(p_metadata, '{}'::jsonb)
  );
end;
$$;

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
    and document_type_code = p_document_type_code
    and is_active = true
  order by valid_until nulls last, created_at desc
  limit 1;

  if not found then
    raise exception 'FISCAL_NUMBERING_RANGE_NOT_FOUND';
  end if;

  return v_row;
end;
$$;

revoke all on function public.fiscal_get_active_numbering_range(uuid, public.fiscal_env, text, text) from public;
grant execute on function public.fiscal_get_active_numbering_range(uuid, public.fiscal_env, text, text) to service_role;

create or replace function public.clear_store_provider_token(
  p_store_id uuid,
  p_provider text,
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

revoke all on function public.clear_store_provider_token(uuid, text, public.fiscal_env) from public;
grant execute on function public.clear_store_provider_token(uuid, text, public.fiscal_env) to service_role;

create or replace function public.clear_store_fiscal_provider_account(
  p_store_id uuid,
  p_provider text,
  p_environment public.fiscal_env
) returns void
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
begin
  if p_store_id is null or p_provider is null or p_environment is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  delete from public.store_fiscal_provider_accounts
  where store_id = p_store_id
    and provider = p_provider
    and environment = p_environment;

  perform public.clear_store_provider_token(p_store_id, p_provider, p_environment);
end;
$$;

revoke all on function public.clear_store_fiscal_provider_account(uuid, text, public.fiscal_env) from public;
grant execute on function public.clear_store_fiscal_provider_account(uuid, text, public.fiscal_env) to authenticated, service_role;

create or replace function public.create_store_fiscal_profile(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_provider text,
  p_country_code text,
  p_legal_name text,
  p_tax_id text,
  p_address text,
  p_commercial_name text default null,
  p_email text default null,
  p_phone text default null,
  p_country_fiscal_data jsonb default '{}'::jsonb,
  p_enabled boolean default true,
  p_sandbox_enabled boolean default true,
  p_production_enabled boolean default false,
  p_settings jsonb default '{}'::jsonb
) returns public.store_fiscal_profiles
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_new public.store_fiscal_profiles;
begin
  if p_store_id is null
     or p_provider is null
     or btrim(p_provider) = ''
     or p_environment is null
     or p_country_code is null
     or btrim(p_country_code) = ''
     or p_legal_name is null
     or btrim(p_legal_name) = ''
     or p_tax_id is null
     or btrim(p_tax_id) = ''
     or p_address is null
     or btrim(p_address) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_settings is not null and jsonb_typeof(p_settings) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_country_fiscal_data is not null and jsonb_typeof(p_country_fiscal_data) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  if exists (
    select 1
    from public.store_fiscal_profiles sfp
    where sfp.store_id = p_store_id
      and sfp.provider = p_provider
      and sfp.environment = p_environment
  ) then
    raise exception 'FISCAL_PROFILE_ALREADY_EXISTS';
  end if;

  insert into public.store_fiscal_profiles (
    store_id,
    provider,
    country_code,
    environment,
    legal_name,
    commercial_name,
    tax_id,
    country_fiscal_data,
    email,
    phone,
    address,
    enabled,
    sandbox_enabled,
    production_enabled,
    settings
  )
  values (
    p_store_id,
    btrim(p_provider),
    upper(btrim(p_country_code)),
    p_environment,
    btrim(p_legal_name),
    nullif(btrim(p_commercial_name), ''),
    btrim(p_tax_id),
    coalesce(p_country_fiscal_data, '{}'::jsonb),
    nullif(btrim(p_email), ''),
    nullif(btrim(p_phone), ''),
    btrim(p_address),
    coalesce(p_enabled, true),
    coalesce(p_sandbox_enabled, true),
    coalesce(p_production_enabled, false),
    coalesce(p_settings, '{}'::jsonb)
  )
  returning * into v_new;

  return v_new;
end;
$$;

revoke all on function public.create_store_fiscal_profile(uuid, public.fiscal_env, text, text, text, text, text, text, text, text, jsonb, boolean, boolean, boolean, jsonb) from public;
grant execute on function public.create_store_fiscal_profile(uuid, public.fiscal_env, text, text, text, text, text, text, text, text, jsonb, boolean, boolean, boolean, jsonb) to authenticated, service_role;

create or replace function public.fiscal_create_invoice_draft(
  p_store_id uuid,
  p_sale_id uuid,
  p_environment public.fiscal_env,
  p_provider text
) returns uuid
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_sale public.sales;
  v_customer public.customers;
  v_profile public.store_fiscal_profiles;
  v_range public.store_numbering_ranges;
  v_invoice_id uuid;
  v_reference_code text;
  v_idx integer := 0;
  v_line_extension_amount numeric(14,4);
  v_total_amount numeric(14,4);
  v_invoice_doc_type text;
  v_document_code text;
  v_operation_type text;
  v_payment_form text;
  v_payment_method_code text;
  v_tax_tribute_id integer;
  v_default_tribute_id integer;
  r_item record;
begin
  if p_store_id is null or p_sale_id is null or p_environment is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select s.*
    into v_sale
  from public.sales s
  where s.id = p_sale_id
    and s.store_id = p_store_id
    and s.environment = p_environment
  limit 1;

  if not found then
    raise exception 'FISCAL_SALE_NOT_FOUND';
  end if;

  if exists (
    select 1
    from public.electronic_invoices ei
    where ei.sale_id = p_sale_id
  ) then
    raise exception 'FISCAL_INVOICE_ALREADY_EXISTS_FOR_SALE';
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

  if v_sale.customer_id is not null then
    select *
      into v_customer
    from public.customers c
    where c.id = v_sale.customer_id
      and c.store_id = p_store_id
      and c.environment = p_environment
    limit 1;
  end if;

  v_invoice_doc_type    := coalesce(nullif(btrim(v_profile.country_fiscal_data->>'invoice_document_type_code'), ''), '21');
  v_document_code       := coalesce(nullif(btrim(v_profile.country_fiscal_data->>'invoice_document_code'), ''), '01');
  v_operation_type      := coalesce(nullif(btrim(v_profile.country_fiscal_data->>'default_operation_type'), ''), '10');
  v_payment_form        := coalesce(nullif(btrim(v_profile.country_fiscal_data->>'default_payment_form'), ''), '1');
  v_payment_method_code := coalesce(nullif(btrim(v_profile.country_fiscal_data->>'default_payment_method_code'), ''), '10');
  v_tax_tribute_id      := coalesce((v_profile.country_fiscal_data->>'tax_tribute_id')::integer, 18);
  v_default_tribute_id  := coalesce((v_profile.country_fiscal_data->>'default_tribute_id')::integer, 21);

  v_range := public.fiscal_get_active_numbering_range(
    p_store_id,
    p_environment,
    v_invoice_doc_type,
    p_provider
  );

  v_reference_code := 'SALE-' || p_sale_id::text;

  insert into public.electronic_invoices (
    store_id,
    sale_id,
    sale_number,
    provider,
    environment,
    status,
    provider_numbering_range_id,
    numbering_range_id,
    document_code,
    operation_type,
    reference_code,
    issue_date,
    payment_form,
    payment_method_code,
    customer_snapshot,
    company_snapshot,
    totals_snapshot,
    sale_snapshot
  )
  values (
    p_store_id,
    p_sale_id,
    v_sale.invoice_id,
    p_provider,
    p_environment,
    'draft',
    v_range.provider_numbering_range_id,
    v_range.provider_numbering_range_id,
    v_document_code,
    v_operation_type,
    v_reference_code,
    current_date,
    v_payment_form,
    v_payment_method_code,
    jsonb_build_object(
      'id', v_customer.id,
      'country_code', coalesce(v_customer.country_code, v_profile.country_code),
      'tax_id', coalesce(v_customer.tax_id, '222222222222'),
      'company', coalesce(v_customer.legal_name, v_customer.full_name, ''),
      'trade_name', coalesce(v_customer.trade_name, ''),
      'legal_name', coalesce(v_customer.legal_name, v_customer.full_name, 'Consumidor final'),
      'full_name', coalesce(v_customer.full_name, v_customer.legal_name, 'Consumidor final'),
      'address', coalesce(v_customer.address, v_profile.address, 'NA'),
      'email', coalesce(v_customer.billing_email, v_customer.email, v_profile.email, 'na@example.com'),
      'phone', coalesce(v_customer.billing_phone, v_customer.phone, v_profile.phone, '0000000000'),
      'country_fiscal_data', coalesce(v_customer.country_fiscal_data, '{}'::jsonb)
    ),
    jsonb_build_object(
      'store_id', v_profile.store_id,
      'country_code', v_profile.country_code,
      'legal_name', v_profile.legal_name,
      'commercial_name', v_profile.commercial_name,
      'tax_id', v_profile.tax_id,
      'country_fiscal_data', v_profile.country_fiscal_data,
      'email', v_profile.email,
      'phone', v_profile.phone,
      'address', v_profile.address,
      'settings', v_profile.settings
    ),
    jsonb_build_object(
      'subtotal', v_sale.subtotal,
      'tax_total', v_sale.tax_total,
      'discount_total', v_sale.discount_total,
      'total', v_sale.grand_total
    ),
    to_jsonb(v_sale)
  )
  returning id into v_invoice_id;

  for r_item in
    select
      si.*,
      p.name as product_name,
      p.sku as product_sku,
      p.tax as product_tax
    from public.sale_items si
    left join public.products p
      on p.id = si.product_id
     and p.environment = p_environment
    where si.sale_id = p_sale_id
      and si.environment = p_environment
    order by si.created_at, si.id
  loop
    v_idx := v_idx + 1;

    v_line_extension_amount := (r_item.quantity * r_item.unit_price) - coalesce(r_item.discount_amount, 0);
    v_total_amount := v_line_extension_amount + coalesce(r_item.tax_amount, 0);

    if nullif(btrim(r_item.measure_unit_code), '') is null then
      raise exception 'FISCAL_MEASURE_UNIT_CODE_MISSING';
    end if;

    if r_item.unit_measure_id is null then
      raise exception 'FISCAL_UNIT_MEASURE_ID_MISSING';
    end if;

    insert into public.electronic_invoice_items (
      electronic_invoice_id,
      sale_item_id,
      product_id,
      line_index,
      quantity,
      measure_unit_code,
      unit_measure_id,
      price,
      discount_rate,
      discount_amount,
      tax_rate,
      tax_amount,
      line_extension_amount,
      total_amount,
      description,
      code_reference,
      standard_code_id,
      standard_code,
      is_excluded,
      tribute_id,
      raw_payload
    )
    values (
      v_invoice_id,
      r_item.id,
      r_item.product_id,
      v_idx,
      r_item.quantity,
      r_item.measure_unit_code,
      r_item.unit_measure_id,
      r_item.unit_price,
      0,
      coalesce(r_item.discount_amount, 0),
      coalesce(r_item.product_tax, 0),
      coalesce(r_item.tax_amount, 0),
      coalesce(v_line_extension_amount, 0),
      coalesce(v_total_amount, 0),
      coalesce(r_item.name, r_item.product_name, 'Item'),
      coalesce(r_item.product_sku, 'SKU-' || v_idx::text),
      1,
      null,
      false,
      case when coalesce(r_item.tax_amount, 0) > 0 then v_tax_tribute_id else v_default_tribute_id end,
      to_jsonb(r_item)
    );
  end loop;

  insert into public.electronic_invoice_events (
    electronic_invoice_id,
    event_type,
    status_before,
    status_after,
    message
  )
  values (
    v_invoice_id,
    'draft_created',
    null,
    'draft',
    'Invoice draft created from sale'
  );

  perform public.log_fiscal_provider_event(
    p_store_id,
    p_provider,
    p_environment,
    'invoice',
    v_invoice_id,
    'draft_created',
    null,
    null,
    null,
    null,
    jsonb_build_object('sale_id', p_sale_id)
  );

  return v_invoice_id;
end;
$$;

revoke all on function public.fiscal_create_invoice_draft(uuid, uuid, public.fiscal_env, text) from public;
grant execute on function public.fiscal_create_invoice_draft(uuid, uuid, public.fiscal_env, text) to service_role;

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

create or replace function public.fiscal_mark_invoice_submitted(
  p_invoice_id uuid,
  p_request_payload jsonb
) returns void
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_prev public.fiscal_doc_status;
  v_store_id uuid;
  v_provider text;
  v_environment public.fiscal_env;
begin
  if p_invoice_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select status, store_id, provider, environment
    into v_prev, v_store_id, v_provider, v_environment
  from public.electronic_invoices
  where id = p_invoice_id
  limit 1;

  if not found then
    raise exception 'FISCAL_INVOICE_NOT_FOUND';
  end if;

  update public.electronic_invoices
  set
    status = 'submitted',
    request_payload = p_request_payload,
    attempt_count = attempt_count + 1,
    last_attempt_at = now()
  where id = p_invoice_id;

  insert into public.electronic_invoice_events (
    electronic_invoice_id,
    event_type,
    status_before,
    status_after,
    request_payload,
    message
  )
  values (
    p_invoice_id,
    'submitted_to_provider',
    v_prev,
    'submitted',
    p_request_payload,
    'Invoice submitted to provider'
  );

  perform public.log_fiscal_provider_event(
    v_store_id,
    v_provider,
    v_environment,
    'invoice',
    p_invoice_id,
    'submitted',
    p_request_payload,
    null,
    null,
    null,
    '{}'::jsonb
  );
end;
$$;

revoke all on function public.fiscal_mark_invoice_submitted(uuid, jsonb) from public;
grant execute on function public.fiscal_mark_invoice_submitted(uuid, jsonb) to service_role;

create or replace function public.fiscal_mark_invoice_validated(
  p_invoice_id uuid,
  p_response_payload jsonb,
  p_provider_document_id bigint,
  p_invoice_number text,
  p_fiscal_uid text,
  p_pdf_url text default null,
  p_xml_url text default null
) returns void
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_prev public.fiscal_doc_status;
  v_store_id uuid;
  v_provider text;
  v_environment public.fiscal_env;
begin
  if p_invoice_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select status, store_id, provider, environment
    into v_prev, v_store_id, v_provider, v_environment
  from public.electronic_invoices
  where id = p_invoice_id
  limit 1;

  if not found then
    raise exception 'FISCAL_INVOICE_NOT_FOUND';
  end if;

  update public.electronic_invoices
  set
    status = 'validated',
    response_payload = p_response_payload,
    provider_document_id = p_provider_document_id,
    invoice_number = p_invoice_number,
    fiscal_uid = p_fiscal_uid,
    pdf_url = coalesce(p_pdf_url, pdf_url),
    xml_url = coalesce(p_xml_url, xml_url),
    validated_at = now(),
    issue_date = coalesce(issue_date, current_date),
    error_code = null,
    error_message = null
  where id = p_invoice_id;

  insert into public.electronic_invoice_events (
    electronic_invoice_id,
    event_type,
    status_before,
    status_after,
    response_payload,
    message
  )
  values (
    p_invoice_id,
    'validated_by_provider',
    v_prev,
    'validated',
    p_response_payload,
    'Invoice validated'
  );

  perform public.log_fiscal_provider_event(
    v_store_id,
    v_provider,
    v_environment,
    'invoice',
    p_invoice_id,
    'validated',
    null,
    p_response_payload,
    null,
    null,
    jsonb_build_object('provider_document_id', p_provider_document_id)
  );
end;
$$;

revoke all on function public.fiscal_mark_invoice_validated(uuid, jsonb, bigint, text, text, text, text) from public;
grant execute on function public.fiscal_mark_invoice_validated(uuid, jsonb, bigint, text, text, text, text) to service_role;

create or replace function public.fiscal_mark_invoice_failed(
  p_invoice_id uuid,
  p_error_code text,
  p_error_message text,
  p_response_payload jsonb default null
) returns void
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_prev public.fiscal_doc_status;
  v_store_id uuid;
  v_provider text;
  v_environment public.fiscal_env;
begin
  if p_invoice_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select status, store_id, provider, environment
    into v_prev, v_store_id, v_provider, v_environment
  from public.electronic_invoices
  where id = p_invoice_id
  limit 1;

  if not found then
    raise exception 'FISCAL_INVOICE_NOT_FOUND';
  end if;

  update public.electronic_invoices
  set
    status = 'failed',
    error_code = p_error_code,
    error_message = p_error_message,
    response_payload = coalesce(p_response_payload, response_payload)
  where id = p_invoice_id;

  insert into public.electronic_invoice_events (
    electronic_invoice_id,
    event_type,
    status_before,
    status_after,
    response_payload,
    message
  )
  values (
    p_invoice_id,
    'provider_error',
    v_prev,
    'failed',
    p_response_payload,
    p_error_message
  );

  perform public.log_fiscal_provider_event(
    v_store_id,
    v_provider,
    v_environment,
    'invoice',
    p_invoice_id,
    'failed',
    null,
    p_response_payload,
    p_error_code,
    p_error_message,
    '{}'::jsonb
  );
end;
$$;

revoke all on function public.fiscal_mark_invoice_failed(uuid, text, text, jsonb) from public;
grant execute on function public.fiscal_mark_invoice_failed(uuid, text, text, jsonb) to service_role;

create or replace function public.fiscal_mark_credit_note_submitted(
  p_credit_note_id uuid,
  p_request_payload jsonb
) returns void
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_store_id uuid;
  v_provider text;
  v_environment public.fiscal_env;
begin
  if p_credit_note_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select store_id, provider, environment
    into v_store_id, v_provider, v_environment
  from public.electronic_credit_notes
  where id = p_credit_note_id
  limit 1;

  update public.electronic_credit_notes
  set
    status = 'submitted',
    request_payload = p_request_payload,
    attempt_count = attempt_count + 1,
    last_attempt_at = now()
  where id = p_credit_note_id;

  if not found then
    raise exception 'FISCAL_CREDIT_NOTE_NOT_FOUND';
  end if;

  perform public.log_fiscal_provider_event(
    v_store_id,
    v_provider,
    v_environment,
    'credit_note',
    p_credit_note_id,
    'submitted',
    p_request_payload,
    null,
    null,
    null,
    '{}'::jsonb
  );
end;
$$;

revoke all on function public.fiscal_mark_credit_note_submitted(uuid, jsonb) from public;
grant execute on function public.fiscal_mark_credit_note_submitted(uuid, jsonb) to service_role;

create or replace function public.fiscal_mark_credit_note_validated(
  p_credit_note_id uuid,
  p_response_payload jsonb,
  p_provider_credit_note_id bigint,
  p_credit_note_number text,
  p_fiscal_uid text,
  p_pdf_url text default null,
  p_xml_url text default null
) returns void
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_store_id uuid;
  v_provider text;
  v_environment public.fiscal_env;
begin
  if p_credit_note_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select store_id, provider, environment
    into v_store_id, v_provider, v_environment
  from public.electronic_credit_notes
  where id = p_credit_note_id
  limit 1;

  update public.electronic_credit_notes
  set
    status = 'validated',
    response_payload = p_response_payload,
    provider_credit_note_id = p_provider_credit_note_id,
    credit_note_number = p_credit_note_number,
    fiscal_uid = p_fiscal_uid,
    pdf_url = coalesce(p_pdf_url, pdf_url),
    xml_url = coalesce(p_xml_url, xml_url),
    validated_at = now(),
    error_code = null,
    error_message = null
  where id = p_credit_note_id;

  if not found then
    raise exception 'FISCAL_CREDIT_NOTE_NOT_FOUND';
  end if;

  perform public.log_fiscal_provider_event(
    v_store_id,
    v_provider,
    v_environment,
    'credit_note',
    p_credit_note_id,
    'validated',
    null,
    p_response_payload,
    null,
    null,
    jsonb_build_object('provider_credit_note_id', p_provider_credit_note_id)
  );
end;
$$;

revoke all on function public.fiscal_mark_credit_note_validated(uuid, jsonb, bigint, text, text, text, text) from public;
grant execute on function public.fiscal_mark_credit_note_validated(uuid, jsonb, bigint, text, text, text, text) to service_role;

create or replace function public.fiscal_mark_credit_note_failed(
  p_credit_note_id uuid,
  p_error_code text,
  p_error_message text,
  p_response_payload jsonb default null
) returns void
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_store_id uuid;
  v_provider text;
  v_environment public.fiscal_env;
begin
  if p_credit_note_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select store_id, provider, environment
    into v_store_id, v_provider, v_environment
  from public.electronic_credit_notes
  where id = p_credit_note_id
  limit 1;

  update public.electronic_credit_notes
  set
    status = 'failed',
    error_code = p_error_code,
    error_message = p_error_message,
    response_payload = coalesce(p_response_payload, response_payload)
  where id = p_credit_note_id;

  if not found then
    raise exception 'FISCAL_CREDIT_NOTE_NOT_FOUND';
  end if;

  perform public.log_fiscal_provider_event(
    v_store_id,
    v_provider,
    v_environment,
    'credit_note',
    p_credit_note_id,
    'failed',
    null,
    p_response_payload,
    p_error_code,
    p_error_message,
    '{}'::jsonb
  );
end;
$$;

revoke all on function public.fiscal_mark_credit_note_failed(uuid, text, text, jsonb) from public;
grant execute on function public.fiscal_mark_credit_note_failed(uuid, text, text, jsonb) to service_role;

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

  v_invoice_doc_type    := coalesce(nullif(btrim(v_profile.country_fiscal_data->>'invoice_document_type_code'), ''), '21');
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
      and snr.is_active = true
  ) into v_has_invoice_range;

  select exists(
    select 1
    from public.store_numbering_ranges snr
    where snr.store_id = p_store_id
      and snr.environment = p_environment
      and snr.provider = p_provider
      and snr.document_type_code = v_credit_note_doc_type
      and snr.is_active = true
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

create or replace function public.get_store_fiscal_profile(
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
  limit 1;

  if not found then
    return json_build_object(
      'store_id', p_store_id,
      'provider', p_provider,
      'environment', p_environment,
      'exists', false,
      'current_user_role', v_ctx ->> 'auth_actor_role',
      'current_employee_id', (v_ctx ->> 'auth_employee_id')::uuid
    );
  end if;

  return json_build_object(
    'id', v_profile.id,
    'store_id', v_profile.store_id,
    'provider', v_profile.provider,
    'country_code', v_profile.country_code,
    'environment', v_profile.environment,
    'legal_name', v_profile.legal_name,
    'commercial_name', v_profile.commercial_name,
    'tax_id', v_profile.tax_id,
    'country_fiscal_data', v_profile.country_fiscal_data,
    'email', v_profile.email,
    'phone', v_profile.phone,
    'address', v_profile.address,
    'enabled', v_profile.enabled,
    'sandbox_enabled', v_profile.sandbox_enabled,
    'production_enabled', v_profile.production_enabled,
    'settings', v_profile.settings,
    'created_at', v_profile.created_at,
    'updated_at', v_profile.updated_at,
    'exists', true,
    'current_user_role', v_ctx ->> 'auth_actor_role',
    'current_employee_id', (v_ctx ->> 'auth_employee_id')::uuid
  );
end;
$$;

revoke all on function public.get_store_fiscal_profile(uuid, public.fiscal_env, text) from public;
grant execute on function public.get_store_fiscal_profile(uuid, public.fiscal_env, text) to authenticated, service_role;

create or replace function public.get_store_numbering_ranges(
  p_store_id uuid,
  p_environment public.fiscal_env default null,
  p_document_type_code text default null,
  p_is_active boolean default null,
  p_provider text default null,
  p_limit integer default 100,
  p_offset integer default 0
) returns table(
  id uuid,
  store_id uuid,
  provider text,
  environment public.fiscal_env,
  provider_numbering_range_id bigint,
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
  if p_store_id is null or p_provider is null or coalesce(p_limit, 0) <= 0 or coalesce(p_offset, -1) < 0 then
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
    snr.provider,
    snr.environment,
    snr.provider_numbering_range_id,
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
    and snr.provider = p_provider
    and (p_environment is null or snr.environment = p_environment)
    and (p_document_type_code is null or snr.document_type_code = p_document_type_code)
    and (p_is_active is null or snr.is_active = p_is_active)
  order by snr.updated_at desc, snr.created_at desc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_store_numbering_ranges(uuid, public.fiscal_env, text, boolean, text, integer, integer) from public;
grant execute on function public.get_store_numbering_ranges(uuid, public.fiscal_env, text, boolean, text, integer, integer) to authenticated, service_role;

create or replace function public.get_store_provider_token(
  p_store_id uuid,
  p_provider text,
  p_environment public.fiscal_env
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_row public.fiscal_provider_tokens;
begin
  if p_store_id is null or p_provider is null or p_environment is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_row
  from public.fiscal_provider_tokens t
  where t.store_id = p_store_id
    and t.provider = p_provider
    and t.environment = p_environment
  limit 1;

  if not found then
    return json_build_object(
      'store_id', p_store_id,
      'provider', p_provider,
      'environment', p_environment,
      'exists', false
    );
  end if;

  return json_build_object(
    'id', v_row.id,
    'store_id', v_row.store_id,
    'provider', v_row.provider,
    'environment', v_row.environment,
    'access_token', v_row.access_token,
    'refresh_token', v_row.refresh_token,
    'expires_at', v_row.expires_at,
    'raw_data', v_row.raw_data,
    'updated_at', v_row.updated_at,
    'exists', true
  );
end;
$$;

revoke all on function public.get_store_provider_token(uuid, text, public.fiscal_env) from public;
grant execute on function public.get_store_provider_token(uuid, text, public.fiscal_env) to service_role;

create or replace function public.get_store_fiscal_provider_account(
  p_store_id uuid,
  p_provider text,
  p_environment public.fiscal_env
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_row public.store_fiscal_provider_accounts;
begin
  if p_store_id is null or p_provider is null or p_environment is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select *
    into v_row
  from public.store_fiscal_provider_accounts sfa
  where sfa.store_id = p_store_id
    and sfa.provider = p_provider
    and sfa.environment = p_environment
  limit 1;

  if not found then
    return json_build_object(
      'store_id', p_store_id,
      'provider', p_provider,
      'environment', p_environment,
      'exists', false,
      'is_active', false,
      'has_credentials', false,
      'credential_keys', '[]'::jsonb,
      'current_user_role', v_ctx ->> 'auth_actor_role',
      'current_employee_id', (v_ctx ->> 'auth_employee_id')::uuid
    );
  end if;

  return json_build_object(
    'id', v_row.id,
    'store_id', v_row.store_id,
    'provider', v_row.provider,
    'environment', v_row.environment,
    'exists', true,
    'is_active', v_row.is_active,
    'account_status', v_row.account_status,
    'credential_keys', (
      select coalesce(jsonb_agg(key order by key), '[]'::jsonb)
      from jsonb_object_keys(v_row.credential_data) key
    ),
    'has_credentials', (v_row.credential_data <> '{}'::jsonb),
    'last_validated_at', v_row.last_validated_at,
    'last_error_code', v_row.last_error_code,
    'last_error_message', v_row.last_error_message,
    'technical_metadata', v_row.technical_metadata,
    'created_at', v_row.created_at,
    'updated_at', v_row.updated_at,
    'current_user_role', v_ctx ->> 'auth_actor_role',
    'current_employee_id', (v_ctx ->> 'auth_employee_id')::uuid
  );
end;
$$;

revoke all on function public.get_store_fiscal_provider_account(uuid, text, public.fiscal_env) from public;
grant execute on function public.get_store_fiscal_provider_account(uuid, text, public.fiscal_env) to authenticated, service_role;

create or replace function public.set_store_fiscal_provider_account(
  p_store_id uuid,
  p_provider text,
  p_environment public.fiscal_env,
  p_credential_data jsonb,
  p_technical_metadata jsonb default '{}'::jsonb,
  p_is_active boolean default true
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_row public.store_fiscal_provider_accounts;
begin
  if p_store_id is null
     or p_provider is null
     or p_environment is null
     or p_credential_data is null then
    raise exception 'BAD_REQUEST';
  end if;

  if jsonb_typeof(p_credential_data) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_technical_metadata is not null and jsonb_typeof(p_technical_metadata) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  insert into public.store_fiscal_provider_accounts (
    store_id, provider, environment, credential_data, technical_metadata,
    account_status, is_active, last_validated_at, last_error_code, last_error_message
  )
  values (
    p_store_id, p_provider, p_environment, p_credential_data,
    coalesce(p_technical_metadata, '{}'::jsonb),
    case when coalesce(p_is_active, true) then 'active' else 'inactive' end,
    coalesce(p_is_active, true), null, null, null
  )
  on conflict (store_id, provider, environment) do update
  set
    credential_data = excluded.credential_data,
    technical_metadata = excluded.technical_metadata,
    account_status = excluded.account_status,
    is_active = excluded.is_active,
    last_error_code = null,
    last_error_message = null,
    updated_at = now()
  returning * into v_row;

  return json_build_object(
    'id', v_row.id,
    'store_id', v_row.store_id,
    'provider', v_row.provider,
    'environment', v_row.environment,
    'exists', true,
    'is_active', v_row.is_active,
    'account_status', v_row.account_status,
    'credential_keys', (
      select coalesce(jsonb_agg(key order by key), '[]'::jsonb)
      from jsonb_object_keys(v_row.credential_data) key
    ),
    'has_credentials', (v_row.credential_data <> '{}'::jsonb),
    'last_validated_at', v_row.last_validated_at,
    'last_error_code', v_row.last_error_code,
    'last_error_message', v_row.last_error_message,
    'updated_at', v_row.updated_at
  );
end;
$$;

revoke all on function public.set_store_fiscal_provider_account(uuid, text, public.fiscal_env, jsonb, jsonb, boolean) from public;
grant execute on function public.set_store_fiscal_provider_account(uuid, text, public.fiscal_env, jsonb, jsonb, boolean) to authenticated, service_role;

create or replace function public.set_store_numbering_range_active(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_provider_numbering_range_id bigint,
  p_document_type_code text,
  p_provider text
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
     or p_provider_numbering_range_id is null
     or p_document_type_code is null
     or p_provider is null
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
    and snr.provider = p_provider
    and snr.environment = p_environment
    and snr.provider_numbering_range_id = p_provider_numbering_range_id
    and snr.document_type_code = btrim(p_document_type_code)
  limit 1;

  if not found then
    raise exception 'FISCAL_NUMBERING_RANGE_NOT_FOUND';
  end if;

  update public.store_numbering_ranges
  set is_active = false, updated_at = now()
  where store_id = p_store_id
    and provider = p_provider
    and environment = p_environment
    and document_type_code = btrim(p_document_type_code);

  update public.store_numbering_ranges
  set is_active = true, updated_at = now()
  where store_id = p_store_id
    and provider = p_provider
    and environment = p_environment
    and provider_numbering_range_id = p_provider_numbering_range_id
    and document_type_code = btrim(p_document_type_code)
  returning * into v_target;

  return json_build_object(
    'id', v_target.id,
    'store_id', v_target.store_id,
    'provider', v_target.provider,
    'environment', v_target.environment,
    'provider_numbering_range_id', v_target.provider_numbering_range_id,
    'document_type_code', v_target.document_type_code,
    'is_active', v_target.is_active,
    'updated_at', v_target.updated_at
  );
end;
$$;

revoke all on function public.set_store_numbering_range_active(uuid, public.fiscal_env, bigint, text, text) from public;
grant execute on function public.set_store_numbering_range_active(uuid, public.fiscal_env, bigint, text, text) to authenticated, service_role;

create or replace function public.set_store_fiscal_profile_data(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_provider text,
  p_country_code text default null,
  p_legal_name text default null,
  p_tax_id text default null,
  p_address text default null,
  p_commercial_name text default null,
  p_email text default null,
  p_phone text default null,
  p_country_fiscal_data jsonb default null,
  p_enabled boolean default null,
  p_sandbox_enabled boolean default null,
  p_production_enabled boolean default null,
  p_settings jsonb default null
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_profile public.store_fiscal_profiles;
begin
  if p_store_id is null or p_environment is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_settings is not null and jsonb_typeof(p_settings) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_country_fiscal_data is not null and jsonb_typeof(p_country_fiscal_data) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_legal_name is not null and btrim(p_legal_name) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_tax_id is not null and btrim(p_tax_id) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_address is not null and btrim(p_address) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  update public.store_fiscal_profiles sfp
  set
    country_code = coalesce(nullif(upper(btrim(p_country_code)), ''), sfp.country_code),
    legal_name = coalesce(nullif(btrim(p_legal_name), ''), sfp.legal_name),
    commercial_name = case when p_commercial_name is null then sfp.commercial_name else nullif(btrim(p_commercial_name), '') end,
    tax_id = coalesce(nullif(btrim(p_tax_id), ''), sfp.tax_id),
    country_fiscal_data = coalesce(sfp.country_fiscal_data, '{}'::jsonb) || coalesce(p_country_fiscal_data, '{}'::jsonb),
    email = case when p_email is null then sfp.email else nullif(btrim(p_email), '') end,
    phone = case when p_phone is null then sfp.phone else nullif(btrim(p_phone), '') end,
    address = coalesce(nullif(btrim(p_address), ''), sfp.address),
    enabled = coalesce(p_enabled, sfp.enabled),
    sandbox_enabled = coalesce(p_sandbox_enabled, sfp.sandbox_enabled),
    production_enabled = coalesce(p_production_enabled, sfp.production_enabled),
    settings = coalesce(p_settings, sfp.settings)
  where sfp.store_id = p_store_id
    and sfp.environment = p_environment
    and sfp.provider = p_provider
  returning * into v_profile;

  if not found then
    raise exception 'FISCAL_PROFILE_NOT_FOUND';
  end if;

  return json_build_object(
    'id', v_profile.id,
    'store_id', v_profile.store_id,
    'provider', v_profile.provider,
    'country_code', v_profile.country_code,
    'environment', v_profile.environment,
    'legal_name', v_profile.legal_name,
    'commercial_name', v_profile.commercial_name,
    'tax_id', v_profile.tax_id,
    'country_fiscal_data', v_profile.country_fiscal_data,
    'email', v_profile.email,
    'phone', v_profile.phone,
    'address', v_profile.address,
    'enabled', v_profile.enabled,
    'sandbox_enabled', v_profile.sandbox_enabled,
    'production_enabled', v_profile.production_enabled,
    'settings', v_profile.settings,
    'updated_at', v_profile.updated_at,
    'current_user_role', v_ctx ->> 'auth_actor_role',
    'current_employee_id', (v_ctx ->> 'auth_employee_id')::uuid
  );
end;
$$;

revoke all on function public.set_store_fiscal_profile_data(uuid, public.fiscal_env, text, text, text, text, text, text, text, text, jsonb, boolean, boolean, boolean, jsonb) from public;
grant execute on function public.set_store_fiscal_profile_data(uuid, public.fiscal_env, text, text, text, text, text, text, text, text, jsonb, boolean, boolean, boolean, jsonb) to authenticated, service_role;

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
    select value from jsonb_array_elements(p_ranges)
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

    select exists(
      select 1
      from public.store_numbering_ranges snr
      where snr.store_id = p_store_id
        and snr.provider = p_provider
        and snr.environment = p_environment
        and snr.provider_numbering_range_id = v_provider_range_id
    ) into v_exists;

    insert into public.store_numbering_ranges (
      store_id, provider, environment, provider_numbering_range_id, document_type_code,
      prefix, from_number, to_number, current_number, resolution_number,
      technical_key, valid_from, valid_until, is_active, raw_data
    )
    values (
      p_store_id, p_provider, p_environment, v_provider_range_id, v_doc_type,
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

  return json_build_object('inserted', v_inserted, 'updated', v_updated);
end;
$$;

revoke all on function public.upsert_store_numbering_ranges(uuid, public.fiscal_env, jsonb, text) from public;
grant execute on function public.upsert_store_numbering_ranges(uuid, public.fiscal_env, jsonb, text) to authenticated, service_role;

create or replace function public.upsert_store_provider_token(
  p_store_id uuid,
  p_provider text,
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
    store_id, provider, environment, access_token, refresh_token, expires_at, raw_data
  )
  values (
    p_store_id, p_provider, p_environment, p_access_token,
    p_refresh_token, p_expires_at, coalesce(p_raw_data, '{}'::jsonb)
  )
  on conflict (store_id, provider, environment) do update
  set
    access_token = excluded.access_token,
    refresh_token = excluded.refresh_token,
    expires_at = excluded.expires_at,
    raw_data = excluded.raw_data,
    updated_at = now()
  returning * into v_row;

  return v_row;
end;
$$;

revoke all on function public.upsert_store_provider_token(uuid, text, public.fiscal_env, text, text, timestamptz, jsonb) from public;
grant execute on function public.upsert_store_provider_token(uuid, text, public.fiscal_env, text, text, timestamptz, jsonb) to service_role;

create or replace function public.resolve_store_fiscal_provider_context(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_provider text
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_account public.store_fiscal_provider_accounts;
  v_profile public.store_fiscal_profiles;
  v_token public.fiscal_provider_tokens;
begin
  if p_store_id is null or p_environment is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_account
  from public.store_fiscal_provider_accounts sfc
  where sfc.store_id = p_store_id
    and sfc.environment = p_environment
    and sfc.provider = p_provider
    and sfc.is_active = true
  limit 1;

  if not found or v_account.credential_data = '{}'::jsonb then
    raise exception 'FISCAL_CREDENTIALS_NOT_FOUND';
  end if;

  select *
    into v_profile
  from public.store_fiscal_profiles sfp
  where sfp.store_id = p_store_id
    and sfp.environment = p_environment
    and sfp.provider = p_provider
    and sfp.enabled = true
  limit 1;

  select *
    into v_token
  from public.fiscal_provider_tokens fat
  where fat.store_id = p_store_id
    and fat.environment = p_environment
    and fat.provider = p_provider
  limit 1;

  return json_build_object(
    'store_id', p_store_id,
    'provider', p_provider,
    'environment', p_environment,
    'fallback_to_env', false,
    'provider_account', jsonb_build_object(
      'id', v_account.id,
      'credential_data', v_account.credential_data,
      'technical_metadata', v_account.technical_metadata,
      'account_status', v_account.account_status,
      'is_active', v_account.is_active,
      'last_validated_at', v_account.last_validated_at,
      'last_error_code', v_account.last_error_code,
      'last_error_message', v_account.last_error_message,
      'updated_at', v_account.updated_at
    ),
    'credentials', jsonb_build_object(
      'id', v_account.id,
      'credential_data', v_account.credential_data,
      'settings', v_account.technical_metadata,
      'is_active', v_account.is_active,
      'last_validated_at', v_account.last_validated_at,
      'last_error_code', v_account.last_error_code,
      'last_error_message', v_account.last_error_message,
      'updated_at', v_account.updated_at
    ),
    'profile', case
      when v_profile.id is null then null
      else jsonb_build_object(
        'id', v_profile.id,
        'provider', v_profile.provider,
        'country_code', v_profile.country_code,
        'environment', v_profile.environment,
        'legal_name', v_profile.legal_name,
        'commercial_name', v_profile.commercial_name,
        'tax_id', v_profile.tax_id,
        'country_fiscal_data', v_profile.country_fiscal_data,
        'email', v_profile.email,
        'phone', v_profile.phone,
        'address', v_profile.address,
        'settings', v_profile.settings
      )
    end,
    'token_cache', case
      when v_token.id is null then null
      else jsonb_build_object(
        'id', v_token.id,
        'access_token', v_token.access_token,
        'refresh_token', v_token.refresh_token,
        'expires_at', v_token.expires_at,
        'updated_at', v_token.updated_at
      )
    end
  );
end;
$$;

revoke all on function public.resolve_store_fiscal_provider_context(uuid, public.fiscal_env, text) from public;
grant execute on function public.resolve_store_fiscal_provider_context(uuid, public.fiscal_env, text) to service_role;

create or replace function public.get_electronic_invoices(
  p_store_id uuid,
  p_environment public.fiscal_env default null,
  p_status public.fiscal_doc_status default null,
  p_sale_id uuid default null,
  p_search text default null,
  p_date_from timestamptz default null,
  p_date_to timestamptz default null,
  p_limit integer default 20,
  p_offset integer default 0
) returns table(
  id uuid,
  store_id uuid,
  sale_id uuid,
  sale_number bigint,
  provider text,
  environment public.fiscal_env,
  status public.fiscal_doc_status,
  provider_document_id bigint,
  numbering_range_id bigint,
  document_code text,
  operation_type text,
  reference_code text,
  invoice_number text,
  fiscal_uid text,
  payment_form text,
  payment_method_code text,
  issue_date date,
  validated_at timestamptz,
  customer_name text,
  customer_email text,
  customer_document text,
  total_amount numeric,
  sale_subtotal numeric,
  sale_total numeric,
  sale_timezone text,
  sale_payment_method public.payment_method,
  sale_employee_name text,
  cash_register_name text,
  total_items_quantity numeric,
  dian_status text,
  error_code text,
  error_message text,
  pdf_url text,
  xml_url text,
  created_at timestamptz,
  updated_at timestamptz,
  credit_notes_count bigint,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_search text;
begin
  if p_store_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if coalesce(p_limit, 0) <= 0 or coalesce(p_offset, -1) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  if p_date_from is not null and p_date_to is not null and p_date_from > p_date_to then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  v_search := nullif(btrim(p_search), '');

  return query
  with filtered as (
    select
      ei.id,
      ei.store_id,
      ei.sale_id,
      ei.sale_number,
      ei.provider,
      ei.environment,
      ei.status,
      ei.provider_document_id,
      ei.numbering_range_id,
      ei.document_code,
      ei.operation_type,
      ei.reference_code,
      ei.invoice_number,
      ei.fiscal_uid,
      ei.payment_form,
      ei.payment_method_code,
      ei.issue_date,
      ei.validated_at,
      coalesce(
        nullif(ei.customer_snapshot ->> 'legal_name', ''),
        nullif(ei.customer_snapshot ->> 'names', ''),
        nullif(ei.customer_snapshot ->> 'full_name', ''),
        nullif(ei.customer_snapshot ->> 'company', ''),
        nullif(ei.customer_snapshot ->> 'trade_name', ''),
        'Cliente'
      ) as customer_name,
      coalesce(
        nullif(ei.customer_snapshot ->> 'billing_email', ''),
        nullif(ei.customer_snapshot ->> 'email', '')
      ) as customer_email,
      coalesce(
        nullif(ei.customer_snapshot ->> 'tax_id', ''),
        nullif(ei.customer_snapshot ->> 'document_id', '')
      ) as customer_document,
      coalesce(
        nullif(ei.totals_snapshot ->> 'total', '')::numeric,
        nullif(ei.totals_snapshot ->> 'grand_total', '')::numeric,
        0::numeric
      ) as total_amount,
      coalesce(s.subtotal, 0::numeric) as sale_subtotal,
      coalesce(s.grand_total, 0::numeric) as sale_total,
      s.sale_timezone,
      s.payment_method as sale_payment_method,
      coalesce(e.full_name, 'Unknown Employee') as sale_employee_name,
      coalesce(cr.name, 'Sin caja') as cash_register_name,
      coalesce(items.total_items_quantity, 0::numeric) as total_items_quantity,
      ei.dian_status,
      ei.error_code,
      ei.error_message,
      ei.pdf_url,
      ei.xml_url,
      ei.created_at,
      ei.updated_at,
      (
        select count(*)
        from public.electronic_credit_notes ecn
        where ecn.electronic_invoice_id = ei.id
      ) as credit_notes_count
    from public.electronic_invoices ei
    left join public.sales s on s.id = ei.sale_id
    left join public.employees e on e.id = s.employee_id
    left join public.cash_registers cr on cr.id = s.cash_register_id
    left join lateral (
      select coalesce(sum(case when eii.measure_unit_code != 'unit' then 1::numeric else eii.quantity end), 0::numeric) as total_items_quantity
      from public.electronic_invoice_items eii
      where eii.electronic_invoice_id = ei.id
    ) items on true
    where ei.store_id = p_store_id
      and (p_environment is null or ei.environment = p_environment)
      and (p_status is null or ei.status = p_status)
      and (p_sale_id is null or ei.sale_id = p_sale_id)
      and (p_date_from is null or ei.created_at >= p_date_from)
      and (p_date_to is null or ei.created_at <= p_date_to)
      and (
        v_search is null
        or ei.reference_code ilike '%' || v_search || '%'
        or coalesce(ei.invoice_number, '') ilike '%' || v_search || '%'
        or coalesce(ei.fiscal_uid, '') ilike '%' || v_search || '%'
        or ei.sale_id::text ilike '%' || v_search || '%'
        or coalesce(ei.sale_number::text, '') ilike '%' || v_search || '%'
        or coalesce(ei.error_code, '') ilike '%' || v_search || '%'
        or coalesce(ei.error_message, '') ilike '%' || v_search || '%'
        or coalesce(ei.customer_snapshot ->> 'legal_name', '') ilike '%' || v_search || '%'
        or coalesce(ei.customer_snapshot ->> 'full_name', '') ilike '%' || v_search || '%'
        or coalesce(ei.customer_snapshot ->> 'tax_id', '') ilike '%' || v_search || '%'
        or coalesce(e.full_name, '') ilike '%' || v_search || '%'
      )
  )
  select
    f.id, f.store_id, f.sale_id, f.sale_number, f.provider, f.environment,
    f.status, f.provider_document_id, f.numbering_range_id, f.document_code,
    f.operation_type, f.reference_code, f.invoice_number, f.fiscal_uid,
    f.payment_form, f.payment_method_code, f.issue_date, f.validated_at,
    f.customer_name, f.customer_email, f.customer_document, f.total_amount,
    f.sale_subtotal, f.sale_total, f.sale_timezone, f.sale_payment_method,
    f.sale_employee_name, f.cash_register_name, f.total_items_quantity,
    f.dian_status, f.error_code, f.error_message, f.pdf_url, f.xml_url,
    f.created_at, f.updated_at, f.credit_notes_count,
    count(*) over() as total_count
  from filtered f
  order by f.created_at desc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_electronic_invoices(uuid, public.fiscal_env, public.fiscal_doc_status, uuid, text, timestamptz, timestamptz, integer, integer) from public;
grant execute on function public.get_electronic_invoices(uuid, public.fiscal_env, public.fiscal_doc_status, uuid, text, timestamptz, timestamptz, integer, integer) to authenticated, service_role;

create or replace function public.get_public_sale_by_number_or_cufe(
  p_query text
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_uid uuid := auth.uid();
  v_query text;
  v_row record;
  v_sale_items jsonb;
  v_invoice_items jsonb;
  v_has_electronic_invoice boolean := false;
  v_has_dian_data boolean := false;
begin
  v_query := nullif(btrim(p_query), '');

  if v_query is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select
    s.id as sale_id,
    s.invoice_id as sale_number,
    s.store_id,
    s.environment as sale_environment,
    s.sale_date,
    s.created_at as sale_created_at,
    s.status as sale_status,
    s.sale_timezone,
    s.payment_method,
    s.subtotal,
    s.discount_total,
    s.tax_total,
    s.grand_total,
    s.currency_code,
    coalesce(c.full_name, 'Cliente') as customer_name,
    ei.id as electronic_invoice_id,
    ei.environment,
    ei.reference_code,
    ei.invoice_number,
    ei.fiscal_uid,
    ei.dian_status,
    ei.validated_at,
    ei.pdf_url,
    ei.xml_url,
    coalesce(
      nullif(ei.company_snapshot ->> 'legal_name', ''),
      nullif(ei.company_snapshot ->> 'commercial_name', ''),
      st.name
    ) as company_name,
    st.name as store_name
  into v_row
  from public.sales s
  join public.stores st
    on st.id = s.store_id
  join public.business b
    on b.id = st.business_id
  left join public.customers c on c.id = s.customer_id
  left join public.electronic_invoices ei
    on ei.sale_id = s.id
   and ei.environment = s.environment
  where (
      s.environment = 'production'
      or (
        s.environment = 'sandbox'
        and v_uid is not null
        and b.auth_user_id = v_uid
      )
    )
    and (
      s.invoice_id::text = v_query
      or lower(coalesce(ei.fiscal_uid, '')) = lower(v_query)
    )
  order by
    case when s.environment = 'sandbox' and v_uid is not null and b.auth_user_id = v_uid then 0 else 1 end,
    case when lower(coalesce(ei.fiscal_uid, '')) = lower(v_query) then 0 else 1 end,
    s.created_at desc
  limit 1;

  if not found then
    return json_build_object('found', false);
  end if;

  v_has_electronic_invoice := v_row.electronic_invoice_id is not null;
  v_has_dian_data := (
    nullif(v_row.fiscal_uid, '') is not null
    or nullif(v_row.dian_status, '') is not null
    or v_row.validated_at is not null
  );

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'description', eii.description,
        'code_reference', eii.code_reference,
        'quantity', eii.quantity,
        'measure_unit_code', eii.measure_unit_code,
        'price', eii.price,
        'tax_amount', eii.tax_amount,
        'total_amount', eii.total_amount
      )
      order by eii.line_index asc
    ),
    '[]'::jsonb
  )
  into v_invoice_items
  from public.electronic_invoice_items eii
  where eii.electronic_invoice_id = v_row.electronic_invoice_id;

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'description', si.name,
        'code_reference', coalesce(nullif(p.sku, ''), si.product_id::text),
        'quantity', si.quantity,
        'measure_unit_code', si.measure_unit_code,
        'sale_unit_label', si.sale_unit_label,
        'product_kind', si.product_kind,
        'price', si.unit_price,
        'tax_amount', si.tax_amount,
        'total_amount', ((si.quantity * si.unit_price) - si.discount_amount + si.tax_amount)
      )
      order by si.created_at asc, si.id asc
    ),
    '[]'::jsonb
  )
  into v_sale_items
  from public.sale_items si
  left join public.products p on p.id = si.product_id
  where si.sale_id = v_row.sale_id
    and si.environment = v_row.sale_environment;

  return json_build_object(
    'found', true,
    'query', v_query,
    'has_electronic_invoice', v_has_electronic_invoice,
    'has_dian_data', v_has_dian_data,
    'sale', jsonb_build_object(
      'sale_id', v_row.sale_id,
      'sale_number', v_row.sale_number,
      'store_id', v_row.store_id,
      'sale_date', v_row.sale_date,
      'created_at', v_row.sale_created_at,
      'status', v_row.sale_status,
      'sale_timezone', v_row.sale_timezone,
      'payment_method', v_row.payment_method,
      'subtotal', v_row.subtotal,
      'discount_total', v_row.discount_total,
      'tax_total', v_row.tax_total,
      'grand_total', v_row.grand_total,
      'currency_code', v_row.currency_code,
      'customer_name', v_row.customer_name,
      'store_name', v_row.store_name,
      'company_name', v_row.company_name
    ),
    'invoice', jsonb_build_object(
      'electronic_invoice_id', v_row.electronic_invoice_id,
      'environment', v_row.environment,
      'reference_code', v_row.reference_code,
      'invoice_number', v_row.invoice_number,
      'fiscal_uid', v_row.fiscal_uid,
      'dian_status', v_row.dian_status,
      'validated_at', v_row.validated_at,
      'pdf_url', v_row.pdf_url,
      'xml_url', v_row.xml_url
    ),
    'actions', jsonb_build_object(
      'can_download_pdf', nullif(v_row.pdf_url, '') is not null,
      'can_copy_fiscal_uid', nullif(v_row.fiscal_uid, '') is not null,
      'can_view_dian', v_has_dian_data
    ),
    'sale_items', v_sale_items,
    'invoice_items', v_invoice_items,
    'items', case
      when v_has_electronic_invoice and jsonb_array_length(v_invoice_items) > 0 then v_invoice_items
      else v_sale_items
    end
  );
end;
$$;

revoke all on function public.get_public_sale_by_number_or_cufe(text) from public;
grant execute on function public.get_public_sale_by_number_or_cufe(text) to anon, authenticated, service_role;
