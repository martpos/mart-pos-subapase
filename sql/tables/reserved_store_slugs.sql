-- Canonical table definition: slugs reserved/blocked from public store profiles.

create table if not exists public.reserved_store_slugs (
  slug        text        primary key,
  reason      text,
  created_at  timestamptz not null default now(),

  constraint reserved_store_slugs_slug_len_check
    check (char_length(slug) between 3 and 60),

  constraint reserved_store_slugs_slug_format_check
    check (slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$')
);

-- RLS

alter table public.reserved_store_slugs enable row level security;

drop policy if exists authenticated_read_reserved_store_slugs on public.reserved_store_slugs;
create policy authenticated_read_reserved_store_slugs
on public.reserved_store_slugs
for select
to authenticated
using (true);

drop policy if exists service_role_manage_reserved_store_slugs on public.reserved_store_slugs;
create policy service_role_manage_reserved_store_slugs
on public.reserved_store_slugs
for all
to service_role
using (true)
with check (true);
