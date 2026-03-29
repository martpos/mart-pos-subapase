-- Canonical RPC: mark invoice as validated by Factus.

drop function if exists public.fiscal_mark_invoice_validated(uuid, jsonb, bigint, text, text, text, text);

create or replace function public.fiscal_mark_invoice_validated(
  p_invoice_id uuid,
  p_response_payload jsonb,
  p_factus_bill_id bigint,
  p_invoice_number text,
  p_cufe text,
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
  v_provider public.fiscal_provider;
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
    provider_document_id = p_factus_bill_id,
    factus_bill_id = p_factus_bill_id,
    invoice_number = p_invoice_number,
    cufe = p_cufe,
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
    'validated_by_factus',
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
    jsonb_build_object('provider_document_id', p_factus_bill_id)
  );
end;
$$;

revoke all on function public.fiscal_mark_invoice_validated(uuid, jsonb, bigint, text, text, text, text) from public;
grant execute on function public.fiscal_mark_invoice_validated(uuid, jsonb, bigint, text, text, text, text) to service_role;
