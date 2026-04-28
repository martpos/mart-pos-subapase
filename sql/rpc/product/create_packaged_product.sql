-- Canonical RPC: create product with optional package presentations.
-- The base products row is ALWAYS sellable and holds the total stock in the
-- minimum unit (the "default" sale option). Additional presentations are
-- optional groupings over that stock with their own unit_factor. The RPC
-- never inserts a synthetic default presentation.

drop function if exists public.create_packaged_product_secure(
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
  jsonb
);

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
  v_inventory_unit_label text;
begin
  if p_presentations is not null
     and jsonb_typeof(p_presentations) <> 'array' then
    raise exception 'BAD_REQUEST';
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

  v_inventory_unit_label := lower(coalesce(nullif(btrim(p_inventory_unit_label), ''), 'unit'));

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
         inventory_unit_label = v_inventory_unit_label::public.inventory_unit_label,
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
