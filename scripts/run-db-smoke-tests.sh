#!/usr/bin/env bash
set -euo pipefail

if [[ -z "${DATABASE_URL:-}" ]]; then
  echo "ERROR: DATABASE_URL is required"
  exit 1
fi

if ! command -v psql >/dev/null 2>&1; then
  echo "ERROR: psql is required to run smoke tests"
  exit 1
fi

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SQL_FILE="$ROOT_DIR/scripts/sql/production_smoke.sql"

if [[ ! -f "$SQL_FILE" ]]; then
  echo "ERROR: Missing smoke SQL file: $SQL_FILE"
  exit 1
fi

echo "Running DB smoke tests using $SQL_FILE"
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -f "$SQL_FILE"
echo "DB smoke tests passed."
