-- Canonical RPC: mark credit note as submitted to the provider.

drop function if exists public.fiscal_mark_credit_note_submitted(uuid, jsonb);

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
