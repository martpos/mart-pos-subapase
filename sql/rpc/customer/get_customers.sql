-- Canonical RPC: list customers with actor-context validation.

drop function if exists public.get_customers(
  uuid,
  public.fiscal_env,
  text,
  boolean,
  integer,
  integer,
  uuid
);

create or replace function public.get_customers(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_search text default null,
  p_is_active boolean default null,
  p_limit integer default 20,
  p_offset integer default 0,
  p_actor_employee_id uuid default null
) returns table(
  id uuid,
  store_id uuid,
  business_id uuid,
  environment public.fiscal_env,
  country_code text,
  full_name text,
  legal_name text,
  phone text,
  billing_phone text,
  email text,
  billing_email text,
  tax_id text,
  country_fiscal_data jsonb,
  address text,
  notes text,
  is_active boolean,
  is_fiscal_complete boolean,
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
begin
  if p_store_id is null or p_environment is null or p_actor_employee_id is null then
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

  return query
  select
    c.id,
    c.store_id,
    c.business_id,
    c.environment,
    c.country_code,
    c.full_name,
    c.legal_name,
    c.phone,
    c.billing_phone,
    c.email,
    c.billing_email,
    c.tax_id,
    c.country_fiscal_data,
    c.address,
    c.notes,
    c.is_active,
    c.is_fiscal_complete,
    c.created_at,
    c.updated_at,
    count(*) over() as total_count
  from public.customers c
  where c.store_id = p_store_id
    and c.environment = p_environment
    and (p_is_active is null or c.is_active = p_is_active)
    and (
      p_search is null
      or (
        c.full_name ilike '%' || btrim(p_search) || '%'
        or coalesce(c.legal_name, '') ilike '%' || btrim(p_search) || '%'
        or c.phone ilike '%' || btrim(p_search) || '%'
        or coalesce(c.billing_phone, '') ilike '%' || btrim(p_search) || '%'
        or coalesce(c.email, '') ilike '%' || btrim(p_search) || '%'
        or coalesce(c.billing_email, '') ilike '%' || btrim(p_search) || '%'
        or coalesce(c.tax_id, '') ilike '%' || btrim(p_search) || '%'
      )
    )
  order by c.created_at desc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_customers(
  uuid,
  public.fiscal_env,
  text,
  boolean,
  integer,
  integer,
  uuid
) from public;

grant execute on function public.get_customers(
  uuid,
  public.fiscal_env,
  text,
  boolean,
  integer,
  integer,
  uuid
) to authenticated, service_role;
