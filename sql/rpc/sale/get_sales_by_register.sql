-- Canonical RPC: list register sales with mandatory actor-context validation.
-- NOTE: migration is responsible for dropping legacy overloads.

drop function if exists public.get_sales_by_register(uuid, public.fiscal_env, uuid, bigint, integer, integer, uuid);

create or replace function public.get_sales_by_register(
  p_cash_register_id uuid,
  p_environment public.fiscal_env,
  p_cash_session_id uuid default null,
  p_invoice_id bigint default null,
  p_limit integer default 20,
  p_offset integer default 0,
  p_actor_employee_id uuid default null
) returns table(
  id uuid,
  invoice_id bigint,
  environment public.fiscal_env,
  sale_date timestamptz,
  sale_timezone text,
  grand_total numeric,
  money_received numeric,
  change_amount numeric,
  payment_method public.payment_method,
  status public.sale_status,
  is_refund boolean,
  is_offline boolean,
  employee_id uuid,
  employee_name text,
  cash_register_id uuid,
  cash_register_name text,
  cash_session_id uuid,
  items jsonb,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_register public.cash_registers;
begin
  if p_cash_register_id is null or p_environment is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if coalesce(p_limit, 0) <= 0 or coalesce(p_offset, -1) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_register
  from public.cash_registers cr
  where cr.id = p_cash_register_id
  limit 1;

  if not found then
    raise exception 'CASH_REGISTER_NOT_FOUND';
  end if;

  v_ctx := public.require_rpc_actor_context(v_register.store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  return query
  with filtered as (
    select s.*
    from public.sales s
    where s.store_id = v_register.store_id
      and s.environment = p_environment
      and s.cash_register_id = p_cash_register_id
      and (p_cash_session_id is null or s.cash_session_id = p_cash_session_id)
      and (p_invoice_id is null or s.invoice_id = p_invoice_id)
  ),
  enriched as (
    select
      f.*,
      e.full_name as employee_name,
      cr.name as cash_register_name,
      (
        select jsonb_agg(
          jsonb_build_object(
            'id', si.id,
            'product_id', si.product_id,
            'employee_id', si.employee_id,
            'name', si.name,
            'quantity', si.quantity,
            'unit_price', si.unit_price,
            'discount', si.discount_amount,
            'tax', si.tax_amount,
            'total',
              (si.quantity * si.unit_price)
              - si.discount_amount
              + si.tax_amount
          )
        )
        from public.sale_items si
        where si.sale_id = f.id
          and si.environment = p_environment
      ) as items
    from filtered f
    left join public.employees e
      on e.id = f.employee_id
    left join public.cash_registers cr
      on cr.id = f.cash_register_id
  )
  select
    en.id,
    en.invoice_id,
    en.environment,
    en.sale_date,
    en.sale_timezone,
    en.grand_total,
    en.money_received,
    en.change_amount,
    en.payment_method,
    en.status,
    en.is_refund,
    en.is_offline,
    en.employee_id,
    en.employee_name,
    en.cash_register_id,
    en.cash_register_name,
    en.cash_session_id,
    coalesce(en.items, '[]'::jsonb),
    count(*) over() as total_count
  from enriched en
  order by en.sale_date desc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_sales_by_register(uuid, public.fiscal_env, uuid, bigint, integer, integer, uuid) from public;
grant execute on function public.get_sales_by_register(uuid, public.fiscal_env, uuid, bigint, integer, integer, uuid) to authenticated, service_role;
