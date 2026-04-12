-- Canonical helper: consume FEFO stock scoped by environment.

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
