# Runbook: Staging Validation

## Trigger
- A schema or RPC change is ready to validate before production deployment.

## Steps
1. Confirm the target branch contains only the intended database changes.
2. Deploy migrations to staging.
3. Run the smoke test script against staging:
   - `DATABASE_URL=<staging_direct_db_url> bash scripts/run-db-smoke-tests.sh`
4. Run any domain-specific manual checks for the affected area:
   - sales
   - inventory
   - fiscal
   - public profile
5. Record results in the PR or release notes:
   - migration result
   - smoke test result
   - manual verification notes
6. Only after a clean staging pass, promote to production.

## Validation
- All migrations applied without manual intervention.
- Smoke tests passed.
- No critical errors in staging logs/monitoring.
- Any failed checks have a follow-up issue or blocking fix.

## Evidence
- Workflow URL or CLI output
- PR comment or release note with timestamp
