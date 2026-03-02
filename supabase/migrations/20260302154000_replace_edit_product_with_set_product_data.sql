-- Replace legacy edit_product with set_product_data using actor-context helper.

drop function if exists public.edit_product(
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
  p_tax numeric default null
) returns public.products
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_prod public.products;
  v_updated public.products;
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

  v_ctx := public.require_rpc_actor_context(v_prod.store_id, p_employee_id);
  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_SET_PRODUCT_DATA';
  end if;

  update public.products p
  set name = coalesce(p_name, p.name),
      sku = p_sku,
      barcode = p_barcode,
      category_id = p_category_id,
      price = coalesce(p_price, p.price),
      secondary_price = p_secondary_price,
      tertiary_price = p_tertiary_price,
      cost_price = p_cost_price,
      tax = coalesce(p_tax, p.tax),
      updated_at = now()
  where p.id = p_product_id
  returning *
    into v_updated;

  return v_updated;
end;
$$;

alter function public.set_product_data(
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
) owner to postgres;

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
  numeric
) to authenticated, service_role;
