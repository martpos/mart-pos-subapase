-- Migration: add_customer_email_to_get_electronic_invoices
-- Created at: 20260309224027

begin;

-- Defensive cleanup for historical variants.
drop function if exists public.get_electronic_invoices(
  uuid,
  public.fiscal_env,
  public.fiscal_doc_status,
  uuid,
  bigint,
  text,
  timestamptz,
  timestamptz,
  integer,
  integer
);

drop function if exists public.get_electronic_invoices(
  uuid,
  public.fiscal_env,
  public.fiscal_doc_status,
  uuid,
  text,
  timestamptz,
  timestamptz,
  integer,
  integer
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
  environment public.fiscal_env,
  status public.fiscal_doc_status,
  factus_bill_id bigint,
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
      ei.environment,
      ei.status,
      ei.factus_bill_id,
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
        nullif(ei.customer_snapshot ->> 'document_number', ''),
        nullif(ei.customer_snapshot ->> 'identification', ''),
        nullif(ei.customer_snapshot ->> 'document_id', '')
      ) as customer_document,
      coalesce(
        nullif(ei.totals_snapshot ->> 'total', '')::numeric,
        nullif(ei.totals_snapshot ->> 'grand_total', '')::numeric,
        0::numeric
      ) as total_amount,
      coalesce(s.subtotal, 0::numeric) as sale_subtotal,
      coalesce(s.grand_total, 0::numeric) as sale_total,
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
      select coalesce(sum(eii.quantity), 0::numeric) as total_items_quantity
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
        or coalesce(ei.customer_snapshot ->> 'names', '') ilike '%' || v_search || '%'
        or coalesce(ei.customer_snapshot ->> 'full_name', '') ilike '%' || v_search || '%'
        or coalesce(ei.customer_snapshot ->> 'document_number', '') ilike '%' || v_search || '%'
        or coalesce(ei.customer_snapshot ->> 'identification', '') ilike '%' || v_search || '%'
        or coalesce(e.full_name, '') ilike '%' || v_search || '%'
      )
  )
  select
    f.id,
    f.store_id,
    f.sale_id,
    f.sale_number,
    f.environment,
    f.status,
    f.factus_bill_id,
    f.numbering_range_id,
    f.document_code,
    f.operation_type,
    f.reference_code,
    f.invoice_number,
    f.cufe,
    f.payment_form,
    f.payment_method_code,
    f.issue_date,
    f.validated_at,
    f.customer_name,
    f.customer_email,
    f.customer_document,
    f.total_amount,
    f.sale_subtotal,
    f.sale_total,
    f.sale_payment_method,
    f.sale_employee_name,
    f.cash_register_name,
    f.total_items_quantity,
    f.dian_status,
    f.error_code,
    f.error_message,
    f.pdf_url,
    f.xml_url,
    f.created_at,
    f.updated_at,
    f.credit_notes_count,
    count(*) over() as total_count
  from filtered f
  order by f.created_at desc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_electronic_invoices(
  uuid,
  public.fiscal_env,
  public.fiscal_doc_status,
  uuid,
  text,
  timestamptz,
  timestamptz,
  integer,
  integer
) from public;

grant execute on function public.get_electronic_invoices(
  uuid,
  public.fiscal_env,
  public.fiscal_doc_status,
  uuid,
  text,
  timestamptz,
  timestamptz,
  integer,
  integer
) to authenticated, service_role;

commit;
