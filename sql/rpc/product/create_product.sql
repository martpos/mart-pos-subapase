-- Canonical RPC: create a simple "unit" product (product_kind = 'unit').
-- Used directly by clients for unit products, and reused internally by the
-- packaged / bulk / variant creators to insert the base row.

drop function if exists public.create_product_secure(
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
  text
);
drop function if exists public.create_product_secure(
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
  text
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
