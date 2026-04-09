# Repository Guidelines

## Project Structure & Module Organization

This repository is currently database-first and organized around Supabase:

- `supabase/config.toml`: local Supabase CLI project configuration.
- `supabase/migrations/`: ordered SQL migrations (source of truth for schema history).
- `sql/rpc/`: canonical RPC definitions grouped by domain folder.
  - `sql/rpc/employee/`: employee/invitation/auth-employee related RPCs.
  - `sql/rpc/product/`: product-related RPCs.
  - `sql/rpc/cash_register/`: cash-register related RPCs.
  - `sql/rpc/rpc_noop.sql`: lightweight smoke-test RPC.
- `docs/db/README.md`: database workflow and conventions.
- `.github/pull_request_template.md`: PR checklist for schema and RLS validation.
- `.agents/` and `skills-lock.json`: local agent/skill metadata; keep if required by your tooling.

Add new schema changes only through `supabase/migrations/` using timestamped migration files.
Keep new RPC SQL files under `sql/rpc/<domain>/` (do not place new domain RPCs at `sql/rpc/` root).
Any object changed/created in migrations must also be reflected in canonical SQL under `sql/**` (tables in `sql/tables`, RPC in `sql/rpc`, helpers in `sql/helpers`, etc.); if the canonical file does not exist yet, create it in the same change.
In canonical SQL under `sql/**`, each RPC file may only include `drop function if exists` for its own canonical signature; do not keep legacy/old-signature drops there (legacy drops belong only in migrations).

## Build, Test, and Development Commands

- `supabase link --project-ref <project_ref>`: links local repo to remote Supabase project.
- `supabase db pull`: pulls remote schema and writes a migration file locally.
- `supabase migration list`: compares local and remote migration history.
- `supabase migration new <name>`: creates a new migration file for manual SQL changes.

Example flow:

```bash
supabase migration new add_products_table
# edit SQL file
supabase migration list
```

## Coding Style & Naming Conventions

- Write SQL using `snake_case` for tables, columns, constraints, and indexes.
- Keep migrations focused: one logical change per file.
- Prefer explicit constraint/index names (e.g., `idx_orders_created_at`).
- Do not edit old migrations that were already applied in shared environments; create a new corrective migration.
- Semantic codes (`raise exception 'SOME_CODE'`) are documented in `docs/db/semantic-codes.json`.
- Any new semantic code added in `sql/helpers/` or `sql/rpc/` must be added to `docs/db/semantic-codes.json` in the same PR/commit.
- Do not register semantic codes from historical snapshots in `supabase/migrations/**`; the catalog scope is only canonical SQL under `sql/**`.

## Testing Guidelines

There is no automated test suite in this repo yet. For now:

- Validate each migration locally before opening a PR.
- Confirm migration alignment with `supabase migration list`.
- Manually verify RLS policies and permissions when tables are added/modified.

## Commit & Pull Request Guidelines

- Follow concise Conventional Commit style seen in history, e.g.:
  - `chore: add initial Supabase schema migration`
  - `db: add invoices table and rls policies`
- PRs should include:
  - brief summary of schema changes,
  - risk/rollback notes,
  - confirmation that migration/RLS checklist items are completed.

## Security & Configuration Tips

- Never commit secrets or service-role credentials.
- Keep `supabase/.temp/` untracked (already ignored).
- Treat migration SQL as production-impacting code and review accordingly.
