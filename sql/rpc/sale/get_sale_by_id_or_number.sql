-- Canonical RPC: get sale detail by sale id or sale number (invoice_id) with actor-context validation.

drop function if exists public.get_sale_by_id_or_number(uuid, public.fiscal_env, uuid, bigint, uuid);

create or replace function public.get_sale_by_id_or_number(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_sale_id uuid default null,
  p_sale_number bigint default null,
  p_actor_employee_id uuid default null
) returns json
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_sale record;
  v_items jsonb;
  v_fiscal jsonb;
  v_has_electronic_invoice boolean := false;
begin
  if p_store_id is null or p_environment is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_sale_id is null and p_sale_number is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select
    s.id,
    s.invoice_id as sale_number,
    s.store_id,
    s.cash_register_id,
    cr.name as cash_register_name,
    s.cash_session_id,
    s.employee_id,
    coalesce(e.full_name, 'Unknown Employee') as employee_name,
    s.customer_id,
    c.full_name as customer_name,
    s.status,
    s.payment_method,
    s.payment_amount,
    s.money_received,
    s.change_amount,
    s.subtotal,
    s.discount_total,
    s.tax_total,
    s.grand_total,
    s.currency_code,
    s.sale_timezone,
    s.is_refund,
    s.is_offline,
    s.notes,
    s.sale_date,
    s.created_at,
    s.updated_at
  into v_sale
  from public.sales s
  left join public.employees e on e.id = s.employee_id
  left join public.customers c
    on c.id = s.customer_id
   and c.environment = p_environment
  left join public.cash_registers cr on cr.id = s.cash_register_id
  where s.store_id = p_store_id
    and s.environment = p_environment
    and (
      (p_sale_id is not null and s.id = p_sale_id)
      or (p_sale_number is not null and s.invoice_id = p_sale_number)
    )
  order by s.created_at desc
  limit 1;

  if not found then
    return json_build_object('found', false);
  end if;

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'id', si.id,
        'product_id', si.product_id,
        'employee_id', si.employee_id,
        'name', si.name,
        'quantity', si.quantity,
        'measure_unit_code', si.measure_unit_code,
        'sale_unit_label', si.sale_unit_label,
        'product_kind', si.product_kind,
        'unit_price', si.unit_price,
        'discount_amount', si.discount_amount,
        'tax_amount', si.tax_amount,
        'line_total', ((si.quantity * si.unit_price) - si.discount_amount + si.tax_amount),
        'created_at', si.created_at
      )
      order by si.created_at asc, si.id asc
    ),
    '[]'::jsonb
  )
  into v_items
  from public.sale_items si
  where si.sale_id = v_sale.id
    and si.environment = p_environment;

  select jsonb_build_object(
    'electronic_invoice_id', ei.id,
    'status', ei.status,
    'reference_code', ei.reference_code,
    'invoice_number', ei.invoice_number,
    'fiscal_uid', ei.fiscal_uid,
    'created_at', ei.created_at,
    'validated_at', ei.validated_at
  )
  into v_fiscal
  from public.electronic_invoices ei
  where ei.sale_id = v_sale.id
    and ei.environment = p_environment
  limit 1;
  v_has_electronic_invoice := found;

  return json_build_object(
    'found', true,
    'has_electronic_invoice', v_has_electronic_invoice,
    'sale', jsonb_build_object(
      'id', v_sale.id,
      'sale_number', v_sale.sale_number,
      'store_id', v_sale.store_id,
      'cash_register_id', v_sale.cash_register_id,
      'cash_register_name', v_sale.cash_register_name,
      'cash_session_id', v_sale.cash_session_id,
      'employee_id', v_sale.employee_id,
      'employee_name', v_sale.employee_name,
      'customer_id', v_sale.customer_id,
      'customer_name', v_sale.customer_name,
      'status', v_sale.status,
      'payment_method', v_sale.payment_method,
      'payment_amount', v_sale.payment_amount,
      'money_received', v_sale.money_received,
      'change_amount', v_sale.change_amount,
      'subtotal', v_sale.subtotal,
      'discount_total', v_sale.discount_total,
      'tax_total', v_sale.tax_total,
      'grand_total', v_sale.grand_total,
      'currency_code', v_sale.currency_code,
      'sale_timezone', v_sale.sale_timezone,
      'is_refund', v_sale.is_refund,
      'is_offline', v_sale.is_offline,
      'notes', v_sale.notes,
      'sale_date', v_sale.sale_date,
      'created_at', v_sale.created_at,
      'updated_at', v_sale.updated_at
    ),
    'items', v_items,
    'fiscal', coalesce(v_fiscal, '{}'::jsonb)
  );
end;
$$;

revoke all on function public.get_sale_by_id_or_number(uuid, public.fiscal_env, uuid, bigint, uuid) from public;
grant execute on function public.get_sale_by_id_or_number(uuid, public.fiscal_env, uuid, bigint, uuid) to authenticated, service_role;
