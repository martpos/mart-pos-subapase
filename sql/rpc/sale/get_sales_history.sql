-- Canonical RPC: paginated sales history.
-- Employee display name resolves from sales.employee_id (actor of sale).
-- Cashier: only their own sales, last 24h, max 10. Filters p_employee_id/p_search/p_limit/p_offset/p_start_date are ignored.

drop function if exists public.get_sales_history(
  uuid,
  public.fiscal_env,
  uuid,
  uuid,
  timestamptz,
  timestamptz,
  public.sale_status,
  int,
  int,
  uuid,
  text
);

create or replace function public.get_sales_history(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_employee_id uuid,
  p_actor_employee_id uuid,
  p_start_date timestamptz default null,
  p_end_date timestamptz default null,
  p_status public.sale_status default null,
  p_limit int default 20,
  p_offset int default 0,
  p_sale_id uuid default null,
  p_search text default null
) returns table (
  id uuid,
  sale_id uuid,
  sale_number bigint,
  store_id uuid,
  environment public.fiscal_env,
  cash_register_id uuid,
  cash_register_name text,
  cash_session_id uuid,
  created_at timestamptz,
  sale_date timestamptz,
  sale_timezone text,
  customer_id uuid,
  customer_name text,
  customer_email text,
  employee_name text,
  payment_method public.payment_method,
  payment_amount numeric,
  money_received numeric,
  change_amount numeric,
  currency_code text,
  subtotal numeric,
  total_items_quantity numeric,
  discount numeric,
  tax numeric,
  total numeric,
  status public.sale_status,
  has_electronic_invoice boolean,
  electronic_invoice_status public.fiscal_doc_status,
  fiscal_uid text,
  is_refund boolean,
  is_offline boolean,
  notes text,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_actor public.employees;
  v_role text;
  v_search text;
  v_limit int;
  v_offset int;
  v_start_date timestamptz;
begin
  if p_store_id is null or p_environment is null or p_employee_id is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  -- Bloquea si el auth user no es owner/admin
  v_ctx := public.require_rpc_actor_context(p_store_id, p_employee_id);

  -- Lookup manual del actor (el que entró el PIN) para determinar su rol
  select * into v_actor
  from public.employees e
  where e.id = p_actor_employee_id
    and e.store_id = p_store_id
    and e.is_active = true
    and e.is_fired = false
    and coalesce(e.invitation_status::text, 'pending') = 'accepted'
  limit 1;

  if not found then
    raise exception 'EMPLOYEE_NOT_FOUND';
  end if;

  v_role := v_actor.role::text;

  if v_role not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  if v_role = 'cashier' then
    -- Cajero: solo sus propias ventas de las últimas 24h, máximo 10 recientes
    v_limit := 10;
    v_offset := 0;
    v_search := null;
    v_start_date := now() - interval '24 hours';
  else
    v_limit := p_limit;
    v_offset := p_offset;
    v_search := nullif(btrim(p_search), '');
    v_start_date := p_start_date;
  end if;

  return query
  select
    s.id as id,
    s.id as sale_id,
    s.invoice_id as sale_number,
    s.store_id,
    s.environment,
    s.cash_register_id,
    cr.name as cash_register_name,
    s.cash_session_id,
    s.created_at,
    s.sale_date,
    s.sale_timezone,
    s.customer_id,
    c.full_name as customer_name,
    c.email as customer_email,
    coalesce(e.full_name, 'Unknown Employee') as employee_name,
    s.payment_method,
    s.payment_amount,
    s.money_received,
    s.change_amount,
    s.currency_code,
    s.subtotal,
    coalesce(items.total_items_quantity, 0::numeric) as total_items_quantity,
    s.discount_total as discount,
    s.tax_total as tax,
    s.grand_total as total,
    s.status,
    (ei.id is not null) as has_electronic_invoice,
    ei.status as electronic_invoice_status,
    ei.fiscal_uid,
    s.is_refund,
    s.is_offline,
    s.notes,
    count(*) over() as total_count
  from public.sales s
  left join public.employees e
    on e.id = s.employee_id
  left join public.cash_registers cr
    on cr.id = s.cash_register_id
  left join public.customers c
    on c.id = s.customer_id
   and c.environment = p_environment
  left join public.electronic_invoices ei
    on ei.sale_id = s.id
   and ei.environment = p_environment
  left join lateral (
    select coalesce(sum(case when si.product_kind = 'bulk' then 1::numeric else si.quantity end), 0::numeric) as total_items_quantity
    from public.sale_items si
    where si.sale_id = s.id
      and si.environment = p_environment
  ) items on true
  where s.store_id = p_store_id
    and s.environment = p_environment
    and (v_start_date is null or s.created_at >= v_start_date)
    and (p_end_date is null or s.created_at <= p_end_date)
    and (p_sale_id is null or s.id = p_sale_id)
    and (v_role <> 'cashier' or s.employee_id = p_actor_employee_id)
    and (
      v_search is null
      or s.id::text ilike '%' || v_search || '%'
      or coalesce(s.invoice_id::text, '') ilike '%' || v_search || '%'
      or coalesce(ei.invoice_number, '') ilike '%' || v_search || '%'
      or coalesce(ei.reference_code, '') ilike '%' || v_search || '%'
      or coalesce(ei.fiscal_uid, '') ilike '%' || v_search || '%'
      or coalesce(c.full_name, '') ilike '%' || v_search || '%'
      or coalesce(c.email, '') ilike '%' || v_search || '%'
      or coalesce(e.full_name, '') ilike '%' || v_search || '%'
    )
    and (p_sale_id is not null or (p_status is null or s.status = p_status))
  order by s.created_at desc
  limit v_limit
  offset v_offset;
end;
$$;

revoke all on function public.get_sales_history(
  uuid,
  public.fiscal_env,
  uuid,
  uuid,
  timestamptz,
  timestamptz,
  public.sale_status,
  int,
  int,
  uuid,
  text
) from public;

grant execute on function public.get_sales_history(
  uuid,
  public.fiscal_env,
  uuid,
  uuid,
  timestamptz,
  timestamptz,
  public.sale_status,
  int,
  int,
  uuid,
  text
) to authenticated, service_role;
