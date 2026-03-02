-- Add explicitly named invitation RPC: accept_employee_invitation.

drop function if exists public.accept_employee_invitation(uuid);

create or replace function public.accept_employee_invitation(
  p_employee_id uuid
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_uid uuid := auth.uid();
  v_email text;
  v_target public.employees;
  v_new_business_id uuid;
  v_exists_business boolean;
begin
  if v_uid is null then
    raise exception 'AUTH_NOT_AUTHENTICATED';
  end if;

  if p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select u.email
    into v_email
  from auth.users u
  where u.id = v_uid
  limit 1;

  if v_email is null then
    raise exception 'AUTH_EMAIL_NOT_FOUND';
  end if;

  select *
    into v_target
  from public.employees e
  where e.id = p_employee_id
    and e.invitation_status = 'pending'
    and e.auth_user_id is null
  limit 1;

  if not found then
    raise exception 'INVITATION_NOT_FOUND_OR_ALREADY_ACCEPTED';
  end if;

  if lower(v_target.email) <> lower(v_email) then
    raise exception 'EMAIL_MISMATCH';
  end if;

  select exists(
    select 1
    from public.business b
    where b.auth_user_id = v_uid
  )
  into v_exists_business;

  if not v_exists_business then
    insert into public.business (auth_user_id, created_at)
    values (v_uid, now())
    returning id
      into v_new_business_id;
  end if;

  update public.employees e
  set auth_user_id = v_uid,
      invitation_status = 'accepted',
      updated_at = now()
  where e.id = p_employee_id;

  return json_build_object(
    'status', 'success',
    'message', 'INVITATION_ACCEPTED',
    'internal_id', v_target.internal_id,
    'store_id', v_target.store_id,
    'own_business_id', coalesce(v_new_business_id, (select b.id from public.business b where b.auth_user_id = v_uid limit 1))
  );
end;
$$;

alter function public.accept_employee_invitation(uuid) owner to postgres;

revoke all on function public.accept_employee_invitation(uuid) from public;

grant execute on function public.accept_employee_invitation(uuid) to authenticated, service_role;
