-- Replace legacy toggle_employee_status with set_employee_status using helper contexts.

drop function if exists public.toggle_employee_status(uuid);

drop function if exists public.set_employee_status(
  uuid,
  boolean,
  uuid
);

create or replace function public.set_employee_status(
  p_employee_id uuid,
  p_active boolean,
  p_actor_employee_id uuid
) returns public.employees
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_plan_ctx jsonb;
  v_target public.employees;
  v_updated public.employees;
  v_max_employees int;
  v_active_employees int;
  v_business_id uuid;
begin
  if p_employee_id is null or p_actor_employee_id is null or p_active is null then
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

  v_ctx := public.require_rpc_actor_context(v_target.store_id, p_actor_employee_id);
  v_plan_ctx := public.get_auth_plan_usage_context(v_target.store_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_SET_EMPLOYEE_STATUS';
  end if;

  if v_target.role = 'owner' and p_active = false then
    raise exception 'EMPLOYEE_CANNOT_DEACTIVATE_OWNER';
  end if;

  v_max_employees := (v_plan_ctx #>> '{limits,max_employees}')::int;
  v_business_id := (v_ctx ->> 'business_id')::uuid;

  if v_max_employees < 0 then
    raise exception 'PLAN_INVALID_MAX_EMPLOYEES';
  end if;

  if p_active = true and coalesce(v_target.is_active, false) = false then
    select count(*)
      into v_active_employees
    from public.employees e
    join public.stores s on s.id = e.store_id
    where s.business_id = v_business_id
      and e.is_active = true
      and e.is_fired = false;

    if v_max_employees is not null and v_active_employees >= v_max_employees then
      raise exception 'PLAN_LIMIT_REACHED_EMPLOYEES';
    end if;
  end if;

  update public.employees e
  set is_active = p_active,
      updated_at = now()
  where e.id = p_employee_id
  returning *
    into v_updated;

  return v_updated;
end;
$$;

alter function public.set_employee_status(
  uuid,
  boolean,
  uuid
) owner to postgres;

revoke all on function public.set_employee_status(
  uuid,
  boolean,
  uuid
) from public;

grant execute on function public.set_employee_status(
  uuid,
  boolean,
  uuid
) to authenticated, service_role;
