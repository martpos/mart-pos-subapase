-- Canonical indexes: fiscal documents and provider state.

create index if not exists idx_store_fiscal_profiles_store_id
  on public.store_fiscal_profiles(store_id);

create index if not exists idx_store_fiscal_profiles_store_provider_environment
  on public.store_fiscal_profiles(store_id, provider, environment);

create index if not exists idx_store_numbering_ranges_store_doc
  on public.store_numbering_ranges(store_id, provider, environment, document_type_code, is_active);

create index if not exists idx_store_numbering_ranges_provider_range
  on public.store_numbering_ranges(store_id, provider, environment, provider_numbering_range_id);

create index if not exists idx_electronic_invoices_store_status
  on public.electronic_invoices(store_id, status, created_at desc);

create index if not exists idx_electronic_invoices_store_environment_status_created_at
  on public.electronic_invoices(store_id, environment, status, created_at desc);

create index if not exists idx_electronic_invoices_provider_document_id
  on public.electronic_invoices(provider_document_id);

create index if not exists idx_electronic_invoices_invoice_number
  on public.electronic_invoices(invoice_number);

create index if not exists idx_electronic_invoices_store_sale_number
  on public.electronic_invoices(store_id, sale_number);

create index if not exists idx_electronic_invoice_items_invoice_id
  on public.electronic_invoice_items(electronic_invoice_id);

create index if not exists idx_electronic_invoice_events_invoice_id
  on public.electronic_invoice_events(electronic_invoice_id, created_at desc);

create index if not exists idx_electronic_credit_notes_invoice_id
  on public.electronic_credit_notes(electronic_invoice_id);

create index if not exists idx_electronic_credit_notes_provider_credit_note_id
  on public.electronic_credit_notes(provider_credit_note_id);

create index if not exists idx_electronic_credit_note_items_note_id
  on public.electronic_credit_note_items(electronic_credit_note_id);

create index if not exists idx_fiscal_provider_tokens_store_provider_environment
  on public.fiscal_provider_tokens(store_id, provider, environment);

create index if not exists idx_store_fiscal_provider_accounts_store_provider_environment
  on public.store_fiscal_provider_accounts(store_id, provider, environment);

create index if not exists idx_fiscal_provider_logs_scope
  on public.fiscal_provider_logs(store_id, provider, environment, created_at desc);
