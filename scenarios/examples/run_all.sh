#!/usr/bin/env bash
set -euo pipefail
DB="${1:-yunbao_04dev_test}"
DIR="$(cd "$(dirname "$0")" && pwd)"
PASS=0
for f in "$DIR"/S*.sql; do
  base="$(basename "$f")"
  out=$(sudo -n -u postgres psql -d "$DB" -v ON_ERROR_STOP=1 -f "$f" 2>&1)
  line=$(printf '%s\n' "$out" | grep 'PASS:' | tail -1)
  echo "[$base] $line"
  PASS=$((PASS + 1))
done
echo "ALL $PASS SCENARIOS PASSED on $DB"
