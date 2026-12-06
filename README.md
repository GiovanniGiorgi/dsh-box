# dsh-box

Self-hosted packaging of **DeepSeek Harness (`dsh`)** behind Caddy for Podman/Buildah
(rootless, SELinux, systemd/Quadlet), with built-in **anti-exfiltration hardening**.

The container runs `dsh` on loopback and exposes it through a password-protected Caddy
reverse proxy in the same container:

```
browser ──► Caddy :8080 (password) ──► dsh 127.0.0.1:3080
            └────────── same container ──────────┘
```

Two images are provided, both exposing the same runtime surface (drop-in for one another):

- **`Containerfile`** — the **canonical, egress-zero** image: `dsh` built **from source** at a pinned tag with the telemetry modules **removed**, channel C cut, and **no DeepSeek endpoint by default** (defaults point at loopback). Recommended.
- **`Containerfile.npm`** — the **soft**, quick-release image: `dsh` from the npm package `@deepseek-ai/dsh` with telemetry only **disabled via environment variables** (the code is not modified). One stage, no source audit; tagged `localhost/dsh-box:npm-latest`.

Reference docs: [`EGRESS-ZERO.md`](EGRESS-ZERO.md) (applied state), [`AUDIT-TELEMETRIA.md`](AUDIT-TELEMETRIA.md) (evidence), [`AUDIT-RC5.md`](AUDIT-RC5.md) (re-audit of the current pin), [`HARDENING-BUILD.md`](HARDENING-BUILD.md) (build-from-source recipe and future audit).

## Contents

Copy the whole project folder onto the server. It contains:

| File | Contents |
|---|---|
| `build.sh` | `./build.sh` builds the canonical egress-zero image from source; `./build.sh npm` builds the soft npm image; `./build.sh promote <version>` moves `:latest` after testing |
| `Containerfile` | **Canonical / egress-zero**: `dsh` built from source with the exfiltration channels removed, behind Caddy |
| `Containerfile.npm` | **Soft**: `dsh` from npm, telemetry disabled via env only; quick channel, tagged `:npm-latest` |
| `Containerfile.browser` | Optional headless-browser variant (Chromium + fonts), layered on top of the canonical image |
| `hardening/` | `harden.py` (removes telemetry A/B), `harden-egress.py` (cuts channel C), `harden-no-deepseek-default.py` (default → loopback), `fetch-dsh.sh`, `APPLY.sh`, `patches/` |
| `EGRESS-ZERO.md` | What was removed/repointed, what remains (visible LLM config) and why |
| `dsh/` | Clone of the upstream source (pinned to `dsh-v0.2.2-rc.5`), **excluded from git**; this is the source of the hardened build |
| `container/Caddyfile` | Password, Origin check, static pages (`/static-serve/`), forwarding to `dsh` |
| `container/entrypoint.sh` | Starts `dsh`, captures its token, then starts Caddy |
| `dsh.container` | Quadlet unit to run it as a systemd service |
| `compose.yaml` | For `podman compose` / podman-compose |
| `.env.example` | Configuration variables |

## Security: egress-zero

The goal is that **nothing leaves on its own** toward DeepSeek, and that models are used
**only** through the configuration section. The hardening is re-appliable with
`bash hardening/APPLY.sh` (fail-loud: it stops if the source structure changes, turning
that into an audit event). Stages:

| Stage | Script | Effect on the code |
|---|---|---|
| 1 | `hardening/harden.py` | removes the **telemetry** modules `session-telemetry-otel` (transcript on 👍) and `product-telemetry-otel` (analytics/fingerprint) |
| 2 | `hardening/harden-egress.py` | **removes** channel C `session-log-deepseek` (logs attached to DeepSeek API calls, default-ON) |
| 3 | `hardening/harden-no-deepseek-default.py` | default **functional** endpoints → **loopback** (`http://127.0.0.1:8000`): no `api.deepseek.com` by default |

The **LLM configuration section stays visible and usable** (Models page, account,
providers): providers are inert unless configured. To re-enable DeepSeek, in a trusted
layer:

```
DEEPSEEK_BASE_URL=https://api.deepseek.com/anthropic
DEEPSEEK_SEARCH_BASE_URL=https://api.deepseek.com/v1/tools
```

Build the canonical egress-zero image (`Containerfile`):

```bash
bash hardening/fetch-dsh.sh    # clones ./dsh if missing, checks out the pinned tag
./build.sh                     # builds localhost/dsh-box:<version> (does NOT move :latest)
./build.sh promote 0.2.2-rc.5  # smoke-tests dsh-box-test, confirms, then tags :latest
```

Beyond the code, the durable barrier is the **default-deny network** (Podman
`--internal` / `nft`): see [`EGRESS-ZERO.md`](EGRESS-ZERO.md) §4.

## Requirements

- Podman 4.4 or later (Quadlet and `--userns=keep-id:uid=…`). Rootless is fine, i.e. run it as a normal user.
- For the build: internet access to the npm registry (`registry.npmjs.org`), Docker Hub, and the Debian repositories. Nothing else is needed on the host: no git, Node, or compilers.

## Build

Two images, two build paths: `./build.sh` builds the **canonical egress-zero**
image from source; `./build.sh npm` builds the **soft npm** image.

### Canonical: egress-zero (recommended)

Needs the pinned `./dsh` clone. Prepare it, build, test the startup, then publish:

```bash
bash hardening/fetch-dsh.sh   # clone ./dsh if missing + checkout the pinned tag
./build.sh                    # builds localhost/dsh-box:<version>; does NOT move :latest
./build.sh promote <version>  # after testing the startup, point :latest at it
```

Each run starts from scratch: it re-downloads the Node/Caddy base images, does not
reuse the cache, applies the three hardening stages to the source (it fails loudly
if the structure changed), and runs the zero-hit acceptance checks. It tags **only**
`localhost/dsh-box:<version>` — `:latest` (and therefore the systemd service) stays
on the previous, already-tested version until you run `promote`.
`promote` is not a blind retag: it starts a throwaway `dsh-box-test` container (login
`admin` / `dsh-test`, host port `18081`), waits until the server is up, shows the test
login and asks you to confirm before tagging `:latest`, then removes the test container
whether or not you confirm. Every previously
built image is kept (nothing is auto-removed), so rollback is always available; clean
up with `podman image prune` when you want.

Environment overrides: `IMAGE` (default `localhost/dsh-box`), `CADDY_VERSION`
(default `latest`), `NODE_VERSION` (default `24`), `DSH_PIN` (the source tag). The
pin lives at the top of `hardening/fetch-dsh.sh` and in `Containerfile`
(`dsh-v0.2.2-rc.5`, re-audited in [`AUDIT-RC5.md`](AUDIT-RC5.md)); the hardening is
audited for that tag, so treat a newer tag as something to re-audit rather than a
drop-in.

### Soft: npm quick channel

```bash
./build.sh npm                # builds localhost/dsh-box:npm-latest (default npm "latest")
```

`dsh` comes straight from the npm package with telemetry disabled via env only (the
code is not modified) — the quick, un-audited path. It tags **only**
`localhost/dsh-box:npm-latest`: no version tag and no `:latest`, so it never touches
the canonical deployment. Pin the npm release with `DSH_VERSION=<version> ./build.sh npm`.

### `dsh` version

The **soft** image gets `dsh` from the npm package `@deepseek-ai/dsh`, which already contains the compiled Web UI and the Landlock sandbox launcher for Linux x64 and arm64; the **canonical** image builds that same package from source. The npm labels are the ones the project publishes:

- `latest`: the newest release, stable if one exists, otherwise the latest release candidate. This is what people using `npx @deepseek-ai/dsh` get.
- `next`: the next release in preparation.
- `alpha`: more frequent, less battle-tested development versions.

The `master` branch is not published to npm, so it cannot be installed that way. To find out which version an image contains:

```bash
podman image inspect --format '{{ index .Labels "org.opencontainers.image.version" }}' localhost/dsh-box:latest
```

## Headless browser variant (optional)

If the agent needs to browse the web (the official *browser-use* integration with the Playwright MCP provider), you need an image with Chromium and fonts. It builds on top of the canonical image:

```bash
podman build --no-cache -f Containerfile.browser -t localhost/dsh-box:browser .
```

This requires `@deepseek-ai/dsh` ≥ 0.2.2-rc.1 in the canonical image (today's `./build.sh` standards already satisfy it). Then add the two packages to the profile and point the provider at the system browser:

```yaml
- name: '@deepseek-ai/dsh-browser-use'
- name: '@deepseek-ai/dsh-experimental-browser-use-playwright-mcp'
  config:
    mode: launch
    headless: true
    executablePath: /usr/local/bin/chromium-headless
```

`/usr/local/bin/chromium-headless` is the wrapper included in the variant that adds
`--no-sandbox` and `--disable-dev-shm-usage`, both required inside a rootless container
(Chromium's own sandbox is unusable, `/dev/shm` is small).
To use the variant, pass the `browser` tag instead of `latest` in `podman run`, in the
Quadlet, or in the compose file: ports and volumes do not change. Note: the integration
is experimental, Chromium only, and screenshots require a model route with image support.

## Quick test, without persistence

```bash
podman run -d --rm --name dsh -p 8080:8080 -e AUTH_PASSWORD=admin localhost/dsh-box:latest
```

Open `http://<server>:8080` and log in with `admin`/`admin`. On stop (`podman stop dsh`) the container and its data disappear.

## Validating the configuration without a build

The image contains the Caddy binary, so the configuration can be validated before
starting the service. The `{$VAR}` placeholders in the `Caddyfile` come from the
environment variables (the same ones as in the env file); here they are placeholders,
because what matters is that the file is syntactically correct and that the substitutions
resolve:

```bash
podman run --rm -e SITE_ADDRESS=':8080' -e AUTH_USER=admin \
  -e AUTH_PASSWORD_HASH='$2a$14$x' -e DSH_LAUNCH_TOKEN=verifica \
  -e XDG_DATA_HOME=/tmp \
  --entrypoint caddy localhost/dsh-box:latest \
  validate --config /etc/caddy/Caddyfile --adapter caddyfile
```

`XDG_DATA_HOME` pointed at a writable directory is needed by `validate`, which otherwise
tries to prepare the local CA in the service home and reports a spurious error. For the
real behavior (password, Origin check, token exchange) you still have the manual browser
test from the previous section.

## Normal usage

```bash
mkdir -p ~/dsh-workspace
```

```bash
podman run -d --name dsh -p 8080:8080 --env-file .env --userns=keep-id:uid=1000,gid=1000 -v dsh-data:/data -v ~/dsh-workspace:/workspace:Z localhost/dsh-box:latest
```

- `--userns=keep-id:uid=1000,gid=1000`: the container's `dsh` user (uid 1000) maps to your user on the host, so files created by the agent in `~/dsh-workspace` stay yours. Without this option they belong to a "subordinate" uid and you would need `podman unshare` to manage them.
- `:Z` on the bind mount: required with SELinux (Fedora, RHEL, Alma, Rocky); harmless elsewhere.
- `--env-file .env`: values go **without quotes**, including the password hash.

## As a systemd service (Quadlet)

As a normal user:

```bash
mkdir -p ~/.config/containers/systemd ~/.config/dsh ~/dsh-workspace
cp dsh.container ~/.config/containers/systemd/
cp .env.example ~/.config/dsh/dsh.env
```

Fill in `~/.config/dsh/dsh.env`, then:

```bash
systemctl --user daemon-reload
systemctl --user start dsh
loginctl enable-linger "$USER"
```

`enable-linger` keeps the service running even when you are not logged in. Read the logs with `journalctl --user -u dsh -f`. After a new build: `systemctl --user restart dsh`.

## Password not in plaintext

```bash
podman run --rm -it --entrypoint caddy localhost/dsh-box:latest hash-password
```

The command prompts for a password and prints the `$2a$14$…` hash. Put it in
`AUTH_PASSWORD_HASH=` in the env file, without quotes, and remove `AUTH_PASSWORD`.

## Access: LAN and reverse proxy

The same rules as the Docker version apply: no allow-list of hosts, you can log in from
any name or IP with the password, and requests from other sites get a 403. With an
external reverse proxy that handles the certificate:

- point it at `http://127.0.0.1:8080` (same host) or `http://<server>:8080`;
- publish it at the root of the domain, forward WebSockets, and let the `Authorization` header through;
- if it rewrites the Host it must send `X-Forwarded-Host`; with `X-Forwarded-Proto: https` the cookie becomes `Secure`.

Specific to Podman/Linux:

- **Firewall.** With rootless Podman, published ports go through the host firewall. To open 8080 to the LAN with firewalld: `sudo firewall-cmd --permanent --add-port=8080/tcp && sudo firewall-cmd --reload`. If the proxy is on the same host and you do not need the LAN, publish locally only: `-p 127.0.0.1:8080:8080`.
- **Ports below 1024** (only if you have Caddy do HTTPS with `SITE_ADDRESS=domain`): from rootless you need `sudo sysctl net.ipv4.ip_unprivileged_port_start=80` (persistent in `/etc/sysctl.d/`) or Podman as root.

## Static pages (`/static-serve/`)

Caddy serves the folder `DSH_STATIC_SERVE_DIR` (default `/data/static-serve`, inside the
persistent `/data` volume; created at startup by the entrypoint) at
`http(s)://<host>/static-serve/…`, behind the **same basic auth** as dsh. The intended
use is the harness publishing pages it generates: write them under `/workspace` and
drop a symlink (or a folder of symlinks) into the served folder:

```bash
# dentro il container, come utente dsh
ln -s ../workspace/reports/r1 /data/static-serve/r1
# poi apri http(s)://<host>/static-serve/r1/ (autenticati)
```

- Caddy follows symlinks; the target must exist **inside the container**: a link to
  `/workspace` breaks (404, never a crash) if the container starts without that mount.
- No `browse`: only known paths answer; anything unknown is 404. A directory URL
  redirects to `…/` and serves its `index.html`.
- The prefix is handled by Caddy **before** the catch-all that forwards to dsh: under
  `/static-serve/` nothing reaches dsh anymore (the prefix was chosen precisely because
  dsh does not use it).
- Everything stays under the same password by design. A future public path (e.g.
  `/public-serve/`) would need its own block **without** `basic_auth`: deliberate
  choice, not implemented.

### SPAs with router deep links (`.spa.caddy`)

A static `file_server` 404s on reload of a client-side route
(`/static-serve/mioapp/rotta/profonda`). Each SPA declares its own fallback with a
per-app config file dropped next to its link — the Caddyfile does
`import {$DSH_STATIC_SERVE_DIR}/*.spa.caddy` before the generic handler:

```
# /data/static-serve/mioapp.spa.caddy
handle /static-serve/mioapp/* {
	root * {$DSH_STATIC_SERVE_DIR}/mioapp
	uri strip_prefix /static-serve/mioapp
	try_files {path} /index.html
	file_server
}
```

Build the app with a matching base href (Angular: `--base-href /static-serve/mioapp/`).
An empty glob is fine; a malformed file makes Caddy refuse to start (fail-loud).
Caddy parses config **only at startup** (`admin off`), so adding/removing a
`.spa.caddy` needs `systemctl --user restart container-ds-harness` (or
`podman restart ds-harness`); plain symlinks never do. Alternatively build the SPA
with hash routing (`withHashLocation()`): no file needed, `#/` in URLs.

### The `static-serve` skill (shipped, disabled)

The image carries `static-serve` at `/opt/dsh-skills/static-serve/SKILL.md`: it
teaches the agent this whole mechanism (link, `.spa.caddy`, restart constraint,
verification). dsh does not scan `/opt/dsh-skills`, so it is inactive until you
enable it in the user skill root (live-watched, no dsh restart needed):

```bash
podman exec ds-harness sh -c 'mkdir -p /data/skills \
  && ln -s /opt/dsh-skills/static-serve /data/skills/static-serve'
```

`cp -r` instead of `ln -s` also works if you want to edit the local copy; the link
keeps it pinned to the image version. With a custom preset remember the usual rule:
the preset must mount `dsh-skill-filesystem` + `dsh-tool-skill`.

## Command sandbox

`dsh` confines the agent's commands with Landlock, which requires a kernel 5.13 or later with Landlock enabled:

```bash
cat /sys/kernel/security/lsm
```

If `landlock` is not in the list, the agent's commands fail with `SANDBOX_UNAVAILABLE`. In that case the container acts as the boundary and you can use `DSH_PERMISSION_MODE=danger-full-access`, which also disables approval prompts.

## Variables and configuration

They are the same as the Docker version (see `.env.example`): Caddy credentials `AUTH_*`,
model provider, `DEEPSEEK_BASE_URL`, proxy, telemetry. The egress-zero image adds
`DSH_TELEMETRY_DISABLED=1` and `DSH_PRODUCT_ANALYTICS_OTLP_URL=http://127.0.0.1:1/`.
