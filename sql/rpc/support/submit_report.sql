-- Canonical RPC: submit a bug report or feedback from an authenticated user.

drop function if exists public.submit_report(public.report_type, text, text, uuid, uuid, smallint, jsonb);
drop function if exists public.submit_report(public.report_type, text, text, uuid, jsonb);

create or replace function public.submit_report(
  p_type        public.report_type,
  p_title       text,
  p_description text,
  p_store_id    uuid     default null,
  p_mood        smallint default null,
  p_metadata    jsonb    default null
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_uid         uuid := auth.uid();
  v_business_id uuid;
  v_report_id   uuid;
begin
  if v_uid is null then
    raise exception 'AUTH_NOT_AUTHENTICATED';
  end if;

  if p_type is null then
    raise exception 'BAD_REQUEST';
  end if;

  if nullif(btrim(p_title), '') is null then
    raise exception 'BAD_REQUEST';
  end if;

  if nullif(btrim(p_description), '') is null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_mood is not null and p_mood not between 1 and 5 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  -- resolve business_id from store when provided
  if p_store_id is not null then
    select s.business_id
      into v_business_id
    from public.stores s
    where s.id = p_store_id
    limit 1;
  end if;

  insert into public.user_reports (
    auth_user_id,
    store_id,
    business_id,
    type,
    title,
    description,
    mood,
    metadata
  ) values (
    v_uid,
    p_store_id,
    v_business_id,
    p_type,
    btrim(p_title),
    btrim(p_description),
    p_mood,
    p_metadata
  )
  returning id into v_report_id;

  return json_build_object(
    'id',         v_report_id,
    'type',       p_type,
    'status',     'open'
  );
end;
$$;

revoke all on function public.submit_report(public.report_type, text, text, uuid, smallint, jsonb) from public;
grant execute on function public.submit_report(public.report_type, text, text, uuid, smallint, jsonb) to authenticated;
