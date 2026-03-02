# DB Release Notes

This file tracks database-facing contract changes consumed by clients.

## Entry Template

- Date: YYYY-MM-DD
- Scope: migration / rpc / helper
- Summary: short description
- Semantic Catalog Version: v<semantic-codes.json.version>
- Semantic Codes:
  - Added: CODE_A, CODE_B
  - Changed: CODE_C (old behavior -> new behavior)
  - Removed: CODE_D
- Notes: compatibility, rollout or frontend impact

## 2026-03-02

- Date: 2026-03-02
- Scope: docs / ci
- Summary: enforce semantic code catalog consistency in CI and formalize release-note version tracking.
- Semantic Catalog Version: v1
- Semantic Codes:
  - Added: none
  - Changed: none
  - Removed: none
- Notes: PRs now fail if SQL introduces `raise exception 'CODE'` not registered in `docs/db/semantic-codes.json`.
