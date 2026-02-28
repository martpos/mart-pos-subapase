#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "Usage: $0 <migration_name>"
  exit 1
fi

name="$1"
if [[ ! "$name" =~ ^[a-z0-9_]+$ ]]; then
  echo "Migration name must be snake_case: [a-z0-9_]"
  exit 1
fi

ts="$(date +%Y%m%d%H%M%S)"
file="supabase/migrations/${ts}_${name}.sql"

cat > "$file" <<SQL
-- Migration: ${name}
-- Created at: ${ts}

begin;

-- Write schema changes here.

commit;
SQL

echo "Created $file"
