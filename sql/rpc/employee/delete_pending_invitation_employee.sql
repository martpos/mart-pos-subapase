-- Canonical RPC: delete an employee record when invitation is still pending

drop function if exists public.delete_pending_invitation_employee(uuid);

drop function if exists public.delete_pending_invitation_employee(
  uuid,
  uuid
);

create or replace function public.delete_pending_invitation_employee(
  p_employee_id uuid,
  p_actor_employee_id uuid
) returns uuid
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_target public.employees;
  v_deleted_id uuid;
begin
  if auth.uid() is null then
    raise exception 'AUTH_NOT_AUTHENTICATED';
  end if;

  if p_employee_id is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_target
  from public.employees e
  where e.id = p_employee_id
  limit 1;

  if not found then
    raise exception 'EMPLOYEE_NOT_FOUND';
  end if;

  if coalesce(v_target.invitation_status::text, 'pending') <> 'pending' then
    raise exception 'EMPLOYEE_INVITATION_NOT_PENDING';
  end if;

  if v_target.auth_user_id is not null then
    raise exception 'EMPLOYEE_ALREADY_LINKED';
  end if;

  v_ctx := public.require_rpc_actor_context(v_target.store_id, p_actor_employee_id);
  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_DELETE_PENDING_INVITATION';
  end if;

  delete from public.employees e
  where e.id = p_employee_id
    and coalesce(e.invitation_status::text, 'pending') = 'pending'
    and e.auth_user_id is null
  returning e.id
    into v_deleted_id;

  if v_deleted_id is null then
    raise exception 'EMPLOYEE_DELETE_CONFLICT';
  end if;

  return v_deleted_id;
end;
$$;

revoke all on function public.delete_pending_invitation_employee(
  uuid,
  uuid
) from public;

grant execute on function public.delete_pending_invitation_employee(
  uuid,
  uuid
) to authenticated, service_role;
