-- Canonical RPC: create a variant parent plus its variant children.
-- The parent (product_kind = 'variant') is a fully sellable product that
-- represents the first variant of the group (e.g. "T-Shirt Red"). Each child
-- (product_kind = 'variant_child') is also a fully sellable product with its
-- own independent stock, linked to the parent via parent_product_id.

drop function if exists public.create_variant_product_secure(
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
  jsonb,
  jsonb
);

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
  if p_variant_attributes is not null
     and coalesce(jsonb_typeof(p_variant_attributes), 'null') <> 'object' then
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
      if v_row ? 'variant_attributes'
         and coalesce(jsonb_typeof(v_row -> 'variant_attributes'), 'null') <> 'object' then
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
