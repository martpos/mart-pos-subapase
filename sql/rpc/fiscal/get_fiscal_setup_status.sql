-- Canonical RPC: setup readiness summary for store fiscal operations.

drop function if exists public.get_fiscal_setup_status(uuid, public.fiscal_env, public.fiscal_provider);

create or replace function public.get_fiscal_setup_status(
  p_store_id uuid,
  p_environment public.fiscal_env default 'sandbox',
  p_provider public.fiscal_provider default 'factus'
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_has_profile boolean := false;
  v_has_credentials boolean := false;
  v_has_invoice_range boolean := false;
  v_has_credit_note_range boolean := false;
begin
  if p_store_id is null or p_environment is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select exists(
    select 1
    from public.store_fiscal_profiles sfp
    where sfp.store_id = p_store_id
      and sfp.environment = p_environment
      and sfp.provider = p_provider
      and sfp.enabled = true
  ) into v_has_profile;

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
      and snr.document_type_code = '21'
      and snr.is_active = true
  ) into v_has_invoice_range;

  select exists(
    select 1
    from public.store_numbering_ranges snr
    where snr.store_id = p_store_id
      and snr.environment = p_environment
      and snr.provider = p_provider
      and snr.document_type_code = '22'
      and snr.is_active = true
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

revoke all on function public.get_fiscal_setup_status(uuid, public.fiscal_env, public.fiscal_provider) from public;
grant execute on function public.get_fiscal_setup_status(uuid, public.fiscal_env, public.fiscal_provider) to authenticated, service_role;
