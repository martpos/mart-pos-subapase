-- Migration: add update RPCs for packaged, bulk, and variant products.

-- update_packaged_product_secure

drop function if exists public.update_packaged_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, jsonb
);

create or replace function public.update_packaged_product_secure(
  p_product_id            uuid,
  p_employee_id           uuid,
  p_name                  text    default null,
  p_sku                   text    default null,
  p_category_id           uuid    default null,
  p_price                 numeric default null,
  p_secondary_price       numeric default null,
  p_tertiary_price        numeric default null,
  p_cost_price            numeric default null,
  p_barcode               text    default null,
  p_tax_code              text    default null,
  p_tax_type              text    default null,
  p_tax_rate_manual       numeric default null,
  p_inventory_unit_label  text    default null,
  p_presentations         jsonb   default null
) returns jsonb
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx                jsonb;
  v_product            public.products;
  v_category           public.categories;
  v_row                jsonb;
  v_pres_id            uuid;
  v_default_count      int;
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

  select * into v_product from public.products where id = p_product_id limit 1;

  if not found then raise exception 'PRODUCT_NOT_FOUND'; end if;
  if v_product.is_deleted then raise exception 'PRODUCT_DELETED'; end if;
  if v_product.product_kind <> 'simple' then raise exception 'PRODUCT_KIND_MISMATCH'; end if;

  v_ctx := public.require_rpc_actor_context(v_product.store_id, p_employee_id);
  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_UPDATE_PACKAGED_PRODUCT';
  end if;

  if p_name is not null and btrim(p_name) = '' then raise exception 'PRODUCT_NAME_REQUIRED'; end if;

  if (p_price is not null and p_price < 0)
     or (p_secondary_price is not null and p_secondary_price < 0)
     or (p_tertiary_price is not null and p_tertiary_price < 0)
     or (p_cost_price is not null and p_cost_price < 0) then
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
         inventory_unit_label = case when p_inventory_unit_label is null then inventory_unit_label else nullif(btrim(p_inventory_unit_label), '') end,
         tax                  = case when v_should_refresh_tax then v_product_tax.tax else tax end,
         tax_country          = case when v_should_refresh_tax then v_product_tax.tax_country else tax_country end,
         tax_code             = case when v_should_refresh_tax then v_product_tax.tax_code else tax_code end,
         tax_name             = case when v_should_refresh_tax then v_product_tax.tax_name else tax_name end,
         tax_type             = case when v_should_refresh_tax then v_product_tax.tax_type else tax_type end,
         tax_rate             = case when v_should_refresh_tax then v_product_tax.tax_rate else tax_rate end,
         updated_at           = now()
   where id = p_product_id
   returning * into v_product;

  if p_presentations is not null then
    if jsonb_typeof(p_presentations) <> 'array' then raise exception 'BAD_REQUEST'; end if;

    select count(*) into v_default_count
    from jsonb_array_elements(p_presentations) r
    where coalesce((r ->> 'is_default')::boolean, false) = true;

    if v_default_count > 1 then raise exception 'MULTIPLE_DEFAULT_PRESENTATIONS'; end if;

    for v_row in select * from jsonb_array_elements(p_presentations) loop
      if coalesce((v_row ->> 'unit_factor')::numeric, 0) <= 0 then
        raise exception 'INVALID_PRESENTATION_FACTOR';
      end if;
      if nullif(btrim(coalesce(v_row ->> 'name', '')), '') is null then
        raise exception 'PRODUCT_PRESENTATIONS_REQUIRED';
      end if;

      v_pres_id := nullif(v_row ->> 'id', '')::uuid;

      if v_pres_id is not null then
        update public.product_presentations
           set name            = coalesce(nullif(btrim(v_row ->> 'name'), ''), name),
               sku             = case when v_row ? 'sku' then nullif(btrim(v_row ->> 'sku'), '') else sku end,
               barcode         = case when v_row ? 'barcode' then nullif(btrim(v_row ->> 'barcode'), '') else barcode end,
               price           = coalesce((v_row ->> 'price')::numeric, price),
               secondary_price = case when v_row ? 'secondary_price' then (v_row ->> 'secondary_price')::numeric else secondary_price end,
               tertiary_price  = case when v_row ? 'tertiary_price' then (v_row ->> 'tertiary_price')::numeric else tertiary_price end,
               unit_factor     = coalesce((v_row ->> 'unit_factor')::numeric, unit_factor),
               is_default      = coalesce((v_row ->> 'is_default')::boolean, is_default),
               is_active       = coalesce((v_row ->> 'is_active')::boolean, is_active),
               updated_at      = now()
         where id = v_pres_id
           and product_id = p_product_id;

        if not found then raise exception 'PRODUCT_PRESENTATION_NOT_FOUND'; end if;
      else
        insert into public.product_presentations (
          store_id, product_id, environment, name, sku, barcode,
          price, secondary_price, tertiary_price, unit_factor, is_default, is_active
        ) values (
          v_product.store_id,
          p_product_id,
          v_product.environment,
          btrim(v_row ->> 'name'),
          nullif(btrim(coalesce(v_row ->> 'sku', '')), ''),
          nullif(btrim(coalesce(v_row ->> 'barcode', '')), ''),
          coalesce((v_row ->> 'price')::numeric, 0),
          (v_row ->> 'secondary_price')::numeric,
          (v_row ->> 'tertiary_price')::numeric,
          (v_row ->> 'unit_factor')::numeric,
          coalesce((v_row ->> 'is_default')::boolean, false),
          coalesce((v_row ->> 'is_active')::boolean, true)
        );
      end if;
    end loop;
  end if;

  return jsonb_build_object(
    'product', to_jsonb(v_product),
    'presentations', (
      select coalesce(jsonb_agg(to_jsonb(pp) order by pp.unit_factor asc, pp.name asc), '[]'::jsonb)
      from public.product_presentations pp
      where pp.product_id = p_product_id
        and pp.environment = v_product.environment
        and pp.is_active = true
    )
  );
end;
$$;

revoke all on function public.update_packaged_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, jsonb
) from public;

grant execute on function public.update_packaged_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, jsonb
) to authenticated, service_role;

-- update_bulk_product_secure

drop function if exists public.update_bulk_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, integer, text, numeric, numeric, numeric, boolean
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
  p_measure_unit_country_code text    default null,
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

  if p_measure_unit_id is not null then
    select * into v_measure_unit
    from public.fe_measure_units
    where country_code = upper(btrim(coalesce(p_measure_unit_country_code, 'CO')))
      and id = p_measure_unit_id
    limit 1;
    if not found then raise exception 'BULK_MEASURE_UNIT_NOT_FOUND'; end if;
  end if;

  v_inv_unit_label := case
    when p_inventory_unit_label is not null then nullif(btrim(p_inventory_unit_label), '')
    when p_measure_unit_id is not null      then coalesce(nullif(btrim(v_measure_unit.name), ''), v_product.inventory_unit_label)
    else null
  end;

  select upper(btrim(coalesce(s.country, ''))) into v_store_country
  from public.stores s where s.id = v_product.store_id limit 1;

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
      upper(btrim(coalesce(p_measure_unit_country_code, 'CO'))),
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
  text, text, text, numeric, text, integer, text, numeric, numeric, numeric, boolean
) from public;

grant execute on function public.update_bulk_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, integer, text, numeric, numeric, numeric, boolean
) to authenticated, service_role;

-- update_variant_product_secure

drop function if exists public.update_variant_product_secure(
  uuid, uuid, text, uuid, text, boolean, jsonb
);

create or replace function public.update_variant_product_secure(
  p_product_id        uuid,
  p_employee_id       uuid,
  p_name              text    default null,
  p_category_id       uuid    default null,
  p_tax_code          text    default null,
  p_is_visible_public boolean default null,
  p_variants          jsonb   default null
) returns jsonb
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx       jsonb;
  v_parent    public.products;
  v_category  public.categories;
  v_row       jsonb;
  v_child_id  uuid;
  v_child     public.products;
begin
  if p_product_id is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select * into v_parent from public.products where id = p_product_id limit 1;

  if not found then raise exception 'PRODUCT_NOT_FOUND'; end if;
  if v_parent.is_deleted then raise exception 'PRODUCT_DELETED'; end if;
  if v_parent.product_kind <> 'variant_parent' then raise exception 'PRODUCT_KIND_MISMATCH'; end if;

  v_ctx := public.require_rpc_actor_context(v_parent.store_id, p_employee_id);
  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_UPDATE_VARIANT_PRODUCT';
  end if;

  if p_name is not null and btrim(p_name) = '' then raise exception 'PRODUCT_NAME_REQUIRED'; end if;

  if p_category_id is not null then
    select * into v_category from public.categories where id = p_category_id limit 1;
    if not found or v_category.store_id is distinct from v_parent.store_id then
      raise exception 'CATEGORY_NOT_FOUND';
    end if;
    if v_category.is_active is distinct from true then raise exception 'CATEGORY_INACTIVE'; end if;
  end if;

  update public.products
     set name              = coalesce(nullif(btrim(p_name), ''), name),
         category_id       = coalesce(p_category_id, category_id),
         tax_code          = case when p_tax_code is null then tax_code else nullif(btrim(p_tax_code), '') end,
         is_visible_public = coalesce(p_is_visible_public, is_visible_public),
         updated_at        = now()
   where id = p_product_id
   returning * into v_parent;

  if p_variants is not null then
    if jsonb_typeof(p_variants) <> 'array' then raise exception 'BAD_REQUEST'; end if;

    for v_row in select * from jsonb_array_elements(p_variants) loop
      v_child_id := nullif(v_row ->> 'id', '')::uuid;

      if v_child_id is not null then
        select * into v_child
        from public.products
        where id = v_child_id and parent_product_id = p_product_id
        limit 1;
        if not found then raise exception 'VARIANT_NOT_FOUND'; end if;

        if (v_row ->> 'attributes') is not null
           and coalesce(jsonb_typeof(v_row -> 'attributes'), 'null') <> 'object' then
          raise exception 'VARIANT_ATTRIBUTES_REQUIRED';
        end if;

        if (v_row ->> 'price' is not null and (v_row ->> 'price')::numeric < 0)
           or (v_row ->> 'cost_price' is not null and (v_row ->> 'cost_price')::numeric < 0) then
          raise exception 'INVALID_NUMERIC_VALUE';
        end if;

        update public.products
           set name               = coalesce(nullif(btrim(v_row ->> 'name'), ''), name),
               sku                = case when v_row ? 'sku' then nullif(btrim(v_row ->> 'sku'), '') else sku end,
               barcode            = case when v_row ? 'barcode' then nullif(btrim(v_row ->> 'barcode'), '') else barcode end,
               price              = coalesce((v_row ->> 'price')::numeric, price),
               secondary_price    = case when v_row ? 'secondary_price' then (v_row ->> 'secondary_price')::numeric else secondary_price end,
               tertiary_price     = case when v_row ? 'tertiary_price' then (v_row ->> 'tertiary_price')::numeric else tertiary_price end,
               cost_price         = case when v_row ? 'cost_price' then (v_row ->> 'cost_price')::numeric else cost_price end,
               variant_attributes = coalesce(v_row -> 'attributes', variant_attributes),
               is_visible_public  = coalesce((v_row ->> 'is_visible_public')::boolean, is_visible_public),
               is_deleted         = coalesce((v_row ->> 'is_deleted')::boolean, is_deleted),
               updated_at         = now()
         where id = v_child_id;
      else
        if coalesce(jsonb_typeof(v_row -> 'attributes'), 'null') <> 'object' then
          raise exception 'VARIANT_ATTRIBUTES_REQUIRED';
        end if;

        select *
          into v_child
        from public.create_product_secure(
          v_parent.store_id,
          p_employee_id,
          v_parent.environment,
          coalesce(
            nullif(btrim(v_row ->> 'name'), ''),
            v_parent.name || ' / ' || replace((v_row -> 'attributes')::text, '"', '')
          ),
          v_row ->> 'sku',
          coalesce((v_row ->> 'price')::numeric, 0),
          (v_row ->> 'secondary_price')::numeric,
          (v_row ->> 'tertiary_price')::numeric,
          (v_row ->> 'cost_price')::numeric,
          coalesce(v_row ->> 'tax_code', v_parent.tax_code),
          v_row ->> 'tax_type',
          v_parent.category_id,
          v_row ->> 'barcode',
          coalesce((v_row ->> 'has_expiration')::boolean, false),
          (v_row ->> 'tax_rate_manual')::numeric,
          coalesce((v_row ->> 'is_visible_public')::boolean, v_parent.is_visible_public)
        )
        limit 1;

        update public.products
           set product_kind        = 'variant_child',
               parent_product_id   = p_product_id,
               variant_attributes  = coalesce(v_row -> 'attributes', '{}'::jsonb),
               inventory_unit_label = 'unit',
               updated_at          = now()
         where id = v_child.id;
      end if;
    end loop;
  end if;

  return jsonb_build_object(
    'product', to_jsonb(v_parent),
    'variants', (
      select coalesce(jsonb_agg(to_jsonb(c) order by c.created_at asc), '[]'::jsonb)
      from public.products c
      where c.parent_product_id = p_product_id
        and c.product_kind = 'variant_child'
        and c.is_deleted = false
    )
  );
end;
$$;

revoke all on function public.update_variant_product_secure(
  uuid, uuid, text, uuid, text, boolean, jsonb
) from public;

grant execute on function public.update_variant_product_secure(
  uuid, uuid, text, uuid, text, boolean, jsonb
) to authenticated, service_role;
