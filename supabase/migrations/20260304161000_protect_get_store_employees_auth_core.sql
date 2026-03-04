-- Protect get_store_employees with auth-only core validation.
-- Final signature: get_store_employees(p_store_id uuid)

drop function if exists public.get_store_employees(uuid, uuid);
drop function if exists public.get_store_employees(uuid);

create or replace function public.get_store_employees(
  p_store_id uuid
) returns table(
  id uuid,
  internal_id text,
  full_name text,
  email text,
  role public.employee_role,
  phone_number text,
  photo text,
  is_active boolean,
  is_fired boolean,
  invitation_status public.invitation_status,
  pin_hash text,
  requieres_pin_cash_register boolean,
  created_at timestamptz
)
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_self public.employees;
begin
  set local row_security = off;

  v_self := app.current_employee_in_store(p_store_id);

  if v_self.id is null then
    raise exception 'ACCESS_DENIED_NOT_ALLOWED_AUTH_USER';
  end if;

  if not v_self.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  if v_self.role not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  return query
    select
      e.id,
      e.internal_id,
      e.full_name,
      e.email,
      e.role,
      e.phone_number,
      e.photo_url as photo,
      e.is_active,
      e.is_fired,
      e.invitation_status,
      e.pin_hash,
      e.requieres_pin_cash_register,
      e.created_at
    from public.employees e
    where e.store_id = p_store_id
      and (v_self.role = 'owner' or e.is_active = true)
    order by e.created_at;
end;
$$;

alter function public.get_store_employees(uuid) owner to postgres;

revoke all on function public.get_store_employees(uuid) from public;
grant execute on function public.get_store_employees(uuid) to authenticated, service_role;
