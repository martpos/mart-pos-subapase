-- Canonical RPC: list available product batches with optional environment and
-- target-product alias support for frontend compatibility.

drop function if exists public.get_batches_with_stock(
  uuid,
  uuid,
  public.fiscal_env
);

drop function if exists public.get_batches_with_stock(jsonb);

create or replace function public.get_batches_with_stock(
  p_store_id uuid,
  p_product_id uuid default null,
  p_environment public.fiscal_env default null
) returns table(
  batch_id uuid,
  product_id uuid,
  expiration_date date,
  quantity numeric
)
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_emp public.employees;
begin
  if p_store_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_emp := app.current_employee_in_store(p_store_id);

  if v_emp.id is null then
    raise exception 'ACCESS_DENIED_NOT_IN_STORE';
  end if;

  return query
  select
    b.id,
    b.product_id,
    b.expiration_date::date,
    b.quantity
  from public.product_batches b
  where b.store_id = p_store_id
    and (p_environment is null or b.environment = p_environment)
    and (p_product_id is null or b.product_id = p_product_id)
    and b.quantity > 0
  order by b.expiration_date asc;
end;
$$;

revoke all on function public.get_batches_with_stock(
  uuid,
  uuid,
  public.fiscal_env
) from public;

grant execute on function public.get_batches_with_stock(
  uuid,
  uuid,
  public.fiscal_env
) to anon, authenticated, service_role;

create or replace function public.get_batches_with_stock(
  p_payload jsonb
) returns table(
  batch_id uuid,
  product_id uuid,
  expiration_date date,
  quantity numeric
)
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_store_id uuid;
  v_product_id uuid;
  v_environment public.fiscal_env;
begin
  if p_payload is null or jsonb_typeof(p_payload) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  v_store_id := coalesce(
    nullif(p_payload ->> 'p_store_id', ''),
    nullif(p_payload ->> 'storeId', '')
  )::uuid;

  v_product_id := coalesce(
    nullif(p_payload ->> 'p_product_id', ''),
    nullif(p_payload ->> 'productId', ''),
    nullif(p_payload ->> 'p_target_product_id', ''),
    nullif(p_payload ->> 'targetProductId', '')
  )::uuid;

  v_environment := coalesce(
    nullif(p_payload ->> 'p_environment', ''),
    nullif(p_payload ->> 'environment', '')
  )::public.fiscal_env;

  return query
  select *
  from public.get_batches_with_stock(
    p_store_id => v_store_id,
    p_product_id => v_product_id,
    p_environment => v_environment
  );
end;
$$;

revoke all on function public.get_batches_with_stock(
  jsonb
) from public;

grant execute on function public.get_batches_with_stock(
  jsonb
) to anon, authenticated, service_role;
