-- Canonical RPC: update the status of a report (service_role / support only).

drop function if exists public.update_report_status(uuid, public.report_status);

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
