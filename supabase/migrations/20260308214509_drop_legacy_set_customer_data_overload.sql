-- Migration: drop_legacy_set_customer_data_overload
-- Created at: 20260308214509

begin;

-- Remove legacy overload kept from previous migrations.
drop function if exists public.set_customer_data(
  uuid,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  integer,
  integer,
  integer,
  jsonb,
  uuid
);

-- Optional cleanup: legacy create_customer overload with deprecated document_id argument.
drop function if exists public.create_customer(
  uuid,
  text,
  text,
  text,
  text,
  text,
  text,
  uuid,
  text,
  text,
  text,
  text,
  text,
  text,
  text,
  integer,
  integer,
  integer,
  jsonb
);

commit;
