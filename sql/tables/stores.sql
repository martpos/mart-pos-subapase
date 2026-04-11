-- Canonical table definition: stores.

create table if not exists public.stores (
  id uuid primary key default extensions.uuid_generate_v4(),
  business_id uuid not null,
  name text not null,
  address text,
  phone text,
  logo_url text,
  country text default 'US',
  city text,
  currency_code text not null default 'USD',
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  store_type text not null,
  employee_count text,
  uses_pos_system boolean default false,
  previous_pos_name text,
  timezone text not null,
  locale text not null default 'en-US',
  postal_code text,
  continent text,
  region text,
  latitude numeric,
  longitude numeric,
  constraint stores_business_id_fkey
    foreign key (business_id) references public.business(id) on delete cascade
);
