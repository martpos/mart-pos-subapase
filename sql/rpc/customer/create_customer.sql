-- Canonical RPC: create customer with mandatory actor-context validation.

drop function if exists public.create_customer(
  uuid,
  text,
  text,
  text,
  text,
  text,
  text,
  uuid
);

create or replace function public.create_customer(
  p_store_id uuid,
  p_full_name text,
  p_phone text,
  p_email text default null,
  p_document_id text default null,
  p_address text default null,
  p_notes text default null,
  p_actor_employee_id uuid default null
) returns public.customers
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_store public.stores;
  v_new public.customers;
begin
  if p_store_id is null or p_actor_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_full_name is null or btrim(p_full_name) = '' then
    raise exception 'CUSTOMER_NAME_REQUIRED';
  end if;

  if p_phone is null or btrim(p_phone) = '' then
    raise exception 'CUSTOMER_PHONE_REQUIRED';
  end if;

  set local row_security = off;

  select *
    into v_store
  from public.stores s
  where s.id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  if v_store.is_active is distinct from true then
    raise exception 'STORE_INACTIVE';
  end if;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin', 'cashier') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  insert into public.customers (
    store_id,
    business_id,
    full_name,
    legal_name,
    phone,
    billing_phone,
    email,
    billing_email,
    document_number,
    document_id,
    address,
    notes,
    is_active,
    created_by_employee_id,
    updated_by_employee_id
  )
  values (
    p_store_id,
    v_store.business_id,
    btrim(p_full_name),
    btrim(p_full_name),
    btrim(p_phone),
    btrim(p_phone),
    nullif(btrim(p_email), ''),
    nullif(btrim(p_email), ''),
    nullif(btrim(p_document_id), ''),
    nullif(btrim(p_document_id), ''),
    nullif(btrim(p_address), ''),
    nullif(btrim(p_notes), ''),
    true,
    (v_ctx ->> 'target_employee_id')::uuid,
    (v_ctx ->> 'target_employee_id')::uuid
  )
  returning *
    into v_new;

  return v_new;
exception
  when unique_violation then
    if p_email is not null and btrim(p_email) <> '' then
      raise exception 'CUSTOMER_ALREADY_EXISTS_EMAIL';
    end if;
    raise exception 'CUSTOMER_ALREADY_EXISTS_PHONE';
end;
$$;

revoke all on function public.create_customer(
  uuid,
  text,
  text,
  text,
  text,
  text,
  text,
  uuid
) from public;

grant execute on function public.create_customer(
  uuid,
  text,
  text,
  text,
  text,
  text,
  text,
  uuid
) to authenticated, service_role;
