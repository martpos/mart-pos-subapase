-- Canonical RLS policies: fiscal tables.

alter table public.electronic_invoices enable row level security;
alter table public.electronic_invoice_items enable row level security;
alter table public.electronic_invoice_events enable row level security;
alter table public.electronic_credit_notes enable row level security;
alter table public.electronic_credit_note_items enable row level security;
alter table public.store_fiscal_profiles enable row level security;
alter table public.store_numbering_ranges enable row level security;
alter table public.factus_api_tokens enable row level security;
alter table public.fiscal_provider_tokens enable row level security;
alter table public.store_fiscal_credentials enable row level security;
alter table public.store_fiscal_provider_accounts enable row level security;
alter table public.fiscal_provider_logs enable row level security;

-- Read policies for tenant users.
drop policy if exists tenant_read_electronic_invoices on public.electronic_invoices;
create policy tenant_read_electronic_invoices
on public.electronic_invoices
for select
to authenticated
using (public.can_access_store_scope(store_id));

drop policy if exists tenant_read_electronic_invoice_items on public.electronic_invoice_items;
create policy tenant_read_electronic_invoice_items
on public.electronic_invoice_items
for select
to authenticated
using (
  exists (
    select 1
    from public.electronic_invoices ei
    where ei.id = electronic_invoice_id
      and public.can_access_store_scope(ei.store_id)
  )
);

drop policy if exists tenant_read_electronic_invoice_events on public.electronic_invoice_events;
create policy tenant_read_electronic_invoice_events
on public.electronic_invoice_events
for select
to authenticated
using (
  exists (
    select 1
    from public.electronic_invoices ei
    where ei.id = electronic_invoice_id
      and public.can_access_store_scope(ei.store_id)
  )
);

drop policy if exists tenant_read_electronic_credit_notes on public.electronic_credit_notes;
create policy tenant_read_electronic_credit_notes
on public.electronic_credit_notes
for select
to authenticated
using (public.can_access_store_scope(store_id));

drop policy if exists tenant_read_electronic_credit_note_items on public.electronic_credit_note_items;
create policy tenant_read_electronic_credit_note_items
on public.electronic_credit_note_items
for select
to authenticated
using (
  exists (
    select 1
    from public.electronic_credit_notes ecn
    where ecn.id = electronic_credit_note_id
      and public.can_access_store_scope(ecn.store_id)
  )
);

drop policy if exists tenant_read_store_fiscal_profiles on public.store_fiscal_profiles;
create policy tenant_read_store_fiscal_profiles
on public.store_fiscal_profiles
for select
to authenticated
using (public.can_access_store_scope(store_id));

drop policy if exists tenant_read_store_numbering_ranges on public.store_numbering_ranges;
create policy tenant_read_store_numbering_ranges
on public.store_numbering_ranges
for select
to authenticated
using (public.can_access_store_scope(store_id));

-- Service-role write/read policies for backend-only mutation flows.
drop policy if exists service_role_manage_electronic_invoices on public.electronic_invoices;
create policy service_role_manage_electronic_invoices
on public.electronic_invoices
for all
to service_role
using (true)
with check (true);

drop policy if exists service_role_manage_electronic_invoice_items on public.electronic_invoice_items;
create policy service_role_manage_electronic_invoice_items
on public.electronic_invoice_items
for all
to service_role
using (true)
with check (true);

drop policy if exists service_role_manage_electronic_invoice_events on public.electronic_invoice_events;
create policy service_role_manage_electronic_invoice_events
on public.electronic_invoice_events
for all
to service_role
using (true)
with check (true);

drop policy if exists service_role_manage_electronic_credit_notes on public.electronic_credit_notes;
create policy service_role_manage_electronic_credit_notes
on public.electronic_credit_notes
for all
to service_role
using (true)
with check (true);

drop policy if exists service_role_manage_electronic_credit_note_items on public.electronic_credit_note_items;
create policy service_role_manage_electronic_credit_note_items
on public.electronic_credit_note_items
for all
to service_role
using (true)
with check (true);

drop policy if exists service_role_manage_store_fiscal_profiles on public.store_fiscal_profiles;
create policy service_role_manage_store_fiscal_profiles
on public.store_fiscal_profiles
for all
to service_role
using (true)
with check (true);

drop policy if exists service_role_manage_store_numbering_ranges on public.store_numbering_ranges;
create policy service_role_manage_store_numbering_ranges
on public.store_numbering_ranges
for all
to service_role
using (true)
with check (true);

drop policy if exists service_role_manage_factus_api_tokens on public.factus_api_tokens;
create policy service_role_manage_factus_api_tokens
on public.factus_api_tokens
for all
to service_role
using (true)
with check (true);

drop policy if exists service_role_manage_fiscal_provider_tokens on public.fiscal_provider_tokens;
create policy service_role_manage_fiscal_provider_tokens
on public.fiscal_provider_tokens
for all
to service_role
using (true)
with check (true);

drop policy if exists service_role_manage_store_fiscal_credentials on public.store_fiscal_credentials;
create policy service_role_manage_store_fiscal_credentials
on public.store_fiscal_credentials
for all
to service_role
using (true)
with check (true);

drop policy if exists service_role_manage_store_fiscal_provider_accounts on public.store_fiscal_provider_accounts;
create policy service_role_manage_store_fiscal_provider_accounts
on public.store_fiscal_provider_accounts
for all
to service_role
using (true)
with check (true);

drop policy if exists service_role_manage_fiscal_provider_logs on public.fiscal_provider_logs;
create policy service_role_manage_fiscal_provider_logs
on public.fiscal_provider_logs
for all
to service_role
using (true)
with check (true);
