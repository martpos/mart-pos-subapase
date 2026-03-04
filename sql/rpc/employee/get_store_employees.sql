-- Canonical RPC: list store employees for authenticated store user context.
-- NOTE: migration is responsible for dropping legacy overloads.

drop function if exists public.get_store_employees(uuid);

create or replace function public.get_store_employees(
  p_store_id uuid
) returns table(
  id uuid,
  internal_id text,
  full_name text,
  email text,
  role public.employee_role,
  phone_number text,
  photo text,
  is_active boolean,
  is_fired boolean,
  invitation_status public.invitation_status,
  pin_hash text,
  requieres_pin_cash_register boolean,
  created_at timestamptz
)
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
begin
  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  return query
    select
      e.id,
      e.internal_id,
      e.full_name,
      e.email,
      e.role,
      e.phone_number,
      e.photo_url as photo,
      e.is_active,
      e.is_fired,
      e.invitation_status,
      e.pin_hash,
      e.requieres_pin_cash_register,
      e.created_at
    from public.employees e
    where e.store_id = p_store_id
      and ((v_ctx ->> 'auth_actor_role') = 'owner' or e.is_active = true)
    order by e.created_at;
end;
$$;

revoke all on function public.get_store_employees(uuid) from public;
grant execute on function public.get_store_employees(uuid) to authenticated, service_role;
