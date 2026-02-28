#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MIGRATIONS_DIR="$ROOT_DIR/supabase/migrations"

if [ ! -d "$MIGRATIONS_DIR" ]; then
  echo "Missing migrations directory: $MIGRATIONS_DIR"
  exit 1
fi

invalid_files=()
while IFS= read -r -d '' file; do
  base="$(basename "$file")"
  if [[ ! "$base" =~ ^[0-9]{14}_[a-z0-9_]+\.sql$ ]]; then
    invalid_files+=("$base")
  fi
done < <(find "$MIGRATIONS_DIR" -maxdepth 1 -type f -name '*.sql' -print0 | sort -z)

if [ ${#invalid_files[@]} -gt 0 ]; then
  echo "Invalid migration filename(s):"
  printf ' - %s\n' "${invalid_files[@]}"
  echo "Expected format: YYYYMMDDHHMMSS_description.sql"
  exit 1
fi

echo "Migration naming check passed."
