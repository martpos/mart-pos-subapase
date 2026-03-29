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
