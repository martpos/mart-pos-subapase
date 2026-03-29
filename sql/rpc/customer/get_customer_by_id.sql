-- Canonical RPC: fetch customer by id with actor-context validation.

drop function if exists public.get_customer_by_id(uuid, uuid);

create or replace function public.get_customer_by_id(
  p_customer_id uuid,
  p_actor_employee_id uuid
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_customer public.customers;
begin
  if p_customer_id is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_customer
  from public.customers c
  where c.id = p_customer_id
  limit 1;

  if not found then
    raise exception 'CUSTOMER_NOT_FOUND';
  end if;

  v_ctx := public.require_rpc_actor_context(v_customer.store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  return json_build_object(
    'id', v_customer.id,
    'store_id', v_customer.store_id,
    'business_id', v_customer.business_id,
    'country_code', v_customer.country_code,
    'full_name', v_customer.full_name,
    'legal_name', v_customer.legal_name,
    'trade_name', v_customer.trade_name,
    'phone', v_customer.phone,
    'billing_phone', v_customer.billing_phone,
    'email', v_customer.email,
    'billing_email', v_customer.billing_email,
    'tax_id', v_customer.tax_id,
    'country_fiscal_data', v_customer.country_fiscal_data,
    'document_type_code', v_customer.document_type_code,
    'document_number', v_customer.document_number,
    'dv', v_customer.dv,
    'municipality_id', v_customer.municipality_id,
    'organization_type_id', v_customer.organization_type_id,
    'tribute_id', v_customer.tribute_id,
    'fiscal_responsibilities', v_customer.fiscal_responsibilities,
    'is_fiscal_complete', v_customer.is_fiscal_complete,
    'address', v_customer.address,
    'notes', v_customer.notes,
    'is_active', v_customer.is_active,
    'created_at', v_customer.created_at,
    'updated_at', v_customer.updated_at
  );
end;
$$;

revoke all on function public.get_customer_by_id(uuid, uuid) from public;
grant execute on function public.get_customer_by_id(uuid, uuid) to authenticated, service_role;
