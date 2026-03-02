-- Add new product stock RPCs with explicit owner/admin actor validation.

drop function if exists public.create_product_stock_in(
  uuid,
  uuid,
  numeric,
  numeric,
  uuid
);

create or replace function public.create_product_stock_in(
  p_store_id uuid,
  p_product_id uuid,
  p_qty numeric,
  p_cost numeric default null,
  p_employee_id uuid
) returns uuid
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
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
  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_STOCK_IN';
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

alter function public.create_product_stock_in(
  uuid,
  uuid,
  numeric,
  numeric,
  uuid
) owner to postgres;

revoke all on function public.create_product_stock_in(
  uuid,
  uuid,
  numeric,
  numeric,
  uuid
) from public;

grant execute on function public.create_product_stock_in(
  uuid,
  uuid,
  numeric,
  numeric,
  uuid
) to authenticated, service_role;

drop function if exists public.create_product_stock_in_with_expiration(
  uuid,
  uuid,
  numeric,
  timestamp with time zone,
  numeric,
  uuid
);

create or replace function public.create_product_stock_in_with_expiration(
  p_store_id uuid,
  p_product_id uuid,
  p_qty numeric,
  p_expiration_date timestamp with time zone,
  p_cost numeric default null,
  p_employee_id uuid
) returns uuid
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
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
  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_STOCK_IN';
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

alter function public.create_product_stock_in_with_expiration(
  uuid,
  uuid,
  numeric,
  timestamp with time zone,
  numeric,
  uuid
) owner to postgres;

revoke all on function public.create_product_stock_in_with_expiration(
  uuid,
  uuid,
  numeric,
  timestamp with time zone,
  numeric,
  uuid
) from public;

grant execute on function public.create_product_stock_in_with_expiration(
  uuid,
  uuid,
  numeric,
  timestamp with time zone,
  numeric,
  uuid
) to authenticated, service_role;

drop function if exists public.create_product_stock_out(
  uuid,
  uuid,
  numeric,
  text,
  uuid
);

create or replace function public.create_product_stock_out(
  p_store_id uuid,
  p_product_id uuid,
  p_qty numeric,
  p_reason text default null,
  p_employee_id uuid
) returns uuid
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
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
  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_STOCK_OUT';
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
    'out',
    p_qty,
    null,
    coalesce(p_reason, 'manual_remove'),
    p_employee_id
  )
  returning id into v_movement_id;

  return v_movement_id;
end;
$$;

alter function public.create_product_stock_out(
  uuid,
  uuid,
  numeric,
  text,
  uuid
) owner to postgres;

revoke all on function public.create_product_stock_out(
  uuid,
  uuid,
  numeric,
  text,
  uuid
) from public;

grant execute on function public.create_product_stock_out(
  uuid,
  uuid,
  numeric,
  text,
  uuid
) to authenticated, service_role;

drop function if exists public.create_product_stock_out_from_batch(
  uuid,
  uuid,
  numeric,
  text,
  uuid
);

create or replace function public.create_product_stock_out_from_batch(
  p_store_id uuid,
  p_batch_id uuid,
  p_qty numeric,
  p_reason text default 'manual_adjust',
  p_employee_id uuid
) returns uuid
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_batch public.product_batches;
  v_movement_id uuid;
begin
  if p_store_id is null or p_batch_id is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_qty is null or p_qty <= 0 then
    raise exception 'INVALID_QUANTITY';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);
  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_STOCK_OUT';
  end if;

  select *
    into v_batch
  from public.product_batches pb
  where pb.id = p_batch_id
    and pb.store_id = p_store_id
  for update;

  if not found then
    raise exception 'BATCH_NOT_FOUND';
  end if;

  if v_batch.quantity < p_qty then
    raise exception 'INSUFFICIENT_BATCH_STOCK';
  end if;

  update public.product_batches pb
  set quantity = quantity - p_qty,
      updated_at = now()
  where pb.id = v_batch.id;

  insert into public.stock_movements (
    store_id,
    product_id,
    batch_id,
    type,
    quantity,
    reason,
    ref_table,
    ref_id,
    created_by
  )
  values (
    p_store_id,
    v_batch.product_id,
    v_batch.id,
    'out',
    p_qty,
    p_reason,
    'product_batches',
    v_batch.id,
    p_employee_id
  )
  returning id into v_movement_id;

  return v_movement_id;
end;
$$;

alter function public.create_product_stock_out_from_batch(
  uuid,
  uuid,
  numeric,
  text,
  uuid
) owner to postgres;

revoke all on function public.create_product_stock_out_from_batch(
  uuid,
  uuid,
  numeric,
  text,
  uuid
) from public;

grant execute on function public.create_product_stock_out_from_batch(
  uuid,
  uuid,
  numeric,
  text,
  uuid
) to authenticated, service_role;
