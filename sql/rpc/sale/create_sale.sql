-- Canonical RPC: create sale with mandatory actor-context helper validation.
-- NOTE: migration is responsible for dropping legacy overloads.

drop function if exists public.create_sale_pos(
  uuid,
  uuid,
  public.fiscal_env,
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
);

create or replace function public.create_sale_pos(
  p_store_id uuid,
  p_cash_session_id uuid,
  p_environment public.fiscal_env,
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
     or p_environment is null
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
    and cs.environment = p_environment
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
      and c.environment = p_environment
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
    environment,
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
    p_environment,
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
      and p.store_id = p_store_id
      and p.environment = p_environment
      and p.is_deleted = false
    limit 1;

    if not found then
      raise exception 'PRODUCT_NOT_FOUND';
    end if;

    insert into public.sale_items (
      sale_id,
      store_id,
      environment,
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
      p_environment,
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
        p_environment,
        v_qty,
        v_sale.id,
        v_actor_employee_id
      );
    else
      insert into public.stock_movements (
        store_id,
        product_id,
        environment,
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
        p_environment,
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
  p_environment public.fiscal_env,
  p_items jsonb,
  p_method public.payment_method,
  p_amount numeric,
  p_employee_id uuid
) returns public.sales
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
begin
  return public.create_sale_pos(
    p_store_id,
    p_cash_session_id,
    p_environment,
    p_items,
    p_method,
    p_amount,
    null,
    null,
    null,
    false,
    0,
    p_employee_id
  );
end;
$$;

create or replace function public.create_sale(
  p_store_id uuid,
  p_cash_session_id uuid,
  p_environment public.fiscal_env,
  p_items jsonb,
  p_method public.payment_method,
  p_amount numeric,
  p_invoice_id bigint,
  p_money_received numeric,
  p_sale_date timestamptz,
  p_employee_id uuid
) returns public.sales
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
begin
  return public.create_sale_pos(
    p_store_id,
    p_cash_session_id,
    p_environment,
    p_items,
    p_method,
    p_amount,
    p_invoice_id,
    p_money_received,
    p_sale_date,
    false,
    0,
    p_employee_id
  );
end;
$$;

create or replace function public.create_sale(
  p_store_id uuid,
  p_cash_session_id uuid,
  p_environment public.fiscal_env,
  p_items jsonb,
  p_method public.payment_method,
  p_amount numeric,
  p_invoice_id bigint,
  p_money_received numeric,
  p_sale_date timestamptz,
  p_is_offline boolean,
  p_change_amount numeric,
  p_employee_id uuid
) returns public.sales
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
begin
  return public.create_sale_pos(
    p_store_id,
    p_cash_session_id,
    p_environment,
    p_items,
    p_method,
    p_amount,
    p_invoice_id,
    p_money_received,
    p_sale_date,
    p_is_offline,
    p_change_amount,
    p_employee_id
  );
end;
$$;

create or replace function public.create_sale(
  p_store_id uuid,
  p_cash_session_id uuid,
  p_environment public.fiscal_env,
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
    p_environment,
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
  p_environment public.fiscal_env,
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
    p_environment,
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
  p_environment public.fiscal_env,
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
    p_environment,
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
  uuid, uuid, public.fiscal_env, jsonb, public.payment_method, numeric, uuid
) from public;
revoke all on function public.create_sale(
  uuid, uuid, public.fiscal_env, jsonb, public.payment_method, numeric, uuid, uuid
) from public;
revoke all on function public.create_sale(
  uuid, uuid, public.fiscal_env, jsonb, public.payment_method, numeric, bigint, numeric, timestamptz, uuid, uuid
) from public;
revoke all on function public.create_sale(
  uuid, uuid, public.fiscal_env, jsonb, public.payment_method, numeric, bigint, numeric, timestamptz, boolean, numeric, uuid, uuid
) from public;
revoke all on function public.create_sale(
  uuid, uuid, public.fiscal_env, jsonb, public.payment_method, numeric, bigint, numeric, timestamptz, uuid
) from public;
revoke all on function public.create_sale(
  uuid, uuid, public.fiscal_env, jsonb, public.payment_method, numeric, bigint, numeric, timestamptz, boolean, numeric, uuid
) from public;

grant execute on function public.create_sale(
  uuid, uuid, public.fiscal_env, jsonb, public.payment_method, numeric, uuid
) to authenticated, service_role;
grant execute on function public.create_sale(
  uuid, uuid, public.fiscal_env, jsonb, public.payment_method, numeric, uuid, uuid
) to authenticated, service_role;
grant execute on function public.create_sale(
  uuid, uuid, public.fiscal_env, jsonb, public.payment_method, numeric, bigint, numeric, timestamptz, uuid, uuid
) to authenticated, service_role;
grant execute on function public.create_sale(
  uuid, uuid, public.fiscal_env, jsonb, public.payment_method, numeric, bigint, numeric, timestamptz, boolean, numeric, uuid, uuid
) to authenticated, service_role;
grant execute on function public.create_sale(
  uuid, uuid, public.fiscal_env, jsonb, public.payment_method, numeric, bigint, numeric, timestamptz, uuid
) to authenticated, service_role;
grant execute on function public.create_sale(
  uuid, uuid, public.fiscal_env, jsonb, public.payment_method, numeric, bigint, numeric, timestamptz, boolean, numeric, uuid
) to authenticated, service_role;
