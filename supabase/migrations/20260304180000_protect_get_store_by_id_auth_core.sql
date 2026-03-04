-- Protect get_store_by_id with auth-only core validation.
-- Final signature: get_store_by_id(p_store_id uuid)

drop function if exists public.get_store_by_id(uuid);

create or replace function public.get_store_by_id(
  p_store_id uuid
) returns json
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_self public.employees;
  v_store public.stores;
begin
  if p_store_id is null then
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

  v_self := app.current_employee_in_store(p_store_id);

  if v_self.id is null then
    raise exception 'ACCESS_DENIED_NOT_ALLOWED_AUTH_USER';
  end if;

  if not v_self.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  if v_self.is_fired then
    raise exception 'EMPLOYEE_FIRED';
  end if;

  if coalesce(v_self.invitation_status::text, 'pending') <> 'accepted' then
    raise exception 'EMPLOYEE_NOT_APPROVED';
  end if;

  if v_store.is_active is distinct from true then
    raise exception 'STORE_INACTIVE';
  end if;

  return json_build_object(
    'id', v_store.id,
    'name', v_store.name,
    'logo_url', v_store.logo_url,
    'country', v_store.country,
    'currency_code', v_store.currency_code,
    'address', v_store.address,
    'phone', v_store.phone,
    'is_active', v_store.is_active,
    'created_at', v_store.created_at,
    'updated_at', v_store.updated_at,
    'current_user_role', v_self.role,
    'current_employee_id', v_self.id
  );
end;
$$;

alter function public.get_store_by_id(uuid) owner to postgres;

revoke all on function public.get_store_by_id(uuid) from public;
grant execute on function public.get_store_by_id(uuid) to authenticated, service_role;
