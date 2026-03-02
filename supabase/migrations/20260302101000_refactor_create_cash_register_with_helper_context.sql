-- Refactor create_cash_register to use canonical actor/plan helper context.

drop function if exists public.create_cash_register(
  uuid,
  text,
  text
);

drop function if exists public.create_cash_register(
  uuid,
  text,
  text,
  uuid
);

create or replace function public.create_cash_register(
  p_store_id uuid,
  p_name text,
  p_pin text,
  p_employee_id uuid
) returns public.cash_registers
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_plan_ctx jsonb;
  v_new public.cash_registers;
  v_max_registers int;
  v_total_registers int;
begin
  if p_name is null or btrim(p_name) = '' then
    raise exception 'CASH_REGISTER_NAME_REQUIRED';
  end if;

  if p_pin is null or btrim(p_pin) = '' then
    raise exception 'CASH_REGISTER_PIN_REQUIRED';
  end if;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);
  v_plan_ctx := public.get_auth_plan_usage_context(p_store_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_CREATE_CASH_REGISTER';
  end if;

  v_max_registers := (v_plan_ctx #>> '{limits,max_cash_registers}')::int;
  v_total_registers := coalesce((v_plan_ctx #>> '{usage,cash_registers}')::int, 0);

  if v_max_registers < 0 then
    raise exception 'PLAN_INVALID_MAX_CASH_REGISTERS';
  end if;

  if v_max_registers is not null and v_total_registers >= v_max_registers then
    raise exception 'PLAN_LIMIT_REACHED_CASH_REGISTERS';
  end if;

  insert into public.cash_registers (
    store_id,
    name,
    pin_hash,
    is_active
  )
  values (
    p_store_id,
    btrim(p_name),
    crypt(p_pin, gen_salt('bf')),
    true
  )
  returning *
    into v_new;

  return v_new;
end;
$$;

alter function public.create_cash_register(
  uuid,
  text,
  text,
  uuid
) owner to postgres;

revoke all on function public.create_cash_register(
  uuid,
  text,
  text,
  uuid
) from public;

grant execute on function public.create_cash_register(
  uuid,
  text,
  text,
  uuid
) to authenticated, service_role;
