-- Canonical RPC: list tributes reference catalog for UI selectors.

drop function if exists public.get_fe_tributes(text, text, integer, integer);

create or replace function public.get_fe_tributes(
  p_country_code text,
  p_search text default null,
  p_limit integer default 100,
  p_offset integer default 0
) returns table(
  id integer,
  code text,
  name text,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
begin
  if p_country_code is null or btrim(p_country_code) = '' or coalesce(p_limit, 0) <= 0 or coalesce(p_offset, -1) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  return query
  select
    t.id,
    t.code,
    t.name,
    count(*) over() as total_count
  from public.fe_tributes t
  where t.country_code = upper(btrim(p_country_code))
    and (
      p_search is null
    or t.name ilike '%' || btrim(p_search) || '%'
    or t.code ilike '%' || btrim(p_search) || '%'
    )
  order by t.name asc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_fe_tributes(text, text, integer, integer) from public;
grant execute on function public.get_fe_tributes(text, text, integer, integer) to authenticated, service_role;
