-- Refactor change_cash_register_pin to use actor context helper.

drop function if exists public.change_cash_register_pin(
  uuid,
  text
);

drop function if exists public.change_cash_register_pin(
  uuid,
  text,
  uuid
);

create or replace function public.change_cash_register_pin(
  p_cash_register_id uuid,
  p_new_pin text,
  p_employee_id uuid
) returns public.cash_registers
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_register public.cash_registers;
begin
  if p_cash_register_id is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_new_pin is null or btrim(p_new_pin) = '' then
    raise exception 'CASH_REGISTER_PIN_REQUIRED';
  end if;

  set local row_security = off;

  select *
    into v_register
  from public.cash_registers cr
  where cr.id = p_cash_register_id
  limit 1;

  if not found then
    raise exception 'CASH_REGISTER_NOT_FOUND';
  end if;

  v_ctx := public.require_rpc_actor_context(v_register.store_id, p_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_CHANGE_CASH_REGISTER_PIN';
  end if;

  if v_register.is_active is distinct from true then
    raise exception 'CASH_REGISTER_INACTIVE';
  end if;

  update public.cash_registers cr
  set pin_hash = crypt(p_new_pin, gen_salt('bf')),
      updated_at = now()
  where cr.id = p_cash_register_id
  returning *
    into v_register;

  return v_register;
end;
$$;

alter function public.change_cash_register_pin(
  uuid,
  text,
  uuid
) owner to postgres;

revoke all on function public.change_cash_register_pin(
  uuid,
  text,
  uuid
) from public;

grant execute on function public.change_cash_register_pin(
  uuid,
  text,
  uuid
) to authenticated, service_role;
