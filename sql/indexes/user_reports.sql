-- Canonical indexes: user reports.

create index if not exists idx_user_reports_auth_user_id
  on public.user_reports(auth_user_id);

create index if not exists idx_user_reports_store_id
  on public.user_reports(store_id)
  where store_id is not null;

create index if not exists idx_user_reports_status_created
  on public.user_reports(status, created_at desc);
