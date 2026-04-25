-- Drop measure-unit validation from bulk product create/update RPCs.
-- The fe_measure_units catalog lookup is no longer enforced; the measure_unit_id
-- is still persisted on product_bulk_configs as a free reference.

alter table public.product_bulk_configs
  drop constraint if exists product_bulk_configs_measure_unit_fkey;

alter table public.product_bulk_configs
  alter column measure_unit_id drop not null;

alter table public.product_bulk_configs
  drop column if exists measure_unit_country_code;

drop function if exists public.create_bulk_product_secure(
  uuid,
  uuid,
  public.fiscal_env,
  text,
  text,
  numeric,
  numeric,
  numeric,
  numeric,
  text,
  text,
  uuid,
  text,
  boolean,
  numeric,
  boolean,
  text,
  integer,
  numeric,
  numeric,
  numeric,
  boolean
);

create or replace function public.create_bulk_product_secure(
  p_store_id                 uuid,
  p_employee_id              uuid,
  p_environment              public.fiscal_env,
  p_name                     text,
  p_sku                      text    default null,
  p_price                    numeric default 0,
  p_secondary_price          numeric default null,
  p_tertiary_price           numeric default null,
  p_cost_price               numeric default null,
  p_tax_code                 text    default null,
  p_tax_type                 text    default null,
  p_category_id              uuid    default null,
  p_barcode                  text    default null,
  p_has_expiration           boolean default false,
  p_tax_rate_manual          numeric default null,
  p_is_visible_public        boolean default false,
  p_inventory_unit_label     text    default null,
  p_measure_unit_id          integer default null,
  p_quantity_step            numeric default 0.001,
  p_min_quantity             numeric default 0.001,
  p_stock_unit_factor        numeric default 1,
  p_allows_fraction          boolean default true
) returns jsonb
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_product public.products;
  v_inventory_unit_label text := nullif(btrim(p_inventory_unit_label), '');
begin
  if coalesce(p_quantity_step, 0) <= 0
     or coalesce(p_min_quantity, 0) <= 0
     or coalesce(p_stock_unit_factor, 0) <= 0 then
    raise exception 'INVALID_NUMERIC_VALUE';
  end if;

  if v_inventory_unit_label is null then
    v_inventory_unit_label := 'bulk';
  end if;

  select *
    into v_product
  from public.create_product_secure(
    p_store_id,
    p_employee_id,
    p_environment,
    p_name,
    p_sku,
    p_price,
    p_secondary_price,
    p_tertiary_price,
    p_cost_price,
    p_tax_code,
    p_tax_type,
    p_category_id,
    p_barcode,
    p_has_expiration,
    p_tax_rate_manual,
    p_is_visible_public
  )
  limit 1;

  update public.products p
     set product_kind = 'bulk',
         inventory_unit_label = v_inventory_unit_label,
         updated_at = now()
   where p.id = v_product.id
   returning * into v_product;

  insert into public.product_bulk_configs (
    product_id,
    store_id,
    environment,
    measure_unit_id,
    quantity_step,
    min_quantity,
    stock_unit_factor,
    allows_fraction
  )
  values (
    v_product.id,
    p_store_id,
    p_environment,
    p_measure_unit_id,
    p_quantity_step,
    p_min_quantity,
    p_stock_unit_factor,
    coalesce(p_allows_fraction, true)
  );

  return jsonb_build_object(
    'product', to_jsonb(v_product),
    'bulk_config', (
      select to_jsonb(bc)
      from public.product_bulk_configs bc
      where bc.product_id = v_product.id
    )
  );
end;
$$;

revoke all on function public.create_bulk_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, integer, numeric, numeric, numeric, boolean
) from public;

grant execute on function public.create_bulk_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, integer, numeric, numeric, numeric, boolean
) to authenticated, service_role;


drop function if exists public.update_bulk_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, integer, numeric, numeric, numeric, boolean
);

create or replace function public.update_bulk_product_secure(
  p_product_id                uuid,
  p_employee_id               uuid,
  p_name                      text    default null,
  p_sku                       text    default null,
  p_category_id               uuid    default null,
  p_price                     numeric default null,
  p_secondary_price           numeric default null,
  p_tertiary_price            numeric default null,
  p_cost_price                numeric default null,
  p_barcode                   text    default null,
  p_tax_code                  text    default null,
  p_tax_type                  text    default null,
  p_tax_rate_manual           numeric default null,
  p_inventory_unit_label      text    default null,
  p_measure_unit_id           integer default null,
  p_quantity_step             numeric default null,
  p_min_quantity              numeric default null,
  p_stock_unit_factor         numeric default null,
  p_allows_fraction           boolean default null
) returns jsonb
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx                jsonb;
  v_product            public.products;
  v_category           public.categories;
  v_should_refresh_tax boolean := false;
  v_product_tax        record;
  v_tax_code_input     text;
  v_tax_type_input     text;
  v_tax_rate_input     numeric;
  v_store_country      text;
  v_inv_unit_label     text;
begin
  if p_product_id is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select * into v_product from public.products where id = p_product_id limit 1;

  if not found then raise exception 'PRODUCT_NOT_FOUND'; end if;
  if v_product.is_deleted then raise exception 'PRODUCT_DELETED'; end if;
  if v_product.product_kind <> 'bulk' then raise exception 'PRODUCT_KIND_MISMATCH'; end if;

  v_ctx := public.require_rpc_actor_context(v_product.store_id, p_employee_id);
  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_UPDATE_BULK_PRODUCT';
  end if;

  if p_name is not null and btrim(p_name) = '' then raise exception 'PRODUCT_NAME_REQUIRED'; end if;

  if (p_price is not null and p_price < 0)
     or (p_secondary_price is not null and p_secondary_price < 0)
     or (p_tertiary_price is not null and p_tertiary_price < 0)
     or (p_cost_price is not null and p_cost_price < 0) then
    raise exception 'INVALID_NUMERIC_VALUE';
  end if;

  if (p_quantity_step is not null and p_quantity_step <= 0)
     or (p_min_quantity is not null and p_min_quantity <= 0)
     or (p_stock_unit_factor is not null and p_stock_unit_factor <= 0) then
    raise exception 'INVALID_NUMERIC_VALUE';
  end if;

  if p_category_id is not null then
    select * into v_category from public.categories where id = p_category_id limit 1;
    if not found or v_category.store_id is distinct from v_product.store_id then
      raise exception 'CATEGORY_NOT_FOUND';
    end if;
    if v_category.is_active is distinct from true then raise exception 'CATEGORY_INACTIVE'; end if;
  end if;

  select upper(btrim(coalesce(s.country, ''))) into v_store_country
  from public.stores s where s.id = v_product.store_id limit 1;

  v_inv_unit_label := case
    when p_inventory_unit_label is not null then nullif(btrim(p_inventory_unit_label), '')
    else null
  end;

  v_should_refresh_tax := (
    p_tax_code is not null or p_tax_type is not null or p_tax_rate_manual is not null
    or v_product.tax_country is not null or v_product.tax_code is not null
    or v_product.tax_type is not null or v_store_country = 'CO'
  );

  if v_should_refresh_tax then
    v_tax_code_input := coalesce(nullif(btrim(p_tax_code), ''), v_product.tax_code);
    v_tax_type_input := coalesce(nullif(lower(btrim(p_tax_type)), ''), v_product.tax_type);
    v_tax_rate_input := coalesce(
      p_tax_rate_manual,
      case when coalesce(nullif(lower(btrim(p_tax_type)), ''), v_product.tax_type) = 'vat'
           then coalesce(v_product.tax_rate, v_product.tax) else null end
    );
    select * into v_product_tax
    from public.resolve_product_tax(v_product.store_id, v_tax_code_input, v_tax_type_input, v_tax_rate_input);
  end if;

  update public.products
     set name                 = coalesce(nullif(btrim(p_name), ''), name),
         sku                  = case when p_sku is null then sku else nullif(btrim(p_sku), '') end,
         barcode              = case when p_barcode is null then barcode else nullif(btrim(p_barcode), '') end,
         category_id          = coalesce(p_category_id, category_id),
         price                = coalesce(p_price, price),
         secondary_price      = case when p_secondary_price is null then secondary_price else p_secondary_price end,
         tertiary_price       = case when p_tertiary_price is null then tertiary_price else p_tertiary_price end,
         cost_price           = case when p_cost_price is null then cost_price else p_cost_price end,
         inventory_unit_label = coalesce(v_inv_unit_label, inventory_unit_label),
         tax                  = case when v_should_refresh_tax then v_product_tax.tax else tax end,
         tax_country          = case when v_should_refresh_tax then v_product_tax.tax_country else tax_country end,
         tax_code             = case when v_should_refresh_tax then v_product_tax.tax_code else tax_code end,
         tax_name             = case when v_should_refresh_tax then v_product_tax.tax_name else tax_name end,
         tax_type             = case when v_should_refresh_tax then v_product_tax.tax_type else tax_type end,
         tax_rate             = case when v_should_refresh_tax then v_product_tax.tax_rate else tax_rate end,
         updated_at           = now()
   where id = p_product_id
   returning * into v_product;

  if p_measure_unit_id is not null or p_quantity_step is not null or p_min_quantity is not null
     or p_stock_unit_factor is not null or p_allows_fraction is not null then
    insert into public.product_bulk_configs (
      product_id, store_id, environment,
      measure_unit_id,
      quantity_step, min_quantity, stock_unit_factor, allows_fraction
    ) values (
      p_product_id,
      v_product.store_id,
      v_product.environment,
      p_measure_unit_id,
      p_quantity_step,
      p_min_quantity,
      p_stock_unit_factor,
      p_allows_fraction
    )
    on conflict (product_id) do update
       set measure_unit_id           = case when excluded.measure_unit_id is not null then excluded.measure_unit_id else product_bulk_configs.measure_unit_id end,
           quantity_step             = case when excluded.quantity_step is not null then excluded.quantity_step else product_bulk_configs.quantity_step end,
           min_quantity              = case when excluded.min_quantity is not null then excluded.min_quantity else product_bulk_configs.min_quantity end,
           stock_unit_factor         = case when excluded.stock_unit_factor is not null then excluded.stock_unit_factor else product_bulk_configs.stock_unit_factor end,
           allows_fraction           = case when excluded.allows_fraction is not null then excluded.allows_fraction else product_bulk_configs.allows_fraction end,
           updated_at                = now();
  end if;

  return jsonb_build_object(
    'product', to_jsonb(v_product),
    'bulk_config', (
      select to_jsonb(bc)
      from public.product_bulk_configs bc
      where bc.product_id = p_product_id
    )
  );
end;
$$;

revoke all on function public.update_bulk_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, integer, numeric, numeric, numeric, boolean
) from public;

grant execute on function public.update_bulk_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, integer, numeric, numeric, numeric, boolean
) to authenticated, service_role;


-- Recompile create_sale_pos so it no longer references the dropped column.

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
  v_available_stock numeric(14,3);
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

    if v_qty <= 0 then
      raise exception 'INVALID_QUANTITY';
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

    if v_presentation_id is not null then
      select *
        into v_presentation
      from public.product_presentations pp
      where pp.id = v_presentation_id
        and pp.product_id = v_product.id
        and pp.environment = p_environment
        and pp.is_active = true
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
      select
        bc.product_id,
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

      if coalesce(v_available_stock, 0) < v_qty_in_stock_unit then
        raise exception 'INSUFFICIENT_STOCK';
      end if;
    end if;

    v_subtotal := v_subtotal + (v_qty * v_price);
    v_discount := v_discount + v_disc;
    v_tax := v_tax + v_taxamount;

    v_resolved_item := jsonb_build_object(
      'product_id', v_product.id,
      'presentation_id', v_presentation_id,
      'qty', v_qty,
      'qty_in_stock_unit', v_qty_in_stock_unit,
      'sale_unit_label', v_sale_unit_label,
      'unit_factor', v_unit_factor,
      'product_kind', v_product.product_kind,
      'variant_snapshot', case when v_product.product_kind = 'variant_child' then v_product.variant_attributes else null end,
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


-- Recompile get_store_products so bulk_agg no longer joins fe_measure_units
-- nor exposes measure_unit_country_code.

drop function if exists public.get_store_products(
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  public.product_status,
  boolean,
  integer,
  timestamptz,
  uuid
);

create or replace function public.get_store_products(
  p_store_id          uuid,
  p_environment       public.fiscal_env,
  p_search            text                   default null,
  p_product_id        text                   default null,
  p_sku               text                   default null,
  p_status            public.product_status  default null,
  p_is_deleted        boolean                default null,
  p_limit             integer                default 20,
  p_cursor_created_at timestamptz            default null,
  p_cursor_id         uuid                   default null
) returns table(
  id                  uuid,
  store_id            uuid,
  environment         public.fiscal_env,
  name                text,
  sku                 text,
  barcode             text,
  image_url           text,
  price               numeric,
  secondary_price     numeric,
  tertiary_price      numeric,
  cost_price          numeric,
  tax                 numeric,
  status              public.product_status,
  category_id         uuid,
  category_name       text,
  on_hand             numeric,
  has_expiration      boolean,
  is_deleted          boolean,
  is_visible_public   boolean,
  product_kind        text,
  parent_product_id   uuid,
  parent_product_name text,
  variant_attributes  jsonb,
  is_sellable         boolean,
  tracks_inventory    boolean,
  inventory_unit_label text,
  presentations       jsonb,
  bulk_config         jsonb,
  variant_count       bigint,
  created_at          timestamptz,
  updated_at          timestamptz,
  total_count         bigint
)
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx             jsonb;
  v_search          text := nullif(btrim(p_search), '');
  v_product_id_text text := nullif(btrim(p_product_id), '');
  v_sku             text := nullif(btrim(p_sku), '');
  v_total_count     bigint := 0;
begin
  if p_store_id is null or p_environment is null then
    raise exception 'BAD_REQUEST';
  end if;

  if coalesce(p_limit, 0) <= 0 then
    raise exception 'BAD_REQUEST';
  end if;

  if p_cursor_created_at is null and p_cursor_id is not null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_cursor_created_at is not null and p_cursor_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select count(*)
    into v_total_count
  from public.products p
  left join public.products pp
    on pp.id = p.parent_product_id
  where p.store_id = p_store_id
    and p.environment = p_environment
    and (p_is_deleted is null or p.is_deleted = p_is_deleted)
    and (v_product_id_text is null or p.id = v_product_id_text::uuid)
    and (v_sku is null or p.sku ilike '%' || v_sku || '%')
    and (
      v_search is null
      or (coalesce(p.name, '') || ' ' || coalesce(p.sku, '') || ' ' || coalesce(p.barcode, '') || ' ' || coalesce(pp.name, ''))
           ilike '%' || v_search || '%'
    )
    and (p_status is null or p.status = p_status);

  return query
  with page as (
    select
      p.id,
      p.store_id,
      p.environment,
      p.name,
      p.sku,
      p.barcode,
      p.image_url,
      p.price,
      p.secondary_price,
      p.tertiary_price,
      p.cost_price,
      p.tax,
      p.status,
      p.category_id,
      p.has_expiration,
      p.is_deleted,
      p.is_visible_public,
      p.product_kind,
      p.parent_product_id,
      p.variant_attributes,
      p.is_sellable,
      p.tracks_inventory,
      p.inventory_unit_label,
      p.created_at,
      p.updated_at
    from public.products p
    left join public.products pp
      on pp.id = p.parent_product_id
    where p.store_id = p_store_id
      and p.environment = p_environment
      and (p_is_deleted is null or p.is_deleted = p_is_deleted)
      and (v_product_id_text is null or p.id = v_product_id_text::uuid)
      and (v_sku is null or p.sku ilike '%' || v_sku || '%')
      and (
        v_search is null
        or (coalesce(p.name, '') || ' ' || coalesce(p.sku, '') || ' ' || coalesce(p.barcode, '') || ' ' || coalesce(pp.name, ''))
             ilike '%' || v_search || '%'
      )
      and (p_status is null or p.status = p_status)
      and (
        p_cursor_created_at is null
        or (p.created_at, p.id) < (p_cursor_created_at, p_cursor_id)
      )
    order by p.created_at desc, p.id desc
    limit p_limit
  ),
  presentation_agg as (
    select
      pp.product_id,
      jsonb_agg(
        jsonb_build_object(
          'id', pp.id,
          'name', pp.name,
          'sku', pp.sku,
          'barcode', pp.barcode,
          'price', pp.price,
          'secondary_price', pp.secondary_price,
          'tertiary_price', pp.tertiary_price,
          'unit_factor', pp.unit_factor,
          'is_default', pp.is_default,
          'is_active', pp.is_active
        )
        order by pp.unit_factor asc, pp.name asc
      ) as presentations
    from public.product_presentations pp
    join page on page.id = pp.product_id
    where pp.environment = p_environment
      and pp.is_active = true
    group by pp.product_id
  ),
  bulk_agg as (
    select
      bc.product_id,
      jsonb_build_object(
        'measure_unit_id', bc.measure_unit_id,
        'quantity_step', bc.quantity_step,
        'min_quantity', bc.min_quantity,
        'stock_unit_factor', bc.stock_unit_factor,
        'allows_fraction', bc.allows_fraction
      ) as bulk_config
    from public.product_bulk_configs bc
    join page on page.id = bc.product_id
  ),
  variant_stats as (
    select
      child.parent_product_id,
      count(*)::bigint as variant_count,
      coalesce(sum(si.on_hand), 0) as variant_on_hand
    from public.products child
    left join public.stock_items si
      on si.product_id = child.id
     and si.store_id = child.store_id
     and si.environment = child.environment
    where child.store_id = p_store_id
      and child.environment = p_environment
      and child.parent_product_id in (select page.id from page)
      and child.product_kind = 'variant_child'
      and child.is_deleted = false
    group by child.parent_product_id
  )
  select
    page.id,
    page.store_id,
    page.environment,
    page.name,
    page.sku,
    page.barcode,
    page.image_url,
    page.price,
    page.secondary_price,
    page.tertiary_price,
    page.cost_price,
    page.tax,
    page.status,
    page.category_id,
    c.name as category_name,
    case
      when page.product_kind = 'variant_parent' then coalesce(vs.variant_on_hand, 0)
      else coalesce(si.on_hand, 0)
    end as on_hand,
    page.has_expiration,
    page.is_deleted,
    page.is_visible_public,
    page.product_kind,
    page.parent_product_id,
    parent.name as parent_product_name,
    page.variant_attributes,
    page.is_sellable,
    page.tracks_inventory,
    page.inventory_unit_label,
    coalesce(pa.presentations, '[]'::jsonb) as presentations,
    ba.bulk_config,
    coalesce(vs.variant_count, 0) as variant_count,
    page.created_at,
    page.updated_at,
    v_total_count as total_count
  from page
  left join public.categories c
    on c.id = page.category_id
  left join public.products parent
    on parent.id = page.parent_product_id
  left join public.stock_items si
    on si.store_id = page.store_id
   and si.environment = page.environment
   and si.product_id = page.id
  left join presentation_agg pa
    on pa.product_id = page.id
  left join bulk_agg ba
    on ba.product_id = page.id
  left join variant_stats vs
    on vs.parent_product_id = page.id
  order by page.created_at desc, page.id desc;
end;
$$;

revoke all on function public.get_store_products(
  uuid, public.fiscal_env, text, text, text, public.product_status,
  boolean, integer, timestamptz, uuid
) from public;

grant execute on function public.get_store_products(
  uuid, public.fiscal_env, text, text, text, public.product_status,
  boolean, integer, timestamptz, uuid
) to authenticated, service_role;
