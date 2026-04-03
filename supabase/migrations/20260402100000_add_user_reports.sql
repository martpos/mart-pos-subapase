-- Add user_reports table for bug reports and feedback submission.
-- Rollback guidance:
--   1) drop function public.update_report_status(uuid, public.report_status);
--   2) drop function public.get_my_reports(uuid, int);
--   3) drop function public.submit_report(public.report_type, text, text, uuid, smallint, jsonb);
--   4) drop table public.user_reports;
--   5) drop type public.report_status;
--   6) drop type public.report_type;

begin;

-- enums
create type public.report_type as enum (
  'bug',
  'feedback',
  'feature_request',
  'complaint'
);

create type public.report_status as enum (
  'open',
  'in_review',
  'resolved',
  'closed'
);

-- table
create table public.user_reports (
  id            uuid        primary key default extensions.uuid_generate_v4(),
  auth_user_id  uuid        not null,
  store_id      uuid,
  business_id   uuid,
  type          public.report_type    not null,
  title         text        not null,
  description   text        not null,
  status        public.report_status  not null default 'open',
  mood          smallint              check (mood between 1 and 5),
  metadata      jsonb,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);

create index idx_user_reports_auth_user_id
  on public.user_reports(auth_user_id);

create index idx_user_reports_store_id
  on public.user_reports(store_id)
  where store_id is not null;

create index idx_user_reports_status_created
  on public.user_reports(status, created_at desc);

-- updated_at trigger
create trigger set_updated_at_user_reports
  before update on public.user_reports
  for each row execute function public.set_updated_at();

-- rls
alter table public.user_reports enable row level security;

create policy user_read_own_reports
on public.user_reports
for select
to authenticated
using (auth_user_id = auth.uid());

create policy user_insert_own_reports
on public.user_reports
for insert
to authenticated
with check (auth_user_id = auth.uid());

create policy service_role_manage_user_reports
on public.user_reports
for all
to service_role
using (true)
with check (true);

-- rpc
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
    'id',     v_report_id,
    'type',   p_type,
    'status', 'open'
  );
end;
$$;

revoke all on function public.submit_report(public.report_type, text, text, uuid, smallint, jsonb) from public;
grant execute on function public.submit_report(public.report_type, text, text, uuid, smallint, jsonb) to authenticated;

-- get_my_reports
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

-- update_report_status (service_role only)
create or replace function public.update_report_status(
  p_report_id  uuid,
  p_status     public.report_status
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_updated_id uuid;
begin
  if p_report_id is null or p_status is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  update public.user_reports
     set status = p_status
   where id = p_report_id
  returning id into v_updated_id;

  if v_updated_id is null then
    raise exception 'NOT_FOUND';
  end if;

  return json_build_object(
    'id',     v_updated_id,
    'status', p_status
  );
end;
$$;

revoke all on function public.update_report_status(uuid, public.report_status) from public;
grant execute on function public.update_report_status(uuid, public.report_status) to service_role;

commit;
