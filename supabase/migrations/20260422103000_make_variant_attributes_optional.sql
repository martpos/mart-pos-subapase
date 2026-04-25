-- Make variant_attributes optional for variant parent/child create flows.
-- Still validate that variant_attributes is a JSON object when it is provided.

-- create_variant_product_secure -----------------------------------------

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

-- update_variant_product_secure -----------------------------------------

drop function if exists public.update_variant_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, text, text, jsonb, jsonb, uuid[]
);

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
               status             = case
                                      when v_row ? 'is_deleted' and coalesce((v_row ->> 'is_deleted')::boolean, is_deleted) = false
                                        then 'active'::public.product_status
                                      when v_row ? 'is_deleted' and coalesce((v_row ->> 'is_deleted')::boolean, is_deleted) = true
                                        then 'inactive'::public.product_status
                                      else status
                                    end,
               is_visible_public  = coalesce((v_row ->> 'is_visible_public')::boolean, is_visible_public),
               updated_at         = now()
         where id = v_child_id;
      else
        if v_row ? 'variant_attributes'
           and coalesce(jsonb_typeof(v_row -> 'variant_attributes'), 'null') <> 'object' then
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
          coalesce(
            (v_row ->> 'tax_rate_manual')::numeric,
            case
              when coalesce(v_row ->> 'tax_type', v_parent.tax_type) = 'vat'
                then coalesce(v_parent.tax_rate, v_parent.tax)
              else null
            end
          ),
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
           status = 'inactive'::public.product_status,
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

revoke all on function public.update_variant_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, text, text, jsonb, jsonb, uuid[]
) from public;

grant execute on function public.update_variant_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, text, text, jsonb, jsonb, uuid[]
) to authenticated, service_role;
