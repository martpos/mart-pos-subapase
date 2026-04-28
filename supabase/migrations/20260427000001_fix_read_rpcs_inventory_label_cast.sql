-- Fix get_store_products and search_products: cast inventory_unit_label::text
-- in the CTE page SELECT so the returns table(...text...) declaration stays compatible
-- after inventory_unit_label was changed to an enum type.

-- get_store_products -----------------------------------------------------------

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
      p.inventory_unit_label::text,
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

revoke all on function public.get_store_products(
  uuid, public.fiscal_env, text, text, text, public.product_status,
  boolean, integer, timestamptz, uuid
) from public;

grant execute on function public.get_store_products(
  uuid, public.fiscal_env, text, text, text, public.product_status,
  boolean, integer, timestamptz, uuid
) to authenticated, service_role;

-- search_products --------------------------------------------------------------

drop function if exists public.search_products(uuid, public.fiscal_env, text, text);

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
      p.inventory_unit_label::text,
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

revoke all on function public.search_products(uuid, public.fiscal_env, text, text) from public;

grant execute on function public.search_products(uuid, public.fiscal_env, text, text)
  to authenticated, service_role;
