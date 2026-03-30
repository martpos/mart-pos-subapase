-- Canonical table definition: sale line items.

create table if not exists public.sale_items (
  id uuid primary key default extensions.uuid_generate_v4(),
  sale_id uuid not null,
  store_id uuid not null,
  environment public.fiscal_env not null default 'production',
  product_id uuid,
  employee_id uuid not null,
  name text not null,
  quantity numeric(14,3) not null,
  original_price numeric(14,2) not null,
  cost numeric(14,2) not null,
  unit_price numeric(14,2) not null,
  discount_amount numeric(14,2) not null default 0,
  tax_amount numeric(14,2) not null default 0,
  created_at timestamptz not null default now(),
  constraint sale_items_quantity_check check (quantity > 0),
  constraint sale_items_employee_id_fkey
    foreign key (employee_id) references public.employees(id),
  constraint sale_items_product_id_fkey
    foreign key (product_id) references public.products(id),
  constraint sale_items_sale_id_fkey
    foreign key (sale_id) references public.sales(id) on delete cascade,
  constraint sale_items_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade
);

create index if not exists idx_sale_items_sale_environment
  on public.sale_items(sale_id, environment);
