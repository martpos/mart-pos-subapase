-- Remove Colombia-first legacy fields now that fiscal/customer contracts are multi-country only.

update public.store_fiscal_profiles
set tax_id = coalesce(tax_id, nullif(btrim(nit), '')),
    country_fiscal_data = coalesce(country_fiscal_data, '{}'::jsonb) || jsonb_strip_nulls(
      jsonb_build_object(
        'legacy_nit', nullif(btrim(nit), ''),
        'legacy_dv', nullif(btrim(dv), ''),
        'municipality_id', municipality_id,
        'tribute_id', tribute_id,
        'organization_type_id', organization_type_id,
        'identification_document_id', identification_document_id,
        'responsibilities', responsibilities
      )
    )
where nit is not null
   or dv is not null
   or municipality_id is not null
   or tribute_id is not null
   or organization_type_id is not null
   or identification_document_id is not null
   or responsibilities <> '[]'::jsonb;

alter table public.store_fiscal_profiles
  drop column if exists nit,
  drop column if exists dv,
  drop column if exists municipality_id,
  drop column if exists tribute_id,
  drop column if exists organization_type_id,
  drop column if exists identification_document_id,
  drop column if exists responsibilities;

update public.customers
set tax_id = coalesce(tax_id, nullif(btrim(document_number), '')),
    country_fiscal_data = coalesce(country_fiscal_data, '{}'::jsonb) || jsonb_strip_nulls(
      jsonb_build_object(
        'legacy_document_type_code', nullif(btrim(document_type_code), ''),
        'legacy_document_number', nullif(btrim(document_number), ''),
        'legacy_dv', nullif(btrim(dv), ''),
        'municipality_id', municipality_id,
        'organization_type_id', organization_type_id,
        'tribute_id', tribute_id,
        'fiscal_responsibilities', fiscal_responsibilities
      )
    )
where document_type_code is not null
   or document_number is not null
   or dv is not null
   or municipality_id is not null
   or organization_type_id is not null
   or tribute_id is not null
   or fiscal_responsibilities <> '[]'::jsonb;

alter table public.customers
  drop constraint if exists customers_document_type_code_not_blank,
  drop constraint if exists customers_document_number_not_blank;

drop index if exists public.idx_customers_store_document_number;

alter table public.customers
  drop column if exists document_type_code,
  drop column if exists document_number,
  drop column if exists dv,
  drop column if exists municipality_id,
  drop column if exists organization_type_id,
  drop column if exists tribute_id,
  drop column if exists fiscal_responsibilities;

create or replace function public.sync_customer_fiscal_completeness()
returns trigger
language plpgsql
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_usable_name text;
  v_usable_email text;
begin
  v_usable_name := coalesce(nullif(btrim(new.legal_name), ''), nullif(btrim(new.full_name), ''));
  v_usable_email := coalesce(nullif(btrim(new.billing_email), ''), nullif(btrim(new.email), ''));

  new.is_fiscal_complete := (
    nullif(btrim(coalesce(new.tax_id, '')), '') is not null
    and v_usable_name is not null
    and nullif(btrim(coalesce(new.address, '')), '') is not null
    and v_usable_email is not null
  );

  if tg_op = 'UPDATE' then
    new.updated_at := now();
  end if;

  return new;
end;
$$;

drop function if exists public.create_store_fiscal_profile(
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  text,
  integer,
  integer,
  integer,
  integer,
  text,
  text,
  text,
  text,
  text,
  jsonb,
  jsonb,
  boolean,
  boolean,
  boolean,
  jsonb,
  public.fiscal_provider
);

create or replace function public.create_store_fiscal_profile(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_provider public.fiscal_provider,
  p_country_code text,
  p_legal_name text,
  p_tax_id text,
  p_address text,
  p_commercial_name text default null,
  p_email text default null,
  p_phone text default null,
  p_country_fiscal_data jsonb default '{}'::jsonb,
  p_enabled boolean default true,
  p_sandbox_enabled boolean default true,
  p_production_enabled boolean default false,
  p_settings jsonb default '{}'::jsonb
) returns public.store_fiscal_profiles
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_new public.store_fiscal_profiles;
begin
  if p_store_id is null
     or p_provider is null
     or p_environment is null
     or p_country_code is null
     or btrim(p_country_code) = ''
     or p_legal_name is null
     or btrim(p_legal_name) = ''
     or p_tax_id is null
     or btrim(p_tax_id) = ''
     or p_address is null
     or btrim(p_address) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_settings is not null and jsonb_typeof(p_settings) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_country_fiscal_data is not null and jsonb_typeof(p_country_fiscal_data) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  if exists (
    select 1
    from public.store_fiscal_profiles sfp
    where sfp.store_id = p_store_id
      and sfp.provider = p_provider
      and sfp.environment = p_environment
  ) then
    raise exception 'FISCAL_PROFILE_ALREADY_EXISTS';
  end if;

  insert into public.store_fiscal_profiles (
    store_id,
    provider,
    country_code,
    environment,
    legal_name,
    commercial_name,
    tax_id,
    country_fiscal_data,
    email,
    phone,
    address,
    enabled,
    sandbox_enabled,
    production_enabled,
    settings
  )
  values (
    p_store_id,
    p_provider,
    upper(btrim(p_country_code)),
    p_environment,
    btrim(p_legal_name),
    nullif(btrim(p_commercial_name), ''),
    btrim(p_tax_id),
    coalesce(p_country_fiscal_data, '{}'::jsonb),
    nullif(btrim(p_email), ''),
    nullif(btrim(p_phone), ''),
    btrim(p_address),
    coalesce(p_enabled, true),
    coalesce(p_sandbox_enabled, true),
    coalesce(p_production_enabled, false),
    coalesce(p_settings, '{}'::jsonb)
  )
  returning *
    into v_new;

  return v_new;
end;
$$;

revoke all on function public.create_store_fiscal_profile(
  uuid,
  public.fiscal_env,
  public.fiscal_provider,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  jsonb,
  boolean,
  boolean,
  boolean,
  jsonb
) from public;

grant execute on function public.create_store_fiscal_profile(
  uuid,
  public.fiscal_env,
  public.fiscal_provider,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  jsonb,
  boolean,
  boolean,
  boolean,
  jsonb
) to authenticated, service_role;

drop function if exists public.set_store_fiscal_profile_data(
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  text,
  integer,
  integer,
  integer,
  integer,
  text,
  text,
  text,
  text,
  text,
  jsonb,
  jsonb,
  boolean,
  boolean,
  boolean,
  jsonb,
  public.fiscal_provider
);

create or replace function public.set_store_fiscal_profile_data(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_provider public.fiscal_provider,
  p_country_code text default null,
  p_legal_name text default null,
  p_tax_id text default null,
  p_address text default null,
  p_commercial_name text default null,
  p_email text default null,
  p_phone text default null,
  p_country_fiscal_data jsonb default null,
  p_enabled boolean default null,
  p_sandbox_enabled boolean default null,
  p_production_enabled boolean default null,
  p_settings jsonb default null
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_profile public.store_fiscal_profiles;
begin
  if p_store_id is null or p_environment is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_settings is not null and jsonb_typeof(p_settings) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_country_fiscal_data is not null and jsonb_typeof(p_country_fiscal_data) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_legal_name is not null and btrim(p_legal_name) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_tax_id is not null and btrim(p_tax_id) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_address is not null and btrim(p_address) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  update public.store_fiscal_profiles sfp
  set
    country_code = coalesce(nullif(upper(btrim(p_country_code)), ''), sfp.country_code),
    legal_name = coalesce(nullif(btrim(p_legal_name), ''), sfp.legal_name),
    commercial_name = case when p_commercial_name is null then sfp.commercial_name else nullif(btrim(p_commercial_name), '') end,
    tax_id = coalesce(nullif(btrim(p_tax_id), ''), sfp.tax_id),
    country_fiscal_data = coalesce(sfp.country_fiscal_data, '{}'::jsonb) || coalesce(p_country_fiscal_data, '{}'::jsonb),
    email = case when p_email is null then sfp.email else nullif(btrim(p_email), '') end,
    phone = case when p_phone is null then sfp.phone else nullif(btrim(p_phone), '') end,
    address = coalesce(nullif(btrim(p_address), ''), sfp.address),
    enabled = coalesce(p_enabled, sfp.enabled),
    sandbox_enabled = coalesce(p_sandbox_enabled, sfp.sandbox_enabled),
    production_enabled = coalesce(p_production_enabled, sfp.production_enabled),
    settings = coalesce(p_settings, sfp.settings)
  where sfp.store_id = p_store_id
    and sfp.environment = p_environment
    and sfp.provider = p_provider
  returning *
    into v_profile;

  if not found then
    raise exception 'FISCAL_PROFILE_NOT_FOUND';
  end if;

  return json_build_object(
    'id', v_profile.id,
    'store_id', v_profile.store_id,
    'provider', v_profile.provider,
    'country_code', v_profile.country_code,
    'environment', v_profile.environment,
    'legal_name', v_profile.legal_name,
    'commercial_name', v_profile.commercial_name,
    'tax_id', v_profile.tax_id,
    'country_fiscal_data', v_profile.country_fiscal_data,
    'email', v_profile.email,
    'phone', v_profile.phone,
    'address', v_profile.address,
    'enabled', v_profile.enabled,
    'sandbox_enabled', v_profile.sandbox_enabled,
    'production_enabled', v_profile.production_enabled,
    'settings', v_profile.settings,
    'updated_at', v_profile.updated_at,
    'current_user_role', v_ctx ->> 'auth_actor_role',
    'current_employee_id', (v_ctx ->> 'auth_employee_id')::uuid
  );
end;
$$;

revoke all on function public.set_store_fiscal_profile_data(
  uuid,
  public.fiscal_env,
  public.fiscal_provider,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  jsonb,
  boolean,
  boolean,
  boolean,
  jsonb
) from public;

grant execute on function public.set_store_fiscal_profile_data(
  uuid,
  public.fiscal_env,
  public.fiscal_provider,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  jsonb,
  boolean,
  boolean,
  boolean,
  jsonb
) to authenticated, service_role;

create or replace function public.get_store_fiscal_profile(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_provider public.fiscal_provider
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_profile public.store_fiscal_profiles;
begin
  if p_store_id is null or p_environment is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select *
    into v_profile
  from public.store_fiscal_profiles sfp
  where sfp.store_id = p_store_id
    and sfp.environment = p_environment
    and sfp.provider = p_provider
  limit 1;

  if not found then
    return json_build_object(
      'store_id', p_store_id,
      'provider', p_provider,
      'environment', p_environment,
      'exists', false,
      'current_user_role', v_ctx ->> 'auth_actor_role',
      'current_employee_id', (v_ctx ->> 'auth_employee_id')::uuid
    );
  end if;

  return json_build_object(
    'id', v_profile.id,
    'store_id', v_profile.store_id,
    'provider', v_profile.provider,
    'country_code', v_profile.country_code,
    'environment', v_profile.environment,
    'legal_name', v_profile.legal_name,
    'commercial_name', v_profile.commercial_name,
    'tax_id', v_profile.tax_id,
    'country_fiscal_data', v_profile.country_fiscal_data,
    'email', v_profile.email,
    'phone', v_profile.phone,
    'address', v_profile.address,
    'enabled', v_profile.enabled,
    'sandbox_enabled', v_profile.sandbox_enabled,
    'production_enabled', v_profile.production_enabled,
    'settings', v_profile.settings,
    'created_at', v_profile.created_at,
    'updated_at', v_profile.updated_at,
    'exists', true,
    'current_user_role', v_ctx ->> 'auth_actor_role',
    'current_employee_id', (v_ctx ->> 'auth_employee_id')::uuid
  );
end;
$$;

drop function if exists public.create_customer(
  uuid,
  text,
  text,
  text,
  text,
  text,
  uuid,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  integer,
  integer,
  integer,
  jsonb,
  jsonb
);

create or replace function public.create_customer(
  p_store_id uuid,
  p_full_name text,
  p_phone text,
  p_actor_employee_id uuid,
  p_country_code text default 'CO',
  p_email text default null,
  p_address text default null,
  p_notes text default null,
  p_legal_name text default null,
  p_trade_name text default null,
  p_billing_email text default null,
  p_billing_phone text default null,
  p_tax_id text default null,
  p_country_fiscal_data jsonb default null
) returns public.customers
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_store public.stores;
  v_new public.customers;
begin
  if p_store_id is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_full_name is null or btrim(p_full_name) = '' then
    raise exception 'CUSTOMER_NAME_REQUIRED';
  end if;

  if p_phone is null or btrim(p_phone) = '' then
    raise exception 'CUSTOMER_PHONE_REQUIRED';
  end if;

  if p_country_fiscal_data is not null and jsonb_typeof(p_country_fiscal_data) <> 'object' then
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

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  insert into public.customers (
    store_id,
    business_id,
    country_code,
    full_name,
    legal_name,
    phone,
    billing_phone,
    email,
    billing_email,
    tax_id,
    country_fiscal_data,
    trade_name,
    address,
    notes,
    is_active,
    created_by_employee_id,
    updated_by_employee_id
  )
  values (
    p_store_id,
    v_store.business_id,
    upper(coalesce(nullif(btrim(p_country_code), ''), 'CO')),
    btrim(p_full_name),
    coalesce(nullif(btrim(p_legal_name), ''), btrim(p_full_name)),
    btrim(p_phone),
    coalesce(nullif(btrim(p_billing_phone), ''), btrim(p_phone)),
    nullif(btrim(coalesce(p_email, '')), ''),
    coalesce(nullif(btrim(p_billing_email), ''), nullif(btrim(coalesce(p_email, '')), '')),
    nullif(btrim(p_tax_id), ''),
    coalesce(p_country_fiscal_data, '{}'::jsonb),
    nullif(btrim(p_trade_name), ''),
    nullif(btrim(p_address), ''),
    nullif(btrim(p_notes), ''),
    true,
    (v_ctx ->> 'target_employee_id')::uuid,
    (v_ctx ->> 'target_employee_id')::uuid
  )
  returning *
    into v_new;

  return v_new;
exception
  when unique_violation then
    if p_email is not null and btrim(p_email) <> '' then
      raise exception 'CUSTOMER_ALREADY_EXISTS_EMAIL';
    end if;
    raise exception 'CUSTOMER_ALREADY_EXISTS_PHONE';
end;
$$;

revoke all on function public.create_customer(
  uuid,
  text,
  text,
  uuid,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  jsonb
) from public;

grant execute on function public.create_customer(
  uuid,
  text,
  text,
  uuid,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  jsonb
) to authenticated, service_role;

drop function if exists public.set_customer_data(
  uuid,
  text,
  text,
  text,
  text,
  text,
  uuid,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  integer,
  integer,
  integer,
  jsonb,
  jsonb
);

create or replace function public.set_customer_data(
  p_customer_id uuid,
  p_actor_employee_id uuid,
  p_full_name text default null,
  p_phone text default null,
  p_country_code text default null,
  p_email text default null,
  p_address text default null,
  p_notes text default null,
  p_legal_name text default null,
  p_trade_name text default null,
  p_billing_email text default null,
  p_billing_phone text default null,
  p_tax_id text default null,
  p_country_fiscal_data jsonb default null
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_target public.customers;
  v_updated public.customers;
begin
  if p_customer_id is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_target
  from public.customers c
  where c.id = p_customer_id
  limit 1;

  if not found then
    raise exception 'CUSTOMER_NOT_FOUND';
  end if;

  v_ctx := public.require_rpc_actor_context(v_target.store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  if p_full_name is not null and btrim(p_full_name) = '' then
    raise exception 'CUSTOMER_NAME_REQUIRED';
  end if;

  if p_phone is not null and btrim(p_phone) = '' then
    raise exception 'CUSTOMER_PHONE_REQUIRED';
  end if;

  if p_country_fiscal_data is not null and jsonb_typeof(p_country_fiscal_data) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  update public.customers c
  set country_code = coalesce(nullif(upper(btrim(p_country_code)), ''), c.country_code),
      full_name = coalesce(nullif(btrim(p_full_name), ''), c.full_name),
      phone = coalesce(nullif(btrim(p_phone), ''), c.phone),
      email = case when p_email is null then c.email else nullif(btrim(p_email), '') end,
      address = case when p_address is null then c.address else nullif(btrim(p_address), '') end,
      notes = case when p_notes is null then c.notes else nullif(btrim(p_notes), '') end,
      legal_name = case when p_legal_name is null then c.legal_name else nullif(btrim(p_legal_name), '') end,
      trade_name = case when p_trade_name is null then c.trade_name else nullif(btrim(p_trade_name), '') end,
      billing_email = case when p_billing_email is null then c.billing_email else nullif(btrim(p_billing_email), '') end,
      billing_phone = case when p_billing_phone is null then c.billing_phone else nullif(btrim(p_billing_phone), '') end,
      tax_id = case when p_tax_id is null then c.tax_id else nullif(btrim(p_tax_id), '') end,
      country_fiscal_data = coalesce(c.country_fiscal_data, '{}'::jsonb) || coalesce(p_country_fiscal_data, '{}'::jsonb),
      updated_by_employee_id = (v_ctx ->> 'target_employee_id')::uuid
  where c.id = p_customer_id
  returning *
    into v_updated;

  return json_build_object(
    'id', v_updated.id,
    'country_code', v_updated.country_code,
    'full_name', v_updated.full_name,
    'phone', v_updated.phone,
    'email', v_updated.email,
    'tax_id', v_updated.tax_id,
    'country_fiscal_data', v_updated.country_fiscal_data,
    'legal_name', v_updated.legal_name,
    'trade_name', v_updated.trade_name,
    'billing_email', v_updated.billing_email,
    'billing_phone', v_updated.billing_phone,
    'is_fiscal_complete', v_updated.is_fiscal_complete,
    'address', v_updated.address,
    'notes', v_updated.notes,
    'is_active', v_updated.is_active,
    'updated_at', v_updated.updated_at
  );
exception
  when unique_violation then
    if p_email is not null and btrim(p_email) <> '' then
      raise exception 'CUSTOMER_ALREADY_EXISTS_EMAIL';
    end if;
    raise exception 'CUSTOMER_ALREADY_EXISTS_PHONE';
end;
$$;

revoke all on function public.set_customer_data(
  uuid,
  uuid,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  jsonb
) from public;

grant execute on function public.set_customer_data(
  uuid,
  uuid,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  jsonb
) to authenticated, service_role;

drop function if exists public.get_customers(
  uuid,
  text,
  boolean,
  integer,
  integer,
  uuid
);

create or replace function public.get_customers(
  p_store_id uuid,
  p_search text default null,
  p_is_active boolean default null,
  p_limit integer default 20,
  p_offset integer default 0,
  p_actor_employee_id uuid default null
) returns table(
  id uuid,
  store_id uuid,
  business_id uuid,
  country_code text,
  full_name text,
  legal_name text,
  phone text,
  billing_phone text,
  email text,
  billing_email text,
  tax_id text,
  country_fiscal_data jsonb,
  address text,
  notes text,
  is_active boolean,
  is_fiscal_complete boolean,
  created_at timestamptz,
  updated_at timestamptz,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
begin
  if p_store_id is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if coalesce(p_limit, 0) <= 0 or coalesce(p_offset, -1) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  return query
  select
    c.id,
    c.store_id,
    c.business_id,
    c.country_code,
    c.full_name,
    c.legal_name,
    c.phone,
    c.billing_phone,
    c.email,
    c.billing_email,
    c.tax_id,
    c.country_fiscal_data,
    c.address,
    c.notes,
    c.is_active,
    c.is_fiscal_complete,
    c.created_at,
    c.updated_at,
    count(*) over() as total_count
  from public.customers c
  where c.store_id = p_store_id
    and (p_is_active is null or c.is_active = p_is_active)
    and (
      p_search is null
      or (
        c.full_name ilike '%' || btrim(p_search) || '%'
        or coalesce(c.legal_name, '') ilike '%' || btrim(p_search) || '%'
        or c.phone ilike '%' || btrim(p_search) || '%'
        or coalesce(c.billing_phone, '') ilike '%' || btrim(p_search) || '%'
        or coalesce(c.email, '') ilike '%' || btrim(p_search) || '%'
        or coalesce(c.billing_email, '') ilike '%' || btrim(p_search) || '%'
        or coalesce(c.tax_id, '') ilike '%' || btrim(p_search) || '%'
      )
    )
  order by c.created_at desc
  limit p_limit
  offset p_offset;
end;
$$;

create or replace function public.get_customer_by_id(
  p_customer_id uuid,
  p_actor_employee_id uuid
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_customer public.customers;
begin
  if p_customer_id is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_customer
  from public.customers c
  where c.id = p_customer_id
  limit 1;

  if not found then
    raise exception 'CUSTOMER_NOT_FOUND';
  end if;

  v_ctx := public.require_rpc_actor_context(v_customer.store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  return json_build_object(
    'id', v_customer.id,
    'store_id', v_customer.store_id,
    'business_id', v_customer.business_id,
    'country_code', v_customer.country_code,
    'full_name', v_customer.full_name,
    'legal_name', v_customer.legal_name,
    'trade_name', v_customer.trade_name,
    'phone', v_customer.phone,
    'billing_phone', v_customer.billing_phone,
    'email', v_customer.email,
    'billing_email', v_customer.billing_email,
    'tax_id', v_customer.tax_id,
    'country_fiscal_data', v_customer.country_fiscal_data,
    'is_fiscal_complete', v_customer.is_fiscal_complete,
    'address', v_customer.address,
    'notes', v_customer.notes,
    'is_active', v_customer.is_active,
    'created_at', v_customer.created_at,
    'updated_at', v_customer.updated_at
  );
end;
$$;

create or replace function public.resolve_store_fiscal_provider_context(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_provider public.fiscal_provider
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_account public.store_fiscal_provider_accounts;
  v_profile public.store_fiscal_profiles;
  v_token public.fiscal_provider_tokens;
begin
  if p_store_id is null or p_environment is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_account
  from public.store_fiscal_provider_accounts sfc
  where sfc.store_id = p_store_id
    and sfc.environment = p_environment
    and sfc.provider = p_provider
    and sfc.is_active = true
  limit 1;

  if not found or v_account.credential_data = '{}'::jsonb then
    raise exception 'FISCAL_CREDENTIALS_NOT_FOUND';
  end if;

  select *
    into v_profile
  from public.store_fiscal_profiles sfp
  where sfp.store_id = p_store_id
    and sfp.environment = p_environment
    and sfp.provider = p_provider
    and sfp.enabled = true
  limit 1;

  select *
    into v_token
  from public.fiscal_provider_tokens fat
  where fat.store_id = p_store_id
    and fat.environment = p_environment
    and fat.provider = p_provider
  limit 1;

  return json_build_object(
    'store_id', p_store_id,
    'provider', p_provider,
    'environment', p_environment,
    'fallback_to_env', false,
    'provider_account', jsonb_build_object(
      'id', v_account.id,
      'credential_data', v_account.credential_data,
      'technical_metadata', v_account.technical_metadata,
      'account_status', v_account.account_status,
      'is_active', v_account.is_active,
      'last_validated_at', v_account.last_validated_at,
      'last_error_code', v_account.last_error_code,
      'last_error_message', v_account.last_error_message,
      'updated_at', v_account.updated_at
    ),
    'credentials', jsonb_build_object(
      'id', v_account.id,
      'credential_data', v_account.credential_data,
      'settings', v_account.technical_metadata,
      'is_active', v_account.is_active,
      'last_validated_at', v_account.last_validated_at,
      'last_error_code', v_account.last_error_code,
      'last_error_message', v_account.last_error_message,
      'updated_at', v_account.updated_at
    ),
    'profile', case
      when v_profile.id is null then null
      else jsonb_build_object(
        'id', v_profile.id,
        'provider', v_profile.provider,
        'country_code', v_profile.country_code,
        'environment', v_profile.environment,
        'legal_name', v_profile.legal_name,
        'commercial_name', v_profile.commercial_name,
        'tax_id', v_profile.tax_id,
        'country_fiscal_data', v_profile.country_fiscal_data,
        'email', v_profile.email,
        'phone', v_profile.phone,
        'address', v_profile.address,
        'settings', v_profile.settings
      )
    end,
    'token_cache', case
      when v_token.id is null then null
      else jsonb_build_object(
        'id', v_token.id,
        'access_token', v_token.access_token,
        'refresh_token', v_token.refresh_token,
        'expires_at', v_token.expires_at,
        'updated_at', v_token.updated_at
      )
    end
  );
end;
$$;

create or replace function public.fiscal_create_invoice_draft(
  p_store_id uuid,
  p_sale_id uuid,
  p_environment public.fiscal_env,
  p_provider public.fiscal_provider
) returns uuid
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_sale public.sales;
  v_customer public.customers;
  v_profile public.store_fiscal_profiles;
  v_range public.store_numbering_ranges;
  v_invoice_id uuid;
  v_reference_code text;
  v_idx integer := 0;
  v_line_extension_amount numeric(14,4);
  v_total_amount numeric(14,4);
  r_item record;
begin
  if p_store_id is null or p_sale_id is null or p_environment is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select s.*
    into v_sale
  from public.sales s
  where s.id = p_sale_id
    and s.store_id = p_store_id
  limit 1;

  if not found then
    raise exception 'FISCAL_SALE_NOT_FOUND';
  end if;

  if exists (
    select 1
    from public.electronic_invoices ei
    where ei.sale_id = p_sale_id
  ) then
    raise exception 'FISCAL_INVOICE_ALREADY_EXISTS_FOR_SALE';
  end if;

  select *
    into v_profile
  from public.store_fiscal_profiles
  where store_id = p_store_id
    and provider = p_provider
    and environment = p_environment
    and enabled = true
  limit 1;

  if not found then
    raise exception 'FISCAL_PROFILE_NOT_FOUND';
  end if;

  if v_sale.customer_id is not null then
    select *
      into v_customer
    from public.customers c
    where c.id = v_sale.customer_id
      and c.store_id = p_store_id
    limit 1;
  end if;

  v_range := public.fiscal_get_active_numbering_range(
    p_store_id,
    p_environment,
    '21',
    p_provider
  );

  v_reference_code := 'SALE-' || p_sale_id::text;

  insert into public.electronic_invoices (
    store_id,
    sale_id,
    sale_number,
    provider,
    environment,
    status,
    provider_numbering_range_id,
    numbering_range_id,
    document_code,
    operation_type,
    reference_code,
    issue_date,
    payment_form,
    payment_method_code,
    customer_snapshot,
    company_snapshot,
    totals_snapshot,
    sale_snapshot
  )
  values (
    p_store_id,
    p_sale_id,
    v_sale.invoice_id,
    p_provider,
    p_environment,
    'draft',
    v_range.provider_numbering_range_id,
    v_range.provider_numbering_range_id,
    '01',
    '10',
    v_reference_code,
    current_date,
    '1',
    '10',
    jsonb_build_object(
      'id', v_customer.id,
      'country_code', coalesce(v_customer.country_code, v_profile.country_code),
      'tax_id', coalesce(v_customer.tax_id, '222222222222'),
      'company', coalesce(v_customer.legal_name, v_customer.full_name, ''),
      'trade_name', coalesce(v_customer.trade_name, ''),
      'legal_name', coalesce(v_customer.legal_name, v_customer.full_name, 'Consumidor final'),
      'full_name', coalesce(v_customer.full_name, v_customer.legal_name, 'Consumidor final'),
      'address', coalesce(v_customer.address, v_profile.address, 'NA'),
      'email', coalesce(v_customer.billing_email, v_customer.email, v_profile.email, 'na@example.com'),
      'phone', coalesce(v_customer.billing_phone, v_customer.phone, v_profile.phone, '0000000000'),
      'country_fiscal_data', coalesce(v_customer.country_fiscal_data, '{}'::jsonb)
    ),
    jsonb_build_object(
      'store_id', v_profile.store_id,
      'country_code', v_profile.country_code,
      'legal_name', v_profile.legal_name,
      'commercial_name', v_profile.commercial_name,
      'tax_id', v_profile.tax_id,
      'country_fiscal_data', v_profile.country_fiscal_data,
      'email', v_profile.email,
      'phone', v_profile.phone,
      'address', v_profile.address,
      'settings', v_profile.settings
    ),
    jsonb_build_object(
      'subtotal', v_sale.subtotal,
      'tax_total', v_sale.tax_total,
      'discount_total', v_sale.discount_total,
      'total', v_sale.grand_total
    ),
    to_jsonb(v_sale)
  )
  returning id into v_invoice_id;

  for r_item in
    select
      si.*,
      p.name as product_name,
      p.sku as product_sku,
      p.tax as product_tax
    from public.sale_items si
    left join public.products p on p.id = si.product_id
    where si.sale_id = p_sale_id
    order by si.created_at, si.id
  loop
    v_idx := v_idx + 1;

    v_line_extension_amount := (r_item.quantity * r_item.unit_price) - coalesce(r_item.discount_amount, 0);
    v_total_amount := v_line_extension_amount + coalesce(r_item.tax_amount, 0);

    insert into public.electronic_invoice_items (
      electronic_invoice_id,
      sale_item_id,
      product_id,
      line_index,
      quantity,
      unit_measure_id,
      price,
      discount_rate,
      discount_amount,
      tax_rate,
      tax_amount,
      line_extension_amount,
      total_amount,
      description,
      code_reference,
      standard_code_id,
      standard_code,
      is_excluded,
      tribute_id,
      raw_payload
    )
    values (
      v_invoice_id,
      r_item.id,
      r_item.product_id,
      v_idx,
      r_item.quantity,
      70,
      r_item.unit_price,
      0,
      coalesce(r_item.discount_amount, 0),
      coalesce(r_item.product_tax, 0),
      coalesce(r_item.tax_amount, 0),
      coalesce(v_line_extension_amount, 0),
      coalesce(v_total_amount, 0),
      coalesce(r_item.name, r_item.product_name, 'Item'),
      coalesce(r_item.product_sku, 'SKU-' || v_idx::text),
      1,
      null,
      false,
      case when coalesce(r_item.tax_amount, 0) > 0 then 18 else 21 end,
      to_jsonb(r_item)
    );
  end loop;

  insert into public.electronic_invoice_events (
    electronic_invoice_id,
    event_type,
    status_before,
    status_after,
    message
  )
  values (
    v_invoice_id,
    'draft_created',
    null,
    'draft',
    'Invoice draft created from sale'
  );

  perform public.log_fiscal_provider_event(
    p_store_id,
    p_provider,
    p_environment,
    'invoice',
    v_invoice_id,
    'draft_created',
    null,
    null,
    null,
    null,
    jsonb_build_object('sale_id', p_sale_id)
  );

  return v_invoice_id;
end;
$$;

create or replace function public.get_electronic_invoices(
  p_store_id uuid,
  p_environment public.fiscal_env default null,
  p_status public.fiscal_doc_status default null,
  p_sale_id uuid default null,
  p_search text default null,
  p_date_from timestamptz default null,
  p_date_to timestamptz default null,
  p_limit integer default 20,
  p_offset integer default 0
) returns table(
  id uuid,
  store_id uuid,
  sale_id uuid,
  sale_number bigint,
  provider public.fiscal_provider,
  environment public.fiscal_env,
  status public.fiscal_doc_status,
  provider_document_id bigint,
  numbering_range_id bigint,
  document_code text,
  operation_type text,
  reference_code text,
  invoice_number text,
  cufe text,
  payment_form text,
  payment_method_code text,
  issue_date date,
  validated_at timestamptz,
  customer_name text,
  customer_email text,
  customer_document text,
  total_amount numeric,
  sale_subtotal numeric,
  sale_total numeric,
  sale_payment_method public.payment_method,
  sale_employee_name text,
  cash_register_name text,
  total_items_quantity numeric,
  dian_status text,
  error_code text,
  error_message text,
  pdf_url text,
  xml_url text,
  created_at timestamptz,
  updated_at timestamptz,
  credit_notes_count bigint,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_search text;
begin
  if p_store_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if coalesce(p_limit, 0) <= 0 or coalesce(p_offset, -1) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  if p_date_from is not null and p_date_to is not null and p_date_from > p_date_to then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  v_search := nullif(btrim(p_search), '');

  return query
  with filtered as (
    select
      ei.id,
      ei.store_id,
      ei.sale_id,
      ei.sale_number,
      ei.provider,
      ei.environment,
      ei.status,
      ei.provider_document_id,
      ei.numbering_range_id,
      ei.document_code,
      ei.operation_type,
      ei.reference_code,
      ei.invoice_number,
      ei.cufe,
      ei.payment_form,
      ei.payment_method_code,
      ei.issue_date,
      ei.validated_at,
      coalesce(
        nullif(ei.customer_snapshot ->> 'legal_name', ''),
        nullif(ei.customer_snapshot ->> 'full_name', ''),
        nullif(ei.customer_snapshot ->> 'company', ''),
        nullif(ei.customer_snapshot ->> 'trade_name', ''),
        'Cliente'
      ) as customer_name,
      coalesce(
        nullif(ei.customer_snapshot ->> 'billing_email', ''),
        nullif(ei.customer_snapshot ->> 'email', '')
      ) as customer_email,
      coalesce(
        nullif(ei.customer_snapshot ->> 'tax_id', ''),
        nullif(ei.customer_snapshot ->> 'document_id', '')
      ) as customer_document,
      coalesce(
        nullif(ei.totals_snapshot ->> 'total', '')::numeric,
        nullif(ei.totals_snapshot ->> 'grand_total', '')::numeric,
        0::numeric
      ) as total_amount,
      coalesce(s.subtotal, 0::numeric) as sale_subtotal,
      coalesce(s.grand_total, 0::numeric) as sale_total,
      s.payment_method as sale_payment_method,
      coalesce(e.full_name, 'Unknown Employee') as sale_employee_name,
      coalesce(cr.name, 'Sin caja') as cash_register_name,
      coalesce(items.total_items_quantity, 0::numeric) as total_items_quantity,
      ei.dian_status,
      ei.error_code,
      ei.error_message,
      ei.pdf_url,
      ei.xml_url,
      ei.created_at,
      ei.updated_at,
      (
        select count(*)
        from public.electronic_credit_notes ecn
        where ecn.electronic_invoice_id = ei.id
      ) as credit_notes_count
    from public.electronic_invoices ei
    left join public.sales s on s.id = ei.sale_id
    left join public.employees e on e.id = s.employee_id
    left join public.cash_registers cr on cr.id = s.cash_register_id
    left join lateral (
      select coalesce(sum(eii.quantity), 0::numeric) as total_items_quantity
      from public.electronic_invoice_items eii
      where eii.electronic_invoice_id = ei.id
    ) items on true
    where ei.store_id = p_store_id
      and (p_environment is null or ei.environment = p_environment)
      and (p_status is null or ei.status = p_status)
      and (p_sale_id is null or ei.sale_id = p_sale_id)
      and (p_date_from is null or ei.created_at >= p_date_from)
      and (p_date_to is null or ei.created_at <= p_date_to)
      and (
        v_search is null
        or ei.reference_code ilike '%' || v_search || '%'
        or coalesce(ei.invoice_number, '') ilike '%' || v_search || '%'
        or coalesce(ei.cufe, '') ilike '%' || v_search || '%'
        or ei.sale_id::text ilike '%' || v_search || '%'
        or coalesce(ei.sale_number::text, '') ilike '%' || v_search || '%'
        or coalesce(ei.error_code, '') ilike '%' || v_search || '%'
        or coalesce(ei.error_message, '') ilike '%' || v_search || '%'
        or coalesce(ei.customer_snapshot ->> 'legal_name', '') ilike '%' || v_search || '%'
        or coalesce(ei.customer_snapshot ->> 'full_name', '') ilike '%' || v_search || '%'
        or coalesce(ei.customer_snapshot ->> 'tax_id', '') ilike '%' || v_search || '%'
        or coalesce(e.full_name, '') ilike '%' || v_search || '%'
      )
  )
  select
    f.id,
    f.store_id,
    f.sale_id,
    f.sale_number,
    f.provider,
    f.environment,
    f.status,
    f.provider_document_id,
    f.numbering_range_id,
    f.document_code,
    f.operation_type,
    f.reference_code,
    f.invoice_number,
    f.cufe,
    f.payment_form,
    f.payment_method_code,
    f.issue_date,
    f.validated_at,
    f.customer_name,
    f.customer_email,
    f.customer_document,
    f.total_amount,
    f.sale_subtotal,
    f.sale_total,
    f.sale_payment_method,
    f.sale_employee_name,
    f.cash_register_name,
    f.total_items_quantity,
    f.dian_status,
    f.error_code,
    f.error_message,
    f.pdf_url,
    f.xml_url,
    f.created_at,
    f.updated_at,
    f.credit_notes_count,
    count(*) over() as total_count
  from filtered f
  order by f.created_at desc
  limit p_limit
  offset p_offset;
end;
$$;
