-- Canonical table definition: sales header.

create table if not exists public.sales (
  id uuid primary key default extensions.uuid_generate_v4(),
  business_id uuid not null,
  store_id uuid not null,
  environment public.fiscal_env not null default 'production',
  cash_register_id uuid not null,
  cash_session_id uuid not null,
  employee_id uuid not null,
  customer_id uuid,
  status public.sale_status not null default 'draft',
  is_refund boolean not null default false,
  subtotal numeric(14,2) not null default 0,
  discount_total numeric(14,2) not null default 0,
  tax_total numeric(14,2) not null default 0,
  grand_total numeric(14,2) not null default 0,
  currency_code text not null default 'USD',
  sale_timezone text not null default 'UTC',
  payment_method public.payment_method,
  payment_amount numeric(14,2),
  paid_at timestamptz,
  receipt_format text,
  email_recipient text,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  invoice_id bigint,
  sale_date timestamptz,
  money_received numeric(14,2),
  is_offline boolean not null default false,
  change_amount numeric(14,2) default 0,
  constraint sales_receipt_format_check check (
    receipt_format = any (array['ticket'::text, 'pdf'::text])
  ),
  constraint sales_business_id_fkey
    foreign key (business_id) references public.business(id) on delete cascade,
  constraint sales_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade,
  constraint sales_cash_register_id_fkey
    foreign key (cash_register_id) references public.cash_registers(id),
  constraint sales_cash_session_id_fkey
    foreign key (cash_session_id) references public.cash_sessions(id),
  constraint sales_employee_id_fkey
    foreign key (employee_id) references public.employees(id),
  constraint sales_customer_id_fkey
    foreign key (customer_id) references public.customers(id) on delete set null,
  constraint sales_store_environment_invoice_id_key
    unique nulls distinct (store_id, environment, invoice_id)
);

create index if not exists idx_sales_customer_id
  on public.sales(customer_id)
  where customer_id is not null;

create index if not exists idx_sales_store_environment_created_at
  on public.sales(store_id, environment, created_at desc);
