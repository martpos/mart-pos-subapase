-- Add normalized localized tax fields for products and enforce retail tax resolution in product RPCs.

alter table public.products
  add column if not exists tax_country text,
  add column if not exists tax_code text,
  add column if not exists tax_name text,
  add column if not exists tax_type text,
  add column if not exists tax_rate numeric(8,2);

alter table public.products
  drop constraint if exists products_tax_country_check;
alter table public.products
  add constraint products_tax_country_check
  check (tax_country is null or btrim(tax_country) <> '');

alter table public.products
  drop constraint if exists products_tax_code_check;
alter table public.products
  add constraint products_tax_code_check
  check (tax_code is null or btrim(tax_code) <> '');

alter table public.products
  drop constraint if exists products_tax_type_check;
alter table public.products
  add constraint products_tax_type_check
  check (tax_type is null or tax_type in ('vat', 'exempt', 'excluded'));

alter table public.products
  drop constraint if exists products_tax_rate_range_check;
alter table public.products
  add constraint products_tax_rate_range_check
  check (tax_rate is null or (tax_rate >= 0 and tax_rate <= 100));

update public.products p
set tax_country = nullif(upper(btrim(coalesce(s.country, ''))), ''),
    tax_code = case
      when upper(btrim(coalesce(s.country, ''))) = 'CO' then coalesce(p.tax_code, '01')
      else p.tax_code
    end,
    tax_name = case
      when upper(btrim(coalesce(s.country, ''))) = 'CO' then coalesce(p.tax_name, t.name)
      else p.tax_name
    end,
    tax_type = case
      when upper(btrim(coalesce(s.country, ''))) = 'CO' then coalesce(p.tax_type, 'vat')
      else p.tax_type
    end,
    tax_rate = case
      when upper(btrim(coalesce(s.country, ''))) = 'CO' then coalesce(p.tax_rate, p.tax, 0)
      else p.tax_rate
    end
from public.stores s
left join public.fe_tributes t
  on t.country_code = 'CO'
 and t.code = '01'
where s.id = p.store_id
  and (
    p.tax_country is null
    or (
      upper(btrim(coalesce(s.country, ''))) = 'CO'
      and (p.tax_code is null or p.tax_name is null or p.tax_type is null or p.tax_rate is null)
    )
  );

update public.products
set tax = tax_rate
where tax_rate is not null
  and tax is distinct from tax_rate;

drop function if exists public.resolve_product_tax(uuid, text, text, numeric);

create or replace function public.resolve_product_tax(
  p_store_id uuid,
  p_tax_code text,
  p_tax_type text,
  p_tax_rate_manual numeric default null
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
  v_tribute public.fe_tributes;
  v_tax_country text;
  v_tax_code text;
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

  if v_tax_code = '' then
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

  select *
    into v_tribute
  from public.fe_tributes t
  where t.country_code = v_tax_country
    and t.code = v_tax_code
  limit 1;

  if not found then
    raise exception 'INVALID_TAX_CODE';
  end if;

  return query
  select
    v_tax_country,
    v_tax_code,
    v_tribute.name,
    v_tax_type,
    v_tax_rate,
    v_tax_rate;
end;
$$;

revoke all on function public.resolve_product_tax(uuid, text, text, numeric) from public;
grant execute on function public.resolve_product_tax(uuid, text, text, numeric) to authenticated, service_role;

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
  numeric,
  uuid,
  text,
  boolean
);

create or replace function public.create_product_secure(
  p_store_id uuid,
  p_employee_id uuid,
  p_environment public.fiscal_env,
  p_name text,
  p_sku text default null,
  p_price numeric default 0,
  p_secondary_price numeric default null,
  p_tertiary_price numeric default null,
  p_cost_price numeric default null,
  p_tax_code text default null,
  p_tax_type text default null,
  p_category_id uuid default null,
  p_barcode text default null,
  p_has_expiration boolean default false,
  p_tax_rate_manual numeric default null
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
    select count(*)
      into v_sandbox_total_products
    from public.products p
    where p.store_id = p_store_id
      and p.environment = 'sandbox';

    if coalesce(v_sandbox_total_products, 0) >= 10 then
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
    p_tax_rate_manual
  );

  return query
  insert into public.products (
    store_id,
    category_id,
    environment,
    name,
    sku,
    barcode,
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
    status
  )
  values (
    p_store_id,
    p_category_id,
    p_environment,
    btrim(p_name),
    nullif(btrim(p_sku), ''),
    nullif(btrim(p_barcode), ''),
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
    'active'
  )
  returning *;
end;
$$;

revoke all on function public.create_product_secure(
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
  numeric
) from public;

grant execute on function public.create_product_secure(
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
  numeric
) to authenticated, service_role;

drop function if exists public.set_product_data(
  uuid,
  uuid,
  text,
  text,
  uuid,
  numeric,
  numeric,
  numeric,
  numeric,
  text,
  numeric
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
  p_tax_rate_manual numeric default null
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
      v_tax_rate_input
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
  uuid,
  uuid,
  text,
  text,
  uuid,
  numeric,
  numeric,
  numeric,
  numeric,
  text,
  text,
  text,
  numeric
) from public;

grant execute on function public.set_product_data(
  uuid,
  uuid,
  text,
  text,
  uuid,
  numeric,
  numeric,
  numeric,
  numeric,
  text,
  text,
  text,
  numeric
) to authenticated, service_role;
