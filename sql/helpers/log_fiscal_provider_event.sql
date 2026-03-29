-- Canonical helper: append provider-neutral fiscal integration logs.

create or replace function public.log_fiscal_provider_event(
  p_store_id uuid,
  p_provider public.fiscal_provider,
  p_environment public.fiscal_env,
  p_document_type text,
  p_document_id uuid,
  p_event_type text,
  p_request_payload jsonb default null,
  p_response_payload jsonb default null,
  p_error_code text default null,
  p_error_message text default null,
  p_metadata jsonb default '{}'::jsonb
) returns void
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
begin
  if p_store_id is null
     or p_provider is null
     or p_environment is null
     or p_event_type is null
     or btrim(p_event_type) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_metadata is not null and jsonb_typeof(p_metadata) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  insert into public.fiscal_provider_logs (
    store_id,
    provider,
    environment,
    document_type,
    document_id,
    event_type,
    request_payload,
    response_payload,
    error_code,
    error_message,
    metadata
  )
  values (
    p_store_id,
    p_provider,
    p_environment,
    nullif(btrim(p_document_type), ''),
    p_document_id,
    btrim(p_event_type),
    p_request_payload,
    p_response_payload,
    nullif(btrim(p_error_code), ''),
    nullif(btrim(p_error_message), ''),
    coalesce(p_metadata, '{}'::jsonb)
  );
end;
$$;
