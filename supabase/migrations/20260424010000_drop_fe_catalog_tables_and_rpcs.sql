-- Migration: drop_fe_catalog_tables_and_rpcs
-- FE catalog tables (municipalities, tributes, measure units, reference codes) are no longer
-- used; the app no longer relies on the external fiscal provider catalog sync.

drop function if exists public.get_fe_municipalities(text, integer, integer, integer);
drop function if exists public.upsert_fe_municipalities(text, jsonb);
drop function if exists public.get_fe_tributes(text, integer, integer, integer);
drop function if exists public.upsert_fe_tributes(text, jsonb);
drop function if exists public.get_fe_measure_units(text, integer, integer, integer);
drop function if exists public.upsert_fe_measure_units(text, jsonb);
drop function if exists public.get_fe_reference_codes(text, text, integer, integer, integer);
drop function if exists public.upsert_fe_reference_codes(text, jsonb);

drop table if exists public.fe_reference_codes;
drop table if exists public.fe_measure_units;
drop table if exists public.fe_tributes;
drop table if exists public.fe_municipalities;
