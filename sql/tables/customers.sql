-- Canonical table definition: store customers.

create table if not exists public.customers (
  id uuid primary key default extensions.uuid_generate_v4(),
  store_id uuid not null,
  business_id uuid not null,
  country_code text not null default 'CO',
  full_name text not null,
  phone text not null,
  email text,
  legal_name text,
  trade_name text,
  billing_email text,
  billing_phone text,
  tax_id text,
  country_fiscal_data jsonb not null default '{}'::jsonb,
  document_type_code text,
  document_number text,
  dv text,
  municipality_id integer,
  organization_type_id integer,
  tribute_id integer,
  fiscal_responsibilities jsonb not null default '[]'::jsonb,
  is_fiscal_complete boolean not null default false,
  address text,
  notes text,
  is_active boolean not null default true,
  created_by_employee_id uuid,
  updated_by_employee_id uuid,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint customers_full_name_check check (btrim(full_name) <> ''),
  constraint customers_phone_check check (btrim(phone) <> ''),
  constraint customers_country_fiscal_data_object_check check (
    jsonb_typeof(country_fiscal_data) = 'object'
  ),
  constraint customers_document_type_code_not_blank check (
    document_type_code is null or btrim(document_type_code) <> ''
  ),
  constraint customers_document_number_not_blank check (
    document_number is null or btrim(document_number) <> ''
  ),
  constraint customers_store_phone_key unique (store_id, phone),
  constraint customers_store_email_key unique nulls not distinct (store_id, email),
  constraint customers_business_id_fkey
    foreign key (business_id) references public.business(id) on delete cascade,
  constraint customers_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade,
  constraint customers_created_by_employee_id_fkey
    foreign key (created_by_employee_id) references public.employees(id),
  constraint customers_updated_by_employee_id_fkey
    foreign key (updated_by_employee_id) references public.employees(id)
);

create index if not exists idx_customers_store_created_at
  on public.customers(store_id, created_at desc);

create index if not exists idx_customers_store_is_active
  on public.customers(store_id, is_active);

create index if not exists idx_customers_store_full_name
  on public.customers(store_id, lower(full_name));

create index if not exists idx_customers_store_document_number
  on public.customers(store_id, document_number)
  where document_number is not null;

create index if not exists idx_customers_store_is_fiscal_complete
  on public.customers(store_id, is_fiscal_complete);

create index if not exists idx_customers_store_fiscal_name
  on public.customers(store_id, lower(coalesce(legal_name, full_name)));
