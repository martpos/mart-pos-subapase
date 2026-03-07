-- Mask sensitive customer fields for cashier role in read RPCs.

create or replace function public.get_customers(
  p_store_id uuid,
  p_search text default null,
  p_is_active boolean default null,
  p_limit integer default 20,
  p_offset integer default 0,
  p_actor_employee_id uuid default null
) returns table(
  id uuid,
  store_id uuid,
  business_id uuid,
  full_name text,
  phone text,
  email text,
  document_id text,
  address text,
  notes text,
  is_active boolean,
  created_at timestamptz,
  updated_at timestamptz,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_is_cashier boolean := false;
begin
  if p_store_id is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if coalesce(p_limit, 0) <= 0 or coalesce(p_offset, -1) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  v_is_cashier := coalesce(v_ctx ->> 'target_employee_role', '') = 'cashier';

  return query
  select
    c.id,
    c.store_id,
    c.business_id,
    c.full_name,
    case
      when v_is_cashier then
        case
          when c.phone is null then null
          when length(c.phone) <= 4 then repeat('*', length(c.phone))
          else left(c.phone, 3) || repeat('*', greatest(length(c.phone) - 7, 4)) || right(c.phone, 4)
        end
      else c.phone
    end as phone,
    case
      when v_is_cashier then
        case
          when c.email is null then null
          when position('@' in c.email) = 0 then repeat('*', greatest(length(c.email), 4))
          else
            left(split_part(c.email, '@', 1), 1)
            || repeat('*', greatest(length(split_part(c.email, '@', 1)) - 1, 2))
            || '@'
            || left(split_part(c.email, '@', 2), 1)
            || repeat('*', greatest(length(split_part(c.email, '@', 2)) - 1, 2))
        end
      else c.email
    end as email,
    case
      when v_is_cashier then
        case
          when c.document_id is null then null
          when length(c.document_id) <= 4 then repeat('*', length(c.document_id))
          else left(c.document_id, 2) || repeat('*', greatest(length(c.document_id) - 4, 4)) || right(c.document_id, 2)
        end
      else c.document_id
    end as document_id,
    case
      when v_is_cashier then
        case
          when c.address is null then null
          when length(c.address) <= 6 then repeat('*', length(c.address))
          else left(c.address, 6) || repeat('*', greatest(length(c.address) - 6, 4))
        end
      else c.address
    end as address,
    case
      when v_is_cashier then null
      else c.notes
    end as notes,
    c.is_active,
    c.created_at,
    c.updated_at,
    count(*) over() as total_count
  from public.customers c
  where c.store_id = p_store_id
    and (p_is_active is null or c.is_active = p_is_active)
    and (
      p_search is null
      or (
        c.full_name ilike '%' || btrim(p_search) || '%'
        or c.phone ilike '%' || btrim(p_search) || '%'
        or coalesce(c.email, '') ilike '%' || btrim(p_search) || '%'
        or coalesce(c.document_id, '') ilike '%' || btrim(p_search) || '%'
      )
    )
  order by c.created_at desc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_customers(
  uuid,
  text,
  boolean,
  integer,
  integer,
  uuid
) from public;

grant execute on function public.get_customers(
  uuid,
  text,
  boolean,
  integer,
  integer,
  uuid
) to authenticated, service_role;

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
