#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "Canonical coverage inventory"
echo

for dir in sql/tables sql/rpc sql/helpers sql/rls sql/indexes sql/triggers sql/views; do
  count=$(find "$dir" -type f ! -name '.gitkeep' | wc -l | tr -d ' ')
  printf '%-18s %s\n' "$dir" "$count file(s)"
done

echo
echo "Likely missing core canonical table files:"
for name in employees cash_registers categories; do
  if [[ -f "sql/tables/${name}.sql" ]]; then
    echo "  present: $name"
  else
    echo "  missing: $name"
  fi
done
