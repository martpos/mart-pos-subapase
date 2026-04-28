-- Fix total_items_quantity in list RPCs: bulk items count as 1 per line, not their quantity.
-- Add measure_unit_code / sale_unit_label / product_kind per item in detail RPCs.

-- ── get_sales_history ────────────────────────────────────────────────────────

drop function if exists public.get_sales_history(
  uuid,
  public.fiscal_env,
  uuid,
  uuid,
  timestamptz,
  timestamptz,
  public.sale_status,
  int,
  int,
  uuid,
  text
);

create or replace function public.get_sales_history(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_employee_id uuid,
  p_actor_employee_id uuid,
  p_start_date timestamptz default null,
  p_end_date timestamptz default null,
  p_status public.sale_status default null,
  p_limit int default 20,
  p_offset int default 0,
  p_sale_id uuid default null,
  p_search text default null
) returns table (
  id uuid,
  sale_id uuid,
  sale_number bigint,
  store_id uuid,
  environment public.fiscal_env,
  cash_register_id uuid,
  cash_register_name text,
  cash_session_id uuid,
  created_at timestamptz,
  sale_date timestamptz,
  sale_timezone text,
  customer_id uuid,
  customer_name text,
  customer_email text,
  employee_name text,
  payment_method public.payment_method,
  payment_amount numeric,
  money_received numeric,
  change_amount numeric,
  currency_code text,
  subtotal numeric,
  total_items_quantity numeric,
  discount numeric,
  tax numeric,
  total numeric,
  status public.sale_status,
  has_electronic_invoice boolean,
  electronic_invoice_status public.fiscal_doc_status,
  cufe text,
  is_refund boolean,
  is_offline boolean,
  notes text,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_actor public.employees;
  v_role text;
  v_search text;
  v_limit int;
  v_offset int;
  v_start_date timestamptz;
begin
  if p_store_id is null or p_environment is null or p_employee_id is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);

  select * into v_actor
  from public.employees e
  where e.id = p_actor_employee_id
    and e.store_id = p_store_id
    and e.is_active = true
    and e.is_fired = false
    and coalesce(e.invitation_status::text, 'pending') = 'accepted'
  limit 1;

  if not found then
    raise exception 'EMPLOYEE_NOT_FOUND';
  end if;

  v_role := v_actor.role::text;

  if v_role not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  if v_role = 'cashier' then
    v_limit := 10;
    v_offset := 0;
    v_search := null;
    v_start_date := now() - interval '24 hours';
  else
    v_limit := p_limit;
    v_offset := p_offset;
    v_search := nullif(btrim(p_search), '');
    v_start_date := p_start_date;
  end if;

  return query
  select
    s.id as id,
    s.id as sale_id,
    s.invoice_id as sale_number,
    s.store_id,
    s.environment,
    s.cash_register_id,
    cr.name as cash_register_name,
    s.cash_session_id,
    s.created_at,
    s.sale_date,
    s.sale_timezone,
    s.customer_id,
    c.full_name as customer_name,
    c.email as customer_email,
    coalesce(e.full_name, 'Unknown Employee') as employee_name,
    s.payment_method,
    s.payment_amount,
    s.money_received,
    s.change_amount,
    s.currency_code,
    s.subtotal,
    coalesce(items.total_items_quantity, 0::numeric) as total_items_quantity,
    s.discount_total as discount,
    s.tax_total as tax,
    s.grand_total as total,
    s.status,
    (ei.id is not null) as has_electronic_invoice,
    ei.status as electronic_invoice_status,
    ei.cufe,
    s.is_refund,
    s.is_offline,
    s.notes,
    count(*) over() as total_count
  from public.sales s
  left join public.employees e on e.id = s.employee_id
  left join public.cash_registers cr on cr.id = s.cash_register_id
  left join public.customers c
    on c.id = s.customer_id
   and c.environment = p_environment
  left join public.electronic_invoices ei
    on ei.sale_id = s.id
   and ei.environment = p_environment
  left join lateral (
    select coalesce(sum(case when si.product_kind = 'bulk' then 1::numeric else si.quantity end), 0::numeric) as total_items_quantity
    from public.sale_items si
    where si.sale_id = s.id
      and si.environment = p_environment
  ) items on true
  where s.store_id = p_store_id
    and s.environment = p_environment
    and (v_start_date is null or s.created_at >= v_start_date)
    and (p_end_date is null or s.created_at <= p_end_date)
    and (p_sale_id is null or s.id = p_sale_id)
    and (v_role <> 'cashier' or s.employee_id = p_actor_employee_id)
    and (
      v_search is null
      or s.id::text ilike '%' || v_search || '%'
      or coalesce(s.invoice_id::text, '') ilike '%' || v_search || '%'
      or coalesce(ei.invoice_number, '') ilike '%' || v_search || '%'
      or coalesce(ei.reference_code, '') ilike '%' || v_search || '%'
      or coalesce(ei.cufe, '') ilike '%' || v_search || '%'
      or coalesce(c.full_name, '') ilike '%' || v_search || '%'
      or coalesce(c.email, '') ilike '%' || v_search || '%'
      or coalesce(e.full_name, '') ilike '%' || v_search || '%'
    )
    and (p_sale_id is not null or (p_status is null or s.status = p_status))
  order by s.created_at desc
  limit v_limit
  offset v_offset;
end;
$$;

revoke all on function public.get_sales_history(
  uuid, public.fiscal_env, uuid, uuid, timestamptz, timestamptz, public.sale_status, int, int, uuid, text
) from public;

grant execute on function public.get_sales_history(
  uuid, public.fiscal_env, uuid, uuid, timestamptz, timestamptz, public.sale_status, int, int, uuid, text
) to authenticated, service_role;

-- ── get_electronic_invoices ──────────────────────────────────────────────────

drop function if exists public.get_electronic_invoices(
  uuid, public.fiscal_env, public.fiscal_doc_status, uuid, text, timestamptz, timestamptz, integer, integer
);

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
  provider public.fiscal_provider,
  environment public.fiscal_env,
  status public.fiscal_doc_status,
  provider_document_id bigint,
  numbering_range_id bigint,
  document_code text,
  operation_type text,
  reference_code text,
  invoice_number text,
  cufe text,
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
      ei.cufe,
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
        or coalesce(ei.cufe, '') ilike '%' || v_search || '%'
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
    f.id, f.store_id, f.sale_id, f.sale_number, f.provider, f.environment, f.status,
    f.provider_document_id, f.numbering_range_id, f.document_code, f.operation_type,
    f.reference_code, f.invoice_number, f.cufe, f.payment_form, f.payment_method_code,
    f.issue_date, f.validated_at, f.customer_name, f.customer_email, f.customer_document,
    f.total_amount, f.sale_subtotal, f.sale_total, f.sale_timezone, f.sale_payment_method,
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

revoke all on function public.get_electronic_invoices(
  uuid, public.fiscal_env, public.fiscal_doc_status, uuid, text, timestamptz, timestamptz, integer, integer
) from public;

grant execute on function public.get_electronic_invoices(
  uuid, public.fiscal_env, public.fiscal_doc_status, uuid, text, timestamptz, timestamptz, integer, integer
) to authenticated, service_role;

-- ── get_sale_by_id_or_number ─────────────────────────────────────────────────
-- Each item now includes measure_unit_code, sale_unit_label, product_kind.

drop function if exists public.get_sale_by_id_or_number(uuid, public.fiscal_env, uuid, bigint, uuid);

create or replace function public.get_sale_by_id_or_number(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_sale_id uuid default null,
  p_sale_number bigint default null,
  p_actor_employee_id uuid default null
) returns json
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_sale record;
  v_items jsonb;
  v_fiscal jsonb;
  v_has_electronic_invoice boolean := false;
begin
  if p_store_id is null or p_environment is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_sale_id is null and p_sale_number is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select
    s.id,
    s.invoice_id as sale_number,
    s.store_id,
    s.cash_register_id,
    cr.name as cash_register_name,
    s.cash_session_id,
    s.employee_id,
    coalesce(e.full_name, 'Unknown Employee') as employee_name,
    s.customer_id,
    c.full_name as customer_name,
    s.status,
    s.payment_method,
    s.payment_amount,
    s.money_received,
    s.change_amount,
    s.subtotal,
    s.discount_total,
    s.tax_total,
    s.grand_total,
    s.currency_code,
    s.sale_timezone,
    s.is_refund,
    s.is_offline,
    s.notes,
    s.sale_date,
    s.created_at,
    s.updated_at
  into v_sale
  from public.sales s
  left join public.employees e on e.id = s.employee_id
  left join public.customers c
    on c.id = s.customer_id
   and c.environment = p_environment
  left join public.cash_registers cr on cr.id = s.cash_register_id
  where s.store_id = p_store_id
    and s.environment = p_environment
    and (
      (p_sale_id is not null and s.id = p_sale_id)
      or (p_sale_number is not null and s.invoice_id = p_sale_number)
    )
  order by s.created_at desc
  limit 1;

  if not found then
    return json_build_object('found', false);
  end if;

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', si.id,
        'product_id', si.product_id,
        'employee_id', si.employee_id,
        'name', si.name,
        'quantity', si.quantity,
        'measure_unit_code', si.measure_unit_code,
        'sale_unit_label', si.sale_unit_label,
        'product_kind', si.product_kind,
        'unit_price', si.unit_price,
        'discount_amount', si.discount_amount,
        'tax_amount', si.tax_amount,
        'line_total', ((si.quantity * si.unit_price) - si.discount_amount + si.tax_amount),
        'created_at', si.created_at
      )
      order by si.created_at asc, si.id asc
    ),
    '[]'::jsonb
  )
  into v_items
  from public.sale_items si
  where si.sale_id = v_sale.id
    and si.environment = p_environment;

  select jsonb_build_object(
    'electronic_invoice_id', ei.id,
    'status', ei.status,
    'reference_code', ei.reference_code,
    'invoice_number', ei.invoice_number,
    'cufe', ei.cufe,
    'created_at', ei.created_at,
    'validated_at', ei.validated_at
  )
  into v_fiscal
  from public.electronic_invoices ei
  where ei.sale_id = v_sale.id
    and ei.environment = p_environment
  limit 1;
  v_has_electronic_invoice := found;

  return json_build_object(
    'found', true,
    'has_electronic_invoice', v_has_electronic_invoice,
    'sale', jsonb_build_object(
      'id', v_sale.id,
      'sale_number', v_sale.sale_number,
      'store_id', v_sale.store_id,
      'cash_register_id', v_sale.cash_register_id,
      'cash_register_name', v_sale.cash_register_name,
      'cash_session_id', v_sale.cash_session_id,
      'employee_id', v_sale.employee_id,
      'employee_name', v_sale.employee_name,
      'customer_id', v_sale.customer_id,
      'customer_name', v_sale.customer_name,
      'status', v_sale.status,
      'payment_method', v_sale.payment_method,
      'payment_amount', v_sale.payment_amount,
      'money_received', v_sale.money_received,
      'change_amount', v_sale.change_amount,
      'subtotal', v_sale.subtotal,
      'discount_total', v_sale.discount_total,
      'tax_total', v_sale.tax_total,
      'grand_total', v_sale.grand_total,
      'currency_code', v_sale.currency_code,
      'sale_timezone', v_sale.sale_timezone,
      'is_refund', v_sale.is_refund,
      'is_offline', v_sale.is_offline,
      'notes', v_sale.notes,
      'sale_date', v_sale.sale_date,
      'created_at', v_sale.created_at,
      'updated_at', v_sale.updated_at
    ),
    'items', v_items,
    'fiscal', coalesce(v_fiscal, '{}'::jsonb)
  );
end;
$$;

revoke all on function public.get_sale_by_id_or_number(uuid, public.fiscal_env, uuid, bigint, uuid) from public;
grant execute on function public.get_sale_by_id_or_number(uuid, public.fiscal_env, uuid, bigint, uuid) to authenticated, service_role;

-- ── get_public_sale_by_number_or_cufe ───────────────────────────────────────
-- Items (both invoice and sale) now include measure_unit_code.
-- Sale items also include sale_unit_label and product_kind.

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
    ei.cufe,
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
  join public.stores st on st.id = s.store_id
  join public.business b on b.id = st.business_id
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
      or lower(coalesce(ei.cufe, '')) = lower(v_query)
    )
  order by
    case when s.environment = 'sandbox' and v_uid is not null and b.auth_user_id = v_uid then 0 else 1 end,
    case when lower(coalesce(ei.cufe, '')) = lower(v_query) then 0 else 1 end,
    s.created_at desc
  limit 1;

  if not found then
    return json_build_object('found', false);
  end if;

  v_has_electronic_invoice := v_row.electronic_invoice_id is not null;
  v_has_dian_data := (
    nullif(v_row.cufe, '') is not null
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
      'cufe', v_row.cufe,
      'dian_status', v_row.dian_status,
      'validated_at', v_row.validated_at,
      'pdf_url', v_row.pdf_url,
      'xml_url', v_row.xml_url
    ),
    'actions', jsonb_build_object(
      'can_download_pdf', nullif(v_row.pdf_url, '') is not null,
      'can_copy_cufe', nullif(v_row.cufe, '') is not null,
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
