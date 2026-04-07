-- Canonical RPC: create employee invitation with owner/admin authorization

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
