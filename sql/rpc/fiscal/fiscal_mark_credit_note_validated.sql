-- Canonical RPC: mark credit note as validated by Factus.

drop function if exists public.fiscal_mark_credit_note_validated(uuid, jsonb, bigint, text, text, text, text);

create or replace function public.fiscal_mark_credit_note_validated(
  p_credit_note_id uuid,
  p_response_payload jsonb,
  p_factus_credit_note_id bigint,
  p_credit_note_number text,
  p_cude text,
  p_pdf_url text default null,
  p_xml_url text default null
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
    status = 'validated',
    response_payload = p_response_payload,
    provider_credit_note_id = p_factus_credit_note_id,
    factus_credit_note_id = p_factus_credit_note_id,
    credit_note_number = p_credit_note_number,
    cude = p_cude,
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
    jsonb_build_object('provider_credit_note_id', p_factus_credit_note_id)
  );
end;
$$;

revoke all on function public.fiscal_mark_credit_note_validated(uuid, jsonb, bigint, text, text, text, text) from public;
grant execute on function public.fiscal_mark_credit_note_validated(uuid, jsonb, bigint, text, text, text, text) to service_role;
