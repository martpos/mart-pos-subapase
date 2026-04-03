-- Canonical table definition: verification process history per store.

create table if not exists public.store_verifications (
  id                       uuid        primary key default extensions.uuid_generate_v4(),

  store_id                 uuid        not null
    references public.stores(id) on delete cascade,

  profile_store_id         uuid
    references public.store_public_profiles(store_id) on delete set null,

  status                   text        not null default 'pending',
  verification_type        text        not null default 'business_identity',
  method                   text        not null default 'manual',

  provider                 text,
  provider_reference       text,
  provider_payload         jsonb       not null default '{}'::jsonb,

  legal_name               text,
  trade_name               text,
  tax_id                   text,
  country_code             text        not null default 'CO',
  jurisdiction             text,
  city                     text,

  account_control_status   text        not null default 'unknown',
  business_exists_status   text        not null default 'unknown',

  submitted_at             timestamptz not null default now(),
  reviewed_at              timestamptz,
  approved_at              timestamptz,
  rejected_at              timestamptz,
  expires_at               timestamptz,

  reviewed_by              uuid,
  rejection_reason         text,
  internal_notes           text,
  evidence                 jsonb       not null default '[]'::jsonb,

  created_at               timestamptz not null default now(),
  updated_at               timestamptz not null default now(),

  constraint store_verifications_status_check
    check (status in ('pending','under_review','approved','rejected','expired','canceled')),

  constraint store_verifications_type_check
    check (verification_type in (
      'business_identity','document_review','registry_lookup',
      'account_control','brand_risk_review'
    )),

  constraint store_verifications_method_check
    check (method in ('manual','semi_automatic','automatic')),

  constraint store_verifications_account_control_status_check
    check (account_control_status in ('unknown','unverified','partial','verified','rejected')),

  constraint store_verifications_business_exists_status_check
    check (business_exists_status in ('unknown','not_found','matched','verified','rejected'))
);

create index if not exists idx_store_verifications_store_id
  on public.store_verifications(store_id);

create index if not exists idx_store_verifications_status
  on public.store_verifications(status);

create index if not exists idx_store_verifications_tax_id
  on public.store_verifications(tax_id);

create index if not exists idx_store_verifications_submitted_at
  on public.store_verifications(submitted_at desc);

create trigger tg_touch_store_verifications
  before update on public.store_verifications
  for each row execute function app.touch_updated_at();
