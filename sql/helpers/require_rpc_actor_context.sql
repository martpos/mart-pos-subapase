-- Canonical helper: validates auth actor + target POS employee context
-- IMPORTANT: pass only authorization-context employee id (`p_employee_id`).
-- Do NOT pass operational actor ids like `p_actor_employee_id` to this helper.
drop function if exists public.require_rpc_actor_context(uuid, uuid);

create or replace function public.require_rpc_actor_context(
  p_store_id uuid,
  p_employee_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_uid uuid := auth.uid();
  v_store public.stores;
  v_auth_emp public.employees;
  v_target_emp public.employees;
  v_is_owner_auth boolean := false;
  v_auth_role text;
  v_auth_employee_id uuid;
  v_is_owner_auth_target boolean := false;
begin
  if v_uid is null then
    raise exception 'AUTH_NOT_AUTHENTICATED';
  end if;

  if p_store_id is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_store
  from public.stores s
  where s.id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  if v_store.is_active is distinct from true then
    raise exception 'STORE_INACTIVE';
  end if;

  select *
    into v_auth_emp
  from public.employees e
  where e.auth_user_id = v_uid
    and e.store_id = p_store_id
    and e.is_active = true
    and e.is_fired = false
  limit 1;

  if found then
    if v_auth_emp.role::text not in ('owner', 'admin') then
      raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
    end if;

    v_auth_role := v_auth_emp.role::text;
    v_auth_employee_id := v_auth_emp.id;
  else
    select exists(
      select 1
      from public.business b
      where b.id = v_store.business_id
        and b.auth_user_id = v_uid
    )
    into v_is_owner_auth;

    if not v_is_owner_auth then
      raise exception 'ACCESS_DENIED_NOT_ALLOWED_AUTH_USER';
    end if;

    v_auth_role := 'owner';
    v_auth_employee_id := null;
  end if;

  select *
    into v_target_emp
  from public.employees e
  where e.id = p_employee_id
    and e.store_id = p_store_id
  limit 1;

  if v_target_emp.id is null then
    raise exception 'EMPLOYEE_NOT_FOUND';
  end if;

  if v_target_emp.business_id is distinct from v_store.business_id then
    raise exception 'EMPLOYEE_STORE_MISMATCH';
  end if;

  if v_target_emp.is_active is distinct from true then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  if v_target_emp.is_fired is distinct from false then
    raise exception 'EMPLOYEE_FIRED';
  end if;

  if coalesce(v_target_emp.invitation_status::text, 'pending') <> 'accepted' then
    raise exception 'EMPLOYEE_NOT_APPROVED';
  end if;

  v_is_owner_auth_target := coalesce(v_target_emp.auth_user_id = v_uid, false);

  return jsonb_build_object(
    'auth_uid', v_uid,
    'store_id', v_store.id,
    'business_id', v_store.business_id,
    'auth_actor_role', v_auth_role,
    'auth_employee_id', v_auth_employee_id,
    'target_employee_id', v_target_emp.id,
    'target_employee_role', v_target_emp.role::text,
    'is_owner_auth', v_is_owner_auth_target
  );
end;
$$;

revoke all on function public.require_rpc_actor_context(uuid, uuid) from public;
grant execute on function public.require_rpc_actor_context(uuid, uuid) to authenticated, service_role;
