-- Refactor update_employee_role with actor-context validation and add change_employee_pin RPC.

drop function if exists public.update_employee_role(
  uuid,
  public.employee_role
);

drop function if exists public.update_employee_role(
  uuid,
  public.employee_role,
  uuid
);

create or replace function public.update_employee_role(
  p_employee_id uuid,
  p_role public.employee_role,
  p_actor_employee_id uuid
) returns public.employees
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_target public.employees;
  v_updated public.employees;
begin
  if p_employee_id is null or p_role is null or p_actor_employee_id is null then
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

  if coalesce(v_ctx ->> 'target_employee_role', '') <> 'owner' then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_UPDATE_EMPLOYEE_ROLE';
  end if;

  if p_actor_employee_id = p_employee_id then
    raise exception 'ACTION_OWNER_CANNOT_CHANGE_OWN_ROLE';
  end if;

  if coalesce(v_target.role::text, '') = 'owner' then
    raise exception 'EMPLOYEE_ROLE_CHANGE_FOR_OWNER_NOT_ALLOWED';
  end if;

  if p_role::text = 'owner' then
    raise exception 'EMPLOYEE_ROLE_ASSIGN_OWNER_NOT_ALLOWED';
  end if;

  if v_target.store_id is distinct from (v_ctx ->> 'store_id')::uuid then
    raise exception 'EMPLOYEE_STORE_MISMATCH';
  end if;

  update public.employees e
  set role = p_role,
      updated_at = now()
  where e.id = p_employee_id
  returning *
    into v_updated;

  return v_updated;
end;
$$;

alter function public.update_employee_role(
  uuid,
  public.employee_role,
  uuid
) owner to postgres;

revoke all on function public.update_employee_role(
  uuid,
  public.employee_role,
  uuid
) from public;

grant execute on function public.update_employee_role(
  uuid,
  public.employee_role,
  uuid
) to authenticated, service_role;

drop function if exists public.change_employee_pin(
  uuid,
  text,
  uuid
);

create or replace function public.change_employee_pin(
  p_employee_id uuid,
  p_new_pin text,
  p_actor_employee_id uuid
) returns public.employees
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_target public.employees;
  v_updated public.employees;
begin
  if p_employee_id is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_new_pin is null or btrim(p_new_pin) = '' then
    raise exception 'EMPLOYEE_PIN_REQUIRED';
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

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_CHANGE_EMPLOYEE_PIN';
  end if;

  if v_target.store_id is distinct from (v_ctx ->> 'store_id')::uuid then
    raise exception 'EMPLOYEE_STORE_MISMATCH';
  end if;

  if v_target.is_active is distinct from true then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  if v_target.is_fired is distinct from false then
    raise exception 'EMPLOYEE_FIRED';
  end if;

  if coalesce(v_target.invitation_status::text, 'pending') <> 'accepted' then
    raise exception 'EMPLOYEE_NOT_APPROVED';
  end if;

  update public.employees e
  set pin_hash = encode(extensions.digest(p_new_pin, 'sha256'), 'hex'),
      updated_at = now()
  where e.id = p_employee_id
  returning *
    into v_updated;

  return v_updated;
end;
$$;

alter function public.change_employee_pin(
  uuid,
  text,
  uuid
) owner to postgres;

revoke all on function public.change_employee_pin(
  uuid,
  text,
  uuid
) from public;

grant execute on function public.change_employee_pin(
  uuid,
  text,
  uuid
) to authenticated, service_role;
