-- Canonical table definition: business hours per store, one row per day of week.

create table if not exists public.store_business_hours (
  id           uuid        primary key default extensions.uuid_generate_v4(),
  store_id     uuid        not null
    references public.stores(id) on delete cascade,

  day_of_week  int         not null, -- 0 = Sunday ... 6 = Saturday
  open_time    time,
  close_time   time,
  is_closed    boolean     not null default false,

  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),

  constraint store_business_hours_day_check
    check (day_of_week between 0 and 6),

  constraint store_business_hours_time_check
    check (
      (is_closed = true  and open_time is null  and close_time is null)
      or
      (is_closed = false and open_time is not null and close_time is not null and open_time < close_time)
    )
);

create unique index if not exists idx_store_business_hours_store_day
  on public.store_business_hours(store_id, day_of_week);

create index if not exists idx_store_business_hours_store_id
  on public.store_business_hours(store_id);

create trigger tg_touch_store_business_hours
  before update on public.store_business_hours
  for each row execute function app.touch_updated_at();
