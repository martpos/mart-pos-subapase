-- Redesign the product-domain schema around a single sellable base row.
--
-- Changes:
--   * public.products
--       - add column description text
--       - drop constraints products_variant_parent_sellable_check,
--         products_variant_parent_inventory_check,
--         products_variant_child_parent_check, products_product_kind_check
--       - new product_kind values: unit | presentation | bulk | variant | variant_child
--       - new consistency check: variant_child <=> parent_product_id is not null
--       - default product_kind 'unit' (was 'simple')
--   * public.product_presentations
--       - drop column is_default and unique index uq_product_presentations_default_per_product
--       - add columns description, image_url, is_sellable, is_deleted
--       - rebuild active index without is_default
--   * public.product_bulk_configs
--       - drop column measure_unit_id
--       - add column measure_unit_code text (enum check: unit,g,kg,lb,oz,ml,l,gal,cm,m)
--   * public.sale_items
--       - update product_kind check to new value set, default 'unit'

alter table public.products
  drop constraint if exists products_product_kind_check,
  drop constraint if exists products_variant_parent_sellable_check,
  drop constraint if exists products_variant_parent_inventory_check,
  drop constraint if exists products_variant_child_parent_check;

alter table public.products
  add column if not exists description text;

alter table public.products
  alter column product_kind set default 'unit';

alter table public.products
  add constraint products_product_kind_check
    check (product_kind in ('unit', 'presentation', 'bulk', 'variant', 'variant_child'));

alter table public.products
  add constraint products_variant_child_parent_consistency_check
    check (
      (product_kind = 'variant_child' and parent_product_id is not null)
      or (product_kind <> 'variant_child' and parent_product_id is null)
    );


drop index if exists public.uq_product_presentations_default_per_product;
drop index if exists public.idx_product_presentations_product_environment_active;

alter table public.product_presentations
  drop column if exists is_default;

alter table public.product_presentations
  add column if not exists description text,
  add column if not exists image_url   text,
  add column if not exists is_sellable boolean not null default true,
  add column if not exists is_deleted  boolean not null default false;

create index if not exists idx_product_presentations_product_environment_active
  on public.product_presentations(product_id, environment, is_active)
  where is_deleted = false;


alter table public.product_bulk_configs
  drop column if exists measure_unit_id;

alter table public.product_bulk_configs
  add column if not exists measure_unit_code text not null default 'unit';

alter table public.product_bulk_configs
  drop constraint if exists product_bulk_configs_measure_unit_code_check;

alter table public.product_bulk_configs
  add constraint product_bulk_configs_measure_unit_code_check
    check (measure_unit_code in ('unit', 'g', 'kg', 'lb', 'oz', 'ml', 'l', 'gal', 'cm', 'm'));


alter table public.sale_items
  drop constraint if exists sale_items_product_kind_check;

alter table public.sale_items
  alter column product_kind set default 'unit';

alter table public.sale_items
  add constraint sale_items_product_kind_check
    check (product_kind in ('unit', 'presentation', 'bulk', 'variant', 'variant_child'));
