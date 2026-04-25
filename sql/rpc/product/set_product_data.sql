-- Canonical RPC: set product data with mandatory actor context helper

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
  text,
  text,
  numeric
);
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
  text,
  text,
  numeric,
  text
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
  numeric,
  text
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
  numeric,
  text
) to authenticated, service_role;
