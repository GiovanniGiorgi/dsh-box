#!/usr/bin/env bash
# Usage: diff-audit.sh <old-tag> <new-tag>
set -euo pipefail
OLD=$1 NEW=$2
echo "== 1. New/removed URLs (sources and bundles) =="
git diff -U0 "$OLD" "$NEW" -- '*.ts' '*.tsx' '*.yml' '*.yaml' \
  | grep -E '^[+-].*https?://' | grep -vE 'example\.|\.test|w3\.org|json-schema|github\.com/deepseek-ai/deepseek-harness' || echo "(none)"
echo "== 2. Bundle lines changed (what gets mounted) =="
git diff "$OLD" "$NEW" -- 'packages/bundle/*/cordis.patch.yml' \
  | grep -E '^[+-]\s*-?\s*id:' || echo "(none)"
echo "== 3. New telemetry-like components =="
git diff --name-status "$OLD" "$NEW" | grep -iE 'telemetry|analytics|otel|tracker|beacon' || echo "(none)"
echo "== 4. Default URLs in Config =="
git diff -U0 "$OLD" "$NEW" -- 'packages/**/src/*.ts' | grep -E "^\+.*\.default\('https?://" || echo "(none)"
echo "== 5. New !!js expressions (run at boot) =="
git diff -U0 "$OLD" "$NEW" -- '*.yml' | grep -E '^\+.*!!js' || echo "(none)"
echo "== 6. Session-event consumers (new capture hooks) =="
git diff -U0 "$OLD" "$NEW" -- 'packages/**/src/*.ts' | grep -E "^\+.*'(session/event|feedback/|session-telemetry/record)'" || echo "(none)"
echo "== 7. New requiredStartupEntryIds / DSH_ env =="
git diff -U2 "$OLD" "$NEW" -- packages/boot/app-boot/src | grep -E '^\+.*(requiredStartupEntryIds|DSH_[A-Z_]+)' || echo "(none)"
