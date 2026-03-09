-- Migration: remove_customer_document_id_and_restore_address
-- Created at: 20260308204307

begin;

drop trigger if exists trg_customers_sync_fiscal_completeness on public.customers;

-- Drop legacy function signatures that reference customers.document_id.
drop function if exists public.create_customer(uuid, text, text, text, text, text, uuid, text, text, text, text, text, text, text, integer, integer, integer, jsonb);
drop function if exists public.create_customer(uuid, text, text, text, text, uuid, text, text, text, text, text, text, text, integer, integer, integer, jsonb);
drop function if exists public.set_customer_data(uuid, text, text, text, text, text, uuid, text, text, text, text, text, text, text, integer, integer, integer, jsonb);
drop function if exists public.set_customer_data(uuid, text, text, text, text, uuid, text, text, text, text, text, text, text, integer, integer, integer, jsonb);
drop function if exists public.get_customers(uuid, text, boolean, integer, integer, uuid);
drop function if exists public.get_customer_by_id(uuid, uuid);
drop function if exists public.fiscal_create_invoice_draft(uuid, uuid, public.fiscal_env);

alter table public.customers add column if not exists address text;
alter table public.customers drop column if exists document_id;

-- Canonical helper: maintain customers.is_fiscal_complete and updated_at consistency.

create or replace function public.sync_customer_fiscal_completeness()
returns trigger
language plpgsql
as $$
declare
  v_usable_name text;
  v_usable_email text;
  v_document_number text;
begin
  v_usable_name := coalesce(nullif(btrim(new.legal_name), ''), nullif(btrim(new.full_name), ''));
  v_usable_email := coalesce(nullif(btrim(new.billing_email), ''), nullif(btrim(new.email), ''));
  v_document_number := nullif(btrim(new.document_number), '');

  new.is_fiscal_complete := (
    nullif(btrim(coalesce(new.document_type_code, '')), '') is not null
    and v_document_number is not null
    and v_usable_name is not null
    and nullif(btrim(coalesce(new.address, '')), '') is not null
    and new.municipality_id is not null
    and new.organization_type_id is not null
    and new.tribute_id is not null
    and v_usable_email is not null
  );

  if tg_op = 'UPDATE' then
    new.updated_at := now();
  end if;

  return new;
end;
$$;

-- Canonical trigger declarations: customer fiscal completeness.

drop trigger if exists trg_customers_sync_fiscal_completeness on public.customers;

create trigger trg_customers_sync_fiscal_completeness
before insert or update on public.customers
for each row execute function public.sync_customer_fiscal_completeness();

update public.customers set updated_at = updated_at where true;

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
  integer,
  integer,
  integer,
  jsonb
);

create or replace function public.create_customer(
  p_store_id uuid,
  p_full_name text,
  p_phone text,
  p_email text default null,
  p_address text default null,
  p_notes text default null,
  p_actor_employee_id uuid default null,
  p_legal_name text default null,
  p_trade_name text default null,
  p_billing_email text default null,
  p_billing_phone text default null,
  p_document_type_code text default null,
  p_document_number text default null,
  p_dv text default null,
  p_municipality_id integer default null,
  p_organization_type_id integer default null,
  p_tribute_id integer default null,
  p_fiscal_responsibilities jsonb default null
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
    full_name,
    legal_name,
    phone,
    billing_phone,
    email,
    billing_email,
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
    btrim(p_full_name),
    coalesce(nullif(btrim(p_legal_name), ''), btrim(p_full_name)),
    btrim(p_phone),
    coalesce(nullif(btrim(p_billing_phone), ''), btrim(p_phone)),
    nullif(btrim(coalesce(p_email, '')), ''),
    coalesce(nullif(btrim(p_billing_email), ''), nullif(btrim(coalesce(p_email, '')), '')),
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
  uuid,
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
  jsonb
) from public;

grant execute on function public.create_customer(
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
  integer,
  integer,
  integer,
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
  full_name text,
  legal_name text,
  phone text,
  billing_phone text,
  email text,
  billing_email text,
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
    c.full_name,
    c.legal_name,
    c.phone,
    c.billing_phone,
    c.email,
    c.billing_email,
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
    'full_name', v_customer.full_name,
    'legal_name', v_customer.legal_name,
    'trade_name', v_customer.trade_name,
    'phone', v_customer.phone,
    'billing_phone', v_customer.billing_phone,
    'email', v_customer.email,
    'billing_email', v_customer.billing_email,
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
  integer,
  integer,
  integer,
  jsonb
);

create or replace function public.set_customer_data(
  p_customer_id uuid,
  p_full_name text default null,
  p_phone text default null,
  p_email text default null,
  p_address text default null,
  p_notes text default null,
  p_actor_employee_id uuid default null,
  p_legal_name text default null,
  p_trade_name text default null,
  p_billing_email text default null,
  p_billing_phone text default null,
  p_document_type_code text default null,
  p_document_number text default null,
  p_dv text default null,
  p_municipality_id integer default null,
  p_organization_type_id integer default null,
  p_tribute_id integer default null,
  p_fiscal_responsibilities jsonb default null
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

  update public.customers c
  set full_name = coalesce(nullif(btrim(p_full_name), ''), c.full_name),
      phone = coalesce(nullif(btrim(p_phone), ''), c.phone),
      email = case when p_email is null then c.email else nullif(btrim(p_email), '') end,
      address = case when p_address is null then c.address else nullif(btrim(p_address), '') end,
      notes = case when p_notes is null then c.notes else nullif(btrim(p_notes), '') end,
      legal_name = case when p_legal_name is null then c.legal_name else nullif(btrim(p_legal_name), '') end,
      trade_name = case when p_trade_name is null then c.trade_name else nullif(btrim(p_trade_name), '') end,
      billing_email = case when p_billing_email is null then c.billing_email else nullif(btrim(p_billing_email), '') end,
      billing_phone = case when p_billing_phone is null then c.billing_phone else nullif(btrim(p_billing_phone), '') end,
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
    'full_name', v_updated.full_name,
    'phone', v_updated.phone,
    'email', v_updated.email,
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
  uuid,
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
  jsonb
) from public;

grant execute on function public.set_customer_data(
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
  integer,
  integer,
  integer,
  jsonb
) to authenticated, service_role;

-- Canonical RPC: create invoice draft from an existing sale and freeze invoice lines.

drop function if exists public.fiscal_create_invoice_draft(uuid, uuid, public.fiscal_env);

create or replace function public.fiscal_create_invoice_draft(
  p_store_id uuid,
  p_sale_id uuid,
  p_environment public.fiscal_env default 'sandbox'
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
  if p_store_id is null or p_sale_id is null then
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
    '21'
  );

  v_reference_code := 'SALE-' || p_sale_id::text;

  insert into public.electronic_invoices (
    store_id,
    sale_id,
    provider,
    environment,
    status,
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
    'factus',
    p_environment,
    'draft',
    v_range.factus_numbering_range_id,
    '01',
    '10',
    v_reference_code,
    current_date,
    '1',
    '10',
    jsonb_build_object(
      'id', v_customer.id,
      'identification', coalesce(v_customer.document_number, '222222222222'),
      'dv', v_customer.dv,
      'company', coalesce(v_customer.legal_name, v_customer.full_name, ''),
      'trade_name', coalesce(v_customer.trade_name, ''),
      'names', coalesce(v_customer.legal_name, v_customer.full_name, 'Consumidor final'),
      'address', coalesce(v_customer.address, v_profile.address, 'NA'),
      'email', coalesce(v_customer.billing_email, v_customer.email, v_profile.email, 'na@example.com'),
      'phone', coalesce(v_customer.billing_phone, v_customer.phone, v_profile.phone, '0000000000'),
      'legal_organization_id', coalesce(v_customer.organization_type_id, 2),
      'tribute_id', coalesce(v_customer.tribute_id, 21),
      'identification_document_id',
        coalesce(
          case
            when v_customer.document_type_code ~ '^[0-9]+$' then v_customer.document_type_code::integer
            else null
          end,
          3
        ),
      'municipality_id', coalesce(v_customer.municipality_id, v_profile.municipality_id)
    ),
    jsonb_build_object(
      'store_id', v_profile.store_id,
      'legal_name', v_profile.legal_name,
      'commercial_name', v_profile.commercial_name,
      'nit', v_profile.nit,
      'dv', v_profile.dv,
      'email', v_profile.email,
      'phone', v_profile.phone,
      'address', v_profile.address,
      'municipality_id', v_profile.municipality_id,
      'tribute_id', v_profile.tribute_id,
      'organization_type_id', v_profile.organization_type_id,
      'identification_document_id', v_profile.identification_document_id,
      'responsibilities', v_profile.responsibilities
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

  return v_invoice_id;
end;
$$;

revoke all on function public.fiscal_create_invoice_draft(uuid, uuid, public.fiscal_env) from public;
grant execute on function public.fiscal_create_invoice_draft(uuid, uuid, public.fiscal_env) to service_role;

commit;
