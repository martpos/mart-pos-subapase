-- Canonical RPC: public sale/invoice lookup by sale number or CUFE.

drop function if exists public.get_public_sale_by_number_or_cufe(text);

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
