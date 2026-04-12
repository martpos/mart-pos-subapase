alter table public.sales
  add column if not exists sale_timezone text;

update public.sales s
set sale_timezone = coalesce(nullif(btrim(st.timezone), ''), 'UTC')
from public.stores st
where st.id = s.store_id
  and s.sale_timezone is null;

update public.sales
set sale_timezone = 'UTC'
where sale_timezone is null;

alter table public.sales
  alter column sale_timezone set not null;
