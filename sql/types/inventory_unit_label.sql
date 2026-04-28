-- Canonical enum: accepted values for products.inventory_unit_label.
-- Bulk measurement units mirror product_bulk_configs.measure_unit_code allowed values.
-- Discrete container labels cover common packaging in retail/POS contexts.

do $$ begin
  create type public.inventory_unit_label as enum (
    -- bulk measurement
    'unit', 'g', 'kg', 'lb', 'oz', 'ml', 'l', 'gal', 'cm', 'm',
    -- discrete containers
    'box', 'can', 'bottle', 'bag', 'pack',
    'tablet', 'capsule', 'piece', 'roll', 'jar', 'sachet', 'bundle', 'tray'
  );
exception when duplicate_object then null;
end $$;
