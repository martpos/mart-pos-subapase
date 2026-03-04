-- Refactor create_sale overloads to require actor context helper and enforce sales/month limits.

-- Drop legacy overloads (without p_employee_id).
drop function if exists public.create_sale(
  uuid,
  uuid,
  jsonb,
  public.payment_method,
  numeric
);

drop function if exists public.create_sale(
  uuid,
  uuid,
  jsonb,
  public.payment_method,
  numeric,
  bigint,
  numeric,
  timestamptz
);

drop function if exists public.create_sale(
  uuid,
  uuid,
  jsonb,
  public.payment_method,
  numeric,
  bigint,
  numeric,
  timestamptz,
  boolean,
  numeric
);

-- Drop new overloads if they already exist (safe re-run).
drop function if exists public.create_sale(
  uuid,
  uuid,
  jsonb,
  public.payment_method,
  numeric,
  uuid
);

drop function if exists public.create_sale(
  uuid,
  uuid,
  jsonb,
  public.payment_method,
  numeric,
  bigint,
  numeric,
  timestamptz,
  uuid
);

drop function if exists public.create_sale(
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
  uuid
);

drop function if exists public.create_sale_pos(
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
  uuid
);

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
  p_employee_id uuid default null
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
  v_has_exp boolean;
  v_sale_date timestamptz;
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

    insert into public.sale_items (
      sale_id,
      store_id,
      product_id,
      employee_id,
      name,
      quantity,
      unit_price,
      discount_amount,
      tax_amount
    )
    values (
      v_sale.id,
      p_store_id,
      v_pid,
      v_actor_employee_id,
      coalesce(v_pname, (select p.name from public.products p where p.id = v_pid)),
      v_qty,
      v_price,
      v_disc,
      v_taxamount
    );

    select p.has_expiration
      into v_has_exp
    from public.products p
    where p.id = v_pid;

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

alter function public.create_sale_pos(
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
  uuid
) owner to postgres;

alter function public.create_sale(
  uuid,
  uuid,
  jsonb,
  public.payment_method,
  numeric,
  uuid
) owner to postgres;

alter function public.create_sale(
  uuid,
  uuid,
  jsonb,
  public.payment_method,
  numeric,
  bigint,
  numeric,
  timestamptz,
  uuid
) owner to postgres;

alter function public.create_sale(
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
  uuid
) owner to postgres;

revoke all on function public.create_sale_pos(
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
  uuid
) from public;

revoke all on function public.create_sale(
  uuid,
  uuid,
  jsonb,
  public.payment_method,
  numeric,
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
  uuid
) from public;

grant execute on function public.create_sale(
  uuid,
  uuid,
  jsonb,
  public.payment_method,
  numeric,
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
  uuid
) to authenticated, service_role;
