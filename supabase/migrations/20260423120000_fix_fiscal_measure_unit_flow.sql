-- Persist frontend-sent fiscal measure data end-to-end.
-- Rule: SQL must not resolve FE measure units from catalogs; it only stores and propagates
-- the exact values sent by frontend (`measure_unit_code`, `unit_measure_id`).

alter table public.sale_items
  add column if not exists measure_unit_code text not null default 'unit',
  add column if not exists unit_measure_id integer;

alter table public.sale_items
  drop constraint if exists sale_items_measure_unit_code_check;

alter table public.sale_items
  add constraint sale_items_measure_unit_code_check
    check (measure_unit_code in ('unit', 'g', 'kg', 'lb', 'oz', 'ml', 'l', 'gal', 'cm', 'm'));

alter table public.electronic_invoice_items
  add column if not exists measure_unit_code text not null default 'unit';

alter table public.electronic_invoice_items
  drop constraint if exists electronic_invoice_items_measure_unit_code_check;

alter table public.electronic_invoice_items
  add constraint electronic_invoice_items_measure_unit_code_check
    check (measure_unit_code in ('unit', 'g', 'kg', 'lb', 'oz', 'ml', 'l', 'gal', 'cm', 'm'));

-- Backfill only the internal measure_unit_code for legacy bulk sale items where it can be
-- inferred from product_bulk_configs. `unit_measure_id` is intentionally left null unless it
-- was already provided by application code.
update public.sale_items si
set measure_unit_code = coalesce(
  nullif(btrim(si.measure_unit_code), ''),
  case when si.product_kind = 'bulk' then bc.measure_unit_code else 'unit' end,
  'unit'
)
from public.product_bulk_configs bc
where bc.product_id = si.product_id
  and bc.store_id = si.store_id
  and bc.environment = si.environment
  and (
    si.measure_unit_code is null
    or btrim(si.measure_unit_code) = ''
    or si.measure_unit_code = 'unit'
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
    v_sale_unit_label := coalesce(nullif(btrim(v_product.inventory_unit_label), ''), 'unit');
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
      v_sale_unit_label := coalesce(nullif(btrim(v_product.inventory_unit_label), ''), 'bulk');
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
    and s.environment = p_environment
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
      and c.environment = p_environment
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
    left join public.products p
      on p.id = si.product_id
     and p.environment = p_environment
    where si.sale_id = p_sale_id
      and si.environment = p_environment
    order by si.created_at, si.id
  loop
    v_idx := v_idx + 1;

    v_line_extension_amount := (r_item.quantity * r_item.unit_price) - coalesce(r_item.discount_amount, 0);
    v_total_amount := v_line_extension_amount + coalesce(r_item.tax_amount, 0);

    if nullif(btrim(r_item.measure_unit_code), '') is null then
      raise exception 'FISCAL_MEASURE_UNIT_CODE_MISSING';
    end if;

    if r_item.unit_measure_id is null then
      raise exception 'FISCAL_UNIT_MEASURE_ID_MISSING';
    end if;

    insert into public.electronic_invoice_items (
      electronic_invoice_id,
      sale_item_id,
      product_id,
      line_index,
      quantity,
      measure_unit_code,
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
      r_item.measure_unit_code,
      r_item.unit_measure_id,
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

-- Preserve already-submitted documents as-is. For draft rows that have a linked sale item and
-- already persisted unit_measure_id, copy the values directly from the sale snapshot.
update public.electronic_invoice_items eii
set measure_unit_code = si.measure_unit_code,
    unit_measure_id = coalesce(si.unit_measure_id, eii.unit_measure_id),
    raw_payload = coalesce(eii.raw_payload, '{}'::jsonb)
      || jsonb_build_object(
           'measure_unit_code', si.measure_unit_code,
           'unit_measure_id', si.unit_measure_id
         )
from public.electronic_invoices ei,
     public.sale_items si
where ei.id = eii.electronic_invoice_id
  and si.id = eii.sale_item_id
  and ei.status = 'draft'
  and nullif(btrim(si.measure_unit_code), '') is not null;
