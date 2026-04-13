# Runbook: Post-Deploy Smoke Tests

## Trigger
- Any staging or production migration deployment.

## Command

```bash
DATABASE_URL=<direct_db_url> bash scripts/run-db-smoke-tests.sh
```

## What the Smoke Test Verifies
- Core business tables exist
- Selected helpers and RPCs exist
- `public.rpc_noop()` returns `ok`
- RLS is enabled on critical business tables

## Success Criteria
- Script exits with code `0`
- No assertion failures in SQL output

## Failure Response
1. Stop promotion if the environment is staging.
2. For production:
   - assess blast radius
   - review deploy output
   - decide forward-fix vs rollback per runbooks
3. Record the failure in the PR or incident notes.
