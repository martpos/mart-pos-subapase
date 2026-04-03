-- Canonical table definition: user-submitted reports, bugs, and feedback.

create type if not exists public.report_type as enum (
  'bug',
  'feedback',
  'feature_request',
  'complaint'
);

create type if not exists public.report_status as enum (
  'open',
  'in_review',
  'resolved',
  'closed'
);

create table if not exists public.user_reports (
  id            uuid        primary key default extensions.uuid_generate_v4(),
  auth_user_id  uuid        not null,
  store_id      uuid,
  business_id   uuid,
  type          public.report_type    not null,
  title         text        not null,
  description   text        not null,
  status        public.report_status  not null default 'open',
  mood          smallint              check (mood between 1 and 5),
  metadata      jsonb,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);

create index if not exists idx_user_reports_auth_user_id
  on public.user_reports(auth_user_id);

create index if not exists idx_user_reports_store_id
  on public.user_reports(store_id)
  where store_id is not null;

create index if not exists idx_user_reports_status_created
  on public.user_reports(status, created_at desc);
