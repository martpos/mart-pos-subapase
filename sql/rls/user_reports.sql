-- Canonical RLS policies: user reports and feedback.

alter table public.user_reports enable row level security;

-- authenticated users can see only their own reports
drop policy if exists user_read_own_reports on public.user_reports;
create policy user_read_own_reports
on public.user_reports
for select
to authenticated
using (auth_user_id = auth.uid());

-- authenticated users can insert their own reports (enforced via RPC, but belt-and-suspenders)
drop policy if exists user_insert_own_reports on public.user_reports;
create policy user_insert_own_reports
on public.user_reports
for insert
to authenticated
with check (auth_user_id = auth.uid());

-- service_role has full access for admin/support tooling
drop policy if exists service_role_manage_user_reports on public.user_reports;
create policy service_role_manage_user_reports
on public.user_reports
for all
to service_role
using (true)
with check (true);
