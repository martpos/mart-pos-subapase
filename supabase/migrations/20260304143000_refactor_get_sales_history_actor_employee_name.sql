-- Refactor get_sales_history to keep only the paginated overload.
-- Employee name always resolves from sales.employee_id.

drop function if exists public.get_sales_history(
  uuid,
  timestamptz,
  timestamptz,
  public.sale_status,
  uuid
);

create or replace function public.get_sales_history(
  p_store_id uuid,
  p_start_date timestamptz default null,
  p_end_date timestamptz default null,
  p_status public.sale_status default null,
  p_employee_id uuid default null,
  p_limit int default 20,
  p_offset int default 0,
  p_sale_id uuid default null
) returns table (
  id uuid,
  sale_id uuid,
  store_id uuid,
  cash_register_id uuid,
  cash_register_name text,
  created_at timestamptz,
  employee_name text,
  payment_method public.payment_method,
  subtotal numeric,
  discount numeric,
  tax numeric,
  total numeric,
  status public.sale_status,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_self public.employees;
begin
  set local row_security = off;

  v_self := app.current_employee_in_store(p_store_id);

  if v_self.id is null then
    raise exception 'ACCESS_DENIED_NOT_ALLOWED_AUTH_USER';
  end if;

  if not v_self.is_active then
    raise exception 'EMPLOYEE_INACTIVE';
  end if;

  if v_self.role::text not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  return query
  select
    s.id as id,
    s.id as sale_id,
    s.store_id,
    s.cash_register_id,
    cr.name as cash_register_name,
    s.created_at,
    coalesce(e.full_name, 'Unknown Employee') as employee_name,
    s.payment_method,
    s.subtotal,
    s.discount_total as discount,
    s.tax_total as tax,
    s.grand_total as total,
    s.status,
    count(*) over() as total_count
  from public.sales s
  left join public.employees e
    on e.id = s.employee_id
  left join public.cash_registers cr
    on cr.id = s.cash_register_id
  where s.store_id = p_store_id
    and (p_start_date is null or s.created_at >= p_start_date)
    and (p_end_date is null or s.created_at <= p_end_date)
    and (p_sale_id is null or s.id = p_sale_id)
    and (p_sale_id is not null or (
      (p_status is null or s.status = p_status)
      and (p_employee_id is null or s.employee_id = p_employee_id)
    ))
  order by s.created_at desc
  limit p_limit
  offset p_offset;
end;
$$;

alter function public.get_sales_history(
  uuid,
  timestamptz,
  timestamptz,
  public.sale_status,
  uuid,
  int,
  int,
  uuid
) owner to postgres;

revoke all on function public.get_sales_history(
  uuid,
  timestamptz,
  timestamptz,
  public.sale_status,
  uuid,
  int,
  int,
  uuid
) from public;

grant execute on function public.get_sales_history(
  uuid,
  timestamptz,
  timestamptz,
  public.sale_status,
  uuid,
  int,
  int,
  uuid
) to authenticated, service_role;
