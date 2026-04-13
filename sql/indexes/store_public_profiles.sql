-- Canonical indexes: public store profiles.

create index if not exists idx_store_public_profiles_is_public
  on public.store_public_profiles(is_public);

create index if not exists idx_store_public_profiles_verification_status
  on public.store_public_profiles(verification_status);
