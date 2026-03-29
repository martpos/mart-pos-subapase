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
