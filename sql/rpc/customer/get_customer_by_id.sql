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
  v_is_cashier boolean := false;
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

  v_is_cashier := coalesce(v_ctx ->> 'target_employee_role', '') = 'cashier';

  return json_build_object(
    'id', v_customer.id,
    'store_id', v_customer.store_id,
    'business_id', v_customer.business_id,
    'full_name', v_customer.full_name,
    'phone', case
      when v_is_cashier then
        case
          when v_customer.phone is null then null
          when length(v_customer.phone) <= 4 then repeat('*', length(v_customer.phone))
          else left(v_customer.phone, 3) || repeat('*', greatest(length(v_customer.phone) - 7, 4)) || right(v_customer.phone, 4)
        end
      else v_customer.phone
    end,
    'email', case
      when v_is_cashier then
        case
          when v_customer.email is null then null
          when position('@' in v_customer.email) = 0 then repeat('*', greatest(length(v_customer.email), 4))
          else
            left(split_part(v_customer.email, '@', 1), 1)
            || repeat('*', greatest(length(split_part(v_customer.email, '@', 1)) - 1, 2))
            || '@'
            || left(split_part(v_customer.email, '@', 2), 1)
            || repeat('*', greatest(length(split_part(v_customer.email, '@', 2)) - 1, 2))
        end
      else v_customer.email
    end,
    'document_id', case
      when v_is_cashier then
        case
          when v_customer.document_id is null then null
          when length(v_customer.document_id) <= 4 then repeat('*', length(v_customer.document_id))
          else left(v_customer.document_id, 2) || repeat('*', greatest(length(v_customer.document_id) - 4, 4)) || right(v_customer.document_id, 2)
        end
      else v_customer.document_id
    end,
    'address', case
      when v_is_cashier then
        case
          when v_customer.address is null then null
          when length(v_customer.address) <= 6 then repeat('*', length(v_customer.address))
          else left(v_customer.address, 6) || repeat('*', greatest(length(v_customer.address) - 6, 4))
        end
      else v_customer.address
    end,
    'notes', case
      when v_is_cashier then null
      else v_customer.notes
    end,
    'is_active', v_customer.is_active,
    'created_at', v_customer.created_at,
    'updated_at', v_customer.updated_at
  );
end;
$$;

revoke all on function public.get_customer_by_id(uuid, uuid) from public;
grant execute on function public.get_customer_by_id(uuid, uuid) to authenticated, service_role;
