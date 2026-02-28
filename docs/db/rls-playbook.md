# RLS Playbook

## Baseline
- Enable RLS on all user-facing tables.
- Add policies in the same migration where a table is created.
- Keep policies explicit by operation: `SELECT`, `INSERT`, `UPDATE`, `DELETE`.

## Tenant-Scoped Tables
- Require tenant ownership checks in every policy.
- Avoid policies that rely on mutable client inputs.
- Prefer server-controlled claims for tenant/user identity.

## Common Patterns
- Read policy: allow only rows where tenant id equals authenticated tenant claim.
- Write policy: enforce row tenant id equals authenticated tenant claim.
- Admin policy: isolate elevated permissions to dedicated roles.

## Anti-Patterns
- Broad `USING (true)` policies on business tables.
- Missing `WITH CHECK` clauses for writes.
- Mixing unrelated conditions into one opaque policy.

## Validation Checklist
- Confirm table has `ENABLE ROW LEVEL SECURITY`.
- Confirm policies cover all required operations.
- Test success and failure paths with representative roles.
