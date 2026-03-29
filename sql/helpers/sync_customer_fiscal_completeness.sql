-- Canonical helper: maintain customers.is_fiscal_complete and updated_at consistency.

create or replace function public.sync_customer_fiscal_completeness()
returns trigger
language plpgsql
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_usable_name text;
  v_usable_email text;
  v_tax_identifier text;
  v_municipality_id integer;
  v_organization_type_id integer;
  v_tribute_id integer;
begin
  v_usable_name := coalesce(nullif(btrim(new.legal_name), ''), nullif(btrim(new.full_name), ''));
  v_usable_email := coalesce(nullif(btrim(new.billing_email), ''), nullif(btrim(new.email), ''));
  v_tax_identifier := coalesce(nullif(btrim(new.tax_id), ''), nullif(btrim(new.document_number), ''));
  v_municipality_id := coalesce(
    new.municipality_id,
    nullif(new.country_fiscal_data ->> 'municipality_id', '')::integer
  );
  v_organization_type_id := coalesce(
    new.organization_type_id,
    nullif(new.country_fiscal_data ->> 'organization_type_id', '')::integer
  );
  v_tribute_id := coalesce(
    new.tribute_id,
    nullif(new.country_fiscal_data ->> 'tribute_id', '')::integer
  );

  new.is_fiscal_complete := (
    nullif(btrim(coalesce(new.document_type_code, '')), '') is not null
    and v_tax_identifier is not null
    and v_usable_name is not null
    and nullif(btrim(coalesce(new.address, '')), '') is not null
    and v_municipality_id is not null
    and v_organization_type_id is not null
    and v_tribute_id is not null
    and v_usable_email is not null
  );

  if tg_op = 'UPDATE' then
    new.updated_at := now();
  end if;

  return new;
end;
$$;
