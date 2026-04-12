alter table public.stock_movements
  add column if not exists movement_timezone text;

update public.stock_movements sm
set movement_timezone = coalesce(nullif(btrim(s.timezone), ''), 'UTC')
from public.stores s
where s.id = sm.store_id
  and sm.movement_timezone is null;

update public.stock_movements
set movement_timezone = 'UTC'
where movement_timezone is null;

alter table public.stock_movements
  alter column movement_timezone set not null;
