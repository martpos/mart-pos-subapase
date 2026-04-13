# Database Production Readiness

This document is the source of truth for deciding when the MartPOS Supabase database can be called production-ready.

Status legend:
- `[ ]` Not started
- `[-]` In progress
- `[x]` Done
- `[!]` Blocked / needs evidence

## Master Checklist

- [-] Tests DB pasando
- [-] RLS audit completa
- [-] Performance review hecha
- [-] Staging deploy validado
- [ ] Backup/restore probado
- [ ] Observabilidad activa
- [-] Runbooks aprobados
- [-] Canonicals completos
- [-] Smoke tests post-deploy definidos

## Exit Criteria

### 1) Tests DB pasando
- A reproducible DB test command exists and is documented.
- Core RPCs have automated verification for success and failure paths.
- Security-sensitive flows validate role restrictions.
- The test suite runs against a disposable database before merge/deploy.

Current status:
- Existing checks validate naming, migration safety, and semantic codes.
- Missing behavior tests for RPCs, RLS, and production smoke validation.

### 2) RLS audit completa
- Every user-facing table is listed in an audit inventory.
- Each table has explicit RLS status and policy owner.
- Sensitive tables have tested `SELECT`/`INSERT`/`UPDATE`/`DELETE` coverage.
- Audit evidence is stored in `docs/db/audits/rls-audit.md`.

### 3) Performance review hecha
- Critical queries/RPCs are inventoried.
- Each critical query has an owner, an expected usage pattern, and index review notes.
- Expensive paths have `EXPLAIN (ANALYZE, BUFFERS)` evidence from staging or a safe clone.

### 4) Staging deploy validado
- There is a staging deployment workflow.
- Migrations apply successfully in staging before production.
- Smoke tests run after staging deploy.
- Validation notes are recorded in the PR or release checklist.

### 5) Backup/restore probado
- Production backup source and retention are documented.
- Restore procedure is written and tested.
- RPO/RTO are agreed and recorded.
- At least one restore drill has a dated evidence note.

### 6) Observabilidad activa
- Slow queries, lock contention, failed RPCs, and migration failures are monitored.
- Operational owners know where to inspect alerts and dashboards.
- Fiscal and sales-critical errors have a reporting path.

### 7) Runbooks aprobados
- Failed migration, rollback, hotfix, staging validation, backup/restore, and post-deploy smoke runbooks exist.
- Owners have reviewed and accepted them.

### 8) Canonicals completos
- Tables, RPCs, helpers, RLS, triggers, views, and indexes touched in migrations exist in canonical SQL.
- Canonical coverage is reviewed as part of PR validation.
- `sql/indexes/**` is used instead of leaving index definitions implicit in historical migrations only.

### 9) Smoke tests post-deploy definidos
- A smoke test script exists and is runnable with `DATABASE_URL`.
- The smoke test verifies:
  - critical tables exist
  - selected RPCs/helpers exist
  - `rpc_noop()` responds
  - RLS is enabled on critical tables
- Production deploy can execute the smoke test after migrations.

## Immediate Priorities

1. Land a first smoke test runner and wire it to deploy workflows.
2. Create the first-pass RLS and canonical coverage audits.
3. Establish a performance review inventory for sales, inventory, and fiscal RPCs.
4. Add staging validation and backup/restore runbooks with explicit evidence requirements.

## Evidence Rules

Do not mark an item complete without evidence:
- link to script/workflow
- PR number
- dated validation note
- screenshot/query-plan attachment in the PR when relevant
