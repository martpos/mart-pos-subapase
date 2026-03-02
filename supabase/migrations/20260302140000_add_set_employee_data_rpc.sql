-- Add set_employee_data RPC with actor-context role validation.

drop function if exists public.set_employee_data(
  uuid,
  text,
  text,
  text,
  boolean,
  uuid
);

create or replace function public.set_employee_data(
  p_employee_id uuid,
  p_full_name text,
  p_phone text,
  p_second_phone text,
  p_requieres_pin boolean,
  p_actor_employee_id uuid
) returns json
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
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_SET_EMPLOYEE_DATA';
  end if;

  if coalesce(v_target.role::text, '') = 'owner' and p_actor_employee_id <> p_employee_id then
    raise exception 'ACTION_CANNOT_EDIT_OWNER';
  end if;

  update public.employees e
  set full_name = coalesce(nullif(btrim(p_full_name), ''), e.full_name),
      phone_number = coalesce(nullif(btrim(p_phone), ''), e.phone_number),
      second_phone_number = coalesce(nullif(btrim(p_second_phone), ''), e.second_phone_number),
      requieres_pin_cash_register = coalesce(p_requieres_pin, e.requieres_pin_cash_register),
      updated_at = now()
  where e.id = p_employee_id
  returning *
    into v_updated;

  return json_build_object(
    'id', v_updated.id,
    'full_name', v_updated.full_name,
    'phone_number', v_updated.phone_number,
    'second_phone_number', v_updated.second_phone_number,
    'requieres_pin_cash_register', v_updated.requieres_pin_cash_register,
    'updated_at', v_updated.updated_at
  );
end;
$$;

alter function public.set_employee_data(
  uuid,
  text,
  text,
  text,
  boolean,
  uuid
) owner to postgres;

revoke all on function public.set_employee_data(
  uuid,
  text,
  text,
  text,
  boolean,
  uuid
) from public;

grant execute on function public.set_employee_data(
  uuid,
  text,
  text,
  text,
  boolean,
  uuid
) to authenticated, service_role;
