-- Canonical RPC: mark invoice as failed in provider flow.

drop function if exists public.fiscal_mark_invoice_failed(uuid, text, text, jsonb);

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
