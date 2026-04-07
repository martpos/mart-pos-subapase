-- Keep invited employees inactive until invitation acceptance.
-- On invitation creation: is_active = false.
-- On invitation acceptance: set is_active = true.

drop function if exists public.create_invitation_employee(
  uuid,
  text,
  text,
  public.employee_role,
  text,
  text
);

drop function if exists public.create_invitation_employee(
  uuid,
  text,
  text,
  public.employee_role,
  text,
  text,
  uuid
);

create or replace function public.create_invitation_employee(
  p_store_id uuid,
  p_email text,
  p_full_name text,
  p_role public.employee_role,
  p_internal_id text,
  p_pin_hash text,
  p_employee_id uuid
) returns uuid
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_plan_ctx jsonb;
  v_emp_id uuid;
  v_total_employees int;
  v_max_employees int;
  v_business_id uuid;
begin
  if p_store_id is null
    or p_employee_id is null
    or p_email is null or btrim(p_email) = ''
    or p_full_name is null or btrim(p_full_name) = ''
    or p_role is null
    or p_internal_id is null or btrim(p_internal_id) = ''
  then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);
  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_CREATE_INVITATION_EMPLOYEE';
  end if;
  v_business_id := (v_ctx ->> 'business_id')::uuid;

  v_plan_ctx := public.get_auth_plan_usage_context(p_store_id);
  v_max_employees := (v_plan_ctx #>> '{limits,max_employees}')::int;
  v_total_employees := coalesce((v_plan_ctx #>> '{usage,employees}')::int, 0);

  if v_max_employees < 0 then
    raise exception 'PLAN_INVALID_MAX_EMPLOYEES';
  end if;

  if v_max_employees is not null and v_total_employees >= v_max_employees then
    raise exception 'PLAN_LIMIT_REACHED';
  end if;

  if exists (
    select 1
    from public.employees e
    where e.store_id = p_store_id
      and (
        lower(e.email) = lower(p_email)
        or e.internal_id = p_internal_id
      )
  ) then
    raise exception 'EMPLOYEE_ALREADY_EXISTS_OR_ID_TAKEN';
  end if;

  insert into public.employees (
    store_id,
    business_id,
    full_name,
    email,
    role,
    internal_id,
    pin_hash,
    invitation_status,
    is_active,
    auth_user_id
  )
  values (
    p_store_id,
    v_business_id,
    btrim(p_full_name),
    lower(btrim(p_email)),
    p_role,
    btrim(p_internal_id),
    p_pin_hash,
    'pending',
    false,
    null
  )
  returning id
    into v_emp_id;

  return v_emp_id;
end;
$$;

revoke all on function public.create_invitation_employee(
  uuid,
  text,
  text,
  public.employee_role,
  text,
  text,
  uuid
) from public;

grant execute on function public.create_invitation_employee(
  uuid,
  text,
  text,
  public.employee_role,
  text,
  text,
  uuid
) to authenticated, service_role;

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
      is_active = true,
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

revoke all on function public.accept_employee_invitation(uuid) from public;

grant execute on function public.accept_employee_invitation(uuid) to authenticated, service_role;
