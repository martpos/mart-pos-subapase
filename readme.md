# martpos-supabase

Database-first repository for Supabase schema management.

## Project structure
- `supabase/config.toml`: local Supabase CLI project config.
- `supabase/migrations/`: ordered SQL migrations (source of truth for schema history).
- `docs/db/README.md`: database workflow and conventions.

## Requirements
- Supabase CLI installed.
- Access to the linked Supabase project.

## Common commands
- `supabase link --project-ref <project_ref>`: link local repo to remote project.
- `supabase db pull`: pull remote schema and generate a local migration file.
- `supabase migration list`: compare local and remote migration history.
- `supabase migration new <name>`: create a new migration file.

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
