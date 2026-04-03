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
