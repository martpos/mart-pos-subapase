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
