-- Migration: add_multi_country_fiscal_profile_core

alter table public.store_fiscal_profiles
  add column if not exists tax_id text;

alter table public.store_fiscal_profiles
  add column if not exists country_fiscal_data jsonb not null default '{}'::jsonb;

update public.store_fiscal_profiles
set tax_id = coalesce(tax_id, nit),
    country_fiscal_data = coalesce(country_fiscal_data, '{}'::jsonb)
      || jsonb_build_object(
        'municipality_id', municipality_id,
        'tribute_id', tribute_id,
        'organization_type_id', organization_type_id,
        'identification_document_id', identification_document_id,
        'responsibilities', responsibilities,
        'dv', dv,
        'nit', nit
      )
where tax_id is null
   or country_fiscal_data = '{}'::jsonb;

alter table public.store_fiscal_profiles
  alter column tax_id set not null;

alter table public.store_fiscal_profiles
  drop constraint if exists store_fiscal_profiles_tax_id_check;

alter table public.store_fiscal_profiles
  add constraint store_fiscal_profiles_tax_id_check
  check (btrim(tax_id) <> '');

alter table public.store_fiscal_profiles
  drop constraint if exists store_fiscal_profiles_country_fiscal_data_object_check;

alter table public.store_fiscal_profiles
  add constraint store_fiscal_profiles_country_fiscal_data_object_check
  check (jsonb_typeof(country_fiscal_data) = 'object');

alter table public.store_fiscal_profiles
  alter column nit drop not null;

alter table public.store_fiscal_profiles
  alter column municipality_id drop not null;

alter table public.store_fiscal_profiles
  alter column tribute_id drop not null;

alter table public.store_fiscal_profiles
  alter column organization_type_id drop not null;

alter table public.store_fiscal_profiles
  alter column identification_document_id drop not null;

alter table public.fe_municipalities
  add column if not exists country_code text not null default 'CO';

alter table public.fe_tributes
  add column if not exists country_code text not null default 'CO';

alter table public.fe_measure_units
  add column if not exists country_code text not null default 'CO';

alter table public.fe_reference_codes
  add column if not exists country_code text not null default 'CO';

alter table public.fe_municipalities
  drop constraint if exists fe_municipalities_pkey;
alter table public.fe_municipalities
  add constraint fe_municipalities_pkey primary key (country_code, id);

alter table public.fe_tributes
  drop constraint if exists fe_tributes_pkey;
alter table public.fe_tributes
  add constraint fe_tributes_pkey primary key (country_code, id);

alter table public.fe_measure_units
  drop constraint if exists fe_measure_units_pkey;
alter table public.fe_measure_units
  add constraint fe_measure_units_pkey primary key (country_code, id);

alter table public.fe_reference_codes
  drop constraint if exists fe_reference_codes_pkey;
alter table public.fe_reference_codes
  add constraint fe_reference_codes_pkey primary key (country_code, category, code);

drop function if exists public.get_fe_municipalities(text, integer, integer);
drop function if exists public.get_fe_tributes(text, integer, integer);
drop function if exists public.get_fe_measure_units(text, integer, integer);
drop function if exists public.get_fe_reference_codes(text, text, integer, integer);
drop function if exists public.upsert_fe_municipalities(jsonb);
drop function if exists public.upsert_fe_tributes(jsonb);
drop function if exists public.upsert_fe_measure_units(jsonb);
drop function if exists public.upsert_fe_reference_codes(text, jsonb);
drop function if exists public.create_store_fiscal_profile(uuid, public.fiscal_env, text, text, text, integer, integer, integer, integer, text, text, text, text, jsonb, boolean, boolean, boolean, jsonb, public.fiscal_provider);
drop function if exists public.set_store_fiscal_profile_data(uuid, public.fiscal_env, text, text, text, integer, integer, integer, integer, text, text, text, text, jsonb, boolean, boolean, boolean, jsonb, public.fiscal_provider);

-- Canonical RPC: create fiscal profile for a store (owner/admin).

drop function if exists public.create_store_fiscal_profile(
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  text,
  integer,
  integer,
  integer,
  integer,
  text,
  text,
  text,
  text,
  text,
  jsonb,
  jsonb,
  boolean,
  boolean,
  boolean,
  jsonb,
  public.fiscal_provider
);

create or replace function public.create_store_fiscal_profile(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_country_code text,
  p_legal_name text,
  p_tax_id text,
  p_address text,
  p_municipality_id integer default null,
  p_tribute_id integer default null,
  p_organization_type_id integer default null,
  p_identification_document_id integer default null,
  p_commercial_name text default null,
  p_dv text default null,
  p_email text default null,
  p_phone text default null,
  p_nit text default null,
  p_responsibilities jsonb default '[]'::jsonb,
  p_country_fiscal_data jsonb default '{}'::jsonb,
  p_enabled boolean default true,
  p_sandbox_enabled boolean default true,
  p_production_enabled boolean default false,
  p_settings jsonb default '{}'::jsonb,
  p_provider public.fiscal_provider default null
) returns public.store_fiscal_profiles
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_new public.store_fiscal_profiles;
begin
  if p_store_id is null
     or p_provider is null
     or p_environment is null
     or p_country_code is null
     or btrim(p_country_code) = ''
     or p_legal_name is null
     or btrim(p_legal_name) = ''
     or p_tax_id is null
     or btrim(p_tax_id) = ''
     or p_address is null
     or btrim(p_address) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_responsibilities is not null and jsonb_typeof(p_responsibilities) <> 'array' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_settings is not null and jsonb_typeof(p_settings) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_country_fiscal_data is not null and jsonb_typeof(p_country_fiscal_data) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  if exists (
    select 1
    from public.store_fiscal_profiles sfp
    where sfp.store_id = p_store_id
      and sfp.provider = p_provider
      and sfp.environment = p_environment
  ) then
    raise exception 'FISCAL_PROFILE_ALREADY_EXISTS';
  end if;

  insert into public.store_fiscal_profiles (
    store_id,
    provider,
    country_code,
    environment,
    legal_name,
    commercial_name,
    tax_id,
    country_fiscal_data,
    nit,
    dv,
    email,
    phone,
    address,
    municipality_id,
    tribute_id,
    organization_type_id,
    identification_document_id,
    responsibilities,
    enabled,
    sandbox_enabled,
    production_enabled,
    settings
  )
  values (
    p_store_id,
    p_provider,
    upper(btrim(p_country_code)),
    p_environment,
    btrim(p_legal_name),
    nullif(btrim(p_commercial_name), ''),
    btrim(p_tax_id),
    coalesce(
      p_country_fiscal_data,
      '{}'::jsonb
    ) || jsonb_build_object(
      'municipality_id', p_municipality_id,
      'tribute_id', p_tribute_id,
      'organization_type_id', p_organization_type_id,
      'identification_document_id', p_identification_document_id,
      'responsibilities', coalesce(p_responsibilities, '[]'::jsonb),
      'dv', nullif(btrim(p_dv), ''),
      'nit', nullif(btrim(p_nit), '')
    ),
    coalesce(nullif(btrim(p_nit), ''), btrim(p_tax_id)),
    nullif(btrim(p_dv), ''),
    nullif(btrim(p_email), ''),
    nullif(btrim(p_phone), ''),
    btrim(p_address),
    p_municipality_id,
    p_tribute_id,
    p_organization_type_id,
    p_identification_document_id,
    coalesce(p_responsibilities, '[]'::jsonb),
    coalesce(p_enabled, true),
    coalesce(p_sandbox_enabled, true),
    coalesce(p_production_enabled, false),
    coalesce(p_settings, '{}'::jsonb)
  )
  returning *
    into v_new;

  return v_new;
end;
$$;

revoke all on function public.create_store_fiscal_profile(
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  text,
  integer,
  integer,
  integer,
  integer,
  text,
  text,
  text,
  text,
  text,
  jsonb,
  jsonb,
  boolean,
  boolean,
  boolean,
  jsonb,
  public.fiscal_provider
) from public;

grant execute on function public.create_store_fiscal_profile(
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  text,
  integer,
  integer,
  integer,
  integer,
  text,
  text,
  text,
  text,
  text,
  jsonb,
  jsonb,
  boolean,
  boolean,
  boolean,
  jsonb,
  public.fiscal_provider
) to authenticated, service_role;

-- Canonical RPC: update fiscal profile for a store (owner/admin).

drop function if exists public.set_store_fiscal_profile_data(
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  text,
  integer,
  integer,
  integer,
  integer,
  text,
  text,
  text,
  text,
  text,
  jsonb,
  jsonb,
  boolean,
  boolean,
  boolean,
  jsonb,
  public.fiscal_provider
);

create or replace function public.set_store_fiscal_profile_data(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_country_code text default null,
  p_legal_name text default null,
  p_tax_id text default null,
  p_address text default null,
  p_municipality_id integer default null,
  p_tribute_id integer default null,
  p_organization_type_id integer default null,
  p_identification_document_id integer default null,
  p_commercial_name text default null,
  p_dv text default null,
  p_email text default null,
  p_phone text default null,
  p_nit text default null,
  p_responsibilities jsonb default null,
  p_country_fiscal_data jsonb default null,
  p_enabled boolean default null,
  p_sandbox_enabled boolean default null,
  p_production_enabled boolean default null,
  p_settings jsonb default null,
  p_provider public.fiscal_provider default null
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_profile public.store_fiscal_profiles;
begin
  if p_store_id is null or p_environment is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  if p_responsibilities is not null and jsonb_typeof(p_responsibilities) <> 'array' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_settings is not null and jsonb_typeof(p_settings) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_country_fiscal_data is not null and jsonb_typeof(p_country_fiscal_data) <> 'object' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_legal_name is not null and btrim(p_legal_name) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_tax_id is not null and btrim(p_tax_id) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  if p_address is not null and btrim(p_address) = '' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  update public.store_fiscal_profiles sfp
  set
    country_code = coalesce(nullif(upper(btrim(p_country_code)), ''), sfp.country_code),
    legal_name = coalesce(nullif(btrim(p_legal_name), ''), sfp.legal_name),
    commercial_name = case when p_commercial_name is null then sfp.commercial_name else nullif(btrim(p_commercial_name), '') end,
    tax_id = coalesce(nullif(btrim(p_tax_id), ''), sfp.tax_id),
    country_fiscal_data = coalesce(sfp.country_fiscal_data, '{}'::jsonb)
      || coalesce(p_country_fiscal_data, '{}'::jsonb)
      || jsonb_strip_nulls(jsonb_build_object(
        'municipality_id', p_municipality_id,
        'tribute_id', p_tribute_id,
        'organization_type_id', p_organization_type_id,
        'identification_document_id', p_identification_document_id,
        'responsibilities', p_responsibilities,
        'dv', case when p_dv is null then null else nullif(btrim(p_dv), '') end,
        'nit', case when p_nit is null then null else nullif(btrim(p_nit), '') end
      )),
    nit = case
      when p_nit is null then sfp.nit
      else nullif(btrim(p_nit), '')
    end,
    dv = case when p_dv is null then sfp.dv else nullif(btrim(p_dv), '') end,
    email = case when p_email is null then sfp.email else nullif(btrim(p_email), '') end,
    phone = case when p_phone is null then sfp.phone else nullif(btrim(p_phone), '') end,
    address = coalesce(nullif(btrim(p_address), ''), sfp.address),
    municipality_id = coalesce(p_municipality_id, sfp.municipality_id),
    tribute_id = coalesce(p_tribute_id, sfp.tribute_id),
    organization_type_id = coalesce(p_organization_type_id, sfp.organization_type_id),
    identification_document_id = coalesce(p_identification_document_id, sfp.identification_document_id),
    responsibilities = coalesce(p_responsibilities, sfp.responsibilities),
    enabled = coalesce(p_enabled, sfp.enabled),
    sandbox_enabled = coalesce(p_sandbox_enabled, sfp.sandbox_enabled),
    production_enabled = coalesce(p_production_enabled, sfp.production_enabled),
    settings = coalesce(p_settings, sfp.settings)
  where sfp.store_id = p_store_id
    and sfp.environment = p_environment
    and sfp.provider = p_provider
  returning *
    into v_profile;

  if not found then
    raise exception 'FISCAL_PROFILE_NOT_FOUND';
  end if;

  return json_build_object(
    'id', v_profile.id,
    'store_id', v_profile.store_id,
    'provider', v_profile.provider,
    'country_code', v_profile.country_code,
    'environment', v_profile.environment,
    'legal_name', v_profile.legal_name,
    'commercial_name', v_profile.commercial_name,
    'tax_id', v_profile.tax_id,
    'country_fiscal_data', v_profile.country_fiscal_data,
    'nit', v_profile.nit,
    'dv', v_profile.dv,
    'email', v_profile.email,
    'phone', v_profile.phone,
    'address', v_profile.address,
    'municipality_id', v_profile.municipality_id,
    'tribute_id', v_profile.tribute_id,
    'organization_type_id', v_profile.organization_type_id,
    'identification_document_id', v_profile.identification_document_id,
    'responsibilities', v_profile.responsibilities,
    'enabled', v_profile.enabled,
    'sandbox_enabled', v_profile.sandbox_enabled,
    'production_enabled', v_profile.production_enabled,
    'settings', v_profile.settings,
    'updated_at', v_profile.updated_at,
    'current_user_role', v_ctx ->> 'auth_actor_role',
    'current_employee_id', (v_ctx ->> 'auth_employee_id')::uuid
  );
end;
$$;

revoke all on function public.set_store_fiscal_profile_data(
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  text,
  integer,
  integer,
  integer,
  integer,
  text,
  text,
  text,
  text,
  text,
  jsonb,
  jsonb,
  boolean,
  boolean,
  boolean,
  jsonb,
  public.fiscal_provider
) from public;

grant execute on function public.set_store_fiscal_profile_data(
  uuid,
  public.fiscal_env,
  text,
  text,
  text,
  text,
  integer,
  integer,
  integer,
  integer,
  text,
  text,
  text,
  text,
  text,
  jsonb,
  jsonb,
  boolean,
  boolean,
  boolean,
  jsonb,
  public.fiscal_provider
) to authenticated, service_role;

-- Canonical RPC: get fiscal profile for a store (owner/admin).

drop function if exists public.get_store_fiscal_profile(uuid, public.fiscal_env, public.fiscal_provider);

create or replace function public.get_store_fiscal_profile(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_provider public.fiscal_provider
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_ctx jsonb;
  v_profile public.store_fiscal_profiles;
begin
  if p_store_id is null or p_environment is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  v_ctx := public.require_rpc_auth_store_context(p_store_id);

  if coalesce(v_ctx ->> 'auth_actor_role', '') not in ('owner', 'admin') then
    raise exception 'ACCESS_DENIED_INSUFFICIENT_AUTH_ROLE';
  end if;

  select *
    into v_profile
  from public.store_fiscal_profiles sfp
  where sfp.store_id = p_store_id
    and sfp.environment = p_environment
    and sfp.provider = p_provider
  limit 1;

  if not found then
    return json_build_object(
      'store_id', p_store_id,
      'provider', p_provider,
      'environment', p_environment,
      'exists', false,
      'current_user_role', v_ctx ->> 'auth_actor_role',
      'current_employee_id', (v_ctx ->> 'auth_employee_id')::uuid
    );
  end if;

  return json_build_object(
    'id', v_profile.id,
    'store_id', v_profile.store_id,
    'provider', v_profile.provider,
    'country_code', v_profile.country_code,
    'environment', v_profile.environment,
    'legal_name', v_profile.legal_name,
    'commercial_name', v_profile.commercial_name,
    'tax_id', v_profile.tax_id,
    'country_fiscal_data', v_profile.country_fiscal_data,
    'nit', v_profile.nit,
    'dv', v_profile.dv,
    'email', v_profile.email,
    'phone', v_profile.phone,
    'address', v_profile.address,
    'municipality_id', v_profile.municipality_id,
    'tribute_id', v_profile.tribute_id,
    'organization_type_id', v_profile.organization_type_id,
    'identification_document_id', v_profile.identification_document_id,
    'responsibilities', v_profile.responsibilities,
    'enabled', v_profile.enabled,
    'sandbox_enabled', v_profile.sandbox_enabled,
    'production_enabled', v_profile.production_enabled,
    'settings', v_profile.settings,
    'created_at', v_profile.created_at,
    'updated_at', v_profile.updated_at,
    'exists', true,
    'current_user_role', v_ctx ->> 'auth_actor_role',
    'current_employee_id', (v_ctx ->> 'auth_employee_id')::uuid
  );
end;
$$;

revoke all on function public.get_store_fiscal_profile(uuid, public.fiscal_env, public.fiscal_provider) from public;
grant execute on function public.get_store_fiscal_profile(uuid, public.fiscal_env, public.fiscal_provider) to authenticated, service_role;

-- Canonical RPC: resolve the complete fiscal provider context for backend/server-only operations.

drop function if exists public.resolve_store_fiscal_provider_context(uuid, public.fiscal_env, public.fiscal_provider);

create or replace function public.resolve_store_fiscal_provider_context(
  p_store_id uuid,
  p_environment public.fiscal_env,
  p_provider public.fiscal_provider
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_account public.store_fiscal_provider_accounts;
  v_profile public.store_fiscal_profiles;
  v_token public.fiscal_provider_tokens;
begin
  if p_store_id is null or p_environment is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_account
  from public.store_fiscal_provider_accounts sfc
  where sfc.store_id = p_store_id
    and sfc.environment = p_environment
    and sfc.provider = p_provider
    and sfc.is_active = true
  limit 1;

  if not found or v_account.credential_data = '{}'::jsonb then
    raise exception 'FISCAL_CREDENTIALS_NOT_FOUND';
  end if;

  select *
    into v_profile
  from public.store_fiscal_profiles sfp
  where sfp.store_id = p_store_id
    and sfp.environment = p_environment
    and sfp.provider = p_provider
    and sfp.enabled = true
  limit 1;

  select *
    into v_token
  from public.fiscal_provider_tokens fat
  where fat.store_id = p_store_id
    and fat.environment = p_environment
    and fat.provider = p_provider
  limit 1;

  return json_build_object(
    'store_id', p_store_id,
    'provider', p_provider,
    'environment', p_environment,
    'fallback_to_env', false,
    'provider_account', jsonb_build_object(
      'id', v_account.id,
      'credential_data', v_account.credential_data,
      'technical_metadata', v_account.technical_metadata,
      'account_status', v_account.account_status,
      'is_active', v_account.is_active,
      'last_validated_at', v_account.last_validated_at,
      'last_error_code', v_account.last_error_code,
      'last_error_message', v_account.last_error_message,
      'updated_at', v_account.updated_at
    ),
    'credentials', jsonb_build_object(
      'id', v_account.id,
      'credential_data', v_account.credential_data,
      'settings', v_account.technical_metadata,
      'is_active', v_account.is_active,
      'last_validated_at', v_account.last_validated_at,
      'last_error_code', v_account.last_error_code,
      'last_error_message', v_account.last_error_message,
      'updated_at', v_account.updated_at
    ),
    'profile', case
      when v_profile.id is null then null
      else jsonb_build_object(
        'id', v_profile.id,
        'provider', v_profile.provider,
        'country_code', v_profile.country_code,
        'environment', v_profile.environment,
        'legal_name', v_profile.legal_name,
        'commercial_name', v_profile.commercial_name,
        'tax_id', v_profile.tax_id,
        'country_fiscal_data', v_profile.country_fiscal_data,
        'nit', v_profile.nit,
        'dv', v_profile.dv,
        'email', v_profile.email,
        'phone', v_profile.phone,
        'address', v_profile.address,
        'municipality_id', v_profile.municipality_id,
        'tribute_id', v_profile.tribute_id,
        'organization_type_id', v_profile.organization_type_id,
        'identification_document_id', v_profile.identification_document_id,
        'responsibilities', v_profile.responsibilities,
        'settings', v_profile.settings
      )
    end,
    'token_cache', case
      when v_token.id is null then null
      else jsonb_build_object(
        'id', v_token.id,
        'access_token', v_token.access_token,
        'refresh_token', v_token.refresh_token,
        'expires_at', v_token.expires_at,
        'updated_at', v_token.updated_at
      )
    end
  );
end;
$$;

revoke all on function public.resolve_store_fiscal_provider_context(uuid, public.fiscal_env, public.fiscal_provider) from public;
grant execute on function public.resolve_store_fiscal_provider_context(uuid, public.fiscal_env, public.fiscal_provider) to service_role;

-- Canonical RPC: create invoice draft from an existing sale and freeze invoice lines.

drop function if exists public.fiscal_create_invoice_draft(uuid, uuid, public.fiscal_env, public.fiscal_provider);

create or replace function public.fiscal_create_invoice_draft(
  p_store_id uuid,
  p_sale_id uuid,
  p_environment public.fiscal_env,
  p_provider public.fiscal_provider
) returns uuid
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_sale public.sales;
  v_customer public.customers;
  v_profile public.store_fiscal_profiles;
  v_range public.store_numbering_ranges;
  v_invoice_id uuid;
  v_reference_code text;
  v_idx integer := 0;
  v_line_extension_amount numeric(14,4);
  v_total_amount numeric(14,4);
  r_item record;
begin
  if p_store_id is null or p_sale_id is null or p_environment is null or p_provider is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select s.*
    into v_sale
  from public.sales s
  where s.id = p_sale_id
    and s.store_id = p_store_id
  limit 1;

  if not found then
    raise exception 'FISCAL_SALE_NOT_FOUND';
  end if;

  if exists (
    select 1
    from public.electronic_invoices ei
    where ei.sale_id = p_sale_id
  ) then
    raise exception 'FISCAL_INVOICE_ALREADY_EXISTS_FOR_SALE';
  end if;

  select *
    into v_profile
  from public.store_fiscal_profiles
  where store_id = p_store_id
    and provider = p_provider
    and environment = p_environment
    and enabled = true
  limit 1;

  if not found then
    raise exception 'FISCAL_PROFILE_NOT_FOUND';
  end if;

  if v_sale.customer_id is not null then
    select *
      into v_customer
    from public.customers c
    where c.id = v_sale.customer_id
      and c.store_id = p_store_id
    limit 1;
  end if;

  v_range := public.fiscal_get_active_numbering_range(
    p_store_id,
    p_environment,
    '21',
    p_provider
  );

  v_reference_code := 'SALE-' || p_sale_id::text;

  insert into public.electronic_invoices (
    store_id,
    sale_id,
    sale_number,
    provider,
    environment,
    status,
    provider_numbering_range_id,
    numbering_range_id,
    document_code,
    operation_type,
    reference_code,
    issue_date,
    payment_form,
    payment_method_code,
    customer_snapshot,
    company_snapshot,
    totals_snapshot,
    sale_snapshot
  )
  values (
    p_store_id,
    p_sale_id,
    v_sale.invoice_id,
    p_provider,
    p_environment,
    'draft',
    v_range.provider_numbering_range_id,
    v_range.provider_numbering_range_id,
    '01',
    '10',
    v_reference_code,
    current_date,
    '1',
    '10',
    jsonb_build_object(
      'id', v_customer.id,
      'identification', coalesce(v_customer.document_number, '222222222222'),
      'dv', v_customer.dv,
      'company', coalesce(v_customer.legal_name, v_customer.full_name, ''),
      'trade_name', coalesce(v_customer.trade_name, ''),
      'names', coalesce(v_customer.legal_name, v_customer.full_name, 'Consumidor final'),
      'address', coalesce(v_customer.address, v_profile.address, 'NA'),
      'email', coalesce(v_customer.billing_email, v_customer.email, v_profile.email, 'na@example.com'),
      'phone', coalesce(v_customer.billing_phone, v_customer.phone, v_profile.phone, '0000000000'),
      'legal_organization_id', coalesce(v_customer.organization_type_id, 2),
      'tribute_id', coalesce(v_customer.tribute_id, 21),
      'identification_document_id',
        coalesce(
          case
            when v_customer.document_type_code ~ '^[0-9]+$' then v_customer.document_type_code::integer
            else null
          end,
          3
        ),
      'municipality_id', coalesce(v_customer.municipality_id, v_profile.municipality_id)
    ),
    jsonb_build_object(
      'store_id', v_profile.store_id,
      'country_code', v_profile.country_code,
      'legal_name', v_profile.legal_name,
      'commercial_name', v_profile.commercial_name,
      'tax_id', v_profile.tax_id,
      'country_fiscal_data', v_profile.country_fiscal_data,
      'nit', v_profile.nit,
      'dv', v_profile.dv,
      'email', v_profile.email,
      'phone', v_profile.phone,
      'address', v_profile.address,
      'municipality_id', v_profile.municipality_id,
      'tribute_id', v_profile.tribute_id,
      'organization_type_id', v_profile.organization_type_id,
      'identification_document_id', v_profile.identification_document_id,
      'responsibilities', v_profile.responsibilities
    ),
    jsonb_build_object(
      'subtotal', v_sale.subtotal,
      'tax_total', v_sale.tax_total,
      'discount_total', v_sale.discount_total,
      'total', v_sale.grand_total
    ),
    to_jsonb(v_sale)
  )
  returning id into v_invoice_id;

  for r_item in
    select
      si.*,
      p.name as product_name,
      p.sku as product_sku,
      p.tax as product_tax
    from public.sale_items si
    left join public.products p on p.id = si.product_id
    where si.sale_id = p_sale_id
    order by si.created_at, si.id
  loop
    v_idx := v_idx + 1;

    v_line_extension_amount := (r_item.quantity * r_item.unit_price) - coalesce(r_item.discount_amount, 0);
    v_total_amount := v_line_extension_amount + coalesce(r_item.tax_amount, 0);

    insert into public.electronic_invoice_items (
      electronic_invoice_id,
      sale_item_id,
      product_id,
      line_index,
      quantity,
      unit_measure_id,
      price,
      discount_rate,
      discount_amount,
      tax_rate,
      tax_amount,
      line_extension_amount,
      total_amount,
      description,
      code_reference,
      standard_code_id,
      standard_code,
      is_excluded,
      tribute_id,
      raw_payload
    )
    values (
      v_invoice_id,
      r_item.id,
      r_item.product_id,
      v_idx,
      r_item.quantity,
      70,
      r_item.unit_price,
      0,
      coalesce(r_item.discount_amount, 0),
      coalesce(r_item.product_tax, 0),
      coalesce(r_item.tax_amount, 0),
      coalesce(v_line_extension_amount, 0),
      coalesce(v_total_amount, 0),
      coalesce(r_item.name, r_item.product_name, 'Item'),
      coalesce(r_item.product_sku, 'SKU-' || v_idx::text),
      1,
      null,
      false,
      case when coalesce(r_item.tax_amount, 0) > 0 then 18 else 21 end,
      to_jsonb(r_item)
    );
  end loop;

  insert into public.electronic_invoice_events (
    electronic_invoice_id,
    event_type,
    status_before,
    status_after,
    message
  )
  values (
    v_invoice_id,
    'draft_created',
    null,
    'draft',
    'Invoice draft created from sale'
  );

  perform public.log_fiscal_provider_event(
    p_store_id,
    p_provider,
    p_environment,
    'invoice',
    v_invoice_id,
    'draft_created',
    null,
    null,
    null,
    null,
    jsonb_build_object('sale_id', p_sale_id)
  );

  return v_invoice_id;
end;
$$;

revoke all on function public.fiscal_create_invoice_draft(uuid, uuid, public.fiscal_env, public.fiscal_provider) from public;
grant execute on function public.fiscal_create_invoice_draft(uuid, uuid, public.fiscal_env, public.fiscal_provider) to service_role;

-- Canonical RPC: paginated municipality lookup for UI selectors.

drop function if exists public.get_fe_municipalities(text, text, integer, integer);

create or replace function public.get_fe_municipalities(
  p_country_code text,
  p_search text default null,
  p_limit integer default 50,
  p_offset integer default 0
) returns table(
  id integer,
  name text,
  department text,
  code text,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
begin
  if p_country_code is null or btrim(p_country_code) = '' or coalesce(p_limit, 0) <= 0 or coalesce(p_offset, -1) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  return query
  select
    m.id,
    m.name,
    m.department,
    m.code,
    count(*) over() as total_count
  from public.fe_municipalities m
  where m.country_code = upper(btrim(p_country_code))
    and (
      p_search is null
    or (
      m.name ilike '%' || btrim(p_search) || '%'
      or coalesce(m.department, '') ilike '%' || btrim(p_search) || '%'
      or coalesce(m.code, '') ilike '%' || btrim(p_search) || '%'
    ))
  order by m.name asc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_fe_municipalities(text, text, integer, integer) from public;
grant execute on function public.get_fe_municipalities(text, text, integer, integer) to authenticated, service_role;

-- Canonical RPC: bulk upsert municipalities reference catalog by country.

drop function if exists public.upsert_fe_municipalities(text, jsonb);

create or replace function public.upsert_fe_municipalities(
  p_country_code text,
  p_rows jsonb
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_row jsonb;
  v_id integer;
  v_name text;
  v_processed integer := 0;
begin
  if p_country_code is null or btrim(p_country_code) = '' or p_rows is null or jsonb_typeof(p_rows) <> 'array' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  for v_row in
    select value
    from jsonb_array_elements(p_rows)
  loop
    v_id := nullif(btrim(v_row ->> 'id'), '')::integer;
    v_name := nullif(btrim(v_row ->> 'name'), '');

    if v_id is null or v_name is null then
      raise exception 'BAD_REQUEST';
    end if;

    insert into public.fe_municipalities (
      country_code,
      id,
      name,
      department,
      code,
      raw_data,
      updated_at
    )
    values (
      upper(btrim(p_country_code)),
      v_id,
      v_name,
      nullif(btrim(v_row ->> 'department'), ''),
      nullif(btrim(v_row ->> 'code'), ''),
      v_row,
      now()
    )
    on conflict (country_code, id) do update
    set
      name = excluded.name,
      department = excluded.department,
      code = excluded.code,
      raw_data = excluded.raw_data,
      updated_at = now();

    v_processed := v_processed + 1;
  end loop;

  return json_build_object(
    'processed', v_processed
  );
end;
$$;

revoke all on function public.upsert_fe_municipalities(text, jsonb) from public;
grant execute on function public.upsert_fe_municipalities(text, jsonb) to service_role;

-- Canonical RPC: list tributes reference catalog for UI selectors.

drop function if exists public.get_fe_tributes(text, text, integer, integer);

create or replace function public.get_fe_tributes(
  p_country_code text,
  p_search text default null,
  p_limit integer default 100,
  p_offset integer default 0
) returns table(
  id integer,
  code text,
  name text,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
begin
  if p_country_code is null or btrim(p_country_code) = '' or coalesce(p_limit, 0) <= 0 or coalesce(p_offset, -1) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  return query
  select
    t.id,
    t.code,
    t.name,
    count(*) over() as total_count
  from public.fe_tributes t
  where t.country_code = upper(btrim(p_country_code))
    and (
      p_search is null
    or t.name ilike '%' || btrim(p_search) || '%'
    or t.code ilike '%' || btrim(p_search) || '%'
    )
  order by t.name asc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_fe_tributes(text, text, integer, integer) from public;
grant execute on function public.get_fe_tributes(text, text, integer, integer) to authenticated, service_role;

-- Canonical RPC: bulk upsert tributes reference catalog by country.

drop function if exists public.upsert_fe_tributes(text, jsonb);

create or replace function public.upsert_fe_tributes(
  p_country_code text,
  p_rows jsonb
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_row jsonb;
  v_id integer;
  v_code text;
  v_name text;
  v_processed integer := 0;
begin
  if p_country_code is null or btrim(p_country_code) = '' or p_rows is null or jsonb_typeof(p_rows) <> 'array' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  for v_row in
    select value
    from jsonb_array_elements(p_rows)
  loop
    v_id := nullif(btrim(v_row ->> 'id'), '')::integer;
    v_code := nullif(btrim(v_row ->> 'code'), '');
    v_name := nullif(btrim(v_row ->> 'name'), '');

    if v_id is null or v_code is null or v_name is null then
      raise exception 'BAD_REQUEST';
    end if;

    insert into public.fe_tributes (
      country_code,
      id,
      code,
      name,
      raw_data,
      updated_at
    )
    values (
      upper(btrim(p_country_code)),
      v_id,
      v_code,
      v_name,
      v_row,
      now()
    )
    on conflict (country_code, id) do update
    set
      code = excluded.code,
      name = excluded.name,
      raw_data = excluded.raw_data,
      updated_at = now();

    v_processed := v_processed + 1;
  end loop;

  return json_build_object('processed', v_processed);
end;
$$;

revoke all on function public.upsert_fe_tributes(text, jsonb) from public;
grant execute on function public.upsert_fe_tributes(text, jsonb) to service_role;

-- Canonical RPC: list measure units reference catalog for UI selectors.

drop function if exists public.get_fe_measure_units(text, text, integer, integer);

create or replace function public.get_fe_measure_units(
  p_country_code text,
  p_search text default null,
  p_limit integer default 100,
  p_offset integer default 0
) returns table(
  id integer,
  code text,
  name text,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
begin
  if p_country_code is null or btrim(p_country_code) = '' or coalesce(p_limit, 0) <= 0 or coalesce(p_offset, -1) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  return query
  select
    u.id,
    u.code,
    u.name,
    count(*) over() as total_count
  from public.fe_measure_units u
  where u.country_code = upper(btrim(p_country_code))
    and (
      p_search is null
    or u.name ilike '%' || btrim(p_search) || '%'
    or coalesce(u.code, '') ilike '%' || btrim(p_search) || '%'
    )
  order by u.name asc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_fe_measure_units(text, text, integer, integer) from public;
grant execute on function public.get_fe_measure_units(text, text, integer, integer) to authenticated, service_role;

-- Canonical RPC: bulk upsert measure units reference catalog by country.

drop function if exists public.upsert_fe_measure_units(text, jsonb);

create or replace function public.upsert_fe_measure_units(
  p_country_code text,
  p_rows jsonb
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_row jsonb;
  v_id integer;
  v_name text;
  v_processed integer := 0;
begin
  if p_country_code is null or btrim(p_country_code) = '' or p_rows is null or jsonb_typeof(p_rows) <> 'array' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  for v_row in
    select value
    from jsonb_array_elements(p_rows)
  loop
    v_id := nullif(btrim(v_row ->> 'id'), '')::integer;
    v_name := nullif(btrim(v_row ->> 'name'), '');

    if v_id is null or v_name is null then
      raise exception 'BAD_REQUEST';
    end if;

    insert into public.fe_measure_units (
      country_code,
      id,
      code,
      name,
      raw_data,
      updated_at
    )
    values (
      upper(btrim(p_country_code)),
      v_id,
      nullif(btrim(v_row ->> 'code'), ''),
      v_name,
      v_row,
      now()
    )
    on conflict (country_code, id) do update
    set
      code = excluded.code,
      name = excluded.name,
      raw_data = excluded.raw_data,
      updated_at = now();

    v_processed := v_processed + 1;
  end loop;

  return json_build_object('processed', v_processed);
end;
$$;

revoke all on function public.upsert_fe_measure_units(text, jsonb) from public;
grant execute on function public.upsert_fe_measure_units(text, jsonb) to service_role;

-- Canonical RPC: list reference codes by category for UI selectors.

drop function if exists public.get_fe_reference_codes(text, text, text, integer, integer);

create or replace function public.get_fe_reference_codes(
  p_country_code text,
  p_category text,
  p_search text default null,
  p_limit integer default 100,
  p_offset integer default 0
) returns table(
  category text,
  code text,
  name text,
  total_count bigint
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
begin
  if p_country_code is null or btrim(p_country_code) = '' or p_category is null or btrim(p_category) = '' or coalesce(p_limit, 0) <= 0 or coalesce(p_offset, -1) < 0 then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  return query
  select
    r.category,
    r.code,
    r.name,
    count(*) over() as total_count
  from public.fe_reference_codes r
  where r.country_code = upper(btrim(p_country_code))
    and r.category = btrim(p_category)
    and (
      p_search is null
      or r.name ilike '%' || btrim(p_search) || '%'
      or r.code ilike '%' || btrim(p_search) || '%'
    )
  order by r.code asc
  limit p_limit
  offset p_offset;
end;
$$;

revoke all on function public.get_fe_reference_codes(text, text, text, integer, integer) from public;
grant execute on function public.get_fe_reference_codes(text, text, text, integer, integer) to authenticated, service_role;

-- Canonical RPC: bulk upsert generic reference codes catalog by country.

drop function if exists public.upsert_fe_reference_codes(text, text, jsonb);

create or replace function public.upsert_fe_reference_codes(
  p_country_code text,
  p_category text,
  p_rows jsonb
) returns json
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_row jsonb;
  v_code text;
  v_name text;
  v_processed integer := 0;
begin
  if p_country_code is null or btrim(p_country_code) = '' or p_category is null or btrim(p_category) = '' or p_rows is null or jsonb_typeof(p_rows) <> 'array' then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  for v_row in
    select value
    from jsonb_array_elements(p_rows)
  loop
    v_code := coalesce(
      nullif(btrim(v_row ->> 'code'), ''),
      nullif(btrim(v_row ->> 'id'), '')
    );
    v_name := nullif(btrim(v_row ->> 'name'), '');

    if v_code is null or v_name is null then
      raise exception 'BAD_REQUEST';
    end if;

    insert into public.fe_reference_codes (
      country_code,
      category,
      code,
      name,
      raw_data,
      updated_at
    )
    values (
      upper(btrim(p_country_code)),
      btrim(p_category),
      v_code,
      v_name,
      v_row,
      now()
    )
    on conflict (country_code, category, code) do update
    set
      name = excluded.name,
      raw_data = excluded.raw_data,
      updated_at = now();

    v_processed := v_processed + 1;
  end loop;

  return json_build_object(
    'country_code', upper(btrim(p_country_code)),
    'category', btrim(p_category),
    'processed', v_processed
  );
end;
$$;

revoke all on function public.upsert_fe_reference_codes(text, text, jsonb) from public;
grant execute on function public.upsert_fe_reference_codes(text, text, jsonb) to service_role;
