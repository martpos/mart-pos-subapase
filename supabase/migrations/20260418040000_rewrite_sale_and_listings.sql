-- Rewrite sale + listing RPCs against the redesigned schema.
--   * create_sale_pos             -> no synthetic default presentation fallback;
--                                    variant + variant_child snapshot
--                                    variant_attributes when non-empty
--   * get_store_products          -> filters variant_child from top-level,
--                                    nests variant_children[] under parent,
--                                    exposes measure_unit_code in bulk_config,
--                                    adds description column
--   * search_products             -> base product + each sellable presentation
--                                    as separate sellable rows; no is_default
--                                    assumption; skips deleted presentations
--   * get_public_store_products   -> excludes variant_child from the public
--                                    listing and soft-deleted rows

-- create_sale_pos --------------------------------------------------------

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


-- get_store_products -----------------------------------------------------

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
  id                   uuid,
  store_id             uuid,
  environment          public.fiscal_env,
  name                 text,
  description          text,
  sku                  text,
  barcode              text,
  image_url            text,
  price                numeric,
  secondary_price      numeric,
  tertiary_price       numeric,
  cost_price           numeric,
  tax                  numeric,
  status               public.product_status,
  category_id          uuid,
  category_name        text,
  on_hand              numeric,
  has_expiration       boolean,
  is_deleted           boolean,
  is_visible_public    boolean,
  product_kind         text,
  parent_product_id    uuid,
  variant_attributes   jsonb,
  is_sellable          boolean,
  tracks_inventory     boolean,
  inventory_unit_label text,
  presentations        jsonb,
  bulk_config          jsonb,
  variant_children     jsonb,
  created_at           timestamptz,
  updated_at           timestamptz,
  total_count          bigint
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
  where p.store_id = p_store_id
    and p.environment = p_environment
    and p.product_kind <> 'variant_child'
    and (p_is_deleted is null or p.is_deleted = p_is_deleted)
    and (v_product_id_text is null or p.id = v_product_id_text::uuid)
    and (v_sku is null or p.sku ilike '%' || v_sku || '%')
    and (
      v_search is null
      or (coalesce(p.name, '') || ' ' || coalesce(p.sku, '') || ' ' || coalesce(p.barcode, ''))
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
      p.description,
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
    where p.store_id = p_store_id
      and p.environment = p_environment
      and p.product_kind <> 'variant_child'
      and (p_is_deleted is null or p.is_deleted = p_is_deleted)
      and (v_product_id_text is null or p.id = v_product_id_text::uuid)
      and (v_sku is null or p.sku ilike '%' || v_sku || '%')
      and (
        v_search is null
        or (coalesce(p.name, '') || ' ' || coalesce(p.sku, '') || ' ' || coalesce(p.barcode, ''))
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
          'description', pp.description,
          'image_url', pp.image_url,
          'sku', pp.sku,
          'barcode', pp.barcode,
          'price', pp.price,
          'secondary_price', pp.secondary_price,
          'tertiary_price', pp.tertiary_price,
          'unit_factor', pp.unit_factor,
          'is_sellable', pp.is_sellable,
          'is_active', pp.is_active
        )
        order by pp.unit_factor asc, pp.name asc
      ) as presentations
    from public.product_presentations pp
    join page on page.id = pp.product_id
    where pp.environment = p_environment
      and pp.is_deleted = false
    group by pp.product_id
  ),
  bulk_agg as (
    select
      bc.product_id,
      jsonb_build_object(
        'measure_unit_code', bc.measure_unit_code,
        'quantity_step', bc.quantity_step,
        'min_quantity', bc.min_quantity,
        'stock_unit_factor', bc.stock_unit_factor,
        'allows_fraction', bc.allows_fraction
      ) as bulk_config
    from public.product_bulk_configs bc
    join page on page.id = bc.product_id
  ),
  child_stock as (
    select
      child.id,
      child.parent_product_id,
      child.name,
      child.description,
      child.sku,
      child.barcode,
      child.image_url,
      child.price,
      child.secondary_price,
      child.tertiary_price,
      child.cost_price,
      child.variant_attributes,
      child.is_sellable,
      child.tracks_inventory,
      child.is_deleted,
      child.is_visible_public,
      child.has_expiration,
      child.status,
      child.created_at,
      child.updated_at,
      coalesce(si.on_hand, 0) as on_hand
    from public.products child
    left join public.stock_items si
      on si.product_id = child.id
     and si.store_id = child.store_id
     and si.environment = child.environment
    where child.store_id = p_store_id
      and child.environment = p_environment
      and child.product_kind = 'variant_child'
      and child.is_deleted = false
      and child.parent_product_id in (select page.id from page)
  ),
  variant_children_agg as (
    select
      cs.parent_product_id,
      jsonb_agg(
        jsonb_build_object(
          'id', cs.id,
          'name', cs.name,
          'description', cs.description,
          'sku', cs.sku,
          'barcode', cs.barcode,
          'image_url', cs.image_url,
          'price', cs.price,
          'secondary_price', cs.secondary_price,
          'tertiary_price', cs.tertiary_price,
          'cost_price', cs.cost_price,
          'variant_attributes', cs.variant_attributes,
          'is_sellable', cs.is_sellable,
          'tracks_inventory', cs.tracks_inventory,
          'is_visible_public', cs.is_visible_public,
          'has_expiration', cs.has_expiration,
          'status', cs.status,
          'on_hand', cs.on_hand,
          'created_at', cs.created_at,
          'updated_at', cs.updated_at
        )
        order by cs.created_at asc
      ) as children
    from child_stock cs
    group by cs.parent_product_id
  )
  select
    page.id,
    page.store_id,
    page.environment,
    page.name,
    page.description,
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
    coalesce(si.on_hand, 0) as on_hand,
    page.has_expiration,
    page.is_deleted,
    page.is_visible_public,
    page.product_kind,
    page.parent_product_id,
    page.variant_attributes,
    page.is_sellable,
    page.tracks_inventory,
    page.inventory_unit_label,
    coalesce(pa.presentations, '[]'::jsonb) as presentations,
    ba.bulk_config,
    coalesce(vca.children, '[]'::jsonb) as variant_children,
    page.created_at,
    page.updated_at,
    v_total_count as total_count
  from page
  left join public.categories c
    on c.id = page.category_id
  left join public.stock_items si
    on si.store_id = page.store_id
   and si.environment = page.environment
   and si.product_id = page.id
  left join presentation_agg pa
    on pa.product_id = page.id
  left join bulk_agg ba
    on ba.product_id = page.id
  left join variant_children_agg vca
    on vca.parent_product_id = page.id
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


-- search_products --------------------------------------------------------

drop function if exists public.search_products(uuid, public.fiscal_env, text, text);

create or replace function public.search_products(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_term text,
  p_mode text default 'search'
) returns table(
  id uuid,
  sellable_id uuid,
  sellable_type text,
  presentation_id uuid,
  environment public.fiscal_env,
  name text,
  sku text,
  price numeric,
  secondary_price numeric,
  tertiary_price numeric,
  cost_price numeric,
  tax numeric,
  barcode text,
  image_url text,
  category text,
  on_hand numeric,
  has_expiration boolean,
  has_expired_stock boolean,
  is_deleted boolean,
  is_visible_public boolean,
  product_kind text,
  parent_product_id uuid,
  variant_attributes jsonb,
  sale_unit_label text,
  unit_factor numeric,
  tracks_inventory boolean
)
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_plan_ctx jsonb;
  v_max_products int := 100;
  v_term text;
  v_mode text;
begin
  if p_store_id is null or p_environment is null then
    raise exception 'BAD_REQUEST';
  end if;

  v_term := btrim(coalesce(p_term, ''));
  if v_term = '' then
    raise exception 'BAD_REQUEST';
  end if;

  v_mode := lower(btrim(coalesce(p_mode, 'search')));
  if v_mode not in ('search', 'scan') then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);
  v_plan_ctx := public.get_auth_plan_usage_context((v_ctx ->> 'store_id')::uuid);
  v_max_products := coalesce(nullif(v_plan_ctx #>> '{limits,max_products}', '')::int, 100);

  if v_max_products <= 0 then
    v_max_products := 100;
  end if;

  return query
  with base_products as (
    select
      p.id,
      p.environment,
      p.name,
      p.sku,
      p.price,
      p.secondary_price,
      p.tertiary_price,
      p.cost_price,
      p.tax,
      p.barcode,
      p.image_url,
      p.has_expiration,
      p.is_deleted,
      p.is_visible_public,
      p.product_kind,
      p.parent_product_id,
      p.variant_attributes,
      p.tracks_inventory,
      p.inventory_unit_label,
      c.name as category
    from public.products p
    left join public.categories c
      on c.id = p.category_id
    where p.store_id = p_store_id
      and p.environment = p_environment
      and p.status = 'active'
      and p.is_sellable = true
      and p.is_deleted = false
      and (
        (v_mode = 'scan' and (
          p.barcode = v_term
          or exists (
            select 1
            from public.product_presentations pp
            where pp.product_id = p.id
              and pp.environment = p_environment
              and pp.is_active = true
              and pp.is_deleted = false
              and pp.barcode = v_term
          )
        ))
        or
        (v_mode <> 'scan' and (
          p.name ilike '%' || v_term || '%'
          or p.sku ilike '%' || v_term || '%'
          or p.barcode ilike '%' || v_term || '%'
          or exists (
            select 1
            from public.product_presentations pp
            where pp.product_id = p.id
              and pp.environment = p_environment
              and pp.is_active = true
              and pp.is_deleted = false
              and (
                pp.name ilike '%' || v_term || '%'
                or pp.sku ilike '%' || v_term || '%'
                or pp.barcode ilike '%' || v_term || '%'
              )
          )
        ))
      )
    order by p.created_at asc
    limit v_max_products
  ),
  stock_calc as (
    select
      bp.id as product_id,
      case
        when bp.has_expiration then (
          select coalesce(sum(b.quantity), 0)
          from public.product_batches b
          where b.store_id = p_store_id
            and b.product_id = bp.id
            and b.environment = p_environment
            and b.expiration_date::date >= current_date
        )
        else coalesce(si.on_hand, 0)
      end as on_hand,
      case
        when bp.has_expiration then exists (
          select 1
          from public.product_batches b
          where b.store_id = p_store_id
            and b.product_id = bp.id
            and b.environment = p_environment
            and b.expiration_date::date < current_date
            and b.quantity > 0
        )
        else false
      end as has_expired_stock
    from base_products bp
    left join public.stock_items si
      on si.product_id = bp.id
     and si.store_id = p_store_id
     and si.environment = p_environment
  ),
  sellable_base as (
    select
      bp.id,
      bp.id as sellable_id,
      'product'::text as sellable_type,
      null::uuid as presentation_id,
      bp.environment,
      bp.name,
      bp.sku,
      bp.price,
      bp.secondary_price,
      bp.tertiary_price,
      bp.cost_price,
      bp.tax,
      bp.barcode,
      bp.image_url,
      bp.category,
      sc.on_hand,
      bp.has_expiration,
      sc.has_expired_stock,
      bp.is_deleted,
      bp.is_visible_public,
      bp.product_kind,
      bp.parent_product_id,
      bp.variant_attributes,
      coalesce(nullif(btrim(bp.inventory_unit_label), ''), 'unit') as sale_unit_label,
      1::numeric as unit_factor,
      bp.tracks_inventory
    from base_products bp
    join stock_calc sc on sc.product_id = bp.id
  ),
  sellable_presentations as (
    select
      bp.id,
      pp.id as sellable_id,
      'presentation'::text as sellable_type,
      pp.id as presentation_id,
      bp.environment,
      bp.name || ' / ' || pp.name as name,
      coalesce(pp.sku, bp.sku) as sku,
      coalesce(pp.price, bp.price) as price,
      coalesce(pp.secondary_price, bp.secondary_price) as secondary_price,
      coalesce(pp.tertiary_price, bp.tertiary_price) as tertiary_price,
      coalesce(bp.cost_price, 0) * pp.unit_factor as cost_price,
      bp.tax,
      coalesce(pp.barcode, bp.barcode) as barcode,
      coalesce(pp.image_url, bp.image_url) as image_url,
      bp.category,
      sc.on_hand,
      bp.has_expiration,
      sc.has_expired_stock,
      bp.is_deleted,
      bp.is_visible_public,
      bp.product_kind,
      bp.parent_product_id,
      bp.variant_attributes,
      pp.name as sale_unit_label,
      pp.unit_factor,
      bp.tracks_inventory
    from base_products bp
    join stock_calc sc on sc.product_id = bp.id
    join public.product_presentations pp
      on pp.product_id = bp.id
     and pp.environment = p_environment
     and pp.is_active = true
     and pp.is_deleted = false
     and pp.is_sellable = true
  )
  select * from sellable_base
  union all
  select * from sellable_presentations
  order by name;
end;
$$;

revoke all on function public.search_products(uuid, public.fiscal_env, text, text) from public;
grant execute on function public.search_products(uuid, public.fiscal_env, text, text) to authenticated, service_role;


-- get_public_store_products ---------------------------------------------

drop function if exists public.get_public_store_products(text, text, uuid, int, int);

create or replace function public.get_public_store_products(
  p_slug        text,
  p_search      text    default null,
  p_category_id uuid    default null,
  p_limit       int     default 20,
  p_offset      int     default 0
) returns table (
  id           uuid,
  name         text,
  price        numeric,
  image_url    text,
  category_id  uuid
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_slug     text := lower(btrim(p_slug));
  v_store_id uuid;
  v_search   text;
  v_limit    int  := least(coalesce(p_limit, 20), 100);
begin
  if nullif(v_slug, '') is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select s.id
    into v_store_id
  from public.store_public_profiles spp
  join public.stores s on s.id = spp.store_id
  where spp.slug = v_slug
    and spp.is_public = true
    and s.is_active = true
  limit 1;

  if v_store_id is null then
    raise exception 'NOT_FOUND';
  end if;

  v_search := nullif(btrim(coalesce(p_search, '')), '');

  return query
  with product_sales as (
    select si.product_id, sum(si.quantity)::bigint as total_sold
    from public.sale_items si
    join public.sales s
      on s.id = si.sale_id
     and s.status = 'completed'
     and s.is_refund = false
    where si.store_id = v_store_id
    group by si.product_id
  )
  select
    p.id,
    p.name,
    p.price,
    p.image_url,
    p.category_id
  from public.products p
  left join product_sales ps on ps.product_id = p.id
  where p.store_id = v_store_id
    and p.status = 'active'
    and p.is_sellable = true
    and p.is_visible_public = true
    and p.is_deleted = false
    and p.product_kind <> 'variant_child'
    and (p_category_id is null or p.category_id = p_category_id)
    and (
      v_search is null
      or p.name    ilike '%' || v_search || '%'
      or p.sku     ilike '%' || v_search || '%'
      or p.barcode ilike '%' || v_search || '%'
    )
  order by coalesce(ps.total_sold, 0) desc, p.name
  limit v_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_public_store_products(text, text, uuid, int, int) from public;
grant execute on function public.get_public_store_products(text, text, uuid, int, int) to anon, authenticated, service_role;
