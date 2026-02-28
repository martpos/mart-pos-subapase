# Security

## Private Repository Security Rules
- Never commit secrets, access tokens, or service-role credentials.
- Keep `.env*` files with real values out of version control.
- Use least-privilege database roles and rotate credentials periodically.

## Reporting
- Report suspected incidents internally through your team security contact channel.
- Include timeline, affected systems, and immediate containment actions.

## Secret Handling
- Store secrets in a secure secret manager or CI secret store.
- Use `.env.example` only for variable names and non-sensitive placeholders.

## Database Safety
- Treat all SQL migrations as production-impacting code.
- Require review for changes under `supabase/migrations/` and RLS policy updates.
- Include rollback strategy for all schema-altering pull requests.
