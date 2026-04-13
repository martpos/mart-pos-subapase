-- Canonical indexes: cash sessions.

create unique index if not exists uq_open_session_open_only
  on public.cash_sessions(cash_register_id, environment)
  where status = 'open';

create index if not exists idx_cash_sessions_store_environment_opened_at
  on public.cash_sessions(store_id, environment, opened_at desc);
