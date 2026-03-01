# Database File Structure

## Goal
Keep SQL organized for daily editing, while preserving immutable migration
history in `supabase/migrations/`.

## Rule of Thumb
- Canonical edit location: `sql/**`
- Deploy/audit location: `supabase/migrations/**`

## Object Ownership
- Tables: `sql/tables/*.sql`
- RLS: `sql/rls/*.sql`
- RPC: `sql/rpc/*.sql`
- Helpers: `sql/helpers/*.sql`

## Change Procedure
1. Update canonical file.
2. Create migration.
3. Paste only changed SQL into migration.
4. Run naming/safety checks.
5. Deploy with CI.
