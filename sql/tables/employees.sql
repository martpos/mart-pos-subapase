-- Canonical table definition: store employees and invitations.

create table if not exists public.employees (
  id uuid primary key default extensions.uuid_generate_v4(),
  store_id uuid not null,
  business_id uuid not null,
  auth_user_id uuid,
  full_name text not null,
  email text,
  role public.employee_role not null,
  phone_number text,
  second_phone_number text,
  photo_url text,
  is_active boolean not null default true,
  last_login_at timestamptz,
  requieres_pin_cash_register boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  pin_hash text,
  internal_id text,
  invitation_status public.invitation_status default 'pending',
  is_fired boolean not null default false,
  constraint uq_internal_id_store unique (internal_id, store_id),
  constraint employees_business_id_fkey
    foreign key (business_id) references public.business(id) on delete cascade,
  constraint employees_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade
);
