-- Migration: harden_function_search_paths

do $$
declare
  v_func record;
  v_search_path text;
begin
  for v_func in
    select
      n.nspname as schema_name,
      p.proname as function_name,
      pg_get_function_identity_arguments(p.oid) as identity_args
    from pg_proc p
    join pg_namespace n on n.oid = p.pronamespace
    where (n.nspname = 'app' and p.proname in (
      'get_or_create_stripe_customer',
      'invite_employee',
      'is_admin_in_store',
      'is_cashier_in_store',
      'is_owner',
      'is_owner_in_store',
      'add_stock',
      'apply_stock_movement',
      'cancel_sale',
      'close_cash_session',
      'create_sale',
      'create_store',
      'current_employee',
      'deactivate_employee',
      'open_cash_session',
      'remove_stock',
      'touch_updated_at',
      'update_employee_role'
    ))
    or (n.nspname = 'public' and p.proname in (
      'insert_user_network_log',
      'delete_cash_register',
      'cancel_sale',
      'close_cash_register',
      'rpc_chart_inactive_businesses',
      'rpc_chart_plan_distribution',
      'deactivate_employee',
      'rpc_chart_business_growth',
      'get_or_create_stripe_customer',
      'get_user_summary',
      'insert_or_update_device_details',
      'insert_page_view_log',
      'insert_user_action_log',
      'get_user_analytics_rcp',
      'get_user_insights',
      'insert_user_error_log',
      'handle_monthly_plan_change',
      'insert_user_device_if_not_exists',
      'insert_user_device_log',
      'insert_user_onboarding_log',
      'invite_employee',
      'log_subscription_change',
      'open_cash_register',
      'print_sale_receipt',
      'rpc_chart_daily_usage',
      'rpc_business_deep_stats',
      'rpc_business_overview',
      'rpc_chart_active_businesses',
      'rpc_chart_revenue_growth',
      'rpc_chart_store_activity',
      'rpc_chart_time_to_first_sale',
      'rpc_employees_first_sale',
      'rpc_store_full_stats',
      'set_updated_at',
      'rpc_noop',
      'sync_customer_fiscal_completeness'
    ))
  loop
    v_search_path := case
      when v_func.schema_name = 'app' then '''public'', ''app'', ''extensions'', ''pg_temp'''
      else '''public'', ''app'', ''extensions'', ''pg_temp'''
    end;

    execute format(
      'alter function %I.%I(%s) set search_path = %s',
      v_func.schema_name,
      v_func.function_name,
      v_func.identity_args,
      v_search_path
    );
  end loop;
end;
$$;

-- Canonical helpers that live in sql/**.
create or replace function public.set_updated_at()
returns trigger
language plpgsql
set search_path = 'public', 'extensions', 'pg_temp'
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

create or replace function public.sync_customer_fiscal_completeness()
returns trigger
language plpgsql
set search_path = 'public', 'extensions', 'pg_temp'
as $$
declare
  v_usable_name text;
  v_usable_email text;
  v_document_number text;
begin
  v_usable_name := coalesce(nullif(btrim(new.legal_name), ''), nullif(btrim(new.full_name), ''));
  v_usable_email := coalesce(nullif(btrim(new.billing_email), ''), nullif(btrim(new.email), ''));
  v_document_number := nullif(btrim(new.document_number), '');

  new.is_fiscal_complete := (
    nullif(btrim(coalesce(new.document_type_code, '')), '') is not null
    and v_document_number is not null
    and v_usable_name is not null
    and nullif(btrim(coalesce(new.address, '')), '') is not null
    and new.municipality_id is not null
    and new.organization_type_id is not null
    and new.tribute_id is not null
    and v_usable_email is not null
  );

  if tg_op = 'UPDATE' then
    new.updated_at := now();
  end if;

  return new;
end;
$$;

create or replace function public.rpc_noop()
returns text
language plpgsql
security invoker
set search_path = 'public', 'extensions', 'pg_temp'
as $$
begin
  return 'ok';
end;
$$;

grant execute on function public.rpc_noop() to anon, authenticated, service_role;
