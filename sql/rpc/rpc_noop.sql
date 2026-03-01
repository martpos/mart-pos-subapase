-- Canonical definition for rpc_noop
create or replace function public.rpc_noop()
returns text
language plpgsql
security invoker
as $$
begin
  return 'ok';
end;
$$;

grant execute on function public.rpc_noop() to anon, authenticated, service_role;
