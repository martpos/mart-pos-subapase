begin;

create or replace function public.get_store_by_id(
  p_store_id uuid
) returns json
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_store public.stores;
begin
  if p_store_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  select *
    into v_store
  from public.stores s
  where s.id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  return json_build_object(
    'id', v_store.id,
    'name', v_store.name,
    'logo_url', v_store.logo_url,
    'country', v_store.country,
    'city', v_store.city,
    'timezone', v_store.timezone,
    'locale', v_store.locale,
    'postal_code', v_store.postal_code,
    'latitude', v_store.latitude,
    'longitude', v_store.longitude,
    'currency_code', v_store.currency_code,
    'address', v_store.address,
    'phone', v_store.phone,
    'is_active', v_store.is_active,
    'created_at', v_store.created_at,
    'updated_at', v_store.updated_at,
    'current_user_role', v_ctx ->> 'auth_actor_role',
    'current_employee_id', (v_ctx ->> 'auth_employee_id')::uuid
  );
end;
$$;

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

commit;
