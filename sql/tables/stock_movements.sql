-- Canonical table definition: stock movements scoped by environment.

create table if not exists public.stock_movements (
  id                uuid primary key default extensions.uuid_generate_v4(),
  store_id          uuid not null,
  product_id        uuid not null,
  environment       public.fiscal_env not null default 'production',
  batch_id          uuid,
  date              timestamptz not null default now(),
  type              public.movement_type not null,
  quantity          numeric(14,3) not null,
  unit_cost         numeric(14,3),
  reason            text,
  ref_table         text,
  ref_id            uuid,
  created_by        uuid not null,
  movement_timezone text not null,
  created_at        timestamptz not null default now(),
  constraint stock_movements_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade,
  constraint stock_movements_product_id_fkey
    foreign key (product_id) references public.products(id) on delete cascade,
  constraint stock_movements_created_by_fkey
    foreign key (created_by) references public.employees(id)
);

create index if not exists idx_stock_movements_store_environment_date
  on public.stock_movements(store_id, environment, date desc);

create index if not exists idx_stock_movements_store_environment_product
  on public.stock_movements(store_id, environment, product_id, date desc);
