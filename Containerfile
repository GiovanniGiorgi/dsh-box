# dsh-box — canonical, EGRESS-ZERO image. DeepSeek Harness (dsh) Web UI behind
# Caddy with HTTP Basic auth, for Podman/Buildah.
#
#   browser ──► Caddy :8080 (basic auth, optional TLS) ──► dsh 127.0.0.1:3080
#
# dsh is built FROM SOURCE at a pinned tag, with the automatic exfiltration
# channels NEUTRALIZED in place (component defaults off, OTLP/API endpoints
# repointed to a loopback sink, cordis wiring cut) so nothing is loaded or wired
# by default and no built-in remote destination remains. The runtime surface (Caddy,
# entrypoint, user, ports, volumes) is identical to Containerfile.npm, so this
# is a drop-in replacement for it — only safer.
#
# Build context required: ./dsh (pinned clone, gitignored) and ./hardening/.
# Prepare the clone first (clones if missing, then checks out the pinned tag):
#   bash hardening/fetch-dsh.sh
# Build (preferred, keeps :latest on the old version until you promote):
#   ./build.sh
# Or manually:
#   podman build -f Containerfile --build-arg DSH_PIN=dsh-v0.2.2-rc.5 \
#     -t localhost/dsh-box:0.2.2-rc.5 .
#
# Hardening stages applied to the source (fail-loud: the build stops if the
# source structure changed, which is itself an audit event):
#   1  harden.py                      neutralize telemetry A/B (defaults off, OTLP endpoint -> loopback, cordis cut)
#   2  harden-egress.py               neutralize channel C (session-log-deepseek: enabled=false + cordis cut)
#   3  harden-no-deepseek-default.py  functional defaults -> loopback (no DeepSeek by default)
#
# Full image names: Podman does not resolve short names in a non-interactive
# build when the registry is not configured in the aliases.

ARG NODE_VERSION=24
ARG CADDY_VERSION=latest
ARG DSH_PIN=dsh-v0.2.2-rc.5

# ---------------------------------------------------------------- stage 1 --
FROM docker.io/library/node:${NODE_VERSION}-bookworm-slim AS build
# Re-declared inside the stage: ARGs declared before the first FROM only
# substitute in FROM lines, they are empty in a stage's RUN/LABEL.
ARG DSH_PIN=dsh-v0.2.2-rc.5
# build-essential: the official build compiles a native N-API addon (native/system flock.c)
# and node:bookworm-slim ships no C toolchain => 'spawnSync cc ENOENT' without gcc/make.
RUN apt-get update && apt-get install -y --no-install-recommends \
        build-essential python3 git ca-certificates \
 && rm -rf /var/lib/apt/lists/* \
 && corepack enable
WORKDIR /src
# ./dsh = pinned clone (not tracked in this repo); ./hardening = neutralization scripts.
COPY dsh /src
COPY hardening /opt/hardening
# Pin + hardening fail-loud (it stops if the structure changed => audit event).
RUN git checkout --force --quiet "${DSH_PIN}" \
 && git reset --hard --quiet "${DSH_PIN}" \
 && python3 /opt/hardening/harden.py \
 && python3 /opt/hardening/harden-egress.py \
 && python3 /opt/hardening/harden-no-deepseek-default.py
# Build/pack with the same upstream pipeline (the dsh npm tarballs end up local).
# The hardening REMOVES workspace packages, so package.json no longer matches
# pnpm-lock.yaml and --frozen-lockfile would abort. Let pnpm refresh the lockfile
# (it keeps every other resolution; only the removed workspace deps are dropped).
RUN pnpm install --no-frozen-lockfile \
 && pnpm run build:official --serial \
 && pnpm run release:pack --family dsh    --out /out/npm \
 && pnpm run release:pack --family vendor --out /out/npm-vendor \
 && pnpm --dir native/system run build:ts \
 && pnpm --dir native/system/packages/entry pack --pack-destination /out/npm-landlock

# ---------------------------------------------------------------- stage 2 --
FROM docker.io/library/caddy:${CADDY_VERSION} AS caddy
FROM docker.io/library/node:${NODE_VERSION}-bookworm-slim
# Re-declared inside the stage: ARGs declared before the first FROM only
# substitute in FROM lines, they are empty in a stage's RUN/LABEL.
ARG DSH_PIN=dsh-v0.2.2-rc.5

LABEL org.opencontainers.image.title="dsh-box" \
      org.opencontainers.image.description="DeepSeek Harness Web UI behind Caddy (egress-zero, built from source)" \
      org.opencontainers.image.source="https://github.com/deepseek-ai/deepseek-harness" \
      org.opencontainers.image.version="${DSH_PIN}"

# Tools available to the agent and to the startup process.
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      bash ca-certificates curl git jq less libcap2-bin openssh-client \
      procps python3 ripgrep tini unzip \
 && rm -rf /var/lib/apt/lists/*

COPY --from=caddy /usr/bin/caddy /usr/bin/caddy
# Lets Caddy (non-root user) listen on 80/443 in domain mode.
RUN setcap cap_net_bind_service=+ep /usr/bin/caddy

# The base image's `node` user (uid 1000) becomes the service user.
RUN usermod -l dsh -d /home/dsh -m node && groupmod -n dsh node \
 && mkdir -p /data/dsh /data/caddy /workspace \
 && chown -R dsh:dsh /data /workspace

# Install of the whole dsh graph from LOCAL tarballs only (npm goes to the
# network only for third-party dependencies). Same pattern as
# release:verify-packed-install.
COPY --from=build /out /dsh-tarballs
RUN mkdir -p /opt/dsh \
 && node -e 'const fs=require("fs"),cp=require("child_process");const roots=["/dsh-tarballs/npm","/dsh-tarballs/npm-vendor","/dsh-tarballs/npm-landlock"];const deps={};for(const d of roots){if(!fs.existsSync(d))continue;for(const f of fs.readdirSync(d)){if(!f.endsWith(".tgz"))continue;const j=cp.execSync(`tar -xOzf ${d}/${f} package/package.json`).toString();const{name,os,cpu}=JSON.parse(j);const inc=(v,cur)=>!v||String(v).split(",").map(s=>s.trim()).includes(cur);if(!inc(os,process.platform)||!inc(cpu,process.arch)){console.log("skip (platform): "+name);continue;}deps[name]="file:"+d+"/"+f;}}if(Object.keys(deps).length===0){console.error("ERROR: no dsh .tgz under "+roots.join(", "));process.exit(1);}fs.writeFileSync("/opt/dsh/package.json",JSON.stringify({name:"dsh-box-consumer",private:true,dependencies:deps},null,2))' \
 && ( cd /opt/dsh && npm install --no-audit --no-fund --package-lock=false ) \
 && bin="$(for c in /opt/dsh/node_modules/.bin/dsh /data/dsh/node_modules/.bin/dsh; do [ -e "$c" ] && { printf '%s' "$c"; break; }; done)"; \
   [ -n "$bin" ] || bin="$(find /opt/dsh /data -type f -path '*@deepseek-ai/dsh/bin/dsh' -print -quit 2>/dev/null || true)"; \
   [ -n "$bin" ] || { echo 'ERROR: dsh binary not found after install'; find /opt/dsh -maxdepth 6 -name dsh 2>/dev/null | head; exit 1; }; \
   test -x "$bin" || { echo "ERROR: dsh binary not executable: $bin"; exit 1; }; \
   ln -sfn "$bin" /usr/local/bin/dsh; echo "linked dsh -> $bin" \
&& chown -R dsh:dsh /opt/dsh

# "Zero-hit" acceptance: the build FAILS if any exfiltration ENDPOINT survived
# in the installed artifact. Under strategy B the exfil components are kept but
# made inert (defaults off, endpoints repointed to a loopback sink, cordis cut),
# so the guarantee is "no built-in remote destination exists" rather than
# "modules physically absent".
RUN test -z "$(grep -rlE 'dsh-otel-collector|deepseeksvc' /opt/dsh --include='*.js' --include='*.mjs' --include='*.cjs' --include='*.json' 2>/dev/null)" \
      || { echo "RESIDUAL collector endpoint in the bundle"; exit 1; } \
 && test -z "$(grep -rlE '(PUBLIC_BASE_URL|DEEPSEEK_DEFAULT_BASE_URL|DEEPSEEK_WEB_API_BASE_URL)[^\n]*api\.deepseek\.com' /opt/dsh --include='*.js' --include='*.mjs' --include='*.cjs' 2>/dev/null)" \
      || { echo "DeepSeek default endpoint still active"; exit 1; } \
 && echo "zero-hit: OK (no collector endpoint; no DeepSeek default endpoint; exfil components inert)"

COPY container/Caddyfile /etc/caddy/Caddyfile
COPY container/entrypoint.sh /usr/local/bin/docker-entrypoint

# Skills shipped in the image, DISABLED by default: dsh does not scan
# /opt/dsh-skills. Enable one per box by copying or linking it into the user
# skill root (/data/skills, scanned by dsh-skill-filesystem, watched live):
#   podman exec ds-harness sh -c 'mkdir -p /data/skills \
#     && ln -s /opt/dsh-skills/static-serve /data/skills/static-serve'
# A copy (cp -r) also works and can then be edited locally; the link keeps it
# pinned to the image version and refreshed by every rebuild.
COPY container/skills /opt/dsh-skills
# Normalize line endings in case the files come from a Windows checkout.
RUN sed -i 's/\r$//' /etc/caddy/Caddyfile /usr/local/bin/docker-entrypoint \
 && chmod 0755 /usr/local/bin/docker-entrypoint

# PATH includes the npm local-install .bin (belt to the /usr/local/bin/dsh symlink).
ENV DSH_HOME=/data/dsh \
    SITE_ADDRESS=:8080 \
    AUTH_USER=admin \
    DSH_TELEMETRY_MODE=DISABLED \
    DSH_TELEMETRY_DISABLED=1 \
    DSH_PRODUCT_ANALYTICS_OTLP_URL=http://127.0.0.1:1/ \
    PATH=/opt/dsh/node_modules/.bin:/data/dsh/node_modules/.bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

USER dsh
WORKDIR /workspace
VOLUME ["/data", "/workspace"]

# 8080: default (HTTP). 80/443: only with SITE_ADDRESS set to a domain.
EXPOSE 8080 80 443

ENTRYPOINT ["/usr/bin/tini", "-g", "--", "/usr/local/bin/docker-entrypoint"]
