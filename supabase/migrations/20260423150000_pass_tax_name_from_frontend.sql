-- Pass tax_name directly from frontend instead of resolving from fe_tributes catalog.
-- Removes the fe_tributes DB lookup from resolve_product_tax and propagates
-- p_tax_name through all product create/update RPCs.

-- resolve_product_tax -------------------------------------------------------

drop function if exists public.resolve_product_tax(uuid, text, text, numeric);
drop function if exists public.resolve_product_tax(uuid, text, text, numeric, text);

create or replace function public.resolve_product_tax(
  p_store_id uuid,
  p_tax_code text,
  p_tax_type text,
  p_tax_rate_manual numeric default null,
  p_tax_name text default null
) returns table(
  tax_country text,
  tax_code text,
  tax_name text,
  tax_type text,
  tax_rate numeric,
  tax numeric
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_store public.stores;
  v_tax_country text;
  v_tax_code text;
  v_tax_name text;
  v_tax_type text;
  v_tax_rate numeric;
begin
  if p_store_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_store
  from public.stores s
  where s.id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  if v_store.is_active is distinct from true then
    raise exception 'STORE_INACTIVE';
  end if;

  v_tax_country := upper(btrim(coalesce(v_store.country, '')));
  if v_tax_country = '' then
    raise exception 'STORE_COUNTRY_REQUIRED';
  end if;

  v_tax_code := upper(btrim(coalesce(p_tax_code, '')));
  if v_tax_country = 'CO' and v_tax_code = '' then
    v_tax_code := '01';
  end if;

  if v_tax_country = 'CO' and v_tax_code = '' then
    raise exception 'INVALID_TAX_CODE';
  end if;

  if v_tax_country = 'CO' and v_tax_code <> '01' then
    raise exception 'UNSUPPORTED_TAX_CODE_FOR_RETAIL';
  end if;

  v_tax_type := lower(btrim(coalesce(p_tax_type, '')));
  if v_tax_country = 'CO' and v_tax_type = '' then
    v_tax_type := 'vat';
  end if;

  if v_tax_type not in ('vat', 'exempt', 'excluded') then
    raise exception 'INVALID_TAX_TYPE';
  end if;

  if v_tax_type in ('exempt', 'excluded') then
    v_tax_rate := 0;
  else
    if p_tax_rate_manual is null then
      raise exception 'TAX_RATE_MANUAL_REQUIRED';
    end if;

    if p_tax_rate_manual < 0 or p_tax_rate_manual > 100 then
      raise exception 'TAX_RATE_OUT_OF_RANGE';
    end if;

    if round(p_tax_rate_manual, 2) <> p_tax_rate_manual then
      raise exception 'INVALID_TAX_RATE';
    end if;

    v_tax_rate := p_tax_rate_manual;
  end if;

  if v_tax_country = 'CO' then
    v_tax_name := p_tax_name;
  else
    v_tax_code := nullif(v_tax_code, '');
    v_tax_name := null;
  end if;

  return query
  select
    v_tax_country,
    v_tax_code,
    v_tax_name,
    v_tax_type,
    v_tax_rate,
    v_tax_rate;
end;
$$;

revoke all on function public.resolve_product_tax(uuid, text, text, numeric, text) from public;
grant execute on function public.resolve_product_tax(uuid, text, text, numeric, text) to authenticated, service_role;

-- create_product_secure -----------------------------------------------------

drop function if exists public.create_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, text
);
drop function if exists public.create_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, text, text
);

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
  p_image_url         text    default null,
  p_tax_name          text    default null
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
    p_tax_rate_manual,
    p_tax_name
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
  boolean, text, text, text
) from public;

grant execute on function public.create_product_secure(
  uuid, uuid, public.fiscal_env, text, text, numeric, numeric,
  numeric, numeric, text, text, uuid, text, boolean, numeric,
  boolean, text, text, text
) to authenticated, service_role;

-- update_product_secure -----------------------------------------------------

drop function if exists public.update_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, text, text, boolean
);
drop function if exists public.update_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, text, text, text, boolean
);

create or replace function public.update_product_secure(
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
  p_tax_name              text    default null,
  p_inventory_unit_label  text    default null,
  p_description           text    default null,
  p_image_url             text    default null,
  p_has_expiration        boolean default null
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
begin
  if p_product_id is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select * into v_product from public.products where id = p_product_id limit 1;

  if not found then raise exception 'PRODUCT_NOT_FOUND'; end if;
  if v_product.is_deleted then raise exception 'PRODUCT_DELETED'; end if;
  if v_product.product_kind <> 'unit' then raise exception 'PRODUCT_KIND_MISMATCH'; end if;

  v_ctx := public.require_rpc_actor_context(v_product.store_id, p_employee_id);
  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_SET_PRODUCT_DATA';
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
         inventory_unit_label = case when p_inventory_unit_label is null then inventory_unit_label else nullif(btrim(p_inventory_unit_label), '') end,
         has_expiration       = coalesce(p_has_expiration, has_expiration),
         tax                  = case when v_should_refresh_tax then v_product_tax.tax else tax end,
         tax_country          = case when v_should_refresh_tax then v_product_tax.tax_country else tax_country end,
         tax_code             = case when v_should_refresh_tax then v_product_tax.tax_code else tax_code end,
         tax_name             = case when v_should_refresh_tax then v_product_tax.tax_name else tax_name end,
         tax_type             = case when v_should_refresh_tax then v_product_tax.tax_type else tax_type end,
         tax_rate             = case when v_should_refresh_tax then v_product_tax.tax_rate else tax_rate end,
         updated_at           = now()
   where id = p_product_id
   returning * into v_product;

  return jsonb_build_object('product', to_jsonb(v_product));
end;
$$;

revoke all on function public.update_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, text, text, text, boolean
) from public;

grant execute on function public.update_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, text, text, text, boolean
) to authenticated, service_role;

-- set_product_data ----------------------------------------------------------

drop function if exists public.set_product_data(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric
);
drop function if exists public.set_product_data(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text
);

create or replace function public.set_product_data(
  p_product_id uuid,
  p_employee_id uuid,
  p_name text default null,
  p_sku text default null,
  p_category_id uuid default null,
  p_price numeric default null,
  p_secondary_price numeric default null,
  p_tertiary_price numeric default null,
  p_cost_price numeric default null,
  p_barcode text default null,
  p_tax_code text default null,
  p_tax_type text default null,
  p_tax_rate_manual numeric default null,
  p_tax_name text default null
) returns public.products
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_prod public.products;
  v_updated public.products;
  v_category public.categories;
  v_store_country text;
  v_should_refresh_tax boolean := false;
  v_product_tax record;
  v_tax_code_input text;
  v_tax_type_input text;
  v_tax_rate_input numeric;
begin
  if p_product_id is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_prod
  from public.products p
  where p.id = p_product_id
  limit 1;

  if not found then
    raise exception 'PRODUCT_NOT_FOUND';
  end if;

  if v_prod.is_deleted then
    raise exception 'PRODUCT_DELETED';
  end if;

  v_ctx := public.require_rpc_actor_context(v_prod.store_id, p_employee_id);
  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_SET_PRODUCT_DATA';
  end if;

  if p_name is not null and btrim(p_name) = '' then
    raise exception 'PRODUCT_NAME_REQUIRED';
  end if;

  if (p_price is not null and p_price < 0)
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

    if v_category.store_id is distinct from v_prod.store_id then
      raise exception 'CATEGORY_STORE_MISMATCH';
    end if;

    if v_category.is_active is distinct from true then
      raise exception 'CATEGORY_INACTIVE';
    end if;
  end if;

  select upper(btrim(coalesce(s.country, '')))
    into v_store_country
  from public.stores s
  where s.id = v_prod.store_id
  limit 1;

  v_should_refresh_tax := (
    p_tax_code is not null
    or p_tax_type is not null
    or p_tax_rate_manual is not null
    or v_prod.tax_country is not null
    or v_prod.tax_code is not null
    or v_prod.tax_type is not null
    or v_store_country = 'CO'
  );

  if v_should_refresh_tax then
    v_tax_code_input := coalesce(nullif(btrim(p_tax_code), ''), v_prod.tax_code);
    v_tax_type_input := coalesce(nullif(lower(btrim(p_tax_type)), ''), v_prod.tax_type);
    v_tax_rate_input := coalesce(
      p_tax_rate_manual,
      case
        when coalesce(nullif(lower(btrim(p_tax_type)), ''), v_prod.tax_type) = 'vat' then coalesce(v_prod.tax_rate, v_prod.tax)
        else null
      end
    );

    select *
      into v_product_tax
    from public.resolve_product_tax(
      v_prod.store_id,
      v_tax_code_input,
      v_tax_type_input,
      v_tax_rate_input,
      p_tax_name
    );
  end if;

  update public.products p
  set name = coalesce(nullif(btrim(p_name), ''), p.name),
      sku = case when p_sku is null then null else nullif(btrim(p_sku), '') end,
      barcode = case when p_barcode is null then null else nullif(btrim(p_barcode), '') end,
      category_id = p_category_id,
      price = coalesce(p_price, p.price),
      secondary_price = p_secondary_price,
      tertiary_price = p_tertiary_price,
      cost_price = p_cost_price,
      tax = case when v_should_refresh_tax then v_product_tax.tax else p.tax end,
      tax_country = case when v_should_refresh_tax then v_product_tax.tax_country else p.tax_country end,
      tax_code = case when v_should_refresh_tax then v_product_tax.tax_code else p.tax_code end,
      tax_name = case when v_should_refresh_tax then v_product_tax.tax_name else p.tax_name end,
      tax_type = case when v_should_refresh_tax then v_product_tax.tax_type else p.tax_type end,
      tax_rate = case when v_should_refresh_tax then v_product_tax.tax_rate else p.tax_rate end,
      updated_at = now()
  where p.id = p_product_id
  returning *
    into v_updated;

  return v_updated;
end;
$$;

revoke all on function public.set_product_data(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text
) from public;

grant execute on function public.set_product_data(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text
) to authenticated, service_role;

-- update_packaged_product_secure --------------------------------------------

drop function if exists public.update_packaged_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, text, text, jsonb, uuid[]
);
drop function if exists public.update_packaged_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, text, text, text, jsonb, uuid[]
);

create or replace function public.update_packaged_product_secure(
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
  p_presentations            jsonb   default null,
  p_presentations_to_delete  uuid[]  default null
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
  if v_product.product_kind <> 'presentation' then raise exception 'PRODUCT_KIND_MISMATCH'; end if;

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

    for v_row in select * from jsonb_array_elements(p_presentations) loop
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

      v_pres_id := nullif(v_row ->> 'id', '')::uuid;

      if v_pres_id is not null then
        update public.product_presentations
           set name            = coalesce(nullif(btrim(v_row ->> 'name'), ''), name),
               description     = case when v_row ? 'description' then nullif(btrim(v_row ->> 'description'), '') else description end,
               image_url       = case when v_row ? 'image_url' then nullif(btrim(v_row ->> 'image_url'), '') else image_url end,
               sku             = case when v_row ? 'sku' then nullif(btrim(v_row ->> 'sku'), '') else sku end,
               barcode         = case when v_row ? 'barcode' then nullif(btrim(v_row ->> 'barcode'), '') else barcode end,
               price           = coalesce((v_row ->> 'price')::numeric, price),
               secondary_price = case when v_row ? 'secondary_price' then (v_row ->> 'secondary_price')::numeric else secondary_price end,
               tertiary_price  = case when v_row ? 'tertiary_price' then (v_row ->> 'tertiary_price')::numeric else tertiary_price end,
               unit_factor     = coalesce((v_row ->> 'unit_factor')::numeric, unit_factor),
               is_sellable     = coalesce((v_row ->> 'is_sellable')::boolean, is_sellable),
               is_active       = coalesce((v_row ->> 'is_active')::boolean, is_active),
               updated_at      = now()
         where id = v_pres_id
           and product_id = p_product_id
           and is_deleted = false;

        if not found then raise exception 'PRODUCT_PRESENTATION_NOT_FOUND'; end if;
      else
        insert into public.product_presentations (
          store_id, product_id, environment, name, description, image_url,
          sku, barcode, price, secondary_price, tertiary_price,
          unit_factor, is_sellable, is_active
        ) values (
          v_product.store_id,
          p_product_id,
          v_product.environment,
          btrim(v_row ->> 'name'),
          nullif(btrim(coalesce(v_row ->> 'description', '')), ''),
          nullif(btrim(coalesce(v_row ->> 'image_url', '')), ''),
          nullif(btrim(coalesce(v_row ->> 'sku', '')), ''),
          nullif(btrim(coalesce(v_row ->> 'barcode', '')), ''),
          coalesce((v_row ->> 'price')::numeric, 0),
          (v_row ->> 'secondary_price')::numeric,
          (v_row ->> 'tertiary_price')::numeric,
          (v_row ->> 'unit_factor')::numeric,
          coalesce((v_row ->> 'is_sellable')::boolean, true),
          coalesce((v_row ->> 'is_active')::boolean, true)
        );
      end if;
    end loop;
  end if;

  if p_presentations_to_delete is not null and array_length(p_presentations_to_delete, 1) > 0 then
    update public.product_presentations
       set is_deleted = true,
           is_active = false,
           updated_at = now()
     where product_id = p_product_id
       and id = any(p_presentations_to_delete);
  end if;

  return jsonb_build_object(
    'product', to_jsonb(v_product),
    'presentations', (
      select coalesce(jsonb_agg(to_jsonb(pp) order by pp.unit_factor asc, pp.name asc), '[]'::jsonb)
      from public.product_presentations pp
      where pp.product_id = p_product_id
        and pp.environment = v_product.environment
        and pp.is_deleted = false
    )
  );
end;
$$;

revoke all on function public.update_packaged_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, text, text, text, jsonb, uuid[]
) from public;

grant execute on function public.update_packaged_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, text, text, text, jsonb, uuid[]
) to authenticated, service_role;

-- update_bulk_product_secure ------------------------------------------------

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

-- update_variant_product_secure ---------------------------------------------

drop function if exists public.update_variant_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, text, text, jsonb, jsonb, uuid[]
);
drop function if exists public.update_variant_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, text, text, text, jsonb, jsonb, uuid[]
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
  p_tax_name             text    default null,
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
    from public.resolve_product_tax(v_parent.store_id, v_tax_code_input, v_tax_type_input, v_tax_rate_input, p_tax_name);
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
  text, text, text, numeric, text, text, text, text, jsonb, jsonb, uuid[]
) from public;

grant execute on function public.update_variant_product_secure(
  uuid, uuid, text, text, uuid, numeric, numeric, numeric, numeric,
  text, text, text, numeric, text, text, text, text, jsonb, jsonb, uuid[]
) to authenticated, service_role;
