-- Canonical trigger declarations: updated_at maintenance for fiscal module.

drop trigger if exists trg_store_fiscal_profiles_updated_at on public.store_fiscal_profiles;
create trigger trg_store_fiscal_profiles_updated_at
before update on public.store_fiscal_profiles
for each row execute function public.set_updated_at();

drop trigger if exists trg_store_numbering_ranges_updated_at on public.store_numbering_ranges;
create trigger trg_store_numbering_ranges_updated_at
before update on public.store_numbering_ranges
for each row execute function public.set_updated_at();

drop trigger if exists trg_electronic_invoices_updated_at on public.electronic_invoices;
create trigger trg_electronic_invoices_updated_at
before update on public.electronic_invoices
for each row execute function public.set_updated_at();

drop trigger if exists trg_electronic_credit_notes_updated_at on public.electronic_credit_notes;
create trigger trg_electronic_credit_notes_updated_at
before update on public.electronic_credit_notes
for each row execute function public.set_updated_at();

drop trigger if exists trg_factus_api_tokens_updated_at on public.factus_api_tokens;
create trigger trg_factus_api_tokens_updated_at
before update on public.factus_api_tokens
for each row execute function public.set_updated_at();

drop trigger if exists trg_fiscal_provider_tokens_updated_at on public.fiscal_provider_tokens;
create trigger trg_fiscal_provider_tokens_updated_at
before update on public.fiscal_provider_tokens
for each row execute function public.set_updated_at();

drop trigger if exists trg_store_fiscal_credentials_updated_at on public.store_fiscal_credentials;
create trigger trg_store_fiscal_credentials_updated_at
before update on public.store_fiscal_credentials
for each row execute function public.set_updated_at();

drop trigger if exists trg_store_fiscal_provider_accounts_updated_at on public.store_fiscal_provider_accounts;
create trigger trg_store_fiscal_provider_accounts_updated_at
before update on public.store_fiscal_provider_accounts
for each row execute function public.set_updated_at();
