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
