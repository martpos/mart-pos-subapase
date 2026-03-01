-- Template: rls migration
begin;

-- alter table public.example enable row level security;

-- create policy example_select
-- on public.example
-- for select
-- to authenticated
-- using (true);

commit;
