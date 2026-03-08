-- Canonical RPC: bulk upsert generic reference codes catalog from Factus.

drop function if exists public.upsert_fe_reference_codes(text, jsonb);

create or replace function public.upsert_fe_reference_codes(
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
  if p_category is null or btrim(p_category) = '' or p_rows is null or jsonb_typeof(p_rows) <> 'array' then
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
      category,
      code,
      name,
      raw_data,
      updated_at
    )
    values (
      btrim(p_category),
      v_code,
      v_name,
      v_row,
      now()
    )
    on conflict (category, code) do update
    set
      name = excluded.name,
      raw_data = excluded.raw_data,
      updated_at = now();

    v_processed := v_processed + 1;
  end loop;

  return json_build_object(
    'category', btrim(p_category),
    'processed', v_processed
  );
end;
$$;

revoke all on function public.upsert_fe_reference_codes(text, jsonb) from public;
grant execute on function public.upsert_fe_reference_codes(text, jsonb) to service_role;
