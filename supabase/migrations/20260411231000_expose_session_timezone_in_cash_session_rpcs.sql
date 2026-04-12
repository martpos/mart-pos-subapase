-- get_cash_sessions_history: expose session_timezone per session row.

drop function if exists public.get_cash_sessions_history(uuid, public.fiscal_env, uuid, timestamptz, timestamptz, int, int, uuid, public.cash_session_status, text);

create or replace function public.get_cash_sessions_history(
  p_store_id          uuid,
  p_environment       public.fiscal_env,
  p_actor_employee_id uuid,
  p_start_date        timestamptz              default null,
  p_end_date          timestamptz              default null,
  p_limit             int                      default 20,
  p_offset            int                      default 0,
  p_cash_register_id  uuid                     default null,
  p_status            public.cash_session_status default null,
  p_search            text                     default null
) returns table (
  session_id              uuid,
  cash_register_id        uuid,
  cash_register_name      text,
  status                  public.cash_session_status,
  opened_at               timestamptz,
  closed_at               timestamptz,
  duration_minutes        numeric,
  opened_by_employee_id   uuid,
  opened_by_employee_name text,
  closed_by_employee_id   uuid,
  closed_by_employee_name text,
  opening_cash            numeric,
  closing_cash            numeric,
  total_sales_count       bigint,
  total_sales_amount      numeric,
  total_subtotal          numeric,
  total_discounts         numeric,
  total_taxes             numeric,
  total_refunds_count     bigint,
  total_refunds_amount    numeric,
  cash_sales_amount       numeric,
  card_sales_amount       numeric,
  mixed_sales_amount      numeric,
  expected_cash           numeric,
  cash_variance           numeric,
  notes                   text,
  session_timezone        text,
  total_count             bigint
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx    jsonb;
  v_search text;
begin
  if p_store_id is null or p_environment is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  v_search := nullif(btrim(p_search), '');

  return query
  select
    cs.id                                                         as session_id,
    cs.cash_register_id,
    cr.name                                                       as cash_register_name,
    cs.status,
    cs.opened_at,
    cs.closed_at,
    round(
      extract(epoch from coalesce(cs.closed_at, now()) - cs.opened_at) / 60.0,
      1
    )                                                             as duration_minutes,
    cs.opened_by_employee_id,
    coalesce(eo.full_name, 'Unknown')                            as opened_by_employee_name,
    cs.closed_by_employee_id,
    coalesce(ec.full_name, 'Unknown')                            as closed_by_employee_name,
    coalesce(cs.opening_cash, 0)                                 as opening_cash,
    coalesce(cs.closing_cash, 0)                                 as closing_cash,
    coalesce(agg.total_sales_count, 0)                           as total_sales_count,
    coalesce(agg.total_sales_amount, 0)                          as total_sales_amount,
    coalesce(agg.total_subtotal, 0)                              as total_subtotal,
    coalesce(agg.total_discounts, 0)                             as total_discounts,
    coalesce(agg.total_taxes, 0)                                 as total_taxes,
    coalesce(agg.total_refunds_count, 0)                         as total_refunds_count,
    coalesce(agg.total_refunds_amount, 0)                        as total_refunds_amount,
    coalesce(agg.cash_sales_amount, 0)                           as cash_sales_amount,
    coalesce(agg.card_sales_amount, 0)                           as card_sales_amount,
    coalesce(agg.mixed_sales_amount, 0)                          as mixed_sales_amount,
    coalesce(cs.opening_cash, 0) + coalesce(agg.cash_sales_amount, 0)
                                                                  as expected_cash,
    coalesce(cs.closing_cash, 0)
      - (coalesce(cs.opening_cash, 0) + coalesce(agg.cash_sales_amount, 0))
                                                                  as cash_variance,
    cs.notes,
    cs.session_timezone,
    count(*) over()                                               as total_count
  from public.cash_sessions cs
  join public.cash_registers cr
    on cr.id = cs.cash_register_id
  left join public.employees eo
    on eo.id = cs.opened_by_employee_id
  left join public.employees ec
    on ec.id = cs.closed_by_employee_id
  left join lateral (
    select
      count(*)  filter (where not s.is_refund and s.status = 'completed')  as total_sales_count,
      coalesce(sum(s.grand_total)    filter (where not s.is_refund and s.status = 'completed'), 0) as total_sales_amount,
      coalesce(sum(s.subtotal)       filter (where not s.is_refund and s.status = 'completed'), 0) as total_subtotal,
      coalesce(sum(s.discount_total) filter (where not s.is_refund and s.status = 'completed'), 0) as total_discounts,
      coalesce(sum(s.tax_total)      filter (where not s.is_refund and s.status = 'completed'), 0) as total_taxes,
      count(*)  filter (where s.is_refund and s.status = 'completed')      as total_refunds_count,
      coalesce(sum(s.grand_total)    filter (where s.is_refund and s.status = 'completed'), 0)     as total_refunds_amount,
      coalesce(sum(s.grand_total)    filter (where not s.is_refund and s.status = 'completed' and s.payment_method = 'cash'), 0)  as cash_sales_amount,
      coalesce(sum(s.grand_total)    filter (where not s.is_refund and s.status = 'completed' and s.payment_method = 'card'), 0)  as card_sales_amount,
      coalesce(sum(s.grand_total)    filter (where not s.is_refund and s.status = 'completed' and s.payment_method = 'mixed'), 0) as mixed_sales_amount
    from public.sales s
    where s.cash_session_id = cs.id
      and s.environment = p_environment
  ) agg on true
  where cs.store_id = p_store_id
    and cs.environment = p_environment
    and (p_cash_register_id is null or cs.cash_register_id = p_cash_register_id)
    and (p_status is null or cs.status = p_status)
    and (p_start_date is null or cs.opened_at >= p_start_date)
    and (p_end_date   is null or cs.opened_at <= p_end_date)
    and (
      v_search is null
      or cr.name ilike '%' || v_search || '%'
      or coalesce(eo.full_name, '') ilike '%' || v_search || '%'
      or coalesce(ec.full_name, '') ilike '%' || v_search || '%'
    )
  order by cs.opened_at desc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_cash_sessions_history(uuid, public.fiscal_env, uuid, timestamptz, timestamptz, int, int, uuid, public.cash_session_status, text) from public;
grant execute on function public.get_cash_sessions_history(uuid, public.fiscal_env, uuid, timestamptz, timestamptz, int, int, uuid, public.cash_session_status, text) to authenticated, service_role;


-- get_store_cash_registers: include store_timezone in each cash register object.

drop function if exists public.get_store_cash_registers(uuid);

create or replace function public.get_store_cash_registers(
  p_store_id uuid
) returns json
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx            jsonb;
  v_store_timezone text := 'UTC';
  v_result         json;
begin
  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select coalesce(nullif(btrim(s.timezone), ''), 'UTC')
    into v_store_timezone
  from public.stores s
  where s.id = p_store_id
  limit 1;

  select json_agg(
    json_build_object(
      'id', c.id,
      'store_id', c.store_id,
      'name', c.name,
      'is_active', c.is_active,
      'created_at', c.created_at,
      'updated_at', c.updated_at,
      'store_timezone', v_store_timezone
    )
    order by c.created_at desc
  )
  into v_result
  from public.cash_registers c
  where c.store_id = p_store_id;

  return coalesce(v_result, '[]'::json);
end;
$$;

revoke all on function public.get_store_cash_registers(uuid) from public;
grant execute on function public.get_store_cash_registers(uuid) to authenticated, service_role;
