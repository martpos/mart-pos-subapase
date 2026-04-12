-- Canonical table definition: cash sessions scoped by environment.

create table if not exists public.cash_sessions (
  id uuid primary key default extensions.uuid_generate_v4(),
  store_id uuid not null,
  cash_register_id uuid not null,
  environment public.fiscal_env not null default 'production',
  opened_by_employee_id uuid not null,
  closed_by_employee_id uuid,
  opened_at timestamptz not null default now(),
  closed_at timestamptz,
  opening_cash numeric(12,2) not null default 0,
  closing_cash numeric(12,2),
  status public.cash_session_status not null default 'open',
  notes text,
  session_timezone text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint cash_sessions_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade,
  constraint cash_sessions_cash_register_id_fkey
    foreign key (cash_register_id) references public.cash_registers(id) on delete cascade,
  constraint cash_sessions_opened_by_employee_id_fkey
    foreign key (opened_by_employee_id) references public.employees(id),
  constraint cash_sessions_closed_by_employee_id_fkey
    foreign key (closed_by_employee_id) references public.employees(id)
);

create unique index if not exists uq_open_session_open_only
  on public.cash_sessions(cash_register_id, environment)
  where status = 'open';

create index if not exists idx_cash_sessions_store_environment_opened_at
  on public.cash_sessions(store_id, environment, opened_at desc);
