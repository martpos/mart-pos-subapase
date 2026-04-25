-- Corrective migration:
-- 1) create_variant_product_secure: parent product was created without tax_type / tax_rate_manual,
--    causing INVALID_TAX_TYPE (non-CO stores) or TAX_RATE_MANUAL_REQUIRED (CO stores) inside
--    create_product_secure -> resolve_product_tax. Add the two params and forward them.
-- 2) create_bulk_product_secure / update_bulk_product_secure: measure_unit_country_code was
--    supplied by the client with a hardcoded 'CO' default. Source of truth must be stores.country
--    (same as resolve_product_tax). Remove the param and derive it; fail STORE_COUNTRY_REQUIRED
--    when the store has no country set.

begin;

-- Drop legacy signatures.
drop function if exists public.create_variant_product_secure(
  uuid, uuid, public.fiscal_env, text, text, uuid, boolean, jsonb
);

drop function if exists public.create_bulk_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, integer, text, numeric, numeric, numeric, boolean
);

drop function if exists public.update_bulk_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, integer, text, numeric, numeric, numeric, boolean
);

-- ------------------------------------------------------------------
-- create_variant_product_secure: now accepts and forwards tax_type / tax_rate_manual.
-- ------------------------------------------------------------------
create or replace function public.create_variant_product_secure(
  p_store_id              uuid,
  p_employee_id           uuid,
  p_environment           public.fiscal_env,
  p_name                  text,
  p_tax_code              text    default null,
  p_tax_type              text    default null,
  p_tax_rate_manual       numeric default null,
  p_category_id           uuid    default null,
  p_is_visible_public     boolean default false,
  p_variants              jsonb   default '[]'::jsonb
) returns jsonb
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_parent public.products;
  v_row jsonb;
  v_variant public.products;
  v_variants jsonb := '[]'::jsonb;
begin
  if jsonb_typeof(coalesce(p_variants, '[]'::jsonb)) <> 'array'
     or jsonb_array_length(coalesce(p_variants, '[]'::jsonb)) = 0 then
    raise exception 'VARIANTS_REQUIRED';
  end if;

  select *
    into v_parent
  from public.create_product_secure(
    p_store_id,
    p_employee_id,
    p_environment,
    p_name,
    null,
    0,
    null,
    null,
    null,
    p_tax_code,
    p_tax_type,
    p_category_id,
    null,
    false,
    p_tax_rate_manual,
    p_is_visible_public
  )
  limit 1;

  update public.products p
     set product_kind = 'variant_parent',
         is_sellable = false,
         tracks_inventory = false,
         inventory_unit_label = null,
         updated_at = now()
   where p.id = v_parent.id
   returning * into v_parent;

  for v_row in
    select *
    from jsonb_array_elements(p_variants)
  loop
    if coalesce(jsonb_typeof(v_row -> 'attributes'), 'null') <> 'object' then
      raise exception 'VARIANT_ATTRIBUTES_REQUIRED';
    end if;

    select *
      into v_variant
    from public.create_product_secure(
      p_store_id,
      p_employee_id,
      p_environment,
      coalesce(nullif(btrim(v_row ->> 'name'), ''), p_name || ' / ' || replace((v_row -> 'attributes')::text, '"', '')),
      v_row ->> 'sku',
      coalesce((v_row ->> 'price')::numeric, 0),
      (v_row ->> 'secondary_price')::numeric,
      (v_row ->> 'tertiary_price')::numeric,
      (v_row ->> 'cost_price')::numeric,
      coalesce(v_row ->> 'tax_code', p_tax_code),
      coalesce(v_row ->> 'tax_type', p_tax_type),
      p_category_id,
      v_row ->> 'barcode',
      coalesce((v_row ->> 'has_expiration')::boolean, false),
      coalesce((v_row ->> 'tax_rate_manual')::numeric, p_tax_rate_manual),
      coalesce((v_row ->> 'is_visible_public')::boolean, p_is_visible_public)
    )
    limit 1;

    update public.products p
       set product_kind = 'variant_child',
           parent_product_id = v_parent.id,
           variant_attributes = coalesce(v_row -> 'attributes', '{}'::jsonb),
           inventory_unit_label = 'unit',
           updated_at = now()
     where p.id = v_variant.id
     returning * into v_variant;

    v_variants := v_variants || jsonb_build_array(to_jsonb(v_variant));
  end loop;

  return jsonb_build_object(
    'product', to_jsonb(v_parent),
    'variants', v_variants
  );
end;
$$;

revoke all on function public.create_variant_product_secure(
  uuid, uuid, public.fiscal_env, text, text, text, numeric, uuid, boolean, jsonb
) from public;

grant execute on function public.create_variant_product_secure(
  uuid, uuid, public.fiscal_env, text, text, text, numeric, uuid, boolean, jsonb
) to authenticated, service_role;

-- ------------------------------------------------------------------
-- create_bulk_product_secure: derives measure_unit_country_code from stores.country.
-- ------------------------------------------------------------------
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
  v_measure_unit record;
  v_inventory_unit_label text := nullif(btrim(p_inventory_unit_label), '');
  v_store_country text;
begin
  if p_measure_unit_id is null then
    raise exception 'BULK_MEASURE_UNIT_NOT_FOUND';
  end if;

  if coalesce(p_quantity_step, 0) <= 0
     or coalesce(p_min_quantity, 0) <= 0
     or coalesce(p_stock_unit_factor, 0) <= 0 then
    raise exception 'INVALID_NUMERIC_VALUE';
  end if;

  select upper(btrim(coalesce(s.country, '')))
    into v_store_country
  from public.stores s
  where s.id = p_store_id
  limit 1;

  if v_store_country is null or v_store_country = '' then
    raise exception 'STORE_COUNTRY_REQUIRED';
  end if;

  select *
    into v_measure_unit
  from public.fe_measure_units mu
  where mu.country_code = v_store_country
    and mu.id = p_measure_unit_id
  limit 1;

  if not found then
    raise exception 'BULK_MEASURE_UNIT_NOT_FOUND';
  end if;

  if v_inventory_unit_label is null then
    v_inventory_unit_label := coalesce(nullif(btrim(v_measure_unit.name), ''), 'bulk');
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
    measure_unit_country_code,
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
    v_store_country,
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

-- ------------------------------------------------------------------
-- update_bulk_product_secure: reuses stores.country (already loaded for tax logic)
-- as the measure-unit country, removing the client-provided param.
-- ------------------------------------------------------------------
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
  v_measure_unit       record;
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

  if p_measure_unit_id is not null then
    if v_store_country is null or v_store_country = '' then
      raise exception 'STORE_COUNTRY_REQUIRED';
    end if;

    select * into v_measure_unit
    from public.fe_measure_units
    where country_code = v_store_country
      and id = p_measure_unit_id
    limit 1;
    if not found then raise exception 'BULK_MEASURE_UNIT_NOT_FOUND'; end if;
  end if;

  v_inv_unit_label := case
    when p_inventory_unit_label is not null then nullif(btrim(p_inventory_unit_label), '')
    when p_measure_unit_id is not null      then coalesce(nullif(btrim(v_measure_unit.name), ''), v_product.inventory_unit_label)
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
      measure_unit_country_code, measure_unit_id,
      quantity_step, min_quantity, stock_unit_factor, allows_fraction
    ) values (
      p_product_id,
      v_product.store_id,
      v_product.environment,
      v_store_country,
      p_measure_unit_id,
      p_quantity_step,
      p_min_quantity,
      p_stock_unit_factor,
      p_allows_fraction
    )
    on conflict (product_id) do update
       set measure_unit_country_code = case when excluded.measure_unit_country_code is not null then excluded.measure_unit_country_code else product_bulk_configs.measure_unit_country_code end,
           measure_unit_id           = case when excluded.measure_unit_id is not null then excluded.measure_unit_id else product_bulk_configs.measure_unit_id end,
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

commit;
