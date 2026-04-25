-- Reset product-domain data before the product-model redesign.
-- No real customer data exists yet (confirmed with user). This wipes all rows
-- that depend on products/sales/stock so the schema redesign can proceed
-- against a clean slate.

truncate table
  public.sale_items,
  public.sales,
  public.stock_movements,
  public.product_batches,
  public.stock_items,
  public.product_bulk_configs,
  public.product_presentations,
  public.products
restart identity cascade;
