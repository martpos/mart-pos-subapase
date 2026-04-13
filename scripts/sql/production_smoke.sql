\set ON_ERROR_STOP on

\echo 'Checking required tables...'
do $$
declare
  required_tables text[] := array[
    'stores',
    'sales',
    'sale_items',
    'customers',
    'stock_movements'
  ];
  table_name text;
begin
  foreach table_name in array required_tables loop
    if not exists (
      select 1
      from information_schema.tables t
      where t.table_schema = 'public'
        and t.table_name = table_name
    ) then
      raise exception 'Smoke test failed: missing table public.%', table_name;
    end if;
  end loop;
end
$$;

\echo 'Checking required functions...'
do $$
declare
  required_functions text[] := array[
    'rpc_noop',
    'create_sale',
    'get_sales_history',
    'get_pos_context',
    'get_store_products',
    'get_plan_usage',
    'require_rpc_actor_context'
  ];
  function_name text;
begin
  foreach function_name in array required_functions loop
    if not exists (
      select 1
      from pg_proc p
      join pg_namespace n on n.oid = p.pronamespace
      where n.nspname = 'public'
        and p.proname = function_name
    ) then
      raise exception 'Smoke test failed: missing function public.%', function_name;
    end if;
  end loop;
end
$$;

\echo 'Checking RLS status on critical tables...'
do $$
declare
  critical_tables text[] := array[
    'customers',
    'sales',
    'sale_items',
    'stock_movements'
  ];
  table_name text;
begin
  foreach table_name in array critical_tables loop
    if exists (
      select 1
      from pg_class c
      join pg_namespace n on n.oid = c.relnamespace
      where n.nspname = 'public'
        and c.relname = table_name
        and c.relkind = 'r'
        and c.relrowsecurity = false
    ) then
      raise exception 'Smoke test failed: RLS disabled on public.%', table_name;
    end if;
  end loop;
end
$$;

\echo 'Checking rpc_noop contract...'
do $$
begin
  if public.rpc_noop() <> 'ok' then
    raise exception 'Smoke test failed: unexpected rpc_noop response';
  end if;
end
$$;
