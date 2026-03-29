-- Canonical RPC: list numbering ranges by store/environment/document.

drop function if exists public.get_store_numbering_ranges(uuid, public.fiscal_env, text, boolean, integer, integer, public.fiscal_provider);

create or replace function public.get_store_numbering_ranges(
  p_store_id uuid,
  p_environment public.fiscal_env default null,
  p_document_type_code text default null,
  p_is_active boolean default null,
  p_limit integer default 100,
  p_offset integer default 0,
  p_provider public.fiscal_provider default 'factus'
) returns table(
  id uuid,
  store_id uuid,
  environment public.fiscal_env,
  provider_numbering_range_id bigint,
  factus_numbering_range_id bigint,
  document_type_code text,
  prefix text,
  from_number bigint,
  to_number bigint,
  current_number bigint,
  resolution_number text,
  technical_key text,
  valid_from date,
  valid_until date,
  is_active boolean,
  updated_at timestamptz,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
begin
  if p_store_id is null or coalesce(p_limit, 0) <= 0 or coalesce(p_offset, -1) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  return query
  select
    snr.id,
    snr.store_id,
    snr.environment,
    coalesce(snr.provider_numbering_range_id, snr.factus_numbering_range_id),
    snr.factus_numbering_range_id,
    snr.document_type_code,
    snr.prefix,
    snr.from_number,
    snr.to_number,
    snr.current_number,
    snr.resolution_number,
    snr.technical_key,
    snr.valid_from,
    snr.valid_until,
    snr.is_active,
    snr.updated_at,
    count(*) over() as total_count
  from public.store_numbering_ranges snr
  where snr.store_id = p_store_id
    and snr.provider = p_provider
    and (p_environment is null or snr.environment = p_environment)
    and (p_document_type_code is null or snr.document_type_code = p_document_type_code)
    and (p_is_active is null or snr.is_active = p_is_active)
  order by snr.updated_at desc, snr.created_at desc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_store_numbering_ranges(uuid, public.fiscal_env, text, boolean, integer, integer, public.fiscal_provider) from public;
grant execute on function public.get_store_numbering_ranges(uuid, public.fiscal_env, text, boolean, integer, integer, public.fiscal_provider) to authenticated, service_role;
