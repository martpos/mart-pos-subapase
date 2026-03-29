-- Canonical RPC: mark credit note as failed in provider flow.

drop function if exists public.fiscal_mark_credit_note_failed(uuid, text, text, jsonb);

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
  v_provider public.fiscal_provider;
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
