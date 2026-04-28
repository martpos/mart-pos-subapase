-- Canonical RPC: create sale with mandatory actor-context helper validation.
-- Supports the 5 product kinds (unit, presentation, bulk, variant, variant_child).
-- Rules:
--   * If the cart line provides presentation_id, the line is priced against
--     product_presentations and the stock deduction uses presentation.unit_factor.
--   * If the cart line omits presentation_id, the base products row is sold
--     directly (its own price/sku/stock). No synthetic "default" lookup.
--   * Bulk products apply product_bulk_configs.stock_unit_factor regardless of
--     whether a presentation_id was passed (presentations are unusual for bulk
--     but remain valid).
--   * variant and variant_child sell exactly like unit products — no special
--     resolution, each row has its own stock.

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
  v_sale_timezone text := 'UTC';
  v_max_sales_per_month int;
  v_sales_current_month int;
  v_subtotal numeric := 0;
  v_discount numeric := 0;
  v_tax numeric := 0;
  v_total numeric := 0;
  v_item jsonb;
  v_resolved_item jsonb;
  v_resolved_items jsonb := '[]'::jsonb;
  v_pid uuid;
  v_presentation_id uuid;
  v_qty numeric;
  v_qty_in_stock_unit numeric;
  v_price numeric;
  v_disc numeric;
  v_taxamount numeric;
  v_pname text;
  v_line_name text;
  v_product public.products;
  v_presentation public.product_presentations;
  v_bulk record;
  v_original_price numeric(14,2);
  v_cost numeric(14,2);
  v_has_exp boolean;
  v_sale_date timestamptz;
  v_customer public.customers;
  v_unit_factor numeric(14,3);
  v_sale_unit_label text;
  v_measure_unit_code text;
  v_unit_measure_id integer;
  v_available_stock numeric(14,3);
  v_variant_snapshot jsonb;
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

  select
    s.business_id,
    coalesce(nullif(btrim(s.timezone), ''), 'UTC')
    into v_business,
         v_sale_timezone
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
    v_pid := (v_item ->> 'product_id')::uuid;
    v_presentation_id := nullif(v_item ->> 'presentation_id', '')::uuid;
    v_qty := coalesce((v_item ->> 'qty')::numeric, 0);
    v_disc := coalesce((v_item ->> 'discount')::numeric, 0);
    v_taxamount := coalesce((v_item ->> 'tax')::numeric, 0);
    v_pname := nullif(v_item ->> 'name', '');
    v_available_stock := 0;
    v_measure_unit_code := lower(coalesce(nullif(btrim(v_item ->> 'measure_unit_code'), ''), ''));
    v_unit_measure_id := nullif(btrim(v_item ->> 'unit_measure_id'), '')::integer;

    if v_qty <= 0 then
      raise exception 'INVALID_QUANTITY';
    end if;

    if v_measure_unit_code = '' then
      raise exception 'MISSING_MEASURE_UNIT_CODE';
    end if;

    if v_measure_unit_code not in ('unit', 'g', 'kg', 'lb', 'oz', 'ml', 'l', 'gal', 'cm', 'm') then
      raise exception 'INVALID_MEASURE_UNIT_CODE';
    end if;

    select *
      into v_product
    from public.products p
    where p.id = v_pid
      and p.store_id = p_store_id
      and p.environment = p_environment
      and p.is_deleted = false
    limit 1;

    if not found then
      raise exception 'PRODUCT_NOT_FOUND';
    end if;

    if v_product.is_sellable is distinct from true then
      raise exception 'PRODUCT_NOT_SELLABLE';
    end if;

    v_unit_factor := 1;
    v_qty_in_stock_unit := v_qty;
    v_sale_unit_label := coalesce(nullif(btrim(v_product.inventory_unit_label::text), ''), 'unit');
    v_original_price := coalesce(v_product.price, 0);
    v_cost := coalesce(v_product.cost_price, 0);
    v_has_exp := coalesce(v_product.has_expiration, false);
    v_line_name := coalesce(v_pname, v_product.name);
    v_presentation := null;
    v_bulk := null;

    if v_product.product_kind = 'bulk' then
      select
        bc.product_id,
        bc.measure_unit_code,
        bc.quantity_step,
        bc.min_quantity,
        bc.stock_unit_factor,
        bc.allows_fraction
        into v_bulk
      from public.product_bulk_configs bc
      where bc.product_id = v_product.id
        and bc.store_id = p_store_id
        and bc.environment = p_environment
      limit 1;

      if not found then
        raise exception 'PRODUCT_BULK_CONFIG_NOT_FOUND';
      end if;

    end if;

    if v_presentation_id is not null then
      select *
        into v_presentation
      from public.product_presentations pp
      where pp.id = v_presentation_id
        and pp.product_id = v_product.id
        and pp.environment = p_environment
        and pp.is_active = true
        and pp.is_deleted = false
        and pp.is_sellable = true
      limit 1;

      if not found then
        raise exception 'PRODUCT_PRESENTATION_NOT_FOUND';
      end if;

      v_unit_factor := v_presentation.unit_factor;
      v_qty_in_stock_unit := v_qty * v_unit_factor;
      v_sale_unit_label := v_presentation.name;
      v_original_price := coalesce(v_presentation.price, v_product.price, 0);
      v_cost := coalesce(v_product.cost_price, 0) * v_unit_factor;
      v_line_name := coalesce(v_pname, v_product.name || ' / ' || v_presentation.name);
    elsif v_product.product_kind = 'bulk' then
      if coalesce(v_bulk.allows_fraction, true) = false and trunc(v_qty) <> v_qty then
        raise exception 'INVALID_QUANTITY';
      end if;

      if v_qty < v_bulk.min_quantity then
        raise exception 'INVALID_QUANTITY';
      end if;

      if round(v_qty / v_bulk.quantity_step, 6) <> round(round(v_qty / v_bulk.quantity_step), 6) then
        raise exception 'INVALID_QUANTITY';
      end if;

      v_unit_factor := v_bulk.stock_unit_factor;
      v_qty_in_stock_unit := v_qty * v_unit_factor;
      v_sale_unit_label := coalesce(nullif(btrim(v_product.inventory_unit_label::text), ''), 'bulk');
      v_original_price := coalesce(v_product.price, 0);
      v_cost := coalesce(v_product.cost_price, 0) * v_unit_factor;
      v_line_name := coalesce(v_pname, v_product.name);
    end if;

    v_price := coalesce((v_item ->> 'unit_price')::numeric, v_original_price, 0);

    if coalesce(v_product.tracks_inventory, true) then
      if v_has_exp then
        select coalesce(sum(pb.quantity), 0)
          into v_available_stock
        from public.product_batches pb
        where pb.store_id = p_store_id
          and pb.product_id = v_product.id
          and pb.environment = p_environment
          and pb.expiration_date::date >= current_date;
      else
        select coalesce(si.on_hand, 0)
          into v_available_stock
        from public.stock_items si
        where si.store_id = p_store_id
          and si.product_id = v_product.id
          and si.environment = p_environment
        limit 1;
      end if;

    end if;

    v_subtotal := v_subtotal + (v_qty * v_price);
    v_discount := v_discount + v_disc;
    v_tax := v_tax + v_taxamount;

    v_variant_snapshot := case
      when v_product.product_kind in ('variant', 'variant_child')
           and v_product.variant_attributes is not null
           and v_product.variant_attributes <> '{}'::jsonb
        then v_product.variant_attributes
      else null
    end;

    v_resolved_item := jsonb_build_object(
      'product_id', v_product.id,
      'presentation_id', v_presentation_id,
      'qty', v_qty,
      'qty_in_stock_unit', v_qty_in_stock_unit,
      'sale_unit_label', v_sale_unit_label,
      'measure_unit_code', v_measure_unit_code,
      'unit_measure_id', v_unit_measure_id,
      'unit_factor', v_unit_factor,
      'product_kind', v_product.product_kind,
      'variant_snapshot', v_variant_snapshot,
      'name', v_line_name,
      'unit_price', v_price,
      'discount', v_disc,
      'tax', v_taxamount,
      'original_price', v_original_price,
      'cost', v_cost,
      'has_expiration', v_has_exp,
      'tracks_inventory', coalesce(v_product.tracks_inventory, true)
    );

    v_resolved_items := v_resolved_items || jsonb_build_array(v_resolved_item);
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
    sale_timezone,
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
    v_sale_timezone,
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
    select * from jsonb_array_elements(v_resolved_items)
  loop
    insert into public.sale_items (
      sale_id,
      store_id,
      environment,
      product_id,
      product_presentation_id,
      employee_id,
      name,
      quantity,
      quantity_in_stock_unit,
      sale_unit_label,
      measure_unit_code,
      unit_measure_id,
      unit_factor,
      product_kind,
      variant_snapshot,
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
      (v_item ->> 'product_id')::uuid,
      nullif(v_item ->> 'presentation_id', '')::uuid,
      v_actor_employee_id,
      v_item ->> 'name',
      (v_item ->> 'qty')::numeric,
      (v_item ->> 'qty_in_stock_unit')::numeric,
      v_item ->> 'sale_unit_label',
      v_item ->> 'measure_unit_code',
      (v_item ->> 'unit_measure_id')::integer,
      (v_item ->> 'unit_factor')::numeric,
      v_item ->> 'product_kind',
      nullif(v_item -> 'variant_snapshot', 'null'::jsonb),
      (v_item ->> 'original_price')::numeric,
      (v_item ->> 'cost')::numeric,
      (v_item ->> 'unit_price')::numeric,
      coalesce((v_item ->> 'discount')::numeric, 0),
      coalesce((v_item ->> 'tax')::numeric, 0)
    );

    if coalesce((v_item ->> 'tracks_inventory')::boolean, true) then
      if coalesce((v_item ->> 'has_expiration')::boolean, false) then
        perform public.consume_stock_fefo(
          p_store_id,
          (v_item ->> 'product_id')::uuid,
          p_environment,
          (v_item ->> 'qty_in_stock_unit')::numeric,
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
          created_by,
          movement_timezone
        )
        values (
          p_store_id,
          (v_item ->> 'product_id')::uuid,
          p_environment,
          'out',
          (v_item ->> 'qty_in_stock_unit')::numeric,
          'sale',
          'sales',
          v_sale.id,
          v_actor_employee_id,
          v_sale_timezone
        );
      end if;
    end if;
  end loop;

  return v_sale;
end;
$$;

revoke all on function public.create_sale_pos(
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
) from public;

grant execute on function public.create_sale_pos(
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
) to authenticated, service_role;
