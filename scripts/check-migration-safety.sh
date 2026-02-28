#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MIGRATIONS_DIR="$ROOT_DIR/supabase/migrations"

if [ ! -d "$MIGRATIONS_DIR" ]; then
  echo "Missing migrations directory: $MIGRATIONS_DIR"
  exit 1
fi

status=0

while IFS= read -r -d '' file; do
  base="$(basename "$file")"

  if rg -n "drop[[:space:]]+table" "$file" >/dev/null 2>&1; then
    echo "[$base] contains DROP TABLE. Manual review required."
    status=1
  fi

  if rg -n "alter[[:space:]]+table.*disable[[:space:]]+row[[:space:]]+level[[:space:]]+security" "$file" >/dev/null 2>&1; then
    echo "[$base] disables RLS. Manual review required."
    status=1
  fi
done < <(find "$MIGRATIONS_DIR" -maxdepth 1 -type f -name '*.sql' -print0 | sort -z)

if [ "$status" -ne 0 ]; then
  exit 1
fi

echo "Migration safety check passed."
