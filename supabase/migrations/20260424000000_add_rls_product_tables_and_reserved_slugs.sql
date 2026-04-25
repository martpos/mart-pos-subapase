-- Migration: add_rls_product_tables_and_reserved_slugs

alter table public.product_presentations enable row level security;
alter table public.product_bulk_configs enable row level security;
alter table public.reserved_store_slugs enable row level security;

-- product_presentations

drop policy if exists tenant_read_product_presentations on public.product_presentations;
create policy tenant_read_product_presentations
on public.product_presentations
for select
to authenticated
using (public.can_access_store_scope(store_id));

drop policy if exists service_role_manage_product_presentations on public.product_presentations;
create policy service_role_manage_product_presentations
on public.product_presentations
for all
to service_role
using (true)
with check (true);

-- product_bulk_configs

drop policy if exists tenant_read_product_bulk_configs on public.product_bulk_configs;
create policy tenant_read_product_bulk_configs
on public.product_bulk_configs
for select
to authenticated
using (public.can_access_store_scope(store_id));

drop policy if exists service_role_manage_product_bulk_configs on public.product_bulk_configs;
create policy service_role_manage_product_bulk_configs
on public.product_bulk_configs
for all
to service_role
using (true)
with check (true);

-- reserved_store_slugs (system catalog — authenticated users can read for slug availability checks)

drop policy if exists authenticated_read_reserved_store_slugs on public.reserved_store_slugs;
create policy authenticated_read_reserved_store_slugs
on public.reserved_store_slugs
for select
to authenticated
using (true);

drop policy if exists service_role_manage_reserved_store_slugs on public.reserved_store_slugs;
create policy service_role_manage_reserved_store_slugs
on public.reserved_store_slugs
for all
to service_role
using (true)
with check (true);
