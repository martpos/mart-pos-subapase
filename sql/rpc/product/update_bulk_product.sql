-- Canonical RPC: update a bulk product and its measurement configuration.
-- Accepts measure_unit_code from the fixed catalog
-- (unit|g|kg|lb|oz|ml|l|gal|cm|m). Fails if target product is not
-- product_kind = 'bulk'.

drop function if exists public.update_bulk_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, text, text, text, numeric, numeric, numeric, boolean
);
drop function if exists public.update_bulk_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, text, text, text, text, numeric, numeric, numeric, boolean
);

create or replace function public.update_bulk_product_secure(
  p_product_id               uuid,
  p_employee_id              uuid,
  p_name                     text    default null,
  p_sku                      text    default null,
  p_category_id              uuid    default null,
  p_price                    numeric default null,
  p_secondary_price          numeric default null,
  p_tertiary_price           numeric default null,
  p_cost_price               numeric default null,
  p_barcode                  text    default null,
  p_tax_code                 text    default null,
  p_tax_type                 text    default null,
  p_tax_rate_manual          numeric default null,
  p_tax_name                 text    default null,
  p_inventory_unit_label     text    default null,
  p_description              text    default null,
  p_image_url                text    default null,
  p_measure_unit_code        text    default null,
  p_quantity_step            numeric default null,
  p_min_quantity             numeric default null,
  p_stock_unit_factor        numeric default null,
  p_allows_fraction          boolean default null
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
  v_measure_unit_code  text;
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

  if p_inventory_unit_label is not null and btrim(p_inventory_unit_label) <> '' then
    if lower(btrim(p_inventory_unit_label)) not in (
      'unit','g','kg','lb','oz','ml','l','gal','cm','m',
      'box','can','bottle','bag','pack',
      'tablet','capsule','piece','roll','jar','sachet','bundle','tray'
    ) then
      raise exception 'INVALID_INVENTORY_UNIT_LABEL';
    end if;
  end if;

  v_measure_unit_code := lower(btrim(coalesce(p_measure_unit_code, '')));
  if v_measure_unit_code = '' then
    v_measure_unit_code := null;
  elsif v_measure_unit_code not in ('unit','g','kg','lb','oz','ml','l','gal','cm','m') then
    raise exception 'INVALID_MEASURE_UNIT_CODE';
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
    from public.resolve_product_tax(v_product.store_id, v_tax_code_input, v_tax_type_input, v_tax_rate_input, p_tax_name);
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
         inventory_unit_label = case when p_inventory_unit_label is null then inventory_unit_label
                                     else lower(nullif(btrim(p_inventory_unit_label), ''))::public.inventory_unit_label end,
         tax                  = case when v_should_refresh_tax then v_product_tax.tax else tax end,
         tax_country          = case when v_should_refresh_tax then v_product_tax.tax_country else tax_country end,
         tax_code             = case when v_should_refresh_tax then v_product_tax.tax_code else tax_code end,
         tax_name             = case when v_should_refresh_tax then v_product_tax.tax_name else tax_name end,
         tax_type             = case when v_should_refresh_tax then v_product_tax.tax_type else tax_type end,
         tax_rate             = case when v_should_refresh_tax then v_product_tax.tax_rate else tax_rate end,
         updated_at           = now()
   where id = p_product_id
   returning * into v_product;

  update public.product_bulk_configs
     set measure_unit_code = coalesce(v_measure_unit_code, measure_unit_code),
         quantity_step     = coalesce(p_quantity_step, quantity_step),
         min_quantity      = coalesce(p_min_quantity, min_quantity),
         stock_unit_factor = coalesce(p_stock_unit_factor, stock_unit_factor),
         allows_fraction   = coalesce(p_allows_fraction, allows_fraction),
         updated_at        = now()
   where product_id = p_product_id;

  if not found then
    raise exception 'PRODUCT_BULK_CONFIG_NOT_FOUND';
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
  text, text, text, numeric, text, text, text, text, text, numeric, numeric, numeric, boolean
) from public;

grant execute on function public.update_bulk_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, text, text, text, text, numeric, numeric, numeric, boolean
) to authenticated, service_role;
