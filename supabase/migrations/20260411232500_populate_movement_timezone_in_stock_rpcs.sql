-- Populate movement_timezone from store.timezone in all stock movement insert RPCs
-- and in the consume_stock_fefo helper.

drop function if exists public.create_product_stock_in(
  uuid,
  uuid,
  public.fiscal_env,
  numeric,
  uuid,
  numeric
);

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
  v_ctx               jsonb;
  v_role              text;
  v_prod              public.products;
  v_movement_id       uuid;
  v_movement_timezone text := 'UTC';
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

  select coalesce(nullif(btrim(s.timezone), ''), 'UTC')
    into v_movement_timezone
  from public.stores s
  where s.id = p_store_id
  limit 1;

  insert into public.stock_movements (
    store_id,
    product_id,
    environment,
    type,
    quantity,
    unit_cost,
    reason,
    created_by,
    movement_timezone
  )
  values (
    p_store_id,
    p_product_id,
    p_environment,
    'in',
    p_qty,
    p_cost,
    'manual_add',
    p_employee_id,
    v_movement_timezone
  )
  returning id into v_movement_id;

  return v_movement_id;
end;
$$;

revoke all on function public.create_product_stock_in(
  uuid,
  uuid,
  public.fiscal_env,
  numeric,
  uuid,
  numeric
) from public;

grant execute on function public.create_product_stock_in(
  uuid,
  uuid,
  public.fiscal_env,
  numeric,
  uuid,
  numeric
) to authenticated, service_role;


drop function if exists public.create_product_stock_in_with_expiration(
  uuid,
  uuid,
  public.fiscal_env,
  numeric,
  timestamp with time zone,
  uuid,
  numeric
);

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
  v_ctx               jsonb;
  v_role              text;
  v_prod              public.products;
  v_batch_id          uuid;
  v_movement_id       uuid;
  v_movement_timezone text := 'UTC';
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

  select coalesce(nullif(btrim(s.timezone), ''), 'UTC')
    into v_movement_timezone
  from public.stores s
  where s.id = p_store_id
  limit 1;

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
    created_by,
    movement_timezone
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
    p_employee_id,
    v_movement_timezone
  )
  returning id into v_movement_id;

  return v_movement_id;
end;
$$;

revoke all on function public.create_product_stock_in_with_expiration(
  uuid,
  uuid,
  public.fiscal_env,
  numeric,
  timestamp with time zone,
  uuid,
  numeric
) from public;

grant execute on function public.create_product_stock_in_with_expiration(
  uuid,
  uuid,
  public.fiscal_env,
  numeric,
  timestamp with time zone,
  uuid,
  numeric
) to authenticated, service_role;


drop function if exists public.create_product_stock_out(
  uuid,
  uuid,
  public.fiscal_env,
  numeric,
  uuid,
  text
);

create or replace function public.create_product_stock_out(
  p_store_id uuid,
  p_product_id uuid,
  p_environment public.fiscal_env,
  p_qty numeric,
  p_employee_id uuid,
  p_reason text default null
) returns uuid
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx               jsonb;
  v_prod              public.products;
  v_movement_id       uuid;
  v_movement_timezone text := 'UTC';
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
  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_STOCK_OUT';
  end if;

  select coalesce(nullif(btrim(s.timezone), ''), 'UTC')
    into v_movement_timezone
  from public.stores s
  where s.id = p_store_id
  limit 1;

  insert into public.stock_movements (
    store_id,
    product_id,
    environment,
    type,
    quantity,
    unit_cost,
    reason,
    created_by,
    movement_timezone
  )
  values (
    p_store_id,
    p_product_id,
    p_environment,
    'out',
    p_qty,
    null,
    coalesce(p_reason, 'manual_remove'),
    p_employee_id,
    v_movement_timezone
  )
  returning id into v_movement_id;

  return v_movement_id;
end;
$$;

revoke all on function public.create_product_stock_out(
  uuid,
  uuid,
  public.fiscal_env,
  numeric,
  uuid,
  text
) from public;

grant execute on function public.create_product_stock_out(
  uuid,
  uuid,
  public.fiscal_env,
  numeric,
  uuid,
  text
) to authenticated, service_role;


drop function if exists public.create_product_stock_out_from_batch(
  uuid,
  uuid,
  public.fiscal_env,
  numeric,
  uuid,
  text
);

create or replace function public.create_product_stock_out_from_batch(
  p_store_id uuid,
  p_batch_id uuid,
  p_environment public.fiscal_env,
  p_qty numeric,
  p_employee_id uuid,
  p_reason text default 'manual_adjust'
) returns uuid
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx               jsonb;
  v_batch             public.product_batches;
  v_movement_id       uuid;
  v_movement_timezone text := 'UTC';
begin
  if p_store_id is null or p_batch_id is null or p_environment is null or p_employee_id is null then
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
    and pb.environment = p_environment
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

  select coalesce(nullif(btrim(s.timezone), ''), 'UTC')
    into v_movement_timezone
  from public.stores s
  where s.id = p_store_id
  limit 1;

  insert into public.stock_movements (
    store_id,
    product_id,
    environment,
    batch_id,
    type,
    quantity,
    reason,
    ref_table,
    ref_id,
    created_by,
    movement_timezone
  )
  values (
    p_store_id,
    v_batch.product_id,
    p_environment,
    v_batch.id,
    'out',
    p_qty,
    p_reason,
    'product_batches',
    v_batch.id,
    p_employee_id,
    v_movement_timezone
  )
  returning id into v_movement_id;

  return v_movement_id;
end;
$$;

revoke all on function public.create_product_stock_out_from_batch(
  uuid,
  uuid,
  public.fiscal_env,
  numeric,
  uuid,
  text
) from public;

grant execute on function public.create_product_stock_out_from_batch(
  uuid,
  uuid,
  public.fiscal_env,
  numeric,
  uuid,
  text
) to authenticated, service_role;


-- consume_stock_fefo helper: populate movement_timezone from store.

create or replace function public.consume_stock_fefo(
  p_store_id uuid,
  p_product_id uuid,
  p_environment public.fiscal_env,
  p_quantity numeric,
  p_ref_sale_id uuid,
  p_employee_id uuid
) returns void
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx               jsonb;
  v_remaining         numeric := p_quantity;
  v_batch             record;
  v_movement_timezone text := 'UTC';
begin
  if p_store_id is null
     or p_product_id is null
     or p_environment is null
     or p_quantity is null
     or p_quantity <= 0
     or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select coalesce(nullif(btrim(s.timezone), ''), 'UTC')
    into v_movement_timezone
  from public.stores s
  where s.id = p_store_id
  limit 1;

  for v_batch in
    select *
    from public.product_batches
    where store_id = p_store_id
      and product_id = p_product_id
      and environment = p_environment
      and quantity > 0
      and expiration_date >= current_date
    order by expiration_date asc
    for update
  loop
    exit when v_remaining <= 0;

    if v_batch.quantity >= v_remaining then
      update public.product_batches
      set quantity = quantity - v_remaining,
          updated_at = now()
      where id = v_batch.id;

      insert into public.stock_movements (
        store_id,
        product_id,
        environment,
        batch_id,
        type,
        quantity,
        reason,
        ref_table,
        ref_id,
        created_by,
        movement_timezone
      ) values (
        p_store_id,
        p_product_id,
        p_environment,
        v_batch.id,
        'out',
        v_remaining,
        'sale_fefo',
        'sales',
        p_ref_sale_id,
        p_employee_id,
        v_movement_timezone
      );

      v_remaining := 0;
    else
      update public.product_batches
      set quantity = 0,
          updated_at = now()
      where id = v_batch.id;

      insert into public.stock_movements (
        store_id,
        product_id,
        environment,
        batch_id,
        type,
        quantity,
        reason,
        ref_table,
        ref_id,
        created_by,
        movement_timezone
      ) values (
        p_store_id,
        p_product_id,
        p_environment,
        v_batch.id,
        'out',
        v_batch.quantity,
        'sale_fefo',
        'sales',
        p_ref_sale_id,
        p_employee_id,
        v_movement_timezone
      );

      v_remaining := v_remaining - v_batch.quantity;
    end if;
  end loop;

  if v_remaining > 0 then
    insert into public.stock_movements (
      store_id,
      product_id,
      environment,
      type,
      quantity,
      reason,
      ref_table,
      ref_id,
      created_by,
      movement_timezone
    ) values (
      p_store_id,
      p_product_id,
      p_environment,
      'out',
      v_remaining,
      'emergency_sale_fefo',
      'sales',
      p_ref_sale_id,
      p_employee_id,
      v_movement_timezone
    );
  end if;
end;
$$;
