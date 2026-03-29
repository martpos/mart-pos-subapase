-- Canonical helper: generic updated_at touch trigger function.

create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = 'public', 'extensions', 'pg_temp'
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;
