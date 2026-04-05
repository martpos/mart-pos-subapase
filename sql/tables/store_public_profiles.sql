-- Canonical table definition: public business page configuration per store.

create table if not exists public.store_public_profiles (
  store_id                 uuid        primary key
    references public.stores(id) on delete cascade,

  slug                     text        not null unique,
  is_public                boolean     not null default false,

  description              text,

  public_phone             text,
  public_email             text,
  whatsapp_url             text,
  website_url              text,

  show_address             boolean     not null default true,
  business_type            text,

  -- verification summary (written by internal flows, not by the store owner)
  is_verified              boolean     not null default false,
  verification_status      text        not null default 'unverified',
  verification_method      text,
  verified_at              timestamptz,
  verification_expires_at  timestamptz,

  slug_changed_at          timestamptz,

  created_at               timestamptz not null default now(),
  updated_at               timestamptz not null default now(),

  constraint store_public_profiles_slug_len_check
    check (char_length(slug) between 3 and 60),

  constraint store_public_profiles_slug_format_check
    check (slug ~ '^[a-z0-9]+(?:-[a-z0-9]+)*$'),

  constraint store_public_profiles_verification_status_check
    check (verification_status in (
      'unverified', 'pending', 'under_review', 'registry_checked',
      'document_verified', 'verified', 'rejected', 'expired'
    ))
);

create index if not exists idx_store_public_profiles_is_public
  on public.store_public_profiles(is_public);

create index if not exists idx_store_public_profiles_verification_status
  on public.store_public_profiles(verification_status);

create trigger tg_touch_store_public_profiles
  before update on public.store_public_profiles
  for each row execute function app.touch_updated_at();
