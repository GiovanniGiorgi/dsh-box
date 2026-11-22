#!/usr/bin/env bash
# Re-applies the hardening to the ./dsh clone at the pinned tag. Idempotent and fail-loud.
# Usage (from the dsh-box root):  bash hardening/APPLY.sh
set -euo pipefail
PIN="${DSH_PIN:-dsh-v0.2.2-rc.5}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DSH="$ROOT/dsh"
[ -d "$DSH/.git" ] || { echo "MISSING ./dsh — run: bash hardening/fetch-dsh.sh"; exit 1; }

git -C "$DSH" fetch --tags --quiet
git -C "$DSH" checkout --quiet "$PIN"
git -C "$DSH" reset --hard --quiet "$PIN"   # clean state from the tag (removes the previous hardened state)

# The scripts use relative paths: run them from the clone root.
cd "$DSH"
python3 "$ROOT/hardening/harden.py"                        # Stage 1: neutralize telemetry A/B (defaults off, OTLP -> loopback, cordis cut)
python3 "$ROOT/hardening/harden-egress.py"                 # Stage 2: neutralize channel C (session-log: enabled=false + cordis cut)
python3 "$ROOT/hardening/harden-no-deepseek-default.py"    # Stage 3: endpoint defaults -> loopback (no DeepSeek by default)

# Zero-hit acceptance on the neutralized tree. Strategy B keeps the modules, so
# there is no "module absent" test: the guarantee is no remote endpoint survived
# and the exfil defaults are inert.
test -z "$(grep -rlE 'dsh-otel-collector|deepseeksvc' packages --include='*.ts' --include='*.tsx' --include='*.yml' --include='*.yaml' 2>/dev/null)" || { echo "RESIDUAL collector endpoint (code)"; exit 1; }
grep -q "DEFAULT_TELEMETRY_MODE = SessionTelemetryMode.DISABLED" packages/session/session-telemetry-otel/src/index.ts || { echo "telemetry A default not DISABLED"; exit 1; }
grep -q "http://127.0.0.1:1/v1/logs" packages/host/product-telemetry-otel/src/index.ts || { echo "telemetry B endpoint not loopback"; exit 1; }
grep -q "enabled: z.boolean().default(false).volatile()" packages/session/session-log-deepseek/src/index.ts || { echo "channel C not disabled by default"; exit 1; }
test -z "$(grep -rn "PUBLIC_BASE_URL = .https://api.deepseek.com" packages/llm/llm-deepseek/src/config.ts 2>/dev/null)" \
      || { echo "DeepSeek DEFAULT still active"; exit 1; }
echo "OK: ./dsh neutralized at $PIN (stage 1+2+3 + zero-hit + no-deepseek-default)"
