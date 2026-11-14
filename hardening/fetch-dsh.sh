#!/usr/bin/env bash
# Prepare the pinned upstream dsh clone used to build the egress-zero image
# (./Containerfile). The ./dsh folder is gitignored and comes from the official
# repository.
#
# Usage (from the dsh-box root):  bash hardening/fetch-dsh.sh
#
# The tag below is the single control point: keep it in sync with DSH_PIN in
# ./Containerfile and in hardening/APPLY.sh, and with the audited version in the
# study (see EGRESS-ZERO.md). The stages are audited for that tag: a newer tag
# may need the hardening reviewed before it is trusted.
set -euo pipefail

# --- pinned version (edit this) ---
REPO="${DSH_REPO:-https://github.com/deepseek-ai/deepseek-harness}"
PIN="${DSH_PIN:-dsh-v0.2.2-rc.2}"     # audited version from the study: 0.2.2-rc.2
# ---------------------------------

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DSH="$ROOT/dsh"

if [ -d "$DSH/.git" ]; then
  echo "==> Updating existing clone: $DSH"
  git -C "$DSH" remote set-url origin "$REPO" 2>/dev/null || true
  git -C "$DSH" fetch --tags --quiet origin
else
  echo "==> Cloning $REPO -> $DSH"
  git clone --quiet "$REPO" "$DSH"
fi

# The tag must exist before checking it out (typo? too new? the study's tag?).
git -C "$DSH" rev-parse -q --verify "refs/tags/${PIN}^{commit}" >/dev/null \
  || { echo "tag ${PIN} not found in ${REPO} (typo, or a release newer than the audit?)"; exit 1; }

git -C "$DSH" checkout --quiet "$PIN"
git -C "$DSH" reset --hard --quiet "$PIN"   # clean state from the tag

echo "OK: ${DSH} at ${PIN} ($(git -C "$DSH" rev-parse --short HEAD))"
echo "Next: apply the hardening (bash hardening/APPLY.sh) or build (./build.sh)."
