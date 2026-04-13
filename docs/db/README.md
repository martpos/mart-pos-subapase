# Database Workflow (Supabase)

## Folder Structure
- `supabase/migrations/`: schema changes tracked as SQL migrations.
- `supabase/seed.sql`: optional base data (catalogs, defaults, bootstrap data).
- `docs/db/`: conventions and operational notes.
- `docs/db/production-readiness.md`: production readiness checklist and exit criteria.
- `docs/db/audits/`: audit inventories for RLS, performance, and canonical coverage.
- `docs/db/rls-playbook.md`: baseline patterns and anti-patterns for RLS.
- `docs/db/runbooks/`: operational procedures for rollback/failures/hotfixes.
- `docs/db/observability.md`: required DB signals and release checks.
- `docs/db/semantic-codes.json`: semantic error code catalog used by SQL RPC/helpers.
- `docs/db/release-notes.md`: changelog for database-facing contracts (including semantic code catalog version).

## Daily Flow
1. Create a new migration:
   - `supabase migration new <change_name>`
   - or `bash scripts/new-migration.sh <change_name>`
2. Write SQL in the generated file.
3. Test locally before sharing.
4. Commit the migration with related app code.

## Team Rules
- One logical change per migration.
- Do not edit old migrations already applied in shared environments.
- To correct previous behavior, create a new migration.
- Every schema/RPC/helper object touched in `supabase/migrations/**` must be mirrored in canonical SQL under `sql/**`; if missing, create the canonical file in the same PR.
- In canonical SQL (`sql/**`), RPC files must keep only their own canonical `drop function if exists` signature; remove legacy/old-signature drops from canonical files and keep those only in migrations.
- Keep naming in `snake_case`.
- Add indexes for frequent filters and joins.
- Add `created_at` and `updated_at` in business tables when relevant.

## Security Baseline
- Enable RLS for user-facing tables.
- Create explicit policies in the same migration where possible.
- Never store secrets in SQL or repo files.

## Local Checks
- `bash scripts/check-migration-naming.sh`
- `bash scripts/check-migration-safety.sh`
- `bash scripts/check-semantic-codes.sh`
- `bash scripts/report-canonical-coverage.sh`

## Semantic Code Catalog
- Source of truth: `docs/db/semantic-codes.json`.
- Scope: only canonical SQL under `sql/**` (`sql/helpers`, `sql/rpc`), never historical snapshots in `supabase/migrations/**`.
- CI rule: every `raise exception 'SOME_CODE'` in `sql/**/*.sql` must exist in `semantic-codes.json`.
- Versioning: bump `semantic-codes.json.version` when `codes` entries change (add, remove, rename, meaning change).
- Release notes: when bumping catalog `version`, add an entry to `docs/db/release-notes.md` with the new version and semantic-code changes.

## Suggested Commit Messages
- `db: add products table and indexes`
- `db: add order status enum and constraints`
- `db: add rls policies for invoices`
