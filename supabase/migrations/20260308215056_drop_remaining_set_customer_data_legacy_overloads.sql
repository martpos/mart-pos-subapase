-- Migration: drop_remaining_set_customer_data_legacy_overloads
-- Created at: 20260308215056

begin;

-- Legacy overload with deprecated p_document_id and p_actor_employee_id at the end.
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
  text,
  integer,
  integer,
  integer,
  jsonb,
  uuid
);

-- Defensive cleanup for older accidental variants.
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

commit;
