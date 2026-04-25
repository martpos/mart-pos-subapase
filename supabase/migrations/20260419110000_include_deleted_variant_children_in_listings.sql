-- Include soft-deleted variant children in admin product listings/search so
-- frontend can still display and restore them when needed.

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
          'is_deleted', cs.is_deleted,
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

create or replace function public.search_products(
  p_store_id    uuid,
  p_environment public.fiscal_env,
  p_term        text,
  p_mode        text default 'search'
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
  v_ctx          jsonb;
  v_plan_ctx     jsonb;
  v_max_products int := 100;
  v_term         text;
  v_mode         text;
  v_total_count  bigint := 0;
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

  select count(*)
    into v_total_count
  from public.products p
  where p.store_id = p_store_id
    and p.environment = p_environment
    and p.status = 'active'
    and p.is_deleted = false
    and p.product_kind <> 'variant_child'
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
        or exists (
          select 1
          from public.products child
          where child.parent_product_id = p.id
            and child.environment = p_environment
            and child.barcode = v_term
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
        or exists (
          select 1
          from public.products child
          where child.parent_product_id = p.id
            and child.environment = p_environment
            and (
              child.name ilike '%' || v_term || '%'
              or child.sku ilike '%' || v_term || '%'
              or child.barcode ilike '%' || v_term || '%'
            )
        )
      ))
    );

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
      and p.status = 'active'
      and p.is_deleted = false
      and p.product_kind <> 'variant_child'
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
          or exists (
            select 1
            from public.products child
            where child.parent_product_id = p.id
              and child.environment = p_environment
              and child.barcode = v_term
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
          or exists (
            select 1
            from public.products child
            where child.parent_product_id = p.id
              and child.environment = p_environment
              and (
                child.name ilike '%' || v_term || '%'
                or child.sku ilike '%' || v_term || '%'
                or child.barcode ilike '%' || v_term || '%'
              )
          )
        ))
      )
    order by p.created_at asc
    limit v_max_products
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
          'is_deleted', cs.is_deleted,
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
  order by page.name asc;
end;
$$;

create or replace function public.update_variant_product_secure(
  p_product_id           uuid,
  p_employee_id          uuid,
  p_name                 text    default null,
  p_sku                  text    default null,
  p_category_id          uuid    default null,
  p_price                numeric default null,
  p_secondary_price      numeric default null,
  p_tertiary_price       numeric default null,
  p_cost_price           numeric default null,
  p_barcode              text    default null,
  p_tax_code             text    default null,
  p_tax_type             text    default null,
  p_tax_rate_manual      numeric default null,
  p_inventory_unit_label text    default null,
  p_description          text    default null,
  p_image_url            text    default null,
  p_variant_attributes   jsonb   default null,
  p_children             jsonb   default null,
  p_children_to_delete   uuid[]  default null
) returns jsonb
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx                jsonb;
  v_parent             public.products;
  v_category           public.categories;
  v_row                jsonb;
  v_child_id           uuid;
  v_child              public.products;
  v_should_refresh_tax boolean := false;
  v_product_tax        record;
  v_tax_code_input     text;
  v_tax_type_input     text;
  v_tax_rate_input     numeric;
  v_store_country      text;
begin
  if p_product_id is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select * into v_parent from public.products where id = p_product_id limit 1;

  if not found then raise exception 'PRODUCT_NOT_FOUND'; end if;
  if v_parent.is_deleted then raise exception 'PRODUCT_DELETED'; end if;
  if v_parent.product_kind <> 'variant' then raise exception 'PRODUCT_KIND_MISMATCH'; end if;

  v_ctx := public.require_rpc_actor_context(v_parent.store_id, p_employee_id);
  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_UPDATE_VARIANT_PRODUCT';
  end if;

  if p_name is not null and btrim(p_name) = '' then raise exception 'PRODUCT_NAME_REQUIRED'; end if;

  if (p_price is not null and p_price < 0)
     or (p_secondary_price is not null and p_secondary_price < 0)
     or (p_tertiary_price is not null and p_tertiary_price < 0)
     or (p_cost_price is not null and p_cost_price < 0) then
    raise exception 'INVALID_NUMERIC_VALUE';
  end if;

  if p_variant_attributes is not null
     and coalesce(jsonb_typeof(p_variant_attributes), 'null') <> 'object' then
    raise exception 'VARIANT_ATTRIBUTES_REQUIRED';
  end if;

  if p_category_id is not null then
    select * into v_category from public.categories where id = p_category_id limit 1;
    if not found or v_category.store_id is distinct from v_parent.store_id then
      raise exception 'CATEGORY_NOT_FOUND';
    end if;
    if v_category.is_active is distinct from true then raise exception 'CATEGORY_INACTIVE'; end if;
  end if;

  select upper(btrim(coalesce(s.country, ''))) into v_store_country
  from public.stores s where s.id = v_parent.store_id limit 1;

  v_should_refresh_tax := (
    p_tax_code is not null or p_tax_type is not null or p_tax_rate_manual is not null
    or v_parent.tax_country is not null or v_parent.tax_code is not null
    or v_parent.tax_type is not null or v_store_country = 'CO'
  );

  if v_should_refresh_tax then
    v_tax_code_input := coalesce(nullif(btrim(p_tax_code), ''), v_parent.tax_code);
    v_tax_type_input := coalesce(nullif(lower(btrim(p_tax_type)), ''), v_parent.tax_type);
    v_tax_rate_input := coalesce(
      p_tax_rate_manual,
      case when coalesce(nullif(lower(btrim(p_tax_type)), ''), v_parent.tax_type) = 'vat'
           then coalesce(v_parent.tax_rate, v_parent.tax) else null end
    );
    select * into v_product_tax
    from public.resolve_product_tax(v_parent.store_id, v_tax_code_input, v_tax_type_input, v_tax_rate_input);
  end if;

  update public.products
     set name                 = coalesce(nullif(btrim(p_name), ''), name),
         description          = case when p_description is null then description else nullif(btrim(p_description), '') end,
         image_url            = case when p_image_url is null then image_url else nullif(btrim(p_image_url), '') end,
         sku                  = case when p_sku is null then sku else nullif(btrim(p_sku), '') end,
         barcode              = case when p_barcode is null then barcode else nullif(btrim(p_barcode), '') end,
         category_id          = coalesce(p_category_id, category_id),
         price                = coalesce(p_price, price),
         secondary_price      = case when p_secondary_price is null then secondary_price else p_secondary_price end,
         tertiary_price       = case when p_tertiary_price is null then tertiary_price else p_tertiary_price end,
         cost_price           = case when p_cost_price is null then cost_price else p_cost_price end,
         inventory_unit_label = case when p_inventory_unit_label is null then inventory_unit_label else nullif(btrim(p_inventory_unit_label), '') end,
         variant_attributes   = coalesce(p_variant_attributes, variant_attributes),
         tax                  = case when v_should_refresh_tax then v_product_tax.tax else tax end,
         tax_country          = case when v_should_refresh_tax then v_product_tax.tax_country else tax_country end,
         tax_code             = case when v_should_refresh_tax then v_product_tax.tax_code else tax_code end,
         tax_name             = case when v_should_refresh_tax then v_product_tax.tax_name else tax_name end,
         tax_type             = case when v_should_refresh_tax then v_product_tax.tax_type else tax_type end,
         tax_rate             = case when v_should_refresh_tax then v_product_tax.tax_rate else tax_rate end,
         updated_at           = now()
   where id = p_product_id
   returning * into v_parent;

  if p_children is not null then
    if jsonb_typeof(p_children) <> 'array' then raise exception 'BAD_REQUEST'; end if;

    for v_row in select * from jsonb_array_elements(p_children) loop
      v_child_id := nullif(v_row ->> 'id', '')::uuid;

      if v_child_id is not null then
        select * into v_child
          from public.products
         where id = v_child_id
           and parent_product_id = p_product_id
           and product_kind = 'variant_child'
        limit 1;

        if not found then raise exception 'VARIANT_NOT_FOUND'; end if;

        if v_row ? 'variant_attributes'
           and coalesce(jsonb_typeof(v_row -> 'variant_attributes'), 'null') <> 'object' then
          raise exception 'VARIANT_ATTRIBUTES_REQUIRED';
        end if;

        if ((v_row ->> 'price') is not null and (v_row ->> 'price')::numeric < 0)
           or ((v_row ->> 'cost_price') is not null and (v_row ->> 'cost_price')::numeric < 0) then
          raise exception 'INVALID_NUMERIC_VALUE';
        end if;

        update public.products
           set name               = coalesce(nullif(btrim(v_row ->> 'name'), ''), name),
               description        = case when v_row ? 'description' then nullif(btrim(v_row ->> 'description'), '') else description end,
               image_url          = case when v_row ? 'image_url' then nullif(btrim(v_row ->> 'image_url'), '') else image_url end,
               sku                = case when v_row ? 'sku' then nullif(btrim(v_row ->> 'sku'), '') else sku end,
               barcode            = case when v_row ? 'barcode' then nullif(btrim(v_row ->> 'barcode'), '') else barcode end,
               price              = coalesce((v_row ->> 'price')::numeric, price),
               secondary_price    = case when v_row ? 'secondary_price' then (v_row ->> 'secondary_price')::numeric else secondary_price end,
               tertiary_price     = case when v_row ? 'tertiary_price' then (v_row ->> 'tertiary_price')::numeric else tertiary_price end,
               cost_price         = case when v_row ? 'cost_price' then (v_row ->> 'cost_price')::numeric else cost_price end,
               variant_attributes = coalesce(v_row -> 'variant_attributes', variant_attributes),
               is_deleted         = case when v_row ? 'is_deleted' then coalesce((v_row ->> 'is_deleted')::boolean, is_deleted) else is_deleted end,
               is_visible_public  = coalesce((v_row ->> 'is_visible_public')::boolean, is_visible_public),
               updated_at         = now()
         where id = v_child_id;
      else
        if coalesce(jsonb_typeof(v_row -> 'variant_attributes'), 'null') <> 'object' then
          raise exception 'VARIANT_ATTRIBUTES_REQUIRED';
        end if;

        select *
          into v_child
        from public.create_product_secure(
          v_parent.store_id,
          p_employee_id,
          v_parent.environment,
          coalesce(nullif(btrim(v_row ->> 'name'), ''), v_parent.name),
          v_row ->> 'sku',
          coalesce((v_row ->> 'price')::numeric, v_parent.price),
          coalesce((v_row ->> 'secondary_price')::numeric, v_parent.secondary_price),
          coalesce((v_row ->> 'tertiary_price')::numeric, v_parent.tertiary_price),
          coalesce((v_row ->> 'cost_price')::numeric, v_parent.cost_price),
          coalesce(v_row ->> 'tax_code', v_parent.tax_code),
          coalesce(v_row ->> 'tax_type', v_parent.tax_type),
          v_parent.category_id,
          v_row ->> 'barcode',
          coalesce((v_row ->> 'has_expiration')::boolean, v_parent.has_expiration),
          coalesce((v_row ->> 'tax_rate_manual')::numeric, null),
          coalesce((v_row ->> 'is_visible_public')::boolean, v_parent.is_visible_public),
          coalesce(v_row ->> 'description', null),
          coalesce(v_row ->> 'image_url', null)
        )
        limit 1;

        update public.products
           set product_kind       = 'variant_child',
               parent_product_id  = p_product_id,
               variant_attributes = coalesce(v_row -> 'variant_attributes', '{}'::jsonb),
               updated_at         = now()
         where id = v_child.id;
      end if;
    end loop;
  end if;

  if p_children_to_delete is not null and array_length(p_children_to_delete, 1) > 0 then
    update public.products
       set is_deleted = true,
           updated_at = now()
     where id = any(p_children_to_delete)
       and parent_product_id = p_product_id
       and product_kind = 'variant_child';
  end if;

  return jsonb_build_object(
    'product', to_jsonb(v_parent),
    'children', (
      select coalesce(jsonb_agg(to_jsonb(c) order by c.created_at asc), '[]'::jsonb)
      from public.products c
      where c.parent_product_id = p_product_id
        and c.product_kind = 'variant_child'
        and c.is_deleted = false
    )
  );
end;
$$;
