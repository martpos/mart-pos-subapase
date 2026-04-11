begin;

alter table public.stores
  add column if not exists continent text,
  add column if not exists region text,
  add column if not exists latitude numeric,
  add column if not exists longitude numeric;

drop function if exists public.create_business(
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  boolean,
  text,
  text,
  text,
  text
);

drop function if exists public.create_business(
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  boolean,
  text,
  text,
  text,
  text,
  text,
  text,
  numeric,
  numeric
);

create or replace function public.create_business(
  p_store_name text default 'Sucursal Principal',
  p_register_name text default 'Caja Principal',
  p_employee_name text default 'Owner',
  p_country text default 'US',
  p_currency_code text default 'USD',
  p_pin_hash text default null,
  p_city text default 'No definida',
  p_store_type text default 'other',
  p_employee_count text default '1-2',
  p_uses_pos_system boolean default false,
  p_previous_pos_name text default null,
  p_timezone text default 'UTC',
  p_locale text default 'en-US',
  p_postal_code text default null,
  p_continent text default null,
  p_region text default null,
  p_latitude numeric default null,
  p_longitude numeric default null
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_uid uuid := auth.uid();
  v_email text;
  v_business_id uuid;
  v_store_id uuid;
  v_employee_id uuid;
  v_register_id uuid;
  v_exists_employee boolean;
  v_exists_business boolean;
  v_free_plan_id uuid;
  v_subscription_id uuid;
  v_generated_internal_id text;
  v_timezone text := coalesce(nullif(btrim(p_timezone), ''), 'UTC');
  v_locale text := coalesce(nullif(btrim(p_locale), ''), 'en-US');
begin
  if v_uid is null then
    raise exception 'AUTH_NOT_AUTHENTICATED';
  end if;

  set local row_security = off;

  loop
    v_generated_internal_id := (floor(random() * 9000000000) + 1000000000)::text;
    exit when not exists (select 1 from employees where internal_id = v_generated_internal_id);
  end loop;

  select email into v_email
  from auth.users
  where id = v_uid;

  if v_email is null then
    raise exception 'AUTH_EMAIL_NOT_FOUND';
  end if;

  select exists(select 1 from business where auth_user_id = v_uid)
  into v_exists_business;

  if v_exists_business then
    raise exception 'BUSINESS_ALREADY_EXISTS';
  end if;

  select exists(select 1 from employees where auth_user_id = v_uid and is_active = true)
  into v_exists_employee;

  if v_exists_employee then
    raise exception 'EMPLOYEE_ALREADY_EXISTS';
  end if;

  insert into business (auth_user_id, created_at)
  values (v_uid, now())
  returning id into v_business_id;

  insert into stores (
    business_id,
    name,
    currency_code,
    country,
    city,
    store_type,
    employee_count,
    uses_pos_system,
    previous_pos_name,
    timezone,
    locale,
    postal_code,
    continent,
    region,
    latitude,
    longitude,
    is_active,
    created_at
  )
  values (
    v_business_id,
    coalesce(p_store_name, 'Sucursal Principal'),
    coalesce(p_currency_code, 'USD'),
    coalesce(p_country, 'US'),
    p_city,
    p_store_type,
    p_employee_count,
    p_uses_pos_system,
    p_previous_pos_name,
    v_timezone,
    v_locale,
    p_postal_code,
    p_continent,
    p_region,
    p_latitude,
    p_longitude,
    true,
    now()
  )
  returning id into v_store_id;

  insert into employees (
    store_id,
    business_id,
    auth_user_id,
    internal_id,
    full_name,
    email,
    role,
    pin_hash,
    invitation_status,
    is_active,
    is_fired,
    created_at
  )
  values (
    v_store_id,
    v_business_id,
    v_uid,
    v_generated_internal_id,
    coalesce(p_employee_name, 'Owner'),
    v_email,
    'owner',
    p_pin_hash,
    'accepted',
    true,
    false,
    now()
  )
  returning id into v_employee_id;

  insert into cash_registers (store_id, name, is_active, created_at)
  values (v_store_id, coalesce(p_register_name, 'Caja Principal'), true, now())
  returning id into v_register_id;

  select id into v_free_plan_id
  from plans
  where name = 'free'
  limit 1;

  if v_free_plan_id is null then
    raise exception 'PLAN_FREE_NOT_FOUND';
  end if;

  insert into subscriptions (
    business_id,
    provider,
    status,
    plan_id,
    current_period_start,
    current_period_end,
    created_at
  )
  values (
    v_business_id,
    'internal',
    'free',
    v_free_plan_id,
    now(),
    now() + interval '100 years',
    now()
  )
  returning id into v_subscription_id;

  return json_build_object(
    'business_id', v_business_id,
    'store_id', v_store_id,
    'employee_id', v_employee_id,
    'internal_id', v_generated_internal_id,
    'register_id', v_register_id,
    'subscription_id', v_subscription_id,
    'plan', 'Free',
    'country', coalesce(p_country, 'US'),
    'currency', coalesce(p_currency_code, 'USD')
  );
end;
$$;

revoke all on function public.create_business(
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  boolean,
  text,
  text,
  text,
  text,
  text,
  text,
  numeric,
  numeric
) from public;

grant execute on function public.create_business(
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  boolean,
  text,
  text,
  text,
  text,
  text,
  text,
  numeric,
  numeric
) to anon, authenticated, service_role;

commit;
