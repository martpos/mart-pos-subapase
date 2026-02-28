# Database Workflow (Supabase)

## Folder Structure
- `supabase/migrations/`: schema changes tracked as SQL migrations.
- `supabase/seed.sql`: optional base data (catalogs, defaults, bootstrap data).
- `docs/db/`: conventions and operational notes.
- `docs/db/rls-playbook.md`: baseline patterns and anti-patterns for RLS.
- `docs/db/runbooks/`: operational procedures for rollback/failures/hotfixes.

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

## Suggested Commit Messages
- `db: add products table and indexes`
- `db: add order status enum and constraints`
- `db: add rls policies for invoices`
