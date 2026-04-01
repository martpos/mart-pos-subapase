-- Canonical helper: resolve normalized product tax from store fiscal country + tribute catalog.

drop function if exists public.resolve_product_tax(uuid, text, text, numeric);

create or replace function public.resolve_product_tax(
  p_store_id uuid,
  p_tax_code text,
  p_tax_type text,
  p_tax_rate_manual numeric default null
) returns table(
  tax_country text,
  tax_code text,
  tax_name text,
  tax_type text,
  tax_rate numeric,
  tax numeric
)
language plpgsql
security definer
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_store public.stores;
  v_tribute public.fe_tributes;
  v_tax_country text;
  v_tax_code text;
  v_tax_name text;
  v_tax_type text;
  v_tax_rate numeric;
begin
  if p_store_id is null then
    raise exception 'BAD_REQUEST';
  end if;

  set local row_security = off;

  select *
    into v_store
  from public.stores s
  where s.id = p_store_id
  limit 1;

  if not found then
    raise exception 'STORE_NOT_FOUND';
  end if;

  if v_store.is_active is distinct from true then
    raise exception 'STORE_INACTIVE';
  end if;

  v_tax_country := upper(btrim(coalesce(v_store.country, '')));
  if v_tax_country = '' then
    raise exception 'STORE_COUNTRY_REQUIRED';
  end if;

  v_tax_code := upper(btrim(coalesce(p_tax_code, '')));
  if v_tax_country = 'CO' and v_tax_code = '' then
    v_tax_code := '01';
  end if;

  if v_tax_country = 'CO' and v_tax_code = '' then
    raise exception 'INVALID_TAX_CODE';
  end if;

  if v_tax_country = 'CO' and v_tax_code <> '01' then
    raise exception 'UNSUPPORTED_TAX_CODE_FOR_RETAIL';
  end if;

  v_tax_type := lower(btrim(coalesce(p_tax_type, '')));
  if v_tax_country = 'CO' and v_tax_type = '' then
    v_tax_type := 'vat';
  end if;

  if v_tax_type not in ('vat', 'exempt', 'excluded') then
    raise exception 'INVALID_TAX_TYPE';
  end if;

  if v_tax_type in ('exempt', 'excluded') then
    v_tax_rate := 0;
  else
    if p_tax_rate_manual is null then
      raise exception 'TAX_RATE_MANUAL_REQUIRED';
    end if;

    if p_tax_rate_manual < 0 or p_tax_rate_manual > 100 then
      raise exception 'TAX_RATE_OUT_OF_RANGE';
    end if;

    if round(p_tax_rate_manual, 2) <> p_tax_rate_manual then
      raise exception 'INVALID_TAX_RATE';
    end if;

    v_tax_rate := p_tax_rate_manual;
  end if;

  if v_tax_country = 'CO' then
    select *
      into v_tribute
    from public.fe_tributes t
    where t.country_code = v_tax_country
      and t.code = v_tax_code
    limit 1;

    if not found then
      raise exception 'INVALID_TAX_CODE';
    end if;

    v_tax_name := v_tribute.name;
  else
    v_tax_code := nullif(v_tax_code, '');
    v_tax_name := null;
  end if;

  return query
  select
    v_tax_country,
    v_tax_code,
    v_tax_name,
    v_tax_type,
    v_tax_rate,
    v_tax_rate;
end;
$$;

revoke all on function public.resolve_product_tax(uuid, text, text, numeric) from public;
grant execute on function public.resolve_product_tax(uuid, text, text, numeric) to authenticated, service_role;
