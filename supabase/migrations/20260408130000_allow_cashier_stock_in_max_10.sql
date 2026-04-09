-- Migration: allow_cashier_stock_in_max_10
-- Cashiers can add stock but only up to 10 units per operation.
-- Stock out RPCs remain restricted to owner/admin.

begin;

-- 1. create_product_stock_in

create or replace function public.create_product_stock_in(
  p_store_id uuid,
  p_product_id uuid,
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
  if p_store_id is null or p_product_id is null or p_employee_id is null then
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
    type,
    quantity,
    unit_cost,
    reason,
    created_by
  )
  values (
    p_store_id,
    p_product_id,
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

-- 2. create_product_stock_in_with_expiration

create or replace function public.create_product_stock_in_with_expiration(
  p_store_id uuid,
  p_product_id uuid,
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
  if p_store_id is null or p_product_id is null or p_employee_id is null or p_expiration_date is null then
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
    expiration_date,
    quantity,
    created_by
  )
  values (
    p_store_id,
    p_product_id,
    p_expiration_date,
    p_qty,
    p_employee_id
  )
  on conflict (store_id, product_id, expiration_date)
  do update set
    quantity = public.product_batches.quantity + excluded.quantity,
    updated_at = now()
  returning id into v_batch_id;

  insert into public.stock_movements (
    store_id,
    product_id,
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

commit;
