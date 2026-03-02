#!/usr/bin/env bash
set -euo pipefail

CATALOG_FILE="docs/db/semantic-codes.json"

if [[ ! -f "$CATALOG_FILE" ]]; then
  echo "ERROR: Missing $CATALOG_FILE"
  exit 1
fi

if ! command -v jq >/dev/null 2>&1; then
  echo "ERROR: jq is required for semantic code validation"
  exit 1
fi

if [[ ! -d "sql" ]]; then
  echo "No sql/ directory found; skipping semantic code check."
  exit 0
fi

sql_codes=()
while IFS= read -r line; do
  sql_codes+=("$line")
done < <(
  rg -No --glob 'sql/**/*.sql' "raise\\s+exception\\s+'([A-Z0-9_]+)'" sql \
  | sed -E "s/.*raise[[:space:]]+exception[[:space:]]+'([A-Z0-9_]+)'.*/\\1/" \
  | sort -u
)

catalog_codes=()
while IFS= read -r line; do
  catalog_codes+=("$line")
done < <(jq -r '.codes[].code' "$CATALOG_FILE" | sort -u)

if [[ ${#sql_codes[@]} -eq 0 ]]; then
  echo "No semantic codes found in sql/**/*.sql."
  exit 0
fi

missing=()
for code in "${sql_codes[@]}"; do
  if ! printf '%s\n' "${catalog_codes[@]}" | grep -Fxq "$code"; then
    missing+=("$code")
  fi
done

if [[ ${#missing[@]} -gt 0 ]]; then
  echo "ERROR: Semantic code(s) used in SQL but missing in $CATALOG_FILE:"
  for code in "${missing[@]}"; do
    echo "  - $code"
  done
  echo
  echo "Add missing codes to $CATALOG_FILE before merging."
  exit 1
fi

version=$(jq -r '.version' "$CATALOG_FILE")
echo "Semantic code check passed. Catalog version: $version"
