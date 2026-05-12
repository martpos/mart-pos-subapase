-- Canonical RPC: top customers ranking by spend and frequency.

drop function if exists public.get_top_customers(uuid, public.fiscal_env, uuid, text, integer);

create or replace function public.get_top_customers(
  p_store_id          uuid,
  p_environment       public.fiscal_env,
  p_actor_employee_id uuid,
  p_range             text default '30d',
  p_limit             integer default 10
) returns table(
  customer_id        uuid,
  customer_name      text,
  customer_phone     text,
  customer_email     text,
  sales_count        bigint,
  total_spent        numeric,
  avg_ticket         numeric,
  last_purchase_at   timestamptz
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_start timestamptz;
  v_end timestamptz := now();
begin
  if p_store_id is null or p_environment is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if coalesce(p_limit, 0) <= 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  if p_range = '3m' then
    v_start := date_trunc('day', now() - interval '3 months');
  elsif p_range = '7d' then
    v_start := date_trunc('day', now() - interval '7 days');
  elsif p_range = '1d' then
    v_start := date_trunc('hour', now() - interval '24 hours');
  else
    v_start := date_trunc('day', now() - interval '30 days');
  end if;

  return query
  select
    c.id                                                                 as customer_id,
    c.full_name                                                          as customer_name,
    c.phone                                                              as customer_phone,
    c.email                                                              as customer_email,
    count(s.id)::bigint                                                  as sales_count,
    coalesce(sum(s.grand_total), 0)                                      as total_spent,
    round(coalesce(sum(s.grand_total) / nullif(count(s.id), 0), 0), 2)   as avg_ticket,
    max(s.created_at)                                                    as last_purchase_at
  from public.customers c
  join public.sales s
    on s.customer_id = c.id
   and s.store_id = p_store_id
   and s.environment = p_environment
   and s.status = 'completed'
   and not s.is_refund
   and s.created_at between v_start and v_end
  where c.store_id = p_store_id
    and c.environment = p_environment
  group by c.id, c.full_name, c.phone, c.email
  order by total_spent desc, sales_count desc, customer_name asc
  limit p_limit;
end;
$$;

revoke all on function public.get_top_customers(uuid, public.fiscal_env, uuid, text, integer) from public;
grant execute on function public.get_top_customers(uuid, public.fiscal_env, uuid, text, integer) to authenticated, service_role;
