-- Stop auto-creating the synthetic base "unit" presentation in create_packaged_product_secure.
-- The main product row IS the base unit (price + inventory_unit_label); product_presentations
-- only stores non-base selling modes (packs/bundles). Sales "as-is" reference the product
-- directly; pack sales reference product_presentation_id.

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
  v_default_count int := 0;
  v_inventory_unit_label text := coalesce(nullif(btrim(p_inventory_unit_label), ''), 'unit');
begin
  if jsonb_typeof(coalesce(p_presentations, '[]'::jsonb)) <> 'array'
     or jsonb_array_length(coalesce(p_presentations, '[]'::jsonb)) = 0 then
    raise exception 'PRODUCT_PRESENTATIONS_REQUIRED';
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
     set inventory_unit_label = v_inventory_unit_label,
         updated_at = now()
   where p.id = v_product.id
   returning * into v_product;

  for v_row in
    select *
    from jsonb_array_elements(p_presentations)
  loop
    if coalesce((v_row ->> 'unit_factor')::numeric, 0) <= 0 then
      raise exception 'INVALID_PRESENTATION_FACTOR';
    end if;

    if nullif(btrim(coalesce(v_row ->> 'name', '')), '') is null then
      raise exception 'PRODUCT_PRESENTATIONS_REQUIRED';
    end if;

    if coalesce((v_row ->> 'is_default')::boolean, false) then
      v_default_count := v_default_count + 1;
    end if;

    if v_default_count > 1 then
      raise exception 'MULTIPLE_DEFAULT_PRESENTATIONS';
    end if;

    insert into public.product_presentations (
      store_id,
      product_id,
      environment,
      name,
      sku,
      barcode,
      price,
      secondary_price,
      tertiary_price,
      unit_factor,
      is_default,
      is_active
    )
    values (
      p_store_id,
      v_product.id,
      p_environment,
      btrim(v_row ->> 'name'),
      nullif(btrim(v_row ->> 'sku'), ''),
      nullif(btrim(v_row ->> 'barcode'), ''),
      coalesce((v_row ->> 'price')::numeric, 0),
      (v_row ->> 'secondary_price')::numeric,
      (v_row ->> 'tertiary_price')::numeric,
      (v_row ->> 'unit_factor')::numeric,
      coalesce((v_row ->> 'is_default')::boolean, false),
      coalesce((v_row ->> 'is_active')::boolean, true)
    );
  end loop;

  return jsonb_build_object(
    'product', to_jsonb(v_product),
    'presentations', (
      select coalesce(jsonb_agg(to_jsonb(pp) order by pp.unit_factor, pp.name), '[]'::jsonb)
      from public.product_presentations pp
      where pp.product_id = v_product.id
        and pp.environment = p_environment
    )
  );
end;
$$;

revoke all on function public.create_packaged_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, jsonb
) from public;

grant execute on function public.create_packaged_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, jsonb
) to authenticated, service_role;
