-- Migration: drop_wrong_cashier_overloads
-- Drops incorrect overloads created by early migrations that used
-- outdated signatures (missing p_environment).

begin;

drop function if exists public.get_sales_history(
  uuid, timestamptz, timestamptz, public.sale_status,
  uuid, uuid, int, int, uuid, text
);

drop function if exists public.create_product_stock_in(
  uuid, uuid, numeric, uuid, numeric
);

drop function if exists public.create_product_stock_in_with_expiration(
  uuid, uuid, numeric, timestamp with time zone, uuid, numeric
);

commit;
