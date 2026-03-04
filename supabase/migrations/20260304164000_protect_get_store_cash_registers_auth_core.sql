-- Protect get_store_cash_registers with auth-only core validation.
-- Final signature: get_store_cash_registers(p_store_id uuid)

drop function if exists public.get_store_cash_registers(uuid, uuid);
drop function if exists public.get_store_cash_registers(uuid);

create or replace function public.get_store_cash_registers(
  p_store_id uuid
) returns json
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_self public.employees;
  v_store public.stores;
  v_result json;
begin
  set local row_security = off;

  v_self := app.current_employee_in_store(p_store_id);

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

  if not v_self.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  if v_self.role not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select json_agg(
    json_build_object(
      'id', c.id,
      'store_id', c.store_id,
      'name', c.name,
      'is_active', c.is_active,
      'created_at', c.created_at,
      'updated_at', c.updated_at
    )
    order by c.created_at desc
  )
  into v_result
  from public.cash_registers c
  where c.store_id = p_store_id;

  return coalesce(v_result, '[]'::json);
end;
$$;

alter function public.get_store_cash_registers(uuid) owner to postgres;

revoke all on function public.get_store_cash_registers(uuid) from public;
grant execute on function public.get_store_cash_registers(uuid) to authenticated, service_role;
