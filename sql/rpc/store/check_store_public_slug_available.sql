-- Canonical RPC: check if a slug is available for a public store profile.
-- Public — no auth required. Pass p_store_id to exclude the current store (edit case).

drop function if exists public.check_store_public_slug_available(text, uuid);

create or replace function public.check_store_public_slug_available(
  p_slug      text,
  p_store_id  uuid default null
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_slug text := lower(btrim(p_slug));
begin
  if nullif(v_slug, '') is null then
    raise exception 'BAD_REQUEST';
  end if;

  if char_length(v_slug) < 3 or char_length(v_slug) > 60 then
    return json_build_object('available', false, 'reason', 'INVALID_LENGTH');
  end if;

  if v_slug !~ '^[a-z0-9]+(?:-[a-z0-9]+)*$' then
    return json_build_object('available', false, 'reason', 'INVALID_FORMAT');
  end if;

  set local row_security = off;

  if exists (
    select 1 from public.reserved_store_slugs where slug = v_slug
  ) then
    return json_build_object('available', false, 'reason', 'RESERVED');
  end if;

  if exists (
    select 1 from public.store_public_profiles
    where slug = v_slug
      and (p_store_id is null or store_id <> p_store_id)
  ) then
    return json_build_object('available', false, 'reason', 'TAKEN');
  end if;

  return json_build_object('available', true, 'reason', null);
end;
$$;

revoke all on function public.check_store_public_slug_available(text, uuid) from public;
grant execute on function public.check_store_public_slug_available(text, uuid) to anon, authenticated, service_role;
