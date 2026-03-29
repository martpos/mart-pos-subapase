-- Canonical RPC: list reference codes by category for UI selectors.

drop function if exists public.get_fe_reference_codes(text, text, text, integer, integer);

create or replace function public.get_fe_reference_codes(
  p_country_code text,
  p_category text,
  p_search text default null,
  p_limit integer default 100,
  p_offset integer default 0
) returns table(
  category text,
  code text,
  name text,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
begin
  if p_country_code is null or btrim(p_country_code) = '' or p_category is null or btrim(p_category) = '' or coalesce(p_limit, 0) <= 0 or coalesce(p_offset, -1) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  return query
  select
    r.category,
    r.code,
    r.name,
    count(*) over() as total_count
  from public.fe_reference_codes r
  where r.country_code = upper(btrim(p_country_code))
    and r.category = btrim(p_category)
    and (
      p_search is null
      or r.name ilike '%' || btrim(p_search) || '%'
      or r.code ilike '%' || btrim(p_search) || '%'
    )
  order by r.code asc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_fe_reference_codes(text, text, text, integer, integer) from public;
grant execute on function public.get_fe_reference_codes(text, text, text, integer, integer) to authenticated, service_role;
