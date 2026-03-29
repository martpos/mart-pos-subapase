-- Migration: add_multi_country_customer_fiscal_core

alter table public.customers
  add column if not exists country_code text not null default 'CO';

alter table public.customers
  add column if not exists tax_id text;

alter table public.customers
  add column if not exists country_fiscal_data jsonb not null default '{}'::jsonb;

update public.customers
set tax_id = coalesce(tax_id, document_number),
    country_fiscal_data = coalesce(country_fiscal_data, '{}'::jsonb)
      || jsonb_build_object(
        'municipality_id', municipality_id,
        'organization_type_id', organization_type_id,
        'tribute_id', tribute_id,
        'fiscal_responsibilities', fiscal_responsibilities,
        'dv', dv
      )
where tax_id is null
   or country_fiscal_data = '{}'::jsonb;

alter table public.customers
  drop constraint if exists customers_country_fiscal_data_object_check;

alter table public.customers
  add constraint customers_country_fiscal_data_object_check
  check (jsonb_typeof(country_fiscal_data) = 'object');

drop function if exists public.create_customer(uuid, text, text, text, text, text, uuid, text, text, text, text, text, text, text, integer, integer, integer, jsonb);
drop function if exists public.set_customer_data(uuid, text, text, text, text, text, uuid, text, text, text, text, text, text, text, integer, integer, integer, jsonb);

-- Canonical helper: maintain customers.is_fiscal_complete and updated_at consistency.

create or replace function public.sync_customer_fiscal_completeness()
returns trigger
language plpgsql
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_usable_name text;
  v_usable_email text;
  v_tax_identifier text;
  v_municipality_id integer;
  v_organization_type_id integer;
  v_tribute_id integer;
begin
  v_usable_name := coalesce(nullif(btrim(new.legal_name), ''), nullif(btrim(new.full_name), ''));
  v_usable_email := coalesce(nullif(btrim(new.billing_email), ''), nullif(btrim(new.email), ''));
  v_tax_identifier := coalesce(nullif(btrim(new.tax_id), ''), nullif(btrim(new.document_number), ''));
  v_municipality_id := coalesce(
    new.municipality_id,
    nullif(new.country_fiscal_data ->> 'municipality_id', '')::integer
  );
  v_organization_type_id := coalesce(
    new.organization_type_id,
    nullif(new.country_fiscal_data ->> 'organization_type_id', '')::integer
  );
  v_tribute_id := coalesce(
    new.tribute_id,
    nullif(new.country_fiscal_data ->> 'tribute_id', '')::integer
  );

  new.is_fiscal_complete := (
    nullif(btrim(coalesce(new.document_type_code, '')), '') is not null
    and v_tax_identifier is not null
    and v_usable_name is not null
    and nullif(btrim(coalesce(new.address, '')), '') is not null
    and v_municipality_id is not null
    and v_organization_type_id is not null
    and v_tribute_id is not null
    and v_usable_email is not null
  );

  if tg_op = 'UPDATE' then
    new.updated_at := now();
  end if;

  return new;
end;
$$;

-- Canonical RPC: create customer with mandatory actor-context validation.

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
  p_country_code text default 'CO',
  p_email text default null,
  p_address text default null,
  p_notes text default null,
  p_actor_employee_id uuid default null,
  p_legal_name text default null,
  p_trade_name text default null,
  p_billing_email text default null,
  p_billing_phone text default null,
  p_tax_id text default null,
  p_document_type_code text default null,
  p_document_number text default null,
  p_dv text default null,
  p_municipality_id integer default null,
  p_organization_type_id integer default null,
  p_tribute_id integer default null,
  p_fiscal_responsibilities jsonb default null,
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

  if p_document_type_code is not null and btrim(p_document_type_code) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_document_number is not null and btrim(p_document_number) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_fiscal_responsibilities is not null and jsonb_typeof(p_fiscal_responsibilities) <> 'array' then
    raise exception 'BAD_REQUEST';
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
    document_number,
    trade_name,
    document_type_code,
    dv,
    municipality_id,
    organization_type_id,
    tribute_id,
    fiscal_responsibilities,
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
    coalesce(nullif(btrim(p_tax_id), ''), nullif(btrim(p_document_number), '')),
    coalesce(p_country_fiscal_data, '{}'::jsonb) || jsonb_strip_nulls(jsonb_build_object(
      'municipality_id', p_municipality_id,
      'organization_type_id', p_organization_type_id,
      'tribute_id', p_tribute_id,
      'fiscal_responsibilities', p_fiscal_responsibilities,
      'dv', case when p_dv is null then null else nullif(btrim(p_dv), '') end
    )),
    nullif(btrim(p_document_number), ''),
    nullif(btrim(p_trade_name), ''),
    nullif(btrim(p_document_type_code), ''),
    nullif(btrim(p_dv), ''),
    p_municipality_id,
    p_organization_type_id,
    p_tribute_id,
    coalesce(p_fiscal_responsibilities, '[]'::jsonb),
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
) from public;

grant execute on function public.create_customer(
  uuid,
  text,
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
) to authenticated, service_role;

-- Canonical RPC: list customers with actor-context validation.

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
  document_type_code text,
  document_number text,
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
    c.document_type_code,
    c.document_number,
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
        or coalesce(c.document_number, '') ilike '%' || btrim(p_search) || '%'
      )
    )
  order by c.created_at desc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_customers(
  uuid,
  text,
  boolean,
  integer,
  integer,
  uuid
) from public;

grant execute on function public.get_customers(
  uuid,
  text,
  boolean,
  integer,
  integer,
  uuid
) to authenticated, service_role;

-- Canonical RPC: fetch customer by id with actor-context validation.

drop function if exists public.get_customer_by_id(uuid, uuid);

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
    'document_type_code', v_customer.document_type_code,
    'document_number', v_customer.document_number,
    'dv', v_customer.dv,
    'municipality_id', v_customer.municipality_id,
    'organization_type_id', v_customer.organization_type_id,
    'tribute_id', v_customer.tribute_id,
    'fiscal_responsibilities', v_customer.fiscal_responsibilities,
    'is_fiscal_complete', v_customer.is_fiscal_complete,
    'address', v_customer.address,
    'notes', v_customer.notes,
    'is_active', v_customer.is_active,
    'created_at', v_customer.created_at,
    'updated_at', v_customer.updated_at
  );
end;
$$;

revoke all on function public.get_customer_by_id(uuid, uuid) from public;
grant execute on function public.get_customer_by_id(uuid, uuid) to authenticated, service_role;

-- Canonical RPC: update customer data with actor-context validation.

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
  p_full_name text default null,
  p_phone text default null,
  p_country_code text default null,
  p_email text default null,
  p_address text default null,
  p_notes text default null,
  p_actor_employee_id uuid default null,
  p_legal_name text default null,
  p_trade_name text default null,
  p_billing_email text default null,
  p_billing_phone text default null,
  p_tax_id text default null,
  p_document_type_code text default null,
  p_document_number text default null,
  p_dv text default null,
  p_municipality_id integer default null,
  p_organization_type_id integer default null,
  p_tribute_id integer default null,
  p_fiscal_responsibilities jsonb default null,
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

  if p_document_type_code is not null and btrim(p_document_type_code) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_document_number is not null and btrim(p_document_number) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_fiscal_responsibilities is not null and jsonb_typeof(p_fiscal_responsibilities) <> 'array' then
    raise exception 'BAD_REQUEST';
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
      country_fiscal_data = coalesce(c.country_fiscal_data, '{}'::jsonb)
        || coalesce(p_country_fiscal_data, '{}'::jsonb)
        || jsonb_strip_nulls(jsonb_build_object(
          'municipality_id', p_municipality_id,
          'organization_type_id', p_organization_type_id,
          'tribute_id', p_tribute_id,
          'fiscal_responsibilities', p_fiscal_responsibilities,
          'dv', case when p_dv is null then null else nullif(btrim(p_dv), '') end
        )),
      document_type_code = case when p_document_type_code is null then c.document_type_code else nullif(btrim(p_document_type_code), '') end,
      document_number = case when p_document_number is null then c.document_number else nullif(btrim(p_document_number), '') end,
      dv = case when p_dv is null then c.dv else nullif(btrim(p_dv), '') end,
      municipality_id = coalesce(p_municipality_id, c.municipality_id),
      organization_type_id = coalesce(p_organization_type_id, c.organization_type_id),
      tribute_id = coalesce(p_tribute_id, c.tribute_id),
      fiscal_responsibilities = coalesce(p_fiscal_responsibilities, c.fiscal_responsibilities),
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
    'document_type_code', v_updated.document_type_code,
    'document_number', v_updated.document_number,
    'dv', v_updated.dv,
    'municipality_id', v_updated.municipality_id,
    'organization_type_id', v_updated.organization_type_id,
    'tribute_id', v_updated.tribute_id,
    'fiscal_responsibilities', v_updated.fiscal_responsibilities,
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
  text,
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
) from public;

grant execute on function public.set_customer_data(
  uuid,
  text,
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
) to authenticated, service_role;
