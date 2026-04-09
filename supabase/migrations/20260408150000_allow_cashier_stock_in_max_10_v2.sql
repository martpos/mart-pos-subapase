-- Migration: allow_cashier_stock_in_max_10_v2
-- Fixes previous migration that used wrong signatures (missing p_environment).
-- Cashier can add stock but limited to max 10 units per operation.

begin;

create or replace function public.create_product_stock_in(
  p_store_id uuid,
  p_product_id uuid,
  p_environment public.fiscal_env,
  p_qty numeric,
  p_employee_id uuid,
  p_cost numeric default null
) returns uuid
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_role text;
  v_prod public.products;
  v_movement_id uuid;
begin
  if p_store_id is null or p_product_id is null or p_environment is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_qty is null or p_qty <= 0 then
    raise exception 'INVALID_QUANTITY';
  end if;

  set local row_security = off;

  select *
    into v_prod
  from public.products p
  where p.id = p_product_id
    and p.store_id = p_store_id
    and p.environment = p_environment
    and p.is_deleted = false
  limit 1;

  if not found then
    raise exception 'PRODUCT_NOT_FOUND';
  end if;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);
  v_role := coalesce(v_ctx ->> 'target_employee_role', '');

  if v_role not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_STOCK_IN';
  end if;

  if v_role = 'cashier' and p_qty > 10 then
    raise exception 'CASHIER_STOCK_IN_LIMIT_EXCEEDED';
  end if;

  insert into public.stock_movements (
    store_id,
    product_id,
    environment,
    type,
    quantity,
    unit_cost,
    reason,
    created_by
  )
  values (
    p_store_id,
    p_product_id,
    p_environment,
    'in',
    p_qty,
    p_cost,
    'manual_add',
    p_employee_id
  )
  returning id into v_movement_id;

  return v_movement_id;
end;
$$;

create or replace function public.create_product_stock_in_with_expiration(
  p_store_id uuid,
  p_product_id uuid,
  p_environment public.fiscal_env,
  p_qty numeric,
  p_expiration_date timestamp with time zone,
  p_employee_id uuid,
  p_cost numeric default null
) returns uuid
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_role text;
  v_prod public.products;
  v_batch_id uuid;
  v_movement_id uuid;
begin
  if p_store_id is null or p_product_id is null or p_environment is null or p_employee_id is null or p_expiration_date is null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_qty is null or p_qty <= 0 then
    raise exception 'INVALID_QUANTITY';
  end if;

  set local row_security = off;

  select *
    into v_prod
  from public.products p
  where p.id = p_product_id
    and p.store_id = p_store_id
    and p.environment = p_environment
    and p.is_deleted = false
  limit 1;

  if not found then
    raise exception 'PRODUCT_NOT_FOUND';
  end if;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);
  v_role := coalesce(v_ctx ->> 'target_employee_role', '');

  if v_role not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_STOCK_IN';
  end if;

  if v_role = 'cashier' and p_qty > 10 then
    raise exception 'CASHIER_STOCK_IN_LIMIT_EXCEEDED';
  end if;

  insert into public.product_batches (
    store_id,
    product_id,
    environment,
    expiration_date,
    quantity,
    created_by
  )
  values (
    p_store_id,
    p_product_id,
    p_environment,
    p_expiration_date,
    p_qty,
    p_employee_id
  )
  on conflict (store_id, product_id, environment, expiration_date)
  do update set
    quantity = public.product_batches.quantity + excluded.quantity,
    updated_at = now()
  returning id into v_batch_id;

  insert into public.stock_movements (
    store_id,
    product_id,
    environment,
    batch_id,
    type,
    quantity,
    unit_cost,
    reason,
    ref_table,
    ref_id,
    created_by
  )
  values (
    p_store_id,
    p_product_id,
    p_environment,
    v_batch_id,
    'in',
    p_qty,
    p_cost,
    'manual_add_exp',
    'product_batches',
    v_batch_id,
    p_employee_id
  )
  returning id into v_movement_id;

  return v_movement_id;
end;
$$;

revoke all on function public.create_product_stock_in(
  uuid, uuid, public.fiscal_env, numeric, uuid, numeric
) from public;

grant execute on function public.create_product_stock_in(
  uuid, uuid, public.fiscal_env, numeric, uuid, numeric
) to authenticated, service_role;

revoke all on function public.create_product_stock_in_with_expiration(
  uuid, uuid, public.fiscal_env, numeric, timestamp with time zone, uuid, numeric
) from public;

grant execute on function public.create_product_stock_in_with_expiration(
  uuid, uuid, public.fiscal_env, numeric, timestamp with time zone, uuid, numeric
) to authenticated, service_role;

commit;
