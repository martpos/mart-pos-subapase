-- Add customers domain and integrate optional customer assignment in sale creation.

create table if not exists public.customers (
  id uuid primary key default extensions.uuid_generate_v4(),
  store_id uuid not null,
  business_id uuid not null,
  full_name text not null,
  phone text not null,
  email text,
  document_id text,
  address text,
  notes text,
  is_active boolean not null default true,
  created_by_employee_id uuid,
  updated_by_employee_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint customers_full_name_check check (btrim(full_name) <> ''),
  constraint customers_phone_check check (btrim(phone) <> ''),
  constraint customers_store_phone_key unique (store_id, phone),
  constraint customers_store_email_key unique nulls not distinct (store_id, email),
  constraint customers_business_id_fkey
    foreign key (business_id) references public.business(id) on delete cascade,
  constraint customers_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade,
  constraint customers_created_by_employee_id_fkey
    foreign key (created_by_employee_id) references public.employees(id),
  constraint customers_updated_by_employee_id_fkey
    foreign key (updated_by_employee_id) references public.employees(id)
);

create index if not exists idx_customers_store_created_at
  on public.customers(store_id, created_at desc);

create index if not exists idx_customers_store_is_active
  on public.customers(store_id, is_active);

create index if not exists idx_customers_store_full_name
  on public.customers(store_id, lower(full_name));

alter table public.sales
  add column if not exists customer_id uuid;

do $$
begin
  if not exists (
    select 1
    from pg_constraint
    where conname = 'sales_customer_id_fkey'
      and conrelid = 'public.sales'::regclass
  ) then
    alter table public.sales
      add constraint sales_customer_id_fkey
      foreign key (customer_id) references public.customers(id) on delete set null;
  end if;
end;
$$;

create index if not exists idx_sales_customer_id
  on public.sales(customer_id)
  where customer_id is not null;

drop function if exists public.create_customer(
  uuid,
  text,
  text,
  text,
  text,
  text,
  text,
  uuid
);

create or replace function public.create_customer(
  p_store_id uuid,
  p_full_name text,
  p_phone text,
  p_email text default null,
  p_document_id text default null,
  p_address text default null,
  p_notes text default null,
  p_actor_employee_id uuid default null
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
    phone,
    email,
    document_id,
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
    btrim(p_phone),
    nullif(btrim(p_email), ''),
    nullif(btrim(p_document_id), ''),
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
  uuid
) from public;

grant execute on function public.create_customer(
  uuid,
  text,
  text,
  text,
  text,
  text,
  text,
  uuid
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
  full_name text,
  phone text,
  email text,
  document_id text,
  address text,
  notes text,
  is_active boolean,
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
    c.phone,
    c.email,
    c.document_id,
    c.address,
    c.notes,
    c.is_active,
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
        or c.phone ilike '%' || btrim(p_search) || '%'
        or coalesce(c.email, '') ilike '%' || btrim(p_search) || '%'
        or coalesce(c.document_id, '') ilike '%' || btrim(p_search) || '%'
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
    'phone', v_customer.phone,
    'email', v_customer.email,
    'document_id', v_customer.document_id,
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

drop function if exists public.set_customer_data(
  uuid,
  text,
  text,
  text,
  text,
  text,
  text,
  uuid
);

create or replace function public.set_customer_data(
  p_customer_id uuid,
  p_full_name text default null,
  p_phone text default null,
  p_email text default null,
  p_document_id text default null,
  p_address text default null,
  p_notes text default null,
  p_actor_employee_id uuid default null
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

  update public.customers c
  set full_name = coalesce(nullif(btrim(p_full_name), ''), c.full_name),
      phone = coalesce(nullif(btrim(p_phone), ''), c.phone),
      email = case when p_email is null then c.email else nullif(btrim(p_email), '') end,
      document_id = case when p_document_id is null then c.document_id else nullif(btrim(p_document_id), '') end,
      address = case when p_address is null then c.address else nullif(btrim(p_address), '') end,
      notes = case when p_notes is null then c.notes else nullif(btrim(p_notes), '') end,
      updated_by_employee_id = (v_ctx ->> 'target_employee_id')::uuid,
      updated_at = now()
  where c.id = p_customer_id
  returning *
    into v_updated;

  return json_build_object(
    'id', v_updated.id,
    'full_name', v_updated.full_name,
    'phone', v_updated.phone,
    'email', v_updated.email,
    'document_id', v_updated.document_id,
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
  uuid
) from public;

grant execute on function public.set_customer_data(
  uuid,
  text,
  text,
  text,
  text,
  text,
  text,
  uuid
) to authenticated, service_role;

drop function if exists public.set_customer_status(uuid, boolean, uuid);

create or replace function public.set_customer_status(
  p_customer_id uuid,
  p_is_active boolean,
  p_actor_employee_id uuid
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
  if p_customer_id is null or p_actor_employee_id is null or p_is_active is null then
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

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  update public.customers c
  set is_active = p_is_active,
      updated_by_employee_id = (v_ctx ->> 'target_employee_id')::uuid,
      updated_at = now()
  where c.id = p_customer_id
  returning *
    into v_updated;

  return json_build_object(
    'id', v_updated.id,
    'is_active', v_updated.is_active,
    'updated_at', v_updated.updated_at
  );
end;
$$;

revoke all on function public.set_customer_status(uuid, boolean, uuid) from public;
grant execute on function public.set_customer_status(uuid, boolean, uuid) to authenticated, service_role;

create or replace function public.create_sale_pos(
  p_store_id uuid,
  p_cash_session_id uuid,
  p_items jsonb,
  p_method public.payment_method,
  p_amount numeric,
  p_invoice_id bigint default null,
  p_money_received numeric default null,
  p_sale_date timestamptz default null,
  p_is_offline boolean default false,
  p_change_amount numeric default 0,
  p_employee_id uuid default null,
  p_customer_id uuid default null
) returns public.sales
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_plan_ctx jsonb;
  v_actor_employee_id uuid;
  v_sess record;
  v_sale public.sales;
  v_business uuid;
  v_max_sales_per_month int;
  v_sales_current_month int;
  v_subtotal numeric := 0;
  v_discount numeric := 0;
  v_tax numeric := 0;
  v_total numeric := 0;
  v_item jsonb;
  v_pid uuid;
  v_qty numeric;
  v_price numeric;
  v_disc numeric;
  v_taxamount numeric;
  v_pname text;
  v_product_name text;
  v_original_price numeric(14,2);
  v_cost numeric(14,2);
  v_has_exp boolean;
  v_sale_date timestamptz;
  v_customer public.customers;
begin
  if p_store_id is null
     or p_cash_session_id is null
     or p_method is null
     or p_amount is null
     or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);
  v_plan_ctx := public.get_auth_plan_usage_context(p_store_id);
  v_actor_employee_id := (v_ctx ->> 'target_employee_id')::uuid;

  select *
    into v_sess
  from public.cash_sessions cs
  where cs.id = p_cash_session_id
    and cs.status = 'open'
  limit 1;

  if not found then
    raise exception 'BAD_REQUEST';
  end if;

  if v_sess.store_id is distinct from p_store_id then
    raise exception 'BAD_REQUEST';
  end if;

  select s.business_id
    into v_business
  from public.stores s
  where s.id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  v_max_sales_per_month := nullif(v_plan_ctx #>> '{limits,max_sales_per_month}', '')::int;
  v_sales_current_month := coalesce((v_plan_ctx #>> '{usage,sales_current_month}')::int, 0);

  if v_max_sales_per_month is not null and v_sales_current_month >= v_max_sales_per_month then
    raise exception 'PLAN_LIMIT_REACHED';
  end if;

  v_sale_date := coalesce(p_sale_date, now());

  if p_customer_id is not null then
    select *
      into v_customer
    from public.customers c
    where c.id = p_customer_id
      and c.store_id = p_store_id
    limit 1;

    if not found then
      raise exception 'CUSTOMER_NOT_FOUND';
    end if;

    if v_customer.is_active is distinct from true then
      raise exception 'CUSTOMER_INACTIVE';
    end if;
  end if;

  for v_item in
    select * from jsonb_array_elements(coalesce(p_items, '[]'::jsonb))
  loop
    v_qty := coalesce((v_item ->> 'qty')::numeric, 0);
    v_price := coalesce((v_item ->> 'unit_price')::numeric, 0);
    v_disc := coalesce((v_item ->> 'discount')::numeric, 0);
    v_taxamount := coalesce((v_item ->> 'tax')::numeric, 0);

    if v_qty <= 0 then
      raise exception 'INVALID_QUANTITY';
    end if;

    v_subtotal := v_subtotal + (v_qty * v_price);
    v_discount := v_discount + v_disc;
    v_tax := v_tax + v_taxamount;
  end loop;

  v_total := v_subtotal - v_discount + v_tax;

  insert into public.sales (
    business_id,
    store_id,
    cash_register_id,
    cash_session_id,
    employee_id,
    status,
    subtotal,
    discount_total,
    tax_total,
    grand_total,
    currency_code,
    payment_method,
    payment_amount,
    money_received,
    change_amount,
    customer_id,
    is_offline,
    paid_at,
    invoice_id,
    sale_date
  )
  values (
    v_business,
    p_store_id,
    v_sess.cash_register_id,
    p_cash_session_id,
    v_actor_employee_id,
    'completed',
    v_subtotal,
    v_discount,
    v_tax,
    v_total,
    'USD',
    p_method,
    p_amount,
    p_money_received,
    coalesce(p_change_amount, 0),
    p_customer_id,
    coalesce(p_is_offline, false),
    v_sale_date,
    p_invoice_id,
    v_sale_date
  )
  returning *
    into v_sale;

  for v_item in
    select * from jsonb_array_elements(coalesce(p_items, '[]'::jsonb))
  loop
    v_pid := (v_item ->> 'product_id')::uuid;
    v_qty := coalesce((v_item ->> 'qty')::numeric, 0);
    v_price := coalesce((v_item ->> 'unit_price')::numeric, 0);
    v_disc := coalesce((v_item ->> 'discount')::numeric, 0);
    v_taxamount := coalesce((v_item ->> 'tax')::numeric, 0);
    v_pname := nullif(v_item ->> 'name', '');

    select
      p.name,
      p.price,
      p.cost_price,
      p.has_expiration
      into v_product_name,
           v_original_price,
           v_cost,
           v_has_exp
    from public.products p
    where p.id = v_pid
    limit 1;

    if not found then
      raise exception 'PRODUCT_NOT_FOUND';
    end if;

    insert into public.sale_items (
      sale_id,
      store_id,
      product_id,
      employee_id,
      name,
      quantity,
      original_price,
      cost,
      unit_price,
      discount_amount,
      tax_amount
    )
    values (
      v_sale.id,
      p_store_id,
      v_pid,
      v_actor_employee_id,
      coalesce(v_pname, v_product_name),
      v_qty,
      coalesce(v_original_price, v_price),
      coalesce(v_cost, 0),
      v_price,
      v_disc,
      v_taxamount
    );

    if v_has_exp then
      perform public.consume_stock_fefo(
        p_store_id,
        v_pid,
        v_qty,
        v_sale.id
      );
    else
      insert into public.stock_movements (
        store_id,
        product_id,
        type,
        quantity,
        reason,
        ref_table,
        ref_id,
        created_by
      )
      values (
        p_store_id,
        v_pid,
        'out',
        v_qty,
        'sale',
        'sales',
        v_sale.id,
        v_actor_employee_id
      );
    end if;
  end loop;

  return v_sale;
end;
$$;

create or replace function public.create_sale(
  p_store_id uuid,
  p_cash_session_id uuid,
  p_items jsonb,
  p_method public.payment_method,
  p_amount numeric,
  p_employee_id uuid,
  p_customer_id uuid
) returns public.sales
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
begin
  return public.create_sale_pos(
    p_store_id,
    p_cash_session_id,
    p_items,
    p_method,
    p_amount,
    null,
    null,
    null,
    false,
    0,
    p_employee_id,
    p_customer_id
  );
end;
$$;

create or replace function public.create_sale(
  p_store_id uuid,
  p_cash_session_id uuid,
  p_items jsonb,
  p_method public.payment_method,
  p_amount numeric,
  p_invoice_id bigint,
  p_money_received numeric,
  p_sale_date timestamptz,
  p_employee_id uuid,
  p_customer_id uuid
) returns public.sales
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
begin
  return public.create_sale_pos(
    p_store_id,
    p_cash_session_id,
    p_items,
    p_method,
    p_amount,
    p_invoice_id,
    p_money_received,
    p_sale_date,
    false,
    0,
    p_employee_id,
    p_customer_id
  );
end;
$$;

create or replace function public.create_sale(
  p_store_id uuid,
  p_cash_session_id uuid,
  p_items jsonb,
  p_method public.payment_method,
  p_amount numeric,
  p_invoice_id bigint,
  p_money_received numeric,
  p_sale_date timestamptz,
  p_is_offline boolean,
  p_change_amount numeric,
  p_employee_id uuid,
  p_customer_id uuid
) returns public.sales
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
begin
  return public.create_sale_pos(
    p_store_id,
    p_cash_session_id,
    p_items,
    p_method,
    p_amount,
    p_invoice_id,
    p_money_received,
    p_sale_date,
    p_is_offline,
    p_change_amount,
    p_employee_id,
    p_customer_id
  );
end;
$$;

revoke all on function public.create_sale(
  uuid,
  uuid,
  jsonb,
  public.payment_method,
  numeric,
  uuid,
  uuid
) from public;

revoke all on function public.create_sale(
  uuid,
  uuid,
  jsonb,
  public.payment_method,
  numeric,
  bigint,
  numeric,
  timestamptz,
  uuid,
  uuid
) from public;

revoke all on function public.create_sale(
  uuid,
  uuid,
  jsonb,
  public.payment_method,
  numeric,
  bigint,
  numeric,
  timestamptz,
  boolean,
  numeric,
  uuid,
  uuid
) from public;

grant execute on function public.create_sale(
  uuid,
  uuid,
  jsonb,
  public.payment_method,
  numeric,
  uuid,
  uuid
) to authenticated, service_role;

grant execute on function public.create_sale(
  uuid,
  uuid,
  jsonb,
  public.payment_method,
  numeric,
  bigint,
  numeric,
  timestamptz,
  uuid,
  uuid
) to authenticated, service_role;

grant execute on function public.create_sale(
  uuid,
  uuid,
  jsonb,
  public.payment_method,
  numeric,
  bigint,
  numeric,
  timestamptz,
  boolean,
  numeric,
  uuid,
  uuid
) to authenticated, service_role;
