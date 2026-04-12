alter table public.cash_sessions
  add column if not exists session_timezone text;

update public.cash_sessions cs
set session_timezone = coalesce(nullif(btrim(s.timezone), ''), 'UTC')
from public.stores s
where s.id = cs.store_id
  and cs.session_timezone is null;

update public.cash_sessions
set session_timezone = 'UTC'
where session_timezone is null;

alter table public.cash_sessions
  alter column session_timezone set not null;
