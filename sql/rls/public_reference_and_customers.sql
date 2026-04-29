-- Canonical RLS policies: public reference catalogs and customers.

alter table public.customers enable row level security;
alter table public.fe_municipalities enable row level security;

drop policy if exists tenant_read_customers on public.customers;
create policy tenant_read_customers
on public.customers
for select
to authenticated
using (public.can_access_store_scope(store_id));

drop policy if exists service_role_manage_customers on public.customers;
create policy service_role_manage_customers
on public.customers
for all
to service_role
using (true)
with check (true);

drop policy if exists authenticated_read_fe_municipalities on public.fe_municipalities;
create policy authenticated_read_fe_municipalities
on public.fe_municipalities
for select
to authenticated
using (true);

drop policy if exists service_role_manage_fe_municipalities on public.fe_municipalities;
create policy service_role_manage_fe_municipalities
on public.fe_municipalities
for all
to service_role
using (true)
with check (true);
