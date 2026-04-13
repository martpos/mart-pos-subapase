# Runbook: Backup and Restore

## Trigger
- Production readiness review
- Scheduled recovery drill
- Incident response requiring data recovery

## Required Decisions
- Backup source of truth
- Retention window
- Target RPO (acceptable data loss window)
- Target RTO (acceptable recovery time)
- Owner for restore authorization

## Restore Drill Steps
1. Identify the backup snapshot to validate.
2. Restore into an isolated environment, never directly over production.
3. Validate schema state:
   - migrations history
   - critical tables
   - critical RPC existence
4. Run smoke tests against the restored database:
   - `DATABASE_URL=<restored_db_url> bash scripts/run-db-smoke-tests.sh`
5. Validate at least one read path and one write path in the application or controlled SQL checks.
6. Record:
   - backup timestamp
   - restore start/end time
   - observed RPO/RTO
   - issues found

## Validation
- Restore completed successfully in an isolated environment.
- Smoke tests passed.
- Observed RPO/RTO are within acceptable targets.

## Evidence Log

| Date | Environment | Backup Timestamp | Restore Duration | RPO | RTO | Result | Notes |
|---|---|---|---|---|---|---|---|
| _pending_ |  |  |  |  |  |  |  |
