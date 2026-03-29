-- Canonical RLS policies: public reference catalogs and customers.

alter table public.customers enable row level security;
alter table public.fe_municipalities enable row level security;
alter table public.fe_tributes enable row level security;
alter table public.fe_measure_units enable row level security;
alter table public.fe_reference_codes enable row level security;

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

drop policy if exists authenticated_read_fe_tributes on public.fe_tributes;
create policy authenticated_read_fe_tributes
on public.fe_tributes
for select
to authenticated
using (true);

drop policy if exists service_role_manage_fe_tributes on public.fe_tributes;
create policy service_role_manage_fe_tributes
on public.fe_tributes
for all
to service_role
using (true)
with check (true);

drop policy if exists authenticated_read_fe_measure_units on public.fe_measure_units;
create policy authenticated_read_fe_measure_units
on public.fe_measure_units
for select
to authenticated
using (true);

drop policy if exists service_role_manage_fe_measure_units on public.fe_measure_units;
create policy service_role_manage_fe_measure_units
on public.fe_measure_units
for all
to service_role
using (true)
with check (true);

drop policy if exists authenticated_read_fe_reference_codes on public.fe_reference_codes;
create policy authenticated_read_fe_reference_codes
on public.fe_reference_codes
for select
to authenticated
using (true);

drop policy if exists service_role_manage_fe_reference_codes on public.fe_reference_codes;
create policy service_role_manage_fe_reference_codes
on public.fe_reference_codes
for all
to service_role
using (true)
with check (true);
