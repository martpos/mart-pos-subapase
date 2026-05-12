-- Canonical RPC: fiscal invoice overview by store/environment.

drop function if exists public.get_fiscal_overview(uuid, public.fiscal_env, uuid);

create or replace function public.get_fiscal_overview(
  p_store_id          uuid,
  p_environment       public.fiscal_env,
  p_actor_employee_id uuid
) returns table(
  total_invoices        bigint,
  validated_invoices    bigint,
  failed_invoices       bigint,
  pending_invoices      bigint,
  last_invoice_at       timestamptz,
  total_billed_amount   numeric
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

  set local row_security = off;

  v_ctx := public.require_rpc_actor_context(p_store_id, p_actor_employee_id);

  if coalesce(v_ctx ->> 'target_employee_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  return query
  select
    count(*)::bigint                                                                    as total_invoices,
    count(*) filter (where ei.status = 'validated')::bigint                             as validated_invoices,
    count(*) filter (where ei.status in ('failed', 'rejected', 'cancelled'))::bigint    as failed_invoices,
    count(*) filter (where ei.status in ('draft', 'queued', 'submitted'))::bigint       as pending_invoices,
    max(ei.created_at)                                                                   as last_invoice_at,
    coalesce(sum(s.grand_total) filter (where ei.status = 'validated'), 0)              as total_billed_amount
  from public.electronic_invoices ei
  left join public.sales s
    on s.id = ei.sale_id
  where ei.store_id = p_store_id
    and ei.environment = p_environment;
end;
$$;

revoke all on function public.get_fiscal_overview(uuid, public.fiscal_env, uuid) from public;
grant execute on function public.get_fiscal_overview(uuid, public.fiscal_env, uuid) to authenticated, service_role;
