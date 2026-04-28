-- Canonical RPC: create product sold by bulk / measured quantity.
-- The base products row holds the total stock in the configured measure unit;
-- product_bulk_configs carries the measurement metadata (measure_unit_code,
-- step, min quantity, stock factor, whether fractions are allowed).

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
  text,
  text,
  text,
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
  v_inventory_unit_label text := lower(nullif(btrim(p_inventory_unit_label), ''));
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

  if v_inventory_unit_label is not null and v_inventory_unit_label not in (
    'unit','g','kg','lb','oz','ml','l','gal','cm','m',
    'box','can','bottle','bag','pack',
    'tablet','capsule','piece','roll','jar','sachet','bundle','tray'
  ) then
    raise exception 'INVALID_INVENTORY_UNIT_LABEL';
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
         inventory_unit_label = v_inventory_unit_label::public.inventory_unit_label,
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
