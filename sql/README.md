# SQL Source Structure

This folder is the canonical source for SQL objects by domain. Migrations in
`supabase/migrations/` are still the deployable history.

## Folders
- `tables/`: canonical table definitions and constraints.
- `rls/`: canonical RLS enable statements and policies.
- `rpc/`: canonical function definitions exposed as RPC.
- `helpers/`: internal utility functions/triggers helpers.
- `views/`: view definitions.
- `indexes/`: explicit index definitions.
- `triggers/`: trigger declarations and trigger functions.
- `seeds/`: synthetic seed fragments for local development.
- `_templates/`: reusable migration snippets.

## Workflow
1. Edit canonical SQL files in this `sql/` tree.
2. Create a new migration file.
3. Copy only changed objects into that migration.
4. Validate and deploy.

Do not execute files from this folder directly in production without creating a
migration file.
