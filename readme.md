# martpos-supabase

Database-first repository for Supabase schema management.

## Project structure
- `supabase/config.toml`: local Supabase CLI project config.
- `supabase/migrations/`: ordered SQL migrations (source of truth for schema history).
- `supabase/seed.sql`: local seed data (synthetic only).
- `sql/`: canonical SQL source organized by object type (`tables`, `rls`, `rpc`, `helpers`, etc.).
- `docs/db/README.md`: database workflow and conventions.
- `docs/db/rls-playbook.md`: RLS patterns and validation checklist.
- `docs/db/runbooks/`: rollback, failed migration, and hotfix procedures.
- `docs/db/structure/README.md`: structure and ownership rules for SQL files.
- `scripts/`: migration naming/safety checks and migration helper.

## Requirements
- Supabase CLI installed.
- Access to the linked Supabase project.

## Common commands
- `supabase link --project-ref <project_ref>`: link local repo to remote project.
- `supabase db pull`: pull remote schema and generate a local migration file.
- `supabase migration list`: compare local and remote migration history.
- `supabase migration new <name>`: create a new migration file.
- `bash scripts/new-migration.sh <name>`: create a timestamped migration template.
- `bash scripts/check-migration-naming.sh`: validate migration filenames.
- `bash scripts/check-migration-safety.sh`: detect risky SQL patterns.

## Recommended workflow
1. Create migration: `supabase migration new <name>`
2. Edit SQL in `supabase/migrations/<timestamp>_<name>.sql`
3. Validate migration locally
4. Check migration alignment: `supabase migration list`
5. Open PR and complete migration + RLS checklist

## Conventions
- Use `snake_case` for tables, columns, constraints, and indexes.
- Keep one logical change per migration.
- Do not modify already-applied migrations in shared environments.
- Never commit secrets or service-role credentials.

## Private repo controls
- Required review ownership is defined in `.github/CODEOWNERS`.
- Security handling and incident guidelines are in `SECURITY.md`.
- CI migration checks are configured in `.github/workflows/db-check.yml`.
- Migration deploy pipeline is configured in `.github/workflows/db-deploy.yml`.

## CI/CD secrets
Configure these GitHub Actions secrets in the `production` environment:
- `SUPABASE_ACCESS_TOKEN`
- `SUPABASE_DB_PASSWORD`
- `SUPABASE_PROJECT_REF`
- `SUPABASE_DB_URL` (optional, recommended if pooler connectivity is unstable in CI)

Example `SUPABASE_DB_URL`:
- `postgresql://postgres:<db_password>@db.<project_ref>.supabase.co:5432/postgres?sslmode=require`
