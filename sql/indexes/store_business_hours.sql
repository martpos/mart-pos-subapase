-- Canonical indexes: store business hours.

create unique index if not exists idx_store_business_hours_store_day
  on public.store_business_hours(store_id, day_of_week);

create index if not exists idx_store_business_hours_store_id
  on public.store_business_hours(store_id);
