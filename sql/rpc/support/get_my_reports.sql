-- Canonical RPC: list the authenticated user's own reports with keyset pagination.

drop function if exists public.get_my_reports(uuid, int);

create or replace function public.get_my_reports(
  p_cursor     uuid    default null,
  p_limit      int     default 20
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_uid    uuid := auth.uid();
  v_limit  int  := least(coalesce(p_limit, 20), 100);
  v_rows   json;
begin
  if v_uid is null then
    raise exception 'AUTH_NOT_AUTHENTICATED';
  end if;

  set local row_security = off;

  select coalesce(json_agg(r order by r.created_at desc), '[]')
    into v_rows
  from (
    select
      id,
      type,
      title,
      description,
      mood,
      status,
      store_id,
      created_at
    from public.user_reports
    where auth_user_id = v_uid
      and (p_cursor is null or created_at < (
        select created_at from public.user_reports where id = p_cursor
      ))
    order by created_at desc
    limit v_limit
  ) r;

  return v_rows;
end;
$$;

revoke all on function public.get_my_reports(uuid, int) from public;
grant execute on function public.get_my_reports(uuid, int) to authenticated;
