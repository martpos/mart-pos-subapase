## Summary
- What changed:
- Why this change is needed:
- Scope (tables/functions/policies affected):

## Risk & Rollback
- Risk level: `low` / `medium` / `high`
- Potential impact:
- Rollback plan:

## Migration Checklist
- [ ] A new migration was created using `supabase migration new <name>`
- [ ] Existing applied migrations were **not** modified
- [ ] Migration SQL is focused to one logical change
- [ ] Naming uses `snake_case` and explicit names for constraints/indexes when relevant
- [ ] Migration was tested locally before opening this PR
- [ ] No secrets or credentials were added to SQL or committed files

## RLS & Security Checklist
- [ ] RLS impact was reviewed for all affected tables
- [ ] Policies were added/updated when required
- [ ] Policy coverage was manually verified for expected roles (e.g. anon/authenticated/service role)
- [ ] Permission changes (`GRANT`/`REVOKE`) were reviewed if applicable

## Performance Checklist
- [ ] Indexes were added/updated for new query-heavy columns when needed
- [ ] Query impact was considered for changed views/functions/policies

## Validation
- [ ] `supabase migration list` reviewed (local vs remote state is aligned)
- [ ] App behavior validated with the updated schema
- [ ] Manual verification notes are included below

## Manual Verification Notes
- Steps run:
- Result:

## Additional Context (Optional)
- Related issue(s):
- Follow-up work:
