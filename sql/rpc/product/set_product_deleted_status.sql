-- Canonical RPC: soft delete or restore product with actor-context validation.

drop function if exists public.set_product_deleted_status(uuid, boolean, uuid);

create or replace function public.set_product_deleted_status(
  p_product_id uuid,
  p_is_deleted boolean,
  p_employee_id uuid
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_prod public.products;
  v_new_status public.product_status;
begin
  if p_product_id is null or p_is_deleted is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_prod
  from public.products p
  where p.id = p_product_id
  limit 1;

  if not found then
    raise exception 'PRODUCT_NOT_FOUND';
  end if;

  v_ctx := public.require_rpc_actor_context(v_prod.store_id, p_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_SET_PRODUCT_ACTIVE_STATUS';
  end if;

  if v_prod.store_id is distinct from (v_ctx ->> 'store_id')::uuid then
    raise exception 'PRODUCT_STORE_MISMATCH';
  end if;

  v_new_status := case
    when p_is_deleted then 'inactive'::public.product_status
    else 'active'::public.product_status
  end;

  update public.products p
  set is_deleted = p_is_deleted,
      status = v_new_status,
      updated_at = now()
  where p.id = p_product_id
  returning *
    into v_prod;

  return json_build_object(
    'product_id', v_prod.id,
    'is_deleted', v_prod.is_deleted,
    'status', v_prod.status,
    'updated_at', v_prod.updated_at
  );
end;
$$;

revoke all on function public.set_product_deleted_status(uuid, boolean, uuid) from public;
grant execute on function public.set_product_deleted_status(uuid, boolean, uuid) to authenticated, service_role;
