# Runbook: Rollback

## Trigger
- Migration introduced schema or policy behavior that blocks critical flows.

## Steps
1. Identify the exact migration filename and deployment timestamp.
2. Assess blast radius: affected tables, functions, policies, and services.
3. Prepare a corrective forward migration (preferred) or controlled rollback SQL.
4. Apply in staging and validate critical paths.
5. Apply in production during an approved window.
6. Verify data integrity and access behavior.

## Notes
- Prefer forward-fix migrations over editing historical files.
- Document actions and outcomes in incident or PR notes.
