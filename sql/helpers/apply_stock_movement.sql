-- Canonical helper: apply stock movement into stock_items scoped by environment.

create or replace function app.apply_stock_movement()
returns trigger
language plpgsql
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
begin
  insert into public.stock_items (
    store_id,
    product_id,
    environment,
    on_hand
  )
  values (
    new.store_id,
    new.product_id,
    new.environment,
    0
  )
  on conflict (store_id, product_id, environment) do nothing;

  if new.type = 'in' then
    update public.stock_items
      set on_hand = on_hand + new.quantity,
          updated_at = now()
    where store_id = new.store_id
      and product_id = new.product_id
      and environment = new.environment;
  elsif new.type = 'out' then
    update public.stock_items
      set on_hand = on_hand - new.quantity,
          updated_at = now()
    where store_id = new.store_id
      and product_id = new.product_id
      and environment = new.environment;
  elsif new.type = 'adjust' then
    update public.stock_items
      set on_hand = on_hand + new.quantity,
          updated_at = now()
    where store_id = new.store_id
      and product_id = new.product_id
      and environment = new.environment;
  end if;

  return new;
end;
$$;
