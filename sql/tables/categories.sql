-- Canonical table definition: store product categories.

create table if not exists public.categories (
  id uuid primary key default extensions.uuid_generate_v4(),
  store_id uuid not null,
  name text not null,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint categories_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade
);
