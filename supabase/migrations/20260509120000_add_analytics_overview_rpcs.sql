-- Add analytics and overview RPCs with environment-aware scope.


-- Canonical RPC: inventory overview by store/environment.

drop function if exists public.get_inventory_overview(uuid, public.fiscal_env, uuid, numeric);

create or replace function public.get_inventory_overview(
  p_store_id            uuid,
  p_environment         public.fiscal_env,
  p_actor_employee_id   uuid,
  p_low_stock_threshold numeric default 10
) returns table(
  total_products           bigint,
  active_products          bigint,
  inactive_products        bigint,
  public_products          bigint,
  products_with_stock      bigint,
  products_low_stock       bigint,
  total_stock_units        numeric,
  inventory_cost_value     numeric,
  inventory_retail_value   numeric,
  potential_margin_value   numeric,
  last_product_created_at  timestamptz
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
begin
  if p_store_id is null or p_environment is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if coalesce(p_low_stock_threshold, -1) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  return query
  select
    count(*)::bigint                                                                 as total_products,
    count(*) filter (where p.status = 'active')::bigint                              as active_products,
    count(*) filter (where p.status = 'inactive')::bigint                            as inactive_products,
    count(*) filter (where p.is_visible_public = true)::bigint                       as public_products,
    count(*) filter (
      where p.tracks_inventory = true and coalesce(si.on_hand, 0) > 0
    )::bigint                                                                        as products_with_stock,
    count(*) filter (
      where p.tracks_inventory = true and coalesce(si.on_hand, 0) <= p_low_stock_threshold
    )::bigint                                                                        as products_low_stock,
    coalesce(sum(case when p.tracks_inventory then coalesce(si.on_hand, 0) else 0 end), 0)
                                                                                    as total_stock_units,
    coalesce(sum(case when p.tracks_inventory then coalesce(si.on_hand, 0) * coalesce(p.cost_price, 0) else 0 end), 0)
                                                                                    as inventory_cost_value,
    coalesce(sum(case when p.tracks_inventory then coalesce(si.on_hand, 0) * coalesce(p.price, 0) else 0 end), 0)
                                                                                    as inventory_retail_value,
    coalesce(sum(case when p.tracks_inventory then coalesce(si.on_hand, 0) * (coalesce(p.price, 0) - coalesce(p.cost_price, 0)) else 0 end), 0)
                                                                                    as potential_margin_value,
    max(p.created_at)                                                                as last_product_created_at
  from public.products p
  left join public.stock_items si
    on si.store_id = p.store_id
   and si.product_id = p.id
   and si.environment = p.environment
  where p.store_id = p_store_id
    and p.environment = p_environment
    and p.is_deleted = false;
end;
$$;

revoke all on function public.get_inventory_overview(uuid, public.fiscal_env, uuid, numeric) from public;
grant execute on function public.get_inventory_overview(uuid, public.fiscal_env, uuid, numeric) to authenticated, service_role;


-- Canonical RPC: product sales summary by store/environment/range.

drop function if exists public.get_product_sales_summary(uuid, public.fiscal_env, uuid, uuid, text);

create or replace function public.get_product_sales_summary(
  p_store_id          uuid,
  p_environment       public.fiscal_env,
  p_product_id        uuid,
  p_actor_employee_id uuid,
  p_range             text default '30d'
) returns table(
  product_id       uuid,
  product_name     text,
  sku              text,
  units_sold       numeric,
  gross_revenue    numeric,
  sales_count      bigint,
  avg_sale_price   numeric,
  last_sale_at     timestamptz,
  first_sale_at    timestamptz,
  refund_units     numeric,
  refund_amount    numeric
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
  if p_store_id is null or p_environment is null or p_product_id is null or p_actor_employee_id is null then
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
    p.id                                                                                             as product_id,
    p.name                                                                                           as product_name,
    p.sku,
    coalesce(sum(si.quantity) filter (where s.status = 'completed' and not s.is_refund), 0)         as units_sold,
    coalesce(sum(si.unit_price * si.quantity) filter (where s.status = 'completed' and not s.is_refund), 0)
                                                                                                     as gross_revenue,
    count(distinct s.id) filter (where s.status = 'completed' and not s.is_refund)                   as sales_count,
    round(
      coalesce(
        (
          sum(si.unit_price * si.quantity) filter (where s.status = 'completed' and not s.is_refund)
          / nullif(sum(si.quantity) filter (where s.status = 'completed' and not s.is_refund), 0)
        ),
        0
      ),
      2
    )                                                                                                as avg_sale_price,
    max(s.created_at) filter (where s.status = 'completed' and not s.is_refund)                      as last_sale_at,
    min(s.created_at) filter (where s.status = 'completed' and not s.is_refund)                      as first_sale_at,
    coalesce(sum(si.quantity) filter (where s.status = 'completed' and s.is_refund), 0)             as refund_units,
    coalesce(sum(si.unit_price * si.quantity) filter (where s.status = 'completed' and s.is_refund), 0)
                                                                                                     as refund_amount
  from public.products p
  left join public.sale_items si
    on si.product_id = p.id
   and si.store_id = p_store_id
   and si.environment = p_environment
  left join public.sales s
    on s.id = si.sale_id
   and s.store_id = p_store_id
   and s.environment = p_environment
   and s.created_at between v_start and v_end
  where p.id = p_product_id
    and p.store_id = p_store_id
    and p.environment = p_environment
    and p.is_deleted = false
  group by p.id, p.name, p.sku;
end;
$$;

revoke all on function public.get_product_sales_summary(uuid, public.fiscal_env, uuid, uuid, text) from public;
grant execute on function public.get_product_sales_summary(uuid, public.fiscal_env, uuid, uuid, text) to authenticated, service_role;


-- Canonical RPC: products with stock and no recent sales.

drop function if exists public.get_dead_stock_products(uuid, public.fiscal_env, uuid, integer, integer);

create or replace function public.get_dead_stock_products(
  p_store_id             uuid,
  p_environment          public.fiscal_env,
  p_actor_employee_id    uuid,
  p_days_without_sales   integer default 30,
  p_limit                integer default 50
) returns table(
  product_id             uuid,
  product_name           text,
  sku                    text,
  on_hand                numeric,
  cost_price             numeric,
  inventory_cost_value   numeric,
  last_sale_at           timestamptz,
  days_without_sales     integer,
  created_at             timestamptz
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
begin
  if p_store_id is null or p_environment is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if coalesce(p_days_without_sales, 0) < 0 or coalesce(p_limit, 0) <= 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  return query
  with product_sales as (
    select
      si.product_id,
      max(s.created_at) filter (where s.status = 'completed' and not s.is_refund) as last_sale_at
    from public.sale_items si
    join public.sales s
      on s.id = si.sale_id
    where si.store_id = p_store_id
      and si.environment = p_environment
      and s.store_id = p_store_id
      and s.environment = p_environment
      and si.product_id is not null
    group by si.product_id
  )
  select
    p.id                                                                                           as product_id,
    p.name                                                                                         as product_name,
    p.sku,
    coalesce(st.on_hand, 0)                                                                        as on_hand,
    p.cost_price,
    coalesce(st.on_hand, 0) * coalesce(p.cost_price, 0)                                            as inventory_cost_value,
    ps.last_sale_at,
    floor(extract(epoch from now() - coalesce(ps.last_sale_at, p.created_at)) / 86400)::integer    as days_without_sales,
    p.created_at
  from public.products p
  join public.stock_items st
    on st.store_id = p.store_id
   and st.product_id = p.id
   and st.environment = p.environment
  left join product_sales ps
    on ps.product_id = p.id
  where p.store_id = p_store_id
    and p.environment = p_environment
    and p.is_deleted = false
    and p.tracks_inventory = true
    and coalesce(st.on_hand, 0) > 0
    and floor(extract(epoch from now() - coalesce(ps.last_sale_at, p.created_at)) / 86400)::integer >= p_days_without_sales
  order by days_without_sales desc, on_hand desc, p.created_at asc
  limit p_limit;
end;
$$;

revoke all on function public.get_dead_stock_products(uuid, public.fiscal_env, uuid, integer, integer) from public;
grant execute on function public.get_dead_stock_products(uuid, public.fiscal_env, uuid, integer, integer) to authenticated, service_role;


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


-- Canonical RPC: purchase summary and favorite product for a customer.

drop function if exists public.get_customer_purchase_summary(uuid, uuid, public.fiscal_env, uuid);

create or replace function public.get_customer_purchase_summary(
  p_customer_id        uuid,
  p_store_id           uuid,
  p_environment        public.fiscal_env,
  p_actor_employee_id  uuid
) returns table(
  customer_id            uuid,
  customer_name          text,
  sales_count            bigint,
  total_spent            numeric,
  avg_ticket             numeric,
  last_purchase_at       timestamptz,
  first_purchase_at      timestamptz,
  favorite_product_name  text,
  favorite_product_sku   text
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
begin
  if p_customer_id is null or p_store_id is null or p_environment is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  return query
  with favorite_product as (
    select
      p.name,
      p.sku,
      row_number() over (
        order by sum(si.quantity) desc, sum(si.unit_price * si.quantity) desc, p.name asc
      ) as rn
    from public.sale_items si
    join public.sales s
      on s.id = si.sale_id
    join public.products p
      on p.id = si.product_id
     and p.environment = p_environment
    where s.store_id = p_store_id
      and s.environment = p_environment
      and s.customer_id = p_customer_id
      and s.status = 'completed'
      and not s.is_refund
      and si.product_id is not null
    group by p.name, p.sku
  )
  select
    c.id                                                                as customer_id,
    c.full_name                                                         as customer_name,
    count(s.id)::bigint                                                 as sales_count,
    coalesce(sum(s.grand_total), 0)                                     as total_spent,
    round(coalesce(sum(s.grand_total) / nullif(count(s.id), 0), 0), 2)  as avg_ticket,
    max(s.created_at)                                                   as last_purchase_at,
    min(s.created_at)                                                   as first_purchase_at,
    fp.name                                                             as favorite_product_name,
    fp.sku                                                              as favorite_product_sku
  from public.customers c
  left join public.sales s
    on s.customer_id = c.id
   and s.store_id = p_store_id
   and s.environment = p_environment
   and s.status = 'completed'
   and not s.is_refund
  left join favorite_product fp
    on fp.rn = 1
  where c.id = p_customer_id
    and c.store_id = p_store_id
    and c.environment = p_environment
  group by c.id, c.full_name, fp.name, fp.sku;
end;
$$;

revoke all on function public.get_customer_purchase_summary(uuid, uuid, public.fiscal_env, uuid) from public;
grant execute on function public.get_customer_purchase_summary(uuid, uuid, public.fiscal_env, uuid) to authenticated, service_role;


-- Canonical RPC: detailed sales summary for a specific employee.

drop function if exists public.get_employee_sales_summary(uuid, uuid, public.fiscal_env, uuid, text);

create or replace function public.get_employee_sales_summary(
  p_employee_id        uuid,
  p_store_id           uuid,
  p_environment        public.fiscal_env,
  p_actor_employee_id  uuid,
  p_range              text default '30d'
) returns table(
  employee_id     uuid,
  employee_name   text,
  role            public.employee_role,
  sales_count     bigint,
  total_sales     numeric,
  products_sold   numeric,
  avg_ticket      numeric,
  total_profit    numeric,
  last_sale_at    timestamptz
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
  if p_employee_id is null or p_store_id is null or p_environment is null or p_actor_employee_id is null then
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
    e.id                                                                as employee_id,
    e.full_name                                                         as employee_name,
    e.role,
    coalesce(sales_agg.sales_count, 0)                                  as sales_count,
    coalesce(sales_agg.total_sales, 0)                                  as total_sales,
    coalesce(items_agg.products_sold, 0)                                as products_sold,
    round(coalesce(sales_agg.total_sales / nullif(sales_agg.sales_count, 0), 0), 2)
                                                                        as avg_ticket,
    coalesce(items_agg.total_profit, 0)
                                                                        as total_profit,
    sales_agg.last_sale_at                                              as last_sale_at
  from public.employees e
  left join lateral (
    select
      count(*)::bigint                as sales_count,
      coalesce(sum(s.grand_total), 0) as total_sales,
      max(s.created_at)               as last_sale_at
    from public.sales s
    where s.employee_id = e.id
      and s.store_id = p_store_id
      and s.environment = p_environment
      and s.status = 'completed'
      and not s.is_refund
      and s.created_at between v_start and v_end
  ) sales_agg on true
  left join lateral (
    select
      coalesce(sum(si.quantity), 0)                                       as products_sold,
      coalesce(sum((si.unit_price - coalesce(si.cost, 0)) * si.quantity), 0)
                                                                          as total_profit
    from public.sale_items si
    join public.sales s
      on s.id = si.sale_id
    where s.employee_id = e.id
      and s.store_id = p_store_id
      and s.environment = p_environment
      and s.status = 'completed'
      and not s.is_refund
      and s.created_at between v_start and v_end
      and si.environment = p_environment
  ) items_agg on true
  where e.id = p_employee_id
    and e.store_id = p_store_id
    and e.is_fired = false;
end;
$$;

revoke all on function public.get_employee_sales_summary(uuid, uuid, public.fiscal_env, uuid, text) from public;
grant execute on function public.get_employee_sales_summary(uuid, uuid, public.fiscal_env, uuid, text) to authenticated, service_role;


-- Canonical RPC: single cash-session detail with metrics and variances.

drop function if exists public.get_cash_session_detail(uuid, public.fiscal_env, uuid);

create or replace function public.get_cash_session_detail(
  p_cash_session_id    uuid,
  p_environment        public.fiscal_env,
  p_actor_employee_id  uuid
) returns table(
  session_id                 uuid,
  cash_register_id           uuid,
  cash_register_name         text,
  status                     public.cash_session_status,
  opened_at                  timestamptz,
  closed_at                  timestamptz,
  opened_by_employee_name    text,
  closed_by_employee_name    text,
  opening_cash               numeric,
  closing_cash               numeric,
  expected_cash              numeric,
  cash_variance              numeric,
  total_sales_count          bigint,
  total_sales_amount         numeric,
  cash_sales_amount          numeric,
  card_sales_amount          numeric,
  mixed_sales_amount         numeric,
  refunds_count              bigint,
  refunds_amount             numeric,
  notes                      text
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_session public.cash_sessions;
begin
  if p_cash_session_id is null or p_environment is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_session
  from public.cash_sessions cs
  where cs.id = p_cash_session_id
    and cs.environment = p_environment
  limit 1;

  if not found then
    raise exception 'CASH_SESSION_NOT_FOUND';
  end if;

  v_ctx := public.require_rpc_actor_context(v_session.store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  return query
  select
    cs.id                                                                  as session_id,
    cs.cash_register_id,
    cr.name                                                                as cash_register_name,
    cs.status,
    cs.opened_at,
    cs.closed_at,
    coalesce(eo.full_name, 'Unknown')                                      as opened_by_employee_name,
    coalesce(ec.full_name, 'Unknown')                                      as closed_by_employee_name,
    coalesce(cs.opening_cash, 0)                                           as opening_cash,
    coalesce(cs.closing_cash, 0)                                           as closing_cash,
    coalesce(cs.opening_cash, 0) + coalesce(agg.cash_sales_amount, 0)      as expected_cash,
    coalesce(cs.closing_cash, 0)
      - (coalesce(cs.opening_cash, 0) + coalesce(agg.cash_sales_amount, 0))
                                                                           as cash_variance,
    coalesce(agg.total_sales_count, 0)                                     as total_sales_count,
    coalesce(agg.total_sales_amount, 0)                                    as total_sales_amount,
    coalesce(agg.cash_sales_amount, 0)                                     as cash_sales_amount,
    coalesce(agg.card_sales_amount, 0)                                     as card_sales_amount,
    coalesce(agg.mixed_sales_amount, 0)                                    as mixed_sales_amount,
    coalesce(agg.refunds_count, 0)                                         as refunds_count,
    coalesce(agg.refunds_amount, 0)                                        as refunds_amount,
    cs.notes
  from public.cash_sessions cs
  join public.cash_registers cr
    on cr.id = cs.cash_register_id
  left join public.employees eo
    on eo.id = cs.opened_by_employee_id
  left join public.employees ec
    on ec.id = cs.closed_by_employee_id
  left join lateral (
    select
      count(*) filter (where s.status = 'completed' and not s.is_refund)                       as total_sales_count,
      coalesce(sum(s.grand_total) filter (where s.status = 'completed' and not s.is_refund), 0)
                                                                                               as total_sales_amount,
      coalesce(sum(s.grand_total) filter (
        where s.status = 'completed' and not s.is_refund and s.payment_method = 'cash'
      ), 0)                                                                                    as cash_sales_amount,
      coalesce(sum(s.grand_total) filter (
        where s.status = 'completed' and not s.is_refund and s.payment_method = 'card'
      ), 0)                                                                                    as card_sales_amount,
      coalesce(sum(s.grand_total) filter (
        where s.status = 'completed' and not s.is_refund and s.payment_method = 'mixed'
      ), 0)                                                                                    as mixed_sales_amount,
      count(*) filter (where s.status = 'completed' and s.is_refund)                           as refunds_count,
      coalesce(sum(s.grand_total) filter (where s.status = 'completed' and s.is_refund), 0)   as refunds_amount
    from public.sales s
    where s.cash_session_id = cs.id
      and s.environment = p_environment
  ) agg on true
  where cs.id = p_cash_session_id
    and cs.environment = p_environment;
end;
$$;

revoke all on function public.get_cash_session_detail(uuid, public.fiscal_env, uuid) from public;
grant execute on function public.get_cash_session_detail(uuid, public.fiscal_env, uuid) to authenticated, service_role;


-- Canonical RPC: sales overview for a store/environment/range.

drop function if exists public.get_sales_overview(uuid, public.fiscal_env, uuid, text);

create or replace function public.get_sales_overview(
  p_store_id          uuid,
  p_environment       public.fiscal_env,
  p_actor_employee_id uuid,
  p_range             text default '30d'
) returns table(
  sales_count                 bigint,
  gross_sales                 numeric,
  net_sales                   numeric,
  avg_ticket                  numeric,
  items_sold                  numeric,
  refund_count                bigint,
  refund_amount               numeric,
  best_sale_hour              integer,
  comparison_previous_period  jsonb
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_start timestamptz;
  v_end timestamptz := now();
  v_prev_start timestamptz;
  v_prev_end timestamptz;
begin
  if p_store_id is null or p_environment is null or p_actor_employee_id is null then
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

  v_prev_end := v_start;
  v_prev_start := v_start - (v_end - v_start);

  return query
  with current_sales as (
    select *
    from public.sales s
    where s.store_id = p_store_id
      and s.environment = p_environment
      and s.status = 'completed'
      and s.created_at between v_start and v_end
  ),
  previous_sales as (
    select *
    from public.sales s
    where s.store_id = p_store_id
      and s.environment = p_environment
      and s.status = 'completed'
      and s.created_at between v_prev_start and v_prev_end
  ),
  current_items as (
    select coalesce(sum(si.quantity), 0) as items_sold
    from public.sale_items si
    join current_sales s
      on s.id = si.sale_id
  ),
  previous_items as (
    select coalesce(sum(si.quantity), 0) as items_sold
    from public.sale_items si
    join previous_sales s
      on s.id = si.sale_id
  ),
  best_hour as (
    select extract(hour from s.created_at)::integer as sale_hour
    from current_sales s
    where not s.is_refund
    group by extract(hour from s.created_at)
    order by count(*) desc, sum(s.grand_total) desc, sale_hour asc
    limit 1
  ),
  current_metrics as (
    select
      count(*) filter (where not is_refund)::bigint                        as sales_count,
      coalesce(sum(grand_total) filter (where not is_refund), 0)           as gross_sales,
      count(*) filter (where is_refund)::bigint                            as refund_count,
      coalesce(sum(grand_total) filter (where is_refund), 0)               as refund_amount
    from current_sales
  ),
  previous_metrics as (
    select
      count(*) filter (where not is_refund)::bigint                        as sales_count,
      coalesce(sum(grand_total) filter (where not is_refund), 0)           as gross_sales,
      count(*) filter (where is_refund)::bigint                            as refund_count,
      coalesce(sum(grand_total) filter (where is_refund), 0)               as refund_amount
    from previous_sales
  )
  select
    cm.sales_count,
    cm.gross_sales,
    cm.gross_sales - cm.refund_amount                                      as net_sales,
    round(coalesce(cm.gross_sales / nullif(cm.sales_count, 0), 0), 2)      as avg_ticket,
    ci.items_sold,
    cm.refund_count,
    cm.refund_amount,
    (select sale_hour from best_hour)                                      as best_sale_hour,
    jsonb_build_object(
      'range_start', v_prev_start,
      'range_end', v_prev_end,
      'sales_count', pm.sales_count,
      'gross_sales', pm.gross_sales,
      'net_sales', pm.gross_sales - pm.refund_amount,
      'avg_ticket', round(coalesce(pm.gross_sales / nullif(pm.sales_count, 0), 0), 2),
      'items_sold', pi.items_sold,
      'refund_count', pm.refund_count,
      'refund_amount', pm.refund_amount
    )                                                                       as comparison_previous_period
  from current_metrics cm
  cross join previous_metrics pm
  cross join current_items ci
  cross join previous_items pi;
end;
$$;

revoke all on function public.get_sales_overview(uuid, public.fiscal_env, uuid, text) from public;
grant execute on function public.get_sales_overview(uuid, public.fiscal_env, uuid, text) to authenticated, service_role;


-- Canonical RPC: fiscal invoice overview by store/environment.

drop function if exists public.get_fiscal_overview(uuid, public.fiscal_env, uuid);

create or replace function public.get_fiscal_overview(
  p_store_id          uuid,
  p_environment       public.fiscal_env,
  p_actor_employee_id uuid
) returns table(
  total_invoices        bigint,
  validated_invoices    bigint,
  failed_invoices       bigint,
  pending_invoices      bigint,
  last_invoice_at       timestamptz,
  total_billed_amount   numeric
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
begin
  if p_store_id is null or p_environment is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  return query
  select
    count(*)::bigint                                                                    as total_invoices,
    count(*) filter (where ei.status = 'validated')::bigint                             as validated_invoices,
    count(*) filter (where ei.status in ('failed', 'rejected', 'cancelled'))::bigint    as failed_invoices,
    count(*) filter (where ei.status in ('draft', 'queued', 'submitted'))::bigint       as pending_invoices,
    max(ei.created_at)                                                                   as last_invoice_at,
    coalesce(sum(s.grand_total) filter (where ei.status = 'validated'), 0)              as total_billed_amount
  from public.electronic_invoices ei
  left join public.sales s
    on s.id = ei.sale_id
  where ei.store_id = p_store_id
    and ei.environment = p_environment;
end;
$$;

revoke all on function public.get_fiscal_overview(uuid, public.fiscal_env, uuid) from public;
grant execute on function public.get_fiscal_overview(uuid, public.fiscal_env, uuid) to authenticated, service_role;


-- Canonical RPC: operational overview for assistant/home dashboards.

drop function if exists public.get_store_operational_overview(uuid, public.fiscal_env, uuid);

create or replace function public.get_store_operational_overview(
  p_store_id          uuid,
  p_environment       public.fiscal_env,
  p_actor_employee_id uuid
) returns table(
  store_id                  uuid,
  store_name                text,
  environment               public.fiscal_env,
  currency_code             text,
  timezone                  text,
  product_count             bigint,
  customer_count            bigint,
  employee_count            bigint,
  open_cash_session_count   bigint,
  today_sales_count         bigint,
  today_sales_total         numeric
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_store public.stores;
  v_today_start timestamptz;
  v_today_end timestamptz;
begin
  if p_store_id is null or p_environment is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select *
    into v_store
  from public.stores s
  where s.id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  v_today_start := date_trunc('day', now() at time zone v_store.timezone) at time zone v_store.timezone;
  v_today_end := v_today_start + interval '1 day';

  return query
  select
    v_store.id                                                                                as store_id,
    v_store.name                                                                              as store_name,
    p_environment                                                                             as environment,
    v_store.currency_code,
    v_store.timezone,
    (
      select count(*)::bigint
      from public.products p
      where p.store_id = p_store_id
        and p.environment = p_environment
        and p.is_deleted = false
    )                                                                                         as product_count,
    (
      select count(*)::bigint
      from public.customers c
      where c.store_id = p_store_id
        and c.environment = p_environment
    )                                                                                         as customer_count,
    (
      select count(*)::bigint
      from public.employees e
      where e.store_id = p_store_id
        and e.is_active = true
        and e.is_fired = false
    )                                                                                         as employee_count,
    (
      select count(*)::bigint
      from public.cash_sessions cs
      where cs.store_id = p_store_id
        and cs.environment = p_environment
        and cs.status = 'open'
    )                                                                                         as open_cash_session_count,
    (
      select count(*)::bigint
      from public.sales s
      where s.store_id = p_store_id
        and s.environment = p_environment
        and s.status = 'completed'
        and not s.is_refund
        and s.created_at >= v_today_start
        and s.created_at < v_today_end
    )                                                                                         as today_sales_count,
    (
      select coalesce(sum(s.grand_total), 0)
      from public.sales s
      where s.store_id = p_store_id
        and s.environment = p_environment
        and s.status = 'completed'
        and not s.is_refund
        and s.created_at >= v_today_start
        and s.created_at < v_today_end
    )                                                                                         as today_sales_total;
end;
$$;

revoke all on function public.get_store_operational_overview(uuid, public.fiscal_env, uuid) from public;
grant execute on function public.get_store_operational_overview(uuid, public.fiscal_env, uuid) to authenticated, service_role;


-- Canonical indexes: sales.

create index if not exists idx_sales_customer_id
  on public.sales(customer_id)
  where customer_id is not null;

create index if not exists idx_sales_store_environment_created_at
  on public.sales(store_id, environment, created_at desc);

create index if not exists idx_sales_store_environment_status_created_at
  on public.sales(store_id, environment, status, created_at desc);

create index if not exists idx_sales_store_environment_customer_created_at
  on public.sales(store_id, environment, customer_id, created_at desc)
  where customer_id is not null;

create index if not exists idx_sales_store_environment_employee_created_at
  on public.sales(store_id, environment, employee_id, created_at desc);

create index if not exists idx_sales_store_environment_cash_session_created_at
  on public.sales(store_id, environment, cash_session_id, created_at desc);


-- Canonical indexes: sale items.

create index if not exists idx_sale_items_sale_environment
  on public.sale_items(sale_id, environment);

create index if not exists idx_sale_items_store_environment_product_created_at
  on public.sale_items(store_id, environment, product_id, created_at desc)
  where product_id is not null;

create index if not exists idx_sale_items_store_environment_employee_created_at
  on public.sale_items(store_id, environment, employee_id, created_at desc);


-- Canonical indexes: fiscal documents and provider state.

create index if not exists idx_store_fiscal_profiles_store_id
  on public.store_fiscal_profiles(store_id);

create index if not exists idx_store_fiscal_profiles_store_provider_environment
  on public.store_fiscal_profiles(store_id, provider, environment);

create index if not exists idx_store_numbering_ranges_store_doc
  on public.store_numbering_ranges(store_id, provider, environment, document_type_code, is_active);

create index if not exists idx_store_numbering_ranges_provider_range
  on public.store_numbering_ranges(store_id, provider, environment, provider_numbering_range_id);

create index if not exists idx_electronic_invoices_store_status
  on public.electronic_invoices(store_id, status, created_at desc);

create index if not exists idx_electronic_invoices_store_environment_status_created_at
  on public.electronic_invoices(store_id, environment, status, created_at desc);

create index if not exists idx_electronic_invoices_provider_document_id
  on public.electronic_invoices(provider_document_id);

create index if not exists idx_electronic_invoices_invoice_number
  on public.electronic_invoices(invoice_number);

create index if not exists idx_electronic_invoices_store_sale_number
  on public.electronic_invoices(store_id, sale_number);

create index if not exists idx_electronic_invoice_items_invoice_id
  on public.electronic_invoice_items(electronic_invoice_id);

create index if not exists idx_electronic_invoice_events_invoice_id
  on public.electronic_invoice_events(electronic_invoice_id, created_at desc);

create index if not exists idx_electronic_credit_notes_invoice_id
  on public.electronic_credit_notes(electronic_invoice_id);

create index if not exists idx_electronic_credit_notes_provider_credit_note_id
  on public.electronic_credit_notes(provider_credit_note_id);

create index if not exists idx_electronic_credit_note_items_note_id
  on public.electronic_credit_note_items(electronic_credit_note_id);

create index if not exists idx_fiscal_provider_tokens_store_provider_environment
  on public.fiscal_provider_tokens(store_id, provider, environment);

create index if not exists idx_store_fiscal_provider_accounts_store_provider_environment
  on public.store_fiscal_provider_accounts(store_id, provider, environment);

create index if not exists idx_fiscal_provider_logs_scope
  on public.fiscal_provider_logs(store_id, provider, environment, created_at desc);

