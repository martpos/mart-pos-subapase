# RLS Audit

This audit tracks whether MartPOS business tables have explicit, production-reviewable Row Level Security coverage.

Status legend:
- `done` = canonical RLS exists and was reviewed
- `partial` = some coverage exists but audit is incomplete
- `missing` = no canonical RLS found yet
- `n/a` = not user-facing or intentionally service-only

## Current Snapshot

| Area | Table / Group | Canonical RLS | Status | Notes |
|---|---|---:|---|---|
| Public + customers | `customers`, fiscal reference catalogs | yes | partial | Covered in `sql/rls/public_reference_and_customers.sql`; needs explicit test evidence. |
| Fiscal | `electronic_*`, fiscal provider/account tables | yes | partial | Covered in `sql/rls/fiscal_documents.sql`; needs role-path verification. |
| Support | `user_reports` | yes | partial | Covered in `sql/rls/user_reports.sql`; needs automated validation. |
| Sales | `sales`, `sale_items` | no canonical RLS file found | missing | Sensitive revenue data; high priority. |
| Inventory | `products`, `stock_movements` | no canonical RLS file found | missing | High priority due to stock integrity. |
| POS ops | `cash_registers`, `cash_sessions` | no canonical RLS file found | missing | High priority due to register/session control. |
| Employees | `employees`, invitations/roles | no canonical RLS file found | missing | High priority due to access administration. |
| Store core | `stores`, public profile/business hours, verifications | partial | partial | Public profile/business hours appear in migrations; canonical coverage should be expanded/verified. |

## Audit Procedure

For each table/group:
1. Confirm `ENABLE ROW LEVEL SECURITY`.
2. List policies by operation (`SELECT`, `INSERT`, `UPDATE`, `DELETE`).
3. Record whether policies depend on stable server-side identity only.
4. Validate success and failure paths for:
   - `authenticated`
   - `service_role`
   - owner/admin employee flows when applicable
   - cashier restrictions when applicable
5. Link the evidence (SQL snippet, test file, or PR note).

## Required Follow-ups

- Add canonical RLS coverage for business tables currently represented only in migrations.
- Add automated verification for at least the highest-risk tables:
  - `sales`
  - `sale_items`
  - `products`
  - `stock_movements`
  - `cash_sessions`
  - `cash_registers`
  - `employees`

## Evidence Log

| Date | Reviewer | Scope | Result | Evidence |
|---|---|---|---|---|
| 2026-04-12 | Codex | Repository inventory only | Initial gap analysis complete | This file + `docs/db/production-readiness.md` |
