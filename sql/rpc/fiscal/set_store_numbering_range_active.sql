-- Canonical RPC: set one active numbering range per document type and environment.

drop function if exists public.set_store_numbering_range_active(uuid, public.fiscal_env, bigint, text, public.fiscal_provider);

create or replace function public.set_store_numbering_range_active(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_factus_numbering_range_id bigint,
  p_document_type_code text,
  p_provider public.fiscal_provider default 'factus'
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_target public.store_numbering_ranges;
begin
  if p_store_id is null
     or p_environment is null
     or p_factus_numbering_range_id is null
     or p_document_type_code is null
     or p_provider is null
     or btrim(p_document_type_code) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select *
    into v_target
  from public.store_numbering_ranges snr
  where snr.store_id = p_store_id
    and snr.provider = p_provider
    and snr.environment = p_environment
    and snr.factus_numbering_range_id = p_factus_numbering_range_id
    and snr.document_type_code = btrim(p_document_type_code)
  limit 1;

  if not found then
    raise exception 'FISCAL_NUMBERING_RANGE_NOT_FOUND';
  end if;

  update public.store_numbering_ranges
  set
    is_active = false,
    updated_at = now()
  where store_id = p_store_id
    and provider = p_provider
    and environment = p_environment
    and document_type_code = btrim(p_document_type_code);

  update public.store_numbering_ranges
  set
    is_active = true,
    updated_at = now()
  where store_id = p_store_id
    and provider = p_provider
    and environment = p_environment
    and factus_numbering_range_id = p_factus_numbering_range_id
    and document_type_code = btrim(p_document_type_code)
  returning * into v_target;

  return json_build_object(
    'id', v_target.id,
    'store_id', v_target.store_id,
    'environment', v_target.environment,
    'provider_numbering_range_id', coalesce(v_target.provider_numbering_range_id, v_target.factus_numbering_range_id),
    'factus_numbering_range_id', v_target.factus_numbering_range_id,
    'document_type_code', v_target.document_type_code,
    'is_active', v_target.is_active,
    'updated_at', v_target.updated_at
  );
end;
$$;

revoke all on function public.set_store_numbering_range_active(uuid, public.fiscal_env, bigint, text, public.fiscal_provider) from public;
grant execute on function public.set_store_numbering_range_active(uuid, public.fiscal_env, bigint, text, public.fiscal_provider) to authenticated, service_role;
