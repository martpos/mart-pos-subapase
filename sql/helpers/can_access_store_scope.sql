-- Canonical helper: shared RLS predicate for tenant store access.

drop function if exists public.can_access_store_scope(uuid);

create or replace function public.can_access_store_scope(
  p_store_id uuid
) returns boolean
language sql
stable
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
  select exists (
    select 1
    from public.stores s
    where s.id = p_store_id
      and (
        exists (
          select 1
          from public.business b
          where b.id = s.business_id
            and b.auth_user_id = auth.uid()
        )
        or exists (
          select 1
          from public.employees e
          where e.store_id = s.id
            and e.auth_user_id = auth.uid()
            and e.is_active = true
            and e.is_fired = false
            and coalesce(e.invitation_status::text, 'pending') = 'accepted'
        )
      )
  );
$$;

revoke all on function public.can_access_store_scope(uuid) from public;
grant execute on function public.can_access_store_scope(uuid) to authenticated, service_role;
