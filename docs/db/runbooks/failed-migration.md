# Runbook: Failed Migration

## Trigger
- Migration fails in CI, staging, or production.

## Steps
1. Capture exact SQL error and failing statement.
2. Confirm local and remote migration history with `supabase migration list`.
3. Check object existence and dependency order.
4. Create a new corrective migration to resolve failure cause.
5. Re-run migration in staging.
6. Promote only after successful verification.

## Validation
- Schema objects exist with expected structure.
- RLS policies are present and enforce intended access.
- Application-critical queries and writes succeed.
