-- Canonical indexes: store verifications.

create index if not exists idx_store_verifications_store_id
  on public.store_verifications(store_id);

create index if not exists idx_store_verifications_status
  on public.store_verifications(status);

create index if not exists idx_store_verifications_tax_id
  on public.store_verifications(tax_id);

create index if not exists idx_store_verifications_submitted_at
  on public.store_verifications(submitted_at desc);
