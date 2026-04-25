-- Migration: drop_legacy_log_subscription_plan_tables
-- Removes unused user activity/device/error log tables, the legacy subscriptions
-- and plans tables (replaced by account_subscriptions + billing_tiers), and
-- subscription_history (replaced by subscription_events).

-- Drop subscription_history before plans (FK: old_plan_id / new_plan_id → plans)
drop table if exists public.subscription_history cascade;

-- Drop subscriptions before plans (FK: plan_id / last_plan_id → plans)
drop table if exists public.subscriptions cascade;

-- Drop plans (was referenced by subscriptions and subscription_history)
drop table if exists public.plans cascade;

-- User activity / device / error log tables
drop table if exists public.user_action_logs cascade;
drop table if exists public.user_device_details cascade;
drop table if exists public.user_device_logs cascade;
drop table if exists public.user_error_logs cascade;
drop table if exists public.user_network_logs cascade;
drop table if exists public.user_onboarding_logs cascade;

-- Page view logs
drop table if exists public.page_view_logs cascade;
