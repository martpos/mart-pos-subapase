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
