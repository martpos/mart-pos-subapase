-- Canonical RPC: fetch active numbering range for store/environment/document type.

drop function if exists public.fiscal_get_active_numbering_range(uuid, public.fiscal_env, text, text);

create or replace function public.fiscal_get_active_numbering_range(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_document_type_code text,
  p_provider text
) returns public.store_numbering_ranges
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_row public.store_numbering_ranges;
begin
  if p_store_id is null or p_environment is null or p_document_type_code is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_row
  from public.store_numbering_ranges
  where store_id = p_store_id
    and provider = p_provider
    and environment = p_environment
    and document_type_code = btrim(p_document_type_code)
    and provider_numbering_range_id is not null
    and is_active = true
    and (valid_from is null or valid_from <= current_date)
    and (valid_until is null or valid_until >= current_date)
  order by updated_at desc, created_at desc
  limit 1;

  if not found then
    raise exception 'FISCAL_NUMBERING_RANGE_NOT_FOUND';
  end if;

  return v_row;
end;
$$;

revoke all on function public.fiscal_get_active_numbering_range(uuid, public.fiscal_env, text, text) from public;
grant execute on function public.fiscal_get_active_numbering_range(uuid, public.fiscal_env, text, text) to service_role;
