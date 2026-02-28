# Runbook: Hotfix

## Trigger
- Urgent production issue requiring immediate database-level mitigation.

## Steps
1. Triage impact and define minimal safe fix.
2. Implement a dedicated hotfix migration with clear naming.
3. Include rollback notes in the PR description.
4. Get expedited review from designated owners.
5. Apply to staging, run critical smoke checks, then deploy.
6. Follow with a post-incident cleanup migration if needed.

## Guardrails
- Keep hotfix scope minimal and explicit.
- Avoid bundling unrelated schema changes.
- Preserve migration history integrity.
