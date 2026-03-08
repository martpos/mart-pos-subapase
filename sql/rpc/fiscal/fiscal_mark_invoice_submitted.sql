-- Canonical RPC: mark invoice as submitted to Factus.

drop function if exists public.fiscal_mark_invoice_submitted(uuid, jsonb);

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
begin
  if p_invoice_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select status
    into v_prev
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
    'submitted_to_factus',
    v_prev,
    'submitted',
    p_request_payload,
    'Invoice submitted to Factus'
  );
end;
$$;

revoke all on function public.fiscal_mark_invoice_submitted(uuid, jsonb) from public;
grant execute on function public.fiscal_mark_invoice_submitted(uuid, jsonb) to service_role;
