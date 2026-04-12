-- Migration: add dashboard analytics RPCs
--   get_top_selling_products  — product ranking by qty sold in a time range
--   get_low_stock_products    — low stock / out-of-stock alert
--   get_employee_sales_comparison — per-employee sales breakdown

-- ─── get_top_selling_products ───────────────────────────────────────────────

drop function if exists public.get_top_selling_products(uuid, public.fiscal_env, uuid, text, integer);

create or replace function public.get_top_selling_products(
  p_store_id    uuid,
  p_environment public.fiscal_env,
  p_employee_id uuid,
  p_range       text    default '30d',
  p_limit       integer default 10
) returns table(
  rank          integer,
  product_id    uuid,
  product_name  text,
  sku           text,
  total_qty     numeric,
  total_revenue numeric
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx   jsonb;
  v_start timestamptz;
  v_end   timestamptz := now();
begin
  if p_store_id is null or p_environment is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if coalesce(p_limit, 0) <= 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);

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
    row_number() over (order by sum(si.quantity) desc)::integer as rank,
    p.id                                                         as product_id,
    p.name                                                       as product_name,
    p.sku,
    sum(si.quantity)                                             as total_qty,
    sum(si.unit_price * si.quantity)                             as total_revenue
  from public.sale_items si
  join public.sales s
    on s.id = si.sale_id
  join public.products p
    on  p.id          = si.product_id
    and p.environment = p_environment
  where s.store_id    = p_store_id
    and s.environment = p_environment
    and s.status      = 'completed'
    and s.created_at between v_start and v_end
    and si.product_id is not null
  group by p.id, p.name, p.sku
  order by total_qty desc
  limit p_limit;
end;
$$;

revoke all on function public.get_top_selling_products(uuid, public.fiscal_env, uuid, text, integer) from public;
grant execute on function public.get_top_selling_products(uuid, public.fiscal_env, uuid, text, integer) to authenticated, service_role;


-- ─── get_low_stock_products ─────────────────────────────────────────────────

drop function if exists public.get_low_stock_products(uuid, public.fiscal_env, uuid, numeric);

create or replace function public.get_low_stock_products(
  p_store_id    uuid,
  p_environment public.fiscal_env,
  p_employee_id uuid,
  p_threshold   numeric default 10
) returns table(
  product_id   uuid,
  product_name text,
  sku          text,
  on_hand      numeric,
  threshold    numeric
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
begin
  if p_store_id is null or p_environment is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if coalesce(p_threshold, -1) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  return query
  select
    p.id    as product_id,
    p.name  as product_name,
    p.sku,
    coalesce(si.on_hand, 0) as on_hand,
    p_threshold             as threshold
  from public.products p
  left join public.stock_items si
    on  si.product_id  = p.id
    and si.store_id    = p_store_id
    and si.environment = p_environment
  where p.store_id    = p_store_id
    and p.environment = p_environment
    and p.status      = 'active'
    and p.is_deleted  = false
    and coalesce(si.on_hand, 0) <= p_threshold
  order by coalesce(si.on_hand, 0) asc, p.name asc;
end;
$$;

revoke all on function public.get_low_stock_products(uuid, public.fiscal_env, uuid, numeric) from public;
grant execute on function public.get_low_stock_products(uuid, public.fiscal_env, uuid, numeric) to authenticated, service_role;


-- ─── get_employee_sales_comparison ──────────────────────────────────────────

drop function if exists public.get_employee_sales_comparison(uuid, public.fiscal_env, uuid, text);

create or replace function public.get_employee_sales_comparison(
  p_store_id    uuid,
  p_environment public.fiscal_env,
  p_employee_id uuid,
  p_range       text default '30d'
) returns table(
  employee_id   uuid,
  employee_name text,
  sales_count   bigint,
  total_sales   numeric,
  products_sold numeric,
  total_profit  numeric
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx   jsonb;
  v_start timestamptz;
  v_end   timestamptz := now();
begin
  if p_store_id is null or p_environment is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);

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
    e.id                                                                as employee_id,
    e.full_name                                                         as employee_name,
    count(distinct s.id)                                                as sales_count,
    coalesce(sum(s.grand_total), 0)                                     as total_sales,
    coalesce(sum(si_agg.qty), 0)     as products_sold,
    coalesce(sum(si_agg.profit), 0)  as total_profit
  from public.employees e
  join public.sales s
    on  s.employee_id  = e.id
    and s.store_id     = p_store_id
    and s.environment  = p_environment
    and s.status       = 'completed'
    and s.created_at between v_start and v_end
  left join lateral (
    select
      sum(si.quantity)                                            as qty,
      sum((si.unit_price - coalesce(si.cost, 0)) * si.quantity)  as profit
    from public.sale_items si
    where si.sale_id = s.id
  ) si_agg on true
  where e.store_id  = p_store_id
    and e.is_active = true
    and e.is_fired  = false
  group by e.id, e.full_name
  order by total_sales desc;
end;
$$;

revoke all on function public.get_employee_sales_comparison(uuid, public.fiscal_env, uuid, text) from public;
grant execute on function public.get_employee_sales_comparison(uuid, public.fiscal_env, uuid, text) to authenticated, service_role;
