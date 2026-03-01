-- Template: rpc migration
begin;

-- create or replace function public.rpc_example()
-- returns text
-- language sql
-- stable
-- as $$
--   select 'ok'::text;
-- $$;

-- grant execute on function public.rpc_example() to authenticated, service_role;

commit;
