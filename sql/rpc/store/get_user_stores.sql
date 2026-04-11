-- Canonical RPC: list stores for authenticated user context (all employee roles).

drop function if exists public.get_user_stores();

create or replace function public.get_user_stores()
returns table(
  id uuid,
  business_id uuid,
  name text,
  address text,
  phone text,
  logo_url text,
  country text,
  city text,
  timezone text,
  locale text,
  postal_code text,
  latitude numeric,
  longitude numeric,
  currency_code text,
  is_active boolean,
  created_at timestamptz,
  updated_at timestamptz,
  is_owner boolean,
  employee_id uuid,
  name_employee text,
  employee_role public.employee_role,
  requieres_pin_cash_register boolean
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_uid uuid := auth.uid();
  v_allowed boolean := false;
begin
  if v_uid is null then
    raise exception 'AUTH_NOT_AUTHENTICATED';
  end if;

  set local row_security = off;

  select (
    exists (
      select 1
      from public.business b
      where b.auth_user_id = v_uid
    )
    or exists (
      select 1
      from public.employees e
      where e.auth_user_id = v_uid
        and e.is_active = true
        and e.is_fired = false
        and coalesce(e.invitation_status::text, 'pending') = 'accepted'
    )
  )
  into v_allowed;

  if not v_allowed then
    raise exception 'ACCESS_DENIED_NOT_ALLOWED_AUTH_USER';
  end if;

  return query
  select
    s.id,
    s.business_id,
    s.name,
    s.address,
    s.phone,
    s.logo_url,
    s.country,
    s.city,
    s.timezone,
    s.locale,
    s.postal_code,
    s.latitude,
    s.longitude,
    s.currency_code,
    s.is_active,
    s.created_at,
    s.updated_at,
    (b.auth_user_id = v_uid) as is_owner,
    e.id as employee_id,
    e.full_name as name_employee,
    e.role as employee_role,
    e.requieres_pin_cash_register
  from public.stores s
  join public.business b
    on b.id = s.business_id
  left join lateral (
    select e1.*
    from public.employees e1
    where e1.store_id = s.id
      and e1.auth_user_id = v_uid
      and e1.is_active = true
      and e1.is_fired = false
      and coalesce(e1.invitation_status::text, 'pending') = 'accepted'
    order by e1.created_at desc
    limit 1
  ) e on true
  where b.auth_user_id = v_uid
     or exists (
       select 1
       from public.employees emp
       where emp.store_id = s.id
         and emp.auth_user_id = v_uid
         and emp.is_active = true
         and emp.is_fired = false
         and coalesce(emp.invitation_status::text, 'pending') = 'accepted'
     )
  order by s.created_at desc;
end;
$$;

revoke all on function public.get_user_stores() from public;
grant execute on function public.get_user_stores() to authenticated, service_role;
