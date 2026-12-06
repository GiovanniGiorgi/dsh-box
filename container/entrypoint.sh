#!/usr/bin/env bash
# Starts dsh (loopback only) and then Caddy in front, with basic auth.
# Arguments passed to the container (`docker run ... image <args>`) go to `dsh web`.
set -euo pipefail

log() { printf 'entrypoint: %s\n' "$*" >&2; }

DSH_INTERNAL_PORT=3080
STARTUP_TIMEOUT="${DSH_STARTUP_TIMEOUT:-300}"
export SITE_ADDRESS="${SITE_ADDRESS:-:8080}"
export AUTH_USER="${AUTH_USER:-admin}"

# --- Basic auth credentials -------------------------------------------------
if [[ -z "${AUTH_PASSWORD_HASH:-}" ]]; then
  if [[ -z "${AUTH_PASSWORD:-}" ]]; then
    log "set AUTH_PASSWORD or AUTH_PASSWORD_HASH (see README)"
    exit 64
  fi
  AUTH_PASSWORD_HASH="$(caddy hash-password --plaintext "$AUTH_PASSWORD")"
fi
export AUTH_PASSWORD_HASH

# --- Static pages -------------------------------------------------------------
# Caddy serves this folder at /static-serve/* (same basic auth as dsh). It
# lives under /data, so it survives rebuilds and upgrades; the harness fills
# it with symlinks to pages generated under /workspace.
export DSH_STATIC_SERVE_DIR="${DSH_STATIC_SERVE_DIR:-/data/static-serve}"
mkdir -p "$DSH_STATIC_SERVE_DIR"

# --- dsh web arguments ------------------------------------------------------
# No --trusted-host: Caddy forwards every request with Host 127.0.0.1:3080.
dsh_args=(web --no-open --port "$DSH_INTERNAL_PORT")

if [[ -n "${DSH_PUBLIC_URL:-}" ]]; then
  dsh_args+=(--public-url "$DSH_PUBLIC_URL")
fi

# --- Starting dsh -------------------------------------------------------------
workdir="$(mktemp -d)"
fifo="$workdir/dsh.out"
token_file="$workdir/token"
mkfifo "$fifo"

# dsh and the agent must not see Caddy's credentials.
env -u AUTH_PASSWORD -u AUTH_PASSWORD_HASH -u AUTH_USER \
  dsh "${dsh_args[@]}" "$@" >"$fifo" 2>&1 &
dsh_pid=$!

# Forward dsh's output to the container logs, hiding the launch token
# and saving it for Caddy.
(
  while IFS= read -r line; do
    if [[ "$line" == "dsh web: http"*"token="* ]]; then
      token="${line##*token=}"
      printf '%s' "${token%%[&#]*}" >"$token_file"
      line="${line%%\?token=*} (token handled by Caddy)"
    fi
    printf '%s\n' "$line"
  done <"$fifo"
) &

waited=0
until [[ -s "$token_file" ]]; do
  if ! kill -0 "$dsh_pid" 2>/dev/null; then
    wait "$dsh_pid" || status=$?
    log "dsh exited during startup (code ${status:-0})"
    exit "${status:-1}"
  fi
  if (( waited >= STARTUP_TIMEOUT )); then
    log "dsh did not print the startup URL within ${STARTUP_TIMEOUT}s"
    kill "$dsh_pid" 2>/dev/null || true
    exit 1
  fi
  sleep 1
  waited=$((waited + 1))
done

DSH_LAUNCH_TOKEN="$(<"$token_file")"
export DSH_LAUNCH_TOKEN
rm -f "$token_file"

# --- Starting Caddy -----------------------------------------------------------
XDG_DATA_HOME=/data XDG_CONFIG_HOME="$workdir" \
  caddy run --config /etc/caddy/Caddyfile --adapter caddyfile &
caddy_pid=$!
log "Caddy listening on ${SITE_ADDRESS}, dsh on 127.0.0.1:${DSH_INTERNAL_PORT}"

# --- Supervision: if either process exits, stop the other --------------------
shutdown() {
  kill -TERM "$caddy_pid" "$dsh_pid" 2>/dev/null || true
}
trap shutdown TERM INT

status=0
wait -n "$dsh_pid" "$caddy_pid" || status=$?
shutdown
wait || true
exit "$status"
