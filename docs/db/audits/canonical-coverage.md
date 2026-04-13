# Canonical Coverage Audit

This audit tracks whether the production database can be reasoned about from canonical SQL files instead of historical migrations only.

## Current Snapshot

| Area | Status | Notes |
|---|---|---|
| RPCs | strong | `sql/rpc/**` is broadly populated across core domains. |
| Helpers | partial | `sql/helpers/**` exists and covers core helper functions. |
| Tables | improving | Core missing table canonicals for `employees`, `cash_registers`, and `categories` were added on 2026-04-12; more review is still needed for full parity with live schema. |
| RLS | partial | Only a subset of business domains has canonical RLS coverage. |
| Indexes | missing | `sql/indexes/**` is currently empty. |
| Triggers | partial | Trigger canonicals exist but coverage is not complete. |
| Views | unknown | No active canonical views beyond placeholder directory. |

## High-Priority Missing Canonicals

Current follow-up focus:

- indexes supporting sales, inventory, analytics, and fiscal queries
- broader review of store/public-profile/fiscal canonical parity against latest migrations

## Completion Rule

Do not mark canonical coverage complete until:
- every object changed in migrations is represented in `sql/**`
- critical indexes are explicit in `sql/indexes/**`
- RLS for sensitive tables is represented in `sql/rls/**`

## Evidence Log

| Date | Reviewer | Result | Evidence |
|---|---|---|---|
| 2026-04-12 | Codex | Initial gap inventory complete | This file + `scripts/report-canonical-coverage.sh` |
