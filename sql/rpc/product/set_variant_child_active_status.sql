-- Canonical RPC: activate/deactivate one variant child without soft-deleting it.
-- This lets admin UIs temporarily disable a child variant while preserving it
-- as part of the variant group.

drop function if exists public.set_variant_child_active_status_secure(uuid, uuid, boolean, uuid);

create or replace function public.set_variant_child_active_status_secure(
  p_product_id  uuid,
  p_child_id    uuid,
  p_active      boolean,
  p_employee_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = 'public', 'app', 'extensions', 'pg_temp'
as $$
declare
  v_ctx    jsonb;
  v_parent public.products;
  v_child  public.products;
begin
  if p_product_id is null or p_child_id is null or p_active is null or p_employee_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_parent
  from public.products p
  where p.id = p_product_id
  limit 1;

  if not found then raise exception 'PRODUCT_NOT_FOUND'; end if;
  if v_parent.is_deleted then raise exception 'PRODUCT_DELETED'; end if;
  if v_parent.product_kind <> 'variant' then raise exception 'PRODUCT_KIND_MISMATCH'; end if;

  v_ctx := public.require_rpc_actor_context(v_parent.store_id, p_employee_id);
  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_EMPLOYEE_ROLE_UPDATE_VARIANT_PRODUCT';
  end if;

  select *
    into v_child
  from public.products c
  where c.id = p_child_id
    and c.parent_product_id = p_product_id
    and c.product_kind = 'variant_child'
  limit 1;

  if not found then raise exception 'VARIANT_NOT_FOUND'; end if;
  if v_child.is_deleted then raise exception 'PRODUCT_DELETED'; end if;

  update public.products
     set status = case when p_active then 'active'::public.product_status else 'inactive'::public.product_status end,
         updated_at = now()
   where id = p_child_id
   returning * into v_child;

  return jsonb_build_object(
    'product_id', v_parent.id,
    'child_id', v_child.id,
    'status', v_child.status,
    'is_deleted', v_child.is_deleted,
    'updated_at', v_child.updated_at
  );
end;
$$;

revoke all on function public.set_variant_child_active_status_secure(uuid, uuid, boolean, uuid) from public;
grant execute on function public.set_variant_child_active_status_secure(uuid, uuid, boolean, uuid) to authenticated, service_role;
