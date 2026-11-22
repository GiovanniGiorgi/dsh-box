#!/usr/bin/env bash
# Build helper for the dsh-box images.
#
# Two build targets:
#
#   ./build.sh              CANONICAL egress-zero image, built FROM SOURCE
#                           (./Containerfile, from the ./dsh clone + ./hardening).
#                           Tags ONLY localhost/dsh-box:<version>. It does NOT
#                           move :latest: test that build's startup, then run
#                             ./build.sh promote <version>
#                           to publish it, so production never sees an untested
#                           version (cautious upgrade).
#
#   ./build.sh npm          SOFT image: dsh from the npm package, telemetry only
#                           DISABLED via env (./Containerfile.npm). Quick-release
#                           channel. Tags ONLY localhost/dsh-box:npm-latest —
#                           no version tag, no :latest.
#
#   ./build.sh promote <v>  smoke-test an already-built canonical <version>:
#                           starts a throwaway 'dsh-box-test', waits until the server
#                           is up, shows the test login and asks you to confirm before
#                           tagging :latest, then removes the test container.
#
# Environment variables:
#   IMAGE          base image name      (default: localhost/dsh-box)
#   CADDY_VERSION  caddy image tag      (default: latest)
#   NODE_VERSION   Node major version   (default: 24)
#   DSH_PIN        source tag for the canonical build
#                  (default: dsh-v0.2.2-rc.5; keep it in sync with hardening/fetch-dsh.sh)
#   DSH_VERSION    npm label/version for the npm build (default: latest)
#
# promote (smoke test) overrides:
#   TEST_PORT          host port for the throwaway test container (default: 18081)
#   DSH_TEST_PASSWORD  test password for the smoke container (default: dsh-test)
#   DSH_SMOKE_TIMEOUT  seconds to wait for the server to come up (default: 60)
#   DSH_ASSUME_YES=1   skip the confirmation prompt (promote without asking)
#
# The canonical build needs the pinned ./dsh clone. If it is missing:
#   bash hardening/fetch-dsh.sh
#
set -euo pipefail

IMAGE="${IMAGE:-localhost/dsh-box}"
CADDY_VERSION="${CADDY_VERSION:-latest}"
NODE_VERSION="${NODE_VERSION:-24}"
DSH_PIN="${DSH_PIN:-dsh-v0.2.2-rc.5}"
DSH_VERSION="${DSH_VERSION:-latest}"
dir="$(cd "$(dirname "$0")" && pwd)"

die() { echo "build.sh: $*" >&2; exit 1; }

case "${1:-}" in
  -h | --help)
    awk 'NR>1 && /^#/ { sub(/^# ?/, ""); print; next } NR>1 { exit }' "$0"
    exit 0 ;;
esac

command -v podman >/dev/null || die "podman not found"

# --- promote: smoke-test the version, then (on confirmation) move :latest ---
if [ "${1:-}" = promote ]; then
  [ $# -eq 2 ] || die "usage: ./build.sh promote <version>"
  v="${2#dsh-v}"; v="${v#v}"; vtag="${v//+/_}"
  podman image inspect "${IMAGE}:${vtag}" >/dev/null 2>&1 \
    || die "image ${IMAGE}:${vtag} not found (build it first)"

  test_name="dsh-box-test"
  test_port="${TEST_PORT:-18081}"
  test_user="${AUTH_USER:-admin}"
  test_pass="${DSH_TEST_PASSWORD:-dsh-test}"
  startup_timeout="${DSH_SMOKE_TIMEOUT:-60}"
  assume_yes="${DSH_ASSUME_YES:-0}"

  # always tear the throwaway container down on exit: promoted, declined or Ctrl-C
  cleanup() { podman rm -f "$test_name" >/dev/null 2>&1 || true; }
  trap cleanup EXIT INT TERM
  podman rm -f "$test_name" >/dev/null 2>&1 || true   # clear any leftover

  echo "==> Starting ${test_name} from ${IMAGE}:${vtag} (test login ${test_user}/${test_pass}, port ${test_port})"
  podman run -d --name "$test_name" \
    -p "127.0.0.1:${test_port}:8080" \
    -e AUTH_USER="$test_user" -e AUTH_PASSWORD="$test_pass" \
    "${IMAGE}:${vtag}" >/dev/null

  echo "==> Waiting up to ${startup_timeout}s for the server to come up ..."
  waited=0; up=0
  while [ "$waited" -lt "$startup_timeout" ]; do
    if ! podman ps -q --filter "name=^${test_name}$" | grep -q .; then
      echo "    ${test_name} exited during startup. Last logs:"
      podman logs --tail 40 "$test_name" 2>&1 || true
      die "startup failed: ${IMAGE}:${vtag} did not stay running"
    fi
    if podman logs "$test_name" 2>&1 | grep -q "Caddy listening"; then up=1; break; fi
    sleep 2; waited=$((waited + 2))
  done
  if [ "$up" != 1 ]; then
    echo "    Server not up within ${startup_timeout}s. Last logs:"
    podman logs --tail 40 "$test_name" 2>&1 || true
    die "startup smoke test failed (never saw 'Caddy listening')"
  fi

  echo
  echo "==> SMOKE TEST PASSED: ${test_name} is UP"
  echo "    URL:        http://localhost:${test_port}   (login ${test_user} / ${test_pass})"
  echo "    Container:  ${test_name}  (image ${IMAGE}:${vtag})"
  echo "    The container stays up while you test it."
  echo

  if [ "$assume_yes" = 1 ]; then
    ans="y"
  else
    printf "Promote %s to %s:latest? [y/N] " "${IMAGE}:${vtag}" "${IMAGE}"
    read -r ans || ans=""
  fi

  case "$ans" in
    y|Y|yes|YES|Yes)
      podman tag "${IMAGE}:${vtag}" "${IMAGE}:latest"
      echo "==> Promoted: ${IMAGE}:latest now points at ${v}. Removing ${test_name}."
      ;;
    *)
      echo "==> Not promoted (${IMAGE}:latest unchanged). Removing ${test_name}."
      ;;
  esac
  exit 0
fi

# --- soft npm channel: one floating tag, nothing else ---
if [ "${1:-}" = npm ]; then
  [ $# -eq 1 ] || die "the npm build takes no extra argument"
  echo "==> Building SOFT npm image ${IMAGE}:npm-latest (dsh@${DSH_VERSION}, Caddy ${CADDY_VERSION}, Node ${NODE_VERSION})"
  podman build --pull=always --no-cache \
    --build-arg "NODE_VERSION=${NODE_VERSION}" \
    --build-arg "CADDY_VERSION=${CADDY_VERSION}" \
    --build-arg "DSH_VERSION=${DSH_VERSION}" \
    --tag "${IMAGE}:npm-latest" \
    --file "${dir}/Containerfile.npm" \
    "$dir"
  cat <<EOF

Soft image ready: ${IMAGE}:npm-latest  (dsh@${DSH_VERSION})
  Telemetry is disabled via env only; DeepSeek endpoints are the npm defaults.
  Use it for a quick release. For the audited egress-zero image: ./build.sh
EOF
  exit 0
fi

# --- canonical: build the egress-zero image from the pinned source ---
[ $# -eq 0 ] || die "unknown argument '${1}' (see --help)"
[ -d "${dir}/dsh/.git" ] || die "missing ./dsh clone: run 'bash hardening/fetch-dsh.sh' first"

version="${DSH_PIN#dsh-v}"; version="${version#v}"; vtag="${version//+/_}"
echo "==> Building canonical egress-zero image ${IMAGE}:${vtag} from ${DSH_PIN} (Caddy ${CADDY_VERSION}, Node ${NODE_VERSION})"
podman build --pull=always --no-cache --layers=false \
  --build-arg "NODE_VERSION=${NODE_VERSION}" \
  --build-arg "CADDY_VERSION=${CADDY_VERSION}" \
  --build-arg "DSH_PIN=${DSH_PIN}" \
  --tag "${IMAGE}:${vtag}" \
  --file "${dir}/Containerfile" \
  "$dir"

cat <<EOF

Canonical egress-zero image ready:
  ${IMAGE}:${vtag}   (source ${DSH_PIN})

:latest was NOT moved on purpose. Test the startup, then publish it:
  ./build.sh promote ${version}
EOF
