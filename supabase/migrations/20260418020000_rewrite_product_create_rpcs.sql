-- Rewrite product-create RPCs against the redesigned schema.
--   * create_product_secure           -> product_kind = 'unit', adds p_description + p_image_url
--   * create_packaged_product_secure  -> product_kind = 'presentation', presentations optional
--                                        (never inserts a synthetic default presentation),
--                                        supports description/image_url on presentations
--   * create_bulk_product_secure      -> product_kind = 'bulk', p_measure_unit_code enum,
--                                        no more p_measure_unit_id
--   * create_variant_product_secure   -> product_kind = 'variant' parent (sellable),
--                                        p_children children become 'variant_child' (sellable),
--                                        both tracks_inventory = true with independent stock

-- Drop all legacy overloads first.

drop function if exists public.create_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric, boolean
);

drop function if exists public.create_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, text
);

drop function if exists public.create_packaged_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, jsonb
);

drop function if exists public.create_packaged_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, text, text, jsonb
);

drop function if exists public.create_bulk_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, integer, numeric, numeric, numeric, boolean
);

drop function if exists public.create_bulk_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, text, text, text, numeric, numeric, numeric, boolean
);

drop function if exists public.create_variant_product_secure(
  uuid, uuid, public.fiscal_env, text, text, text, numeric, uuid, boolean, jsonb
);

drop function if exists public.create_variant_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, text, jsonb, jsonb
);


-- create_product_secure --------------------------------------------------

create or replace function public.create_product_secure(
  p_store_id          uuid,
  p_employee_id       uuid,
  p_environment       public.fiscal_env,
  p_name              text,
  p_sku               text    default null,
  p_price             numeric default 0,
  p_secondary_price   numeric default null,
  p_tertiary_price    numeric default null,
  p_cost_price        numeric default null,
  p_tax_code          text    default null,
  p_tax_type          text    default null,
  p_category_id       uuid    default null,
  p_barcode           text    default null,
  p_has_expiration    boolean default false,
  p_tax_rate_manual   numeric default null,
  p_is_visible_public boolean default false,
  p_description       text    default null,
  p_image_url         text    default null
) returns setof public.products
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_plan_ctx jsonb;
  v_max_products int;
  v_total_products int;
  v_sandbox_total_products int;
  v_sandbox_products_limit int;
  v_category public.categories;
  v_product_tax record;
begin
  if p_store_id is null or p_employee_id is null or p_environment is null then
    raise exception 'BAD_REQUEST';
  end if;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);
  v_plan_ctx := public.get_auth_plan_usage_context(p_store_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_CREATE_PRODUCT';
  end if;

  v_max_products := (v_plan_ctx #>> '{limits,max_products}')::int;
  v_total_products := coalesce((v_plan_ctx #>> '{usage,products}')::int, 0);

  if v_max_products < 0 then
    raise exception 'PLAN_INVALID_MAX_PRODUCTS';
  end if;

  if v_max_products is not null and v_total_products >= v_max_products then
    raise exception 'PLAN_LIMIT_REACHED_PRODUCTS';
  end if;

  if p_environment = 'sandbox' then
    v_sandbox_products_limit := case
      when coalesce(v_plan_ctx ->> 'subscription_status', 'starter') = 'active' then 500
      else 100
    end;

    select count(*)
      into v_sandbox_total_products
    from public.products p
    where p.store_id = p_store_id
      and p.environment = 'sandbox';

    if coalesce(v_sandbox_total_products, 0) >= v_sandbox_products_limit then
      raise exception 'PLAN_LIMIT_REACHED_PRODUCTS';
    end if;
  end if;

  if p_name is null or btrim(p_name) = '' then
    raise exception 'PRODUCT_NAME_REQUIRED';
  end if;

  if coalesce(p_price, 0) < 0
     or (p_secondary_price is not null and p_secondary_price < 0)
     or (p_tertiary_price is not null and p_tertiary_price < 0)
     or (p_cost_price is not null and p_cost_price < 0)
  then
    raise exception 'INVALID_NUMERIC_VALUE';
  end if;

  if p_category_id is not null then
    select *
      into v_category
    from public.categories c
    where c.id = p_category_id
    limit 1;

    if v_category.id is null then
      raise exception 'CATEGORY_NOT_FOUND';
    end if;

    if v_category.store_id is distinct from p_store_id then
      raise exception 'CATEGORY_STORE_MISMATCH';
    end if;

    if v_category.is_active is distinct from true then
      raise exception 'CATEGORY_INACTIVE';
    end if;
  end if;

  select *
    into v_product_tax
  from public.resolve_product_tax(
    p_store_id,
    p_tax_code,
    p_tax_type,
    p_tax_rate_manual
  );

  return query
  insert into public.products (
    store_id,
    category_id,
    environment,
    name,
    description,
    sku,
    barcode,
    image_url,
    price,
    secondary_price,
    tertiary_price,
    cost_price,
    tax,
    tax_country,
    tax_code,
    tax_name,
    tax_type,
    tax_rate,
    has_expiration,
    is_visible_public,
    status,
    product_kind,
    variant_attributes,
    is_sellable,
    tracks_inventory,
    inventory_unit_label
  )
  values (
    p_store_id,
    p_category_id,
    p_environment,
    btrim(p_name),
    nullif(btrim(p_description), ''),
    nullif(btrim(p_sku), ''),
    nullif(btrim(p_barcode), ''),
    nullif(btrim(p_image_url), ''),
    coalesce(p_price, 0),
    p_secondary_price,
    p_tertiary_price,
    p_cost_price,
    v_product_tax.tax,
    v_product_tax.tax_country,
    v_product_tax.tax_code,
    v_product_tax.tax_name,
    v_product_tax.tax_type,
    v_product_tax.tax_rate,
    coalesce(p_has_expiration, false),
    coalesce(p_is_visible_public, false),
    'active',
    'unit',
    '{}'::jsonb,
    true,
    true,
    'unit'
  )
  returning *;
end;
$$;

revoke all on function public.create_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, text
) from public;

grant execute on function public.create_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, text
) to authenticated, service_role;


-- create_packaged_product_secure ----------------------------------------

create or replace function public.create_packaged_product_secure(
  p_store_id              uuid,
  p_employee_id           uuid,
  p_environment           public.fiscal_env,
  p_name                  text,
  p_sku                   text    default null,
  p_price                 numeric default 0,
  p_secondary_price       numeric default null,
  p_tertiary_price        numeric default null,
  p_cost_price            numeric default null,
  p_tax_code              text    default null,
  p_tax_type              text    default null,
  p_category_id           uuid    default null,
  p_barcode               text    default null,
  p_has_expiration        boolean default false,
  p_tax_rate_manual       numeric default null,
  p_is_visible_public     boolean default false,
  p_description           text    default null,
  p_image_url             text    default null,
  p_inventory_unit_label  text    default 'unit',
  p_presentations         jsonb   default '[]'::jsonb
) returns jsonb
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_product public.products;
  v_row jsonb;
  v_inventory_unit_label text := coalesce(nullif(btrim(p_inventory_unit_label), ''), 'unit');
begin
  if p_presentations is not null
     and jsonb_typeof(p_presentations) <> 'array' then
    raise exception 'BAD_REQUEST';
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
    p_is_visible_public,
    p_description,
    p_image_url
  )
  limit 1;

  update public.products p
     set product_kind = 'presentation',
         inventory_unit_label = v_inventory_unit_label,
         updated_at = now()
   where p.id = v_product.id
   returning * into v_product;

  if p_presentations is not null and jsonb_array_length(p_presentations) > 0 then
    for v_row in
      select *
      from jsonb_array_elements(p_presentations)
    loop
      if coalesce((v_row ->> 'unit_factor')::numeric, 0) <= 0 then
        raise exception 'INVALID_PRESENTATION_FACTOR';
      end if;

      if nullif(btrim(coalesce(v_row ->> 'name', '')), '') is null then
        raise exception 'PRODUCT_PRESENTATION_NAME_REQUIRED';
      end if;

      if coalesce((v_row ->> 'price')::numeric, 0) < 0
         or ((v_row ->> 'secondary_price') is not null and (v_row ->> 'secondary_price')::numeric < 0)
         or ((v_row ->> 'tertiary_price') is not null and (v_row ->> 'tertiary_price')::numeric < 0) then
        raise exception 'INVALID_NUMERIC_VALUE';
      end if;

      insert into public.product_presentations (
        store_id,
        product_id,
        environment,
        name,
        description,
        image_url,
        sku,
        barcode,
        price,
        secondary_price,
        tertiary_price,
        unit_factor,
        is_sellable,
        is_active
      )
      values (
        p_store_id,
        v_product.id,
        p_environment,
        btrim(v_row ->> 'name'),
        nullif(btrim(v_row ->> 'description'), ''),
        nullif(btrim(v_row ->> 'image_url'), ''),
        nullif(btrim(v_row ->> 'sku'), ''),
        nullif(btrim(v_row ->> 'barcode'), ''),
        coalesce((v_row ->> 'price')::numeric, 0),
        (v_row ->> 'secondary_price')::numeric,
        (v_row ->> 'tertiary_price')::numeric,
        (v_row ->> 'unit_factor')::numeric,
        coalesce((v_row ->> 'is_sellable')::boolean, true),
        coalesce((v_row ->> 'is_active')::boolean, true)
      );
    end loop;
  end if;

  return jsonb_build_object(
    'product', to_jsonb(v_product),
    'presentations', (
      select coalesce(jsonb_agg(to_jsonb(pp) order by pp.unit_factor, pp.name), '[]'::jsonb)
      from public.product_presentations pp
      where pp.product_id = v_product.id
        and pp.environment = p_environment
        and pp.is_deleted = false
    )
  );
end;
$$;

revoke all on function public.create_packaged_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, text, text, jsonb
) from public;

grant execute on function public.create_packaged_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, text, text, jsonb
) to authenticated, service_role;


-- create_bulk_product_secure --------------------------------------------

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
  p_description              text    default null,
  p_image_url                text    default null,
  p_inventory_unit_label     text    default null,
  p_measure_unit_code        text    default 'unit',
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
  v_measure_unit_code text := lower(btrim(coalesce(p_measure_unit_code, '')));
begin
  if v_measure_unit_code = '' then
    raise exception 'MEASURE_UNIT_CODE_REQUIRED';
  end if;

  if v_measure_unit_code not in ('unit','g','kg','lb','oz','ml','l','gal','cm','m') then
    raise exception 'INVALID_MEASURE_UNIT_CODE';
  end if;

  if coalesce(p_quantity_step, 0) <= 0
     or coalesce(p_min_quantity, 0) <= 0
     or coalesce(p_stock_unit_factor, 0) <= 0 then
    raise exception 'INVALID_NUMERIC_VALUE';
  end if;

  if v_inventory_unit_label is null then
    v_inventory_unit_label := v_measure_unit_code;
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
    p_is_visible_public,
    p_description,
    p_image_url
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
    measure_unit_code,
    quantity_step,
    min_quantity,
    stock_unit_factor,
    allows_fraction
  )
  values (
    v_product.id,
    p_store_id,
    p_environment,
    v_measure_unit_code,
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
  boolean, text, text, text, text, numeric, numeric, numeric, boolean
) from public;

grant execute on function public.create_bulk_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, text, text, text, numeric, numeric, numeric, boolean
) to authenticated, service_role;


-- create_variant_product_secure -----------------------------------------

create or replace function public.create_variant_product_secure(
  p_store_id              uuid,
  p_employee_id           uuid,
  p_environment           public.fiscal_env,
  p_name                  text,
  p_sku                   text    default null,
  p_price                 numeric default 0,
  p_secondary_price       numeric default null,
  p_tertiary_price        numeric default null,
  p_cost_price            numeric default null,
  p_tax_code              text    default null,
  p_tax_type              text    default null,
  p_category_id           uuid    default null,
  p_barcode               text    default null,
  p_has_expiration        boolean default false,
  p_tax_rate_manual       numeric default null,
  p_is_visible_public     boolean default false,
  p_description           text    default null,
  p_image_url             text    default null,
  p_variant_attributes    jsonb   default '{}'::jsonb,
  p_children              jsonb   default '[]'::jsonb
) returns jsonb
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_parent public.products;
  v_child  public.products;
  v_row    jsonb;
  v_children_out jsonb := '[]'::jsonb;
begin
  if coalesce(jsonb_typeof(p_variant_attributes), 'null') <> 'object' then
    raise exception 'VARIANT_ATTRIBUTES_REQUIRED';
  end if;

  if p_children is not null
     and jsonb_typeof(p_children) <> 'array' then
    raise exception 'BAD_REQUEST';
  end if;

  select *
    into v_parent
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
    p_is_visible_public,
    p_description,
    p_image_url
  )
  limit 1;

  update public.products p
     set product_kind       = 'variant',
         variant_attributes = coalesce(p_variant_attributes, '{}'::jsonb),
         updated_at         = now()
   where p.id = v_parent.id
   returning * into v_parent;

  if p_children is not null and jsonb_array_length(p_children) > 0 then
    for v_row in
      select *
      from jsonb_array_elements(p_children)
    loop
      if coalesce(jsonb_typeof(v_row -> 'variant_attributes'), 'null') <> 'object' then
        raise exception 'VARIANT_ATTRIBUTES_REQUIRED';
      end if;

      select *
        into v_child
      from public.create_product_secure(
        p_store_id,
        p_employee_id,
        p_environment,
        coalesce(nullif(btrim(v_row ->> 'name'), ''), v_parent.name),
        v_row ->> 'sku',
        coalesce((v_row ->> 'price')::numeric, v_parent.price),
        coalesce((v_row ->> 'secondary_price')::numeric, v_parent.secondary_price),
        coalesce((v_row ->> 'tertiary_price')::numeric, v_parent.tertiary_price),
        coalesce((v_row ->> 'cost_price')::numeric, v_parent.cost_price),
        coalesce(v_row ->> 'tax_code', v_parent.tax_code),
        coalesce(v_row ->> 'tax_type', v_parent.tax_type),
        p_category_id,
        v_row ->> 'barcode',
        coalesce((v_row ->> 'has_expiration')::boolean, v_parent.has_expiration),
        coalesce((v_row ->> 'tax_rate_manual')::numeric, p_tax_rate_manual),
        coalesce((v_row ->> 'is_visible_public')::boolean, v_parent.is_visible_public),
        coalesce(v_row ->> 'description', null),
        coalesce(v_row ->> 'image_url', null)
      )
      limit 1;

      update public.products p
         set product_kind       = 'variant_child',
             parent_product_id  = v_parent.id,
             variant_attributes = coalesce(v_row -> 'variant_attributes', '{}'::jsonb),
             updated_at         = now()
       where p.id = v_child.id
       returning * into v_child;

      v_children_out := v_children_out || jsonb_build_array(to_jsonb(v_child));
    end loop;
  end if;

  return jsonb_build_object(
    'product', to_jsonb(v_parent),
    'children', v_children_out
  );
end;
$$;

revoke all on function public.create_variant_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, text, jsonb, jsonb
) from public;

grant execute on function public.create_variant_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, text, jsonb, jsonb
) to authenticated, service_role;
