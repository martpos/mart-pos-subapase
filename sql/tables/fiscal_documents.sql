-- Canonical table definitions: Colombia fiscal module for Factus integration.

create table if not exists public.store_fiscal_profiles (
  id uuid primary key default extensions.uuid_generate_v4(),
  store_id uuid not null,
  provider public.fiscal_provider not null default 'factus',
  country_code text not null default 'CO',
  environment public.fiscal_env not null default 'sandbox',
  legal_name text not null,
  commercial_name text,
  nit text not null,
  dv text,
  email text,
  phone text,
  address text not null,
  municipality_id integer not null,
  tribute_id integer not null,
  organization_type_id integer not null,
  identification_document_id integer not null,
  responsibilities jsonb not null default '[]'::jsonb,
  enabled boolean not null default true,
  sandbox_enabled boolean not null default true,
  production_enabled boolean not null default false,
  settings jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint store_fiscal_profiles_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade,
  constraint store_fiscal_profiles_store_provider_environment_key
    unique (store_id, provider, environment)
);

create index if not exists idx_store_fiscal_profiles_store_id
  on public.store_fiscal_profiles(store_id);

create index if not exists idx_store_fiscal_profiles_store_provider_environment
  on public.store_fiscal_profiles(store_id, provider, environment);

create table if not exists public.store_numbering_ranges (
  id uuid primary key default extensions.uuid_generate_v4(),
  store_id uuid not null,
  provider public.fiscal_provider not null default 'factus',
  environment public.fiscal_env not null,
  provider_numbering_range_id bigint,
  factus_numbering_range_id bigint not null,
  document_type_code text not null,
  prefix text,
  from_number bigint,
  to_number bigint,
  current_number bigint,
  resolution_number text,
  technical_key text,
  valid_from date,
  valid_until date,
  is_active boolean not null default true,
  raw_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint store_numbering_ranges_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade,
  constraint store_numbering_ranges_store_provider_env_range_key
    unique (store_id, provider, environment, factus_numbering_range_id)
);

create index if not exists idx_store_numbering_ranges_store_doc
  on public.store_numbering_ranges(store_id, provider, environment, document_type_code, is_active);

create index if not exists idx_store_numbering_ranges_provider_range
  on public.store_numbering_ranges(store_id, provider, environment, provider_numbering_range_id);

create table if not exists public.electronic_invoices (
  id uuid primary key default extensions.uuid_generate_v4(),
  store_id uuid not null,
  sale_id uuid not null unique,
  sale_number bigint,
  provider public.fiscal_provider not null default 'factus',
  environment public.fiscal_env not null,
  provider_document_id bigint,
  provider_numbering_range_id bigint,
  status public.fiscal_doc_status not null default 'draft',
  factus_bill_id bigint,
  numbering_range_id bigint,
  document_code text not null default '01',
  operation_type text not null default '10',
  reference_code text not null,
  invoice_number text,
  cufe text,
  payment_form text,
  payment_due_date date,
  payment_method_code text,
  issue_date date,
  validated_at timestamptz,
  last_attempt_at timestamptz,
  attempt_count integer not null default 0,
  customer_snapshot jsonb not null,
  company_snapshot jsonb not null,
  totals_snapshot jsonb not null default '{}'::jsonb,
  sale_snapshot jsonb not null default '{}'::jsonb,
  request_payload jsonb,
  response_payload jsonb,
  pdf_url text,
  xml_url text,
  dian_status text,
  error_code text,
  error_message text,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint electronic_invoices_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade,
  constraint electronic_invoices_sale_id_fkey
    foreign key (sale_id) references public.sales(id) on delete restrict,
  constraint electronic_invoices_store_env_reference_key
    unique (store_id, environment, reference_code)
);

create index if not exists idx_electronic_invoices_store_status
  on public.electronic_invoices(store_id, status, created_at desc);

create index if not exists idx_electronic_invoices_factus_bill_id
  on public.electronic_invoices(factus_bill_id);

create index if not exists idx_electronic_invoices_provider_document_id
  on public.electronic_invoices(provider_document_id);

create index if not exists idx_electronic_invoices_invoice_number
  on public.electronic_invoices(invoice_number);

create index if not exists idx_electronic_invoices_store_sale_number
  on public.electronic_invoices(store_id, sale_number);

create table if not exists public.electronic_invoice_items (
  id uuid primary key default extensions.uuid_generate_v4(),
  electronic_invoice_id uuid not null,
  sale_item_id uuid,
  product_id uuid,
  line_index integer not null,
  quantity numeric(14,4) not null,
  unit_measure_id integer not null,
  price numeric(14,4) not null,
  discount_rate numeric(8,4) not null default 0,
  discount_amount numeric(14,4) not null default 0,
  tax_rate numeric(8,4) not null default 0,
  tax_amount numeric(14,4) not null default 0,
  line_extension_amount numeric(14,4) not null default 0,
  total_amount numeric(14,4) not null default 0,
  description text not null,
  code_reference text not null,
  standard_code_id integer not null default 1,
  standard_code text,
  is_excluded boolean not null default false,
  tribute_id integer not null default 21,
  withholding_taxes jsonb not null default '[]'::jsonb,
  raw_payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  constraint electronic_invoice_items_invoice_id_fkey
    foreign key (electronic_invoice_id) references public.electronic_invoices(id) on delete cascade,
  constraint electronic_invoice_items_sale_item_id_fkey
    foreign key (sale_item_id) references public.sale_items(id) on delete set null,
  constraint electronic_invoice_items_product_id_fkey
    foreign key (product_id) references public.products(id) on delete set null,
  constraint electronic_invoice_items_invoice_line_key
    unique (electronic_invoice_id, line_index)
);

create index if not exists idx_electronic_invoice_items_invoice_id
  on public.electronic_invoice_items(electronic_invoice_id);

create table if not exists public.electronic_invoice_events (
  id uuid primary key default extensions.uuid_generate_v4(),
  electronic_invoice_id uuid not null,
  event_type text not null,
  status_before public.fiscal_doc_status,
  status_after public.fiscal_doc_status,
  request_payload jsonb,
  response_payload jsonb,
  message text,
  created_at timestamptz not null default now(),
  constraint electronic_invoice_events_invoice_id_fkey
    foreign key (electronic_invoice_id) references public.electronic_invoices(id) on delete cascade
);

create index if not exists idx_electronic_invoice_events_invoice_id
  on public.electronic_invoice_events(electronic_invoice_id, created_at desc);

create table if not exists public.electronic_credit_notes (
  id uuid primary key default extensions.uuid_generate_v4(),
  store_id uuid not null,
  electronic_invoice_id uuid not null,
  provider public.fiscal_provider not null default 'factus',
  environment public.fiscal_env not null,
  provider_credit_note_id bigint,
  provider_numbering_range_id bigint,
  provider_parent_document_id bigint,
  status public.fiscal_doc_status not null default 'draft',
  factus_credit_note_id bigint,
  numbering_range_id bigint,
  correction_concept_code text not null,
  customization_id text not null default '20',
  bill_id bigint,
  reference_code text not null,
  credit_note_number text,
  cude text,
  payment_method_code text,
  issue_date date,
  validated_at timestamptz,
  last_attempt_at timestamptz,
  attempt_count integer not null default 0,
  customer_snapshot jsonb not null,
  company_snapshot jsonb not null,
  totals_snapshot jsonb not null default '{}'::jsonb,
  request_payload jsonb,
  response_payload jsonb,
  pdf_url text,
  xml_url text,
  error_code text,
  error_message text,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint electronic_credit_notes_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade,
  constraint electronic_credit_notes_invoice_id_fkey
    foreign key (electronic_invoice_id) references public.electronic_invoices(id) on delete restrict,
  constraint electronic_credit_notes_store_env_reference_key
    unique (store_id, environment, reference_code)
);

create index if not exists idx_electronic_credit_notes_invoice_id
  on public.electronic_credit_notes(electronic_invoice_id);

create index if not exists idx_electronic_credit_notes_provider_credit_note_id
  on public.electronic_credit_notes(provider_credit_note_id);

create table if not exists public.electronic_credit_note_items (
  id uuid primary key default extensions.uuid_generate_v4(),
  electronic_credit_note_id uuid not null,
  electronic_invoice_item_id uuid,
  line_index integer not null,
  quantity numeric(14,4) not null,
  unit_measure_id integer not null,
  price numeric(14,4) not null,
  discount_rate numeric(8,4) not null default 0,
  discount_amount numeric(14,4) not null default 0,
  tax_rate numeric(8,4) not null default 0,
  tax_amount numeric(14,4) not null default 0,
  total_amount numeric(14,4) not null default 0,
  description text not null,
  code_reference text not null,
  standard_code_id integer not null default 1,
  standard_code text,
  is_excluded boolean not null default false,
  tribute_id integer not null default 21,
  withholding_taxes jsonb not null default '[]'::jsonb,
  raw_payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  constraint electronic_credit_note_items_credit_note_id_fkey
    foreign key (electronic_credit_note_id) references public.electronic_credit_notes(id) on delete cascade,
  constraint electronic_credit_note_items_invoice_item_id_fkey
    foreign key (electronic_invoice_item_id) references public.electronic_invoice_items(id) on delete set null,
  constraint electronic_credit_note_items_note_line_key
    unique (electronic_credit_note_id, line_index)
);

create index if not exists idx_electronic_credit_note_items_note_id
  on public.electronic_credit_note_items(electronic_credit_note_id);

create table if not exists public.factus_api_tokens (
  id uuid primary key default extensions.uuid_generate_v4(),
  store_id uuid not null,
  provider public.fiscal_provider not null default 'factus',
  environment public.fiscal_env not null,
  access_token text,
  refresh_token text,
  expires_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint factus_api_tokens_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade,
  constraint factus_api_tokens_store_provider_environment_key
    unique (store_id, provider, environment)
);

create index if not exists idx_factus_api_tokens_store_provider_environment
  on public.factus_api_tokens(store_id, provider, environment);

create table if not exists public.fiscal_provider_tokens (
  id uuid primary key default extensions.uuid_generate_v4(),
  store_id uuid not null,
  provider public.fiscal_provider not null default 'factus',
  environment public.fiscal_env not null,
  access_token text,
  refresh_token text,
  expires_at timestamptz,
  raw_data jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint fiscal_provider_tokens_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade,
  constraint fiscal_provider_tokens_store_provider_environment_key
    unique (store_id, provider, environment),
  constraint fiscal_provider_tokens_raw_data_object_check
    check (jsonb_typeof(raw_data) = 'object')
);

create index if not exists idx_fiscal_provider_tokens_store_provider_environment
  on public.fiscal_provider_tokens(store_id, provider, environment);

create table if not exists public.store_fiscal_credentials (
  id uuid primary key default extensions.uuid_generate_v4(),
  store_id uuid not null,
  provider public.fiscal_provider not null default 'factus',
  environment public.fiscal_env not null,
  credential_data jsonb not null default '{}'::jsonb,
  settings jsonb not null default '{}'::jsonb,
  is_active boolean not null default true,
  last_validated_at timestamptz,
  last_error_code text,
  last_error_message text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint store_fiscal_credentials_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade,
  constraint store_fiscal_credentials_store_provider_environment_key
    unique (store_id, provider, environment),
  constraint store_fiscal_credentials_credential_data_object_check
    check (jsonb_typeof(credential_data) = 'object'),
  constraint store_fiscal_credentials_settings_object_check
    check (jsonb_typeof(settings) = 'object')
);

create index if not exists idx_store_fiscal_credentials_store_provider_environment
  on public.store_fiscal_credentials(store_id, provider, environment);

create table if not exists public.store_fiscal_provider_accounts (
  id uuid primary key default extensions.uuid_generate_v4(),
  store_id uuid not null,
  provider public.fiscal_provider not null default 'factus',
  environment public.fiscal_env not null,
  credential_data jsonb not null default '{}'::jsonb,
  technical_metadata jsonb not null default '{}'::jsonb,
  account_status text not null default 'active',
  is_active boolean not null default true,
  last_validated_at timestamptz,
  last_error_code text,
  last_error_message text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint store_fiscal_provider_accounts_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade,
  constraint store_fiscal_provider_accounts_store_provider_environment_key
    unique (store_id, provider, environment),
  constraint store_fiscal_provider_accounts_credential_data_object_check
    check (jsonb_typeof(credential_data) = 'object'),
  constraint store_fiscal_provider_accounts_technical_metadata_object_check
    check (jsonb_typeof(technical_metadata) = 'object')
);

create index if not exists idx_store_fiscal_provider_accounts_store_provider_environment
  on public.store_fiscal_provider_accounts(store_id, provider, environment);

create table if not exists public.fiscal_provider_logs (
  id uuid primary key default extensions.uuid_generate_v4(),
  store_id uuid not null,
  provider public.fiscal_provider not null,
  environment public.fiscal_env not null,
  document_type text,
  document_id uuid,
  event_type text not null,
  request_payload jsonb,
  response_payload jsonb,
  error_code text,
  error_message text,
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  constraint fiscal_provider_logs_store_id_fkey
    foreign key (store_id) references public.stores(id) on delete cascade
);

create index if not exists idx_fiscal_provider_logs_scope
  on public.fiscal_provider_logs(store_id, provider, environment, created_at desc);

create table if not exists public.fe_municipalities (
  id integer primary key,
  name text not null,
  department text,
  code text,
  raw_data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);

create table if not exists public.fe_tributes (
  id integer primary key,
  code text not null,
  name text not null,
  raw_data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);

create table if not exists public.fe_measure_units (
  id integer primary key,
  code text,
  name text not null,
  raw_data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);

create table if not exists public.fe_reference_codes (
  category text not null,
  code text not null,
  name text not null,
  raw_data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  primary key (category, code)
);
