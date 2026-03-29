-- Canonical enum definitions: fiscal module.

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

  if not exists (select 1 from pg_type where typname = 'fiscal_provider') then
    create type public.fiscal_provider as enum ('factus', 'siigo', 'alegra', 'custom');
  else
    alter type public.fiscal_provider add value if not exists 'factus';
    alter type public.fiscal_provider add value if not exists 'siigo';
    alter type public.fiscal_provider add value if not exists 'alegra';
    alter type public.fiscal_provider add value if not exists 'custom';
  end if;
end;
$$;
