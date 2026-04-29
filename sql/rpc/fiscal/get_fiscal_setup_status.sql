-- Canonical RPC: setup readiness summary for store fiscal operations.

drop function if exists public.get_fiscal_setup_status(uuid, public.fiscal_env, text);

create or replace function public.get_fiscal_setup_status(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_provider text
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_profile public.store_fiscal_profiles;
  v_invoice_doc_type text;
  v_credit_note_doc_type text;
  v_has_profile boolean := false;
  v_has_credentials boolean := false;
  v_has_invoice_range boolean := false;
  v_has_credit_note_range boolean := false;
begin
  if p_store_id is null or p_environment is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select *
    into v_profile
  from public.store_fiscal_profiles sfp
  where sfp.store_id = p_store_id
    and sfp.environment = p_environment
    and sfp.provider = p_provider
    and sfp.enabled = true
  limit 1;

  v_has_profile := found;

  v_invoice_doc_type     := coalesce(nullif(btrim(v_profile.country_fiscal_data->>'invoice_document_type_code'), ''), '21');
  v_credit_note_doc_type := coalesce(nullif(btrim(v_profile.country_fiscal_data->>'credit_note_document_type_code'), ''), '22');

  select exists(
    select 1
    from public.store_fiscal_provider_accounts sfc
    where sfc.store_id = p_store_id
      and sfc.environment = p_environment
      and sfc.provider = p_provider
      and sfc.is_active = true
  ) into v_has_credentials;

  select exists(
    select 1
    from public.store_numbering_ranges snr
    where snr.store_id = p_store_id
      and snr.environment = p_environment
      and snr.provider = p_provider
      and snr.document_type_code = v_invoice_doc_type
      and snr.provider_numbering_range_id is not null
      and snr.is_active = true
      and (snr.valid_from is null or snr.valid_from <= current_date)
      and (snr.valid_until is null or snr.valid_until >= current_date)
  ) into v_has_invoice_range;

  select exists(
    select 1
    from public.store_numbering_ranges snr
    where snr.store_id = p_store_id
      and snr.environment = p_environment
      and snr.provider = p_provider
      and snr.document_type_code = v_credit_note_doc_type
      and snr.provider_numbering_range_id is not null
      and snr.is_active = true
      and (snr.valid_from is null or snr.valid_from <= current_date)
      and (snr.valid_until is null or snr.valid_until >= current_date)
  ) into v_has_credit_note_range;

  return json_build_object(
    'store_id', p_store_id,
    'provider', p_provider,
    'environment', p_environment,
    'has_profile', v_has_profile,
    'has_credentials', v_has_credentials,
    'has_invoice_range', v_has_invoice_range,
    'has_credit_note_range', v_has_credit_note_range,
    'is_ready', (v_has_profile and v_has_credentials and v_has_invoice_range and v_has_credit_note_range),
    'current_user_role', v_ctx ->> 'auth_actor_role',
    'current_employee_id', (v_ctx ->> 'auth_employee_id')::uuid
  );
end;
$$;

revoke all on function public.get_fiscal_setup_status(uuid, public.fiscal_env, text) from public;
grant execute on function public.get_fiscal_setup_status(uuid, public.fiscal_env, text) to authenticated, service_role;
