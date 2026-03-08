-- Canonical trigger declarations: customer fiscal completeness.

drop trigger if exists trg_customers_sync_fiscal_completeness on public.customers;

create trigger trg_customers_sync_fiscal_completeness
before insert or update on public.customers
for each row execute function public.sync_customer_fiscal_completeness();
