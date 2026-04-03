# Contributing

## Scope

This repository is database-first and focused on Supabase schema lifecycle.

## Requirements

- Supabase CLI installed and authenticated.
- Access to the linked Supabase project.

## Workflow

1. Create a migration: `supabase migration new <change_name>`.
2. Implement SQL in `supabase/migrations/<timestamp>_<change_name>.sql`.
3. Validate migration locally.
4. Confirm alignment with `supabase migration list`.
5. Open a PR and complete the database checklist.

## Conventions

- Use `snake_case` for tables, columns, indexes, and constraints.
- Keep one logical change per migration file.
- Prefer explicit names, for example `idx_orders_created_at`.
- Do not edit already-applied migrations in shared environments.

## Pull Requests

- Use concise conventional commits, for example `db: add invoices table and rls policies`.
- Include:
  - summary of schema changes,
  - risk and rollback notes,
  - confirmation of migration and RLS review.
