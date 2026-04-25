-- Canonical table definition: sale line items.

create table if not exists public.sale_items (
  id uuid primary key default extensions.uuid_generate_v4(),
  sale_id uuid not null,
  store_id uuid not null,
  environment public.fiscal_env not null default 'production',
  product_id uuid,
  product_presentation_id uuid,
  employee_id uuid not null,
  name text not null,
  quantity numeric(14,3) not null,
  quantity_in_stock_unit numeric(14,3) not null default 1,
  sale_unit_label text,
  measure_unit_code text not null default 'unit',
  unit_measure_id integer,
  unit_factor numeric(14,3) not null default 1,
  product_kind text not null default 'unit',
  variant_snapshot jsonb,
  original_price numeric(14,2) not null,
  cost numeric(14,2) not null,
  unit_price numeric(14,2) not null,
  discount_amount numeric(14,2) not null default 0,
  tax_amount numeric(14,2) not null default 0,
  created_at timestamptz not null default now(),
  constraint sale_items_quantity_check check (quantity > 0),
  constraint sale_items_quantity_in_stock_unit_check check (quantity_in_stock_unit > 0),
  constraint sale_items_measure_unit_code_check
    check (measure_unit_code in ('unit', 'g', 'kg', 'lb', 'oz', 'ml', 'l', 'gal', 'cm', 'm')),
  constraint sale_items_unit_factor_check check (unit_factor > 0),
  constraint sale_items_product_kind_check check (product_kind in ('unit', 'presentation', 'bulk', 'variant', 'variant_child')),
  constraint sale_items_variant_snapshot_check check (variant_snapshot is null or jsonb_typeof(variant_snapshot) = 'object'),
  constraint sale_items_employee_id_fkey
    foreign key (employee_id) references public.employees(id),
  constraint sale_items_product_id_fkey
    foreign key (product_id) references public.products(id),
  constraint sale_items_product_presentation_id_fkey
    foreign key (product_presentation_id) references public.product_presentations(id) on delete set null,
  constraint sale_items_sale_id_fkey
    foreign key (sale_id) references public.sales(id) on delete cascade,
  constraint sale_items_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade
);
