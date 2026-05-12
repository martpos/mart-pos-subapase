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
