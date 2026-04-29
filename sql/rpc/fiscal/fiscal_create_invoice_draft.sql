-- Canonical RPC: create invoice draft from an existing sale and freeze invoice lines.
-- Defaults (document codes, tribute IDs, etc.) are read from store_fiscal_profiles.country_fiscal_data
-- with Colombia (CO) fallbacks so existing profiles work without changes.

drop function if exists public.fiscal_create_invoice_draft(uuid, uuid, public.fiscal_env, text);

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
