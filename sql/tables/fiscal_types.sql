-- Canonical enum definitions: fiscal module.
-- Note: fiscal_provider was intentionally converted to text to support multi-country providers.

do $$
begin
  if not exists (select 1 from pg_type where typname = 'fiscal_env') then
    create type public.fiscal_env as enum ('sandbox', 'production');
  end if;

  if not exists (select 1 from pg_type where typname = 'fiscal_doc_status') then
    create type public.fiscal_doc_status as enum (
      'draft',
      'queued',
      'submitted',
      'validated',
      'rejected',
      'failed',
      'cancelled'
    );
  end if;
end;
$$;
