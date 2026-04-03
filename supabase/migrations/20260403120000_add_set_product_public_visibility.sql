-- Add set_product_public_visibility RPC to toggle is_visible_public on products.
-- Rollback guidance:
--   1) drop function public.set_product_public_visibility(uuid, boolean, uuid);

begin;

create or replace function public.set_product_public_visibility(
  p_product_id   uuid,
  p_visible      boolean,
  p_employee_id  uuid
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx  jsonb;
  v_prod public.products;
begin
  if p_product_id is null or p_visible is null or p_employee_id is null then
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
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  if v_prod.store_id is distinct from (v_ctx ->> 'store_id')::uuid then
    raise exception 'PRODUCT_STORE_MISMATCH';
  end if;

  if v_prod.is_deleted then
    raise exception 'PRODUCT_DELETED';
  end if;

  if v_prod.is_visible_public = p_visible then
    return json_build_object(
      'product_id',        v_prod.id,
      'is_visible_public', v_prod.is_visible_public,
      'updated_at',        v_prod.updated_at
    );
  end if;

  update public.products
     set is_visible_public = p_visible
   where id = p_product_id
  returning * into v_prod;

  return json_build_object(
    'product_id',        v_prod.id,
    'is_visible_public', v_prod.is_visible_public,
    'updated_at',        v_prod.updated_at
  );
end;
$$;

revoke all on function public.set_product_public_visibility(uuid, boolean, uuid) from public;
grant execute on function public.set_product_public_visibility(uuid, boolean, uuid) to authenticated, service_role;

commit;
