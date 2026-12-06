# AGENTS.md

Guidance for working in this repository.

This is a self-hosted packaging and deployment project for DeepSeek Harness: a
container image (dsh behind Caddy with basic auth) for rootless Podman/Buildah.
It is **not** the dsh source code. There are two build paths:

- **canonical / egress-zero** — `Containerfile` (+ `hardening/`): dsh built from a
  pinned, patched clone with the telemetry modules **removed** and **no DeepSeek
  endpoint by default** (defaults point at loopback). Recommended; built by
  `./build.sh`;
- **soft / quick** — `Containerfile.npm` (+ `build.sh npm`): dsh from the
  `@deepseek-ai/dsh` package with telemetry only disabled via environment
  variables (the code is not modified); tagged `localhost/dsh-box:npm-latest`.

This is a **local** git repository (no remote). The upstream source clone lives
in `dsh/`, **excluded from git**: it is reproducible with
`bash hardening/fetch-dsh.sh` (clones the official repo if missing and checks out
the pinned tag `dsh-v0.2.2-rc.2`) + `bash hardening/APPLY.sh` (re-applies the stages). Project
documentation: `README.md`, `EGRESS-ZERO.md`, `AUDIT-TELEMETRIA.md`,
`HARDENING-BUILD.md`.

## Architecture

```
browser ──► Caddy :8080 (password) ──► dsh 127.0.0.1:3080
            └────────── same container ──────────┘
```

- `container/entrypoint.sh` starts dsh, captures its launch token from stdout
  through a fifo (keeping it out of the logs), then starts Caddy with
  `DSH_LAUNCH_TOKEN`; if either process exits, it stops the other.
- `container/Caddyfile` is the only gate: basic auth, Origin check (403 for
  cross-site requests), token exchange after a dsh 401, and marking the cookie
  `Secure` when traffic is HTTPS.
- dsh listens on loopback only: never expose its port. Caddy forwards with
  `Host: 127.0.0.1:3080`, which is why dsh does not need `--trusted-host`.
- Static pages: Caddy serves `DSH_STATIC_SERVE_DIR` (default `/data/static-serve`,
  created by the entrypoint, inside the `/data` volume) at `/static-serve/*` under the
  same basic auth, before the catch-all to dsh; the harness fills it with symlinks into
  `/workspace`. No `browse`. Per-SPA deep-link fallbacks come from
  `*.spa.caddy` files imported from that same folder (empty glob is fine; broken file
  fails startup; adding one needs a container restart, `admin off`). A future
  `/public-serve/*` would need a block without `basic_auth` (deliberately not
  implemented). Full reference: `STATIC-SERVE.md`.
- Skills ship in the image at `/opt/dsh-skills` (COPY of `container/skills/`),
  disabled by default: dsh scans `/data/skills`, so enable = link/copy from
  `/opt/dsh-skills` into `/data/skills`. Currently ships `static-serve`.

## Files

| File | Role |
|---|---|
| `build.sh` | `./build.sh` builds the canonical egress-zero image from source (tags only `localhost/dsh-box:<version>`, never `:latest`); `./build.sh npm` builds the soft npm image (`:npm-latest`); `./build.sh promote <version>` moves `:latest` after testing |
| `Containerfile` | Canonical egress-zero: 2-stage build from source (pinned `dsh/` clone + `hardening/`, stages 1-3), install from local tarballs, zero-hit acceptance, `dsh` user (uid 1000), Caddy + tini |
| `Containerfile.browser` | Opt-in variant on top of the canonical image: Debian Chromium + fonts + the `/usr/local/bin/chromium-headless` wrapper |
| `Containerfile.npm` | Soft: Node slim base, Caddy copied from the official image, dsh from npm in `/opt/dsh`, telemetry disabled via env only |
| `hardening/` | `harden.py`, `harden-egress.py`, `harden-no-deepseek-default.py` (Stage 1-3), `fetch-dsh.sh`, `APPLY.sh`, `diff-audit.sh`, `patches/` |
| `STATIC-SERVE.md` | Full reference for the static-pages mechanism (publishing, `.spa.caddy`, skill enablement) |
| `EGRESS-ZERO.md` | Security state: what was removed/repointed and what remains (visible LLM config) |
| `dsh/` | Clone of the upstream source (pinned to `dsh-v0.2.2-rc.2`), excluded from git; source of the hardened build |
| `container/Caddyfile` | Caddy configuration (gate + `/static-serve/*` file_server); the `{$VAR}` are substituted at startup from the variables exported by the entrypoint |
| `container/entrypoint.sh` | Startup and supervision of dsh and Caddy |
| `container/skills/` | Skills shipped in the image (`static-serve`) -> `/opt/dsh-skills`, disabled by default |
| `dsh.container` | Quadlet unit for the user's systemd |
| `compose.yaml` | Alternative with `podman compose` |
| `.env.example` | Variables: Caddy credentials (`AUTH_*`) and dsh configuration |
| `.containerignore` | Build context = `container/` + `hardening/` + `dsh/` (everything else ignored) |

## Commands

```bash
bash hardening/fetch-dsh.sh   # clone ./dsh if missing + checkout the pinned tag
./build.sh                    # canonical egress-zero -> localhost/dsh-box:<version> (no :latest)
./build.sh promote <version>  # smoke-test dsh-box-test (is it up?), confirm, then tag :latest
./build.sh npm                # soft npm image -> localhost/dsh-box:npm-latest
./build.sh --help
```

The canonical build never moves `:latest` on its own: it tags only
`localhost/dsh-box:<version>`, so production/Quadlet stay on the previous tested
version until `promote`, which first smoke-tests
`dsh-box-test` (waits for `Caddy listening`) and asks you to confirm. It keeps every previous image (no auto-prune), so rolling
back is always possible. Environment overrides: `IMAGE` (default
`localhost/dsh-box`), `CADDY_VERSION` (default `latest`), `NODE_VERSION` (default
`24`), `DSH_PIN` (source tag, default `dsh-v0.2.2-rc.2`); for the soft build,
`DSH_VERSION` (npm label/version, default `latest`). Quick test:
`podman run -d --rm --name dsh -p 8080:8080 -e AUTH_PASSWORD=admin localhost/dsh-box:latest`
 then open `http://<host>:8080` with `admin`/`admin`.

## This workspace's environment

This folder usually lives **inside the container built by this same
`Containerfile`**: `tini → docker-entrypoint` supervises dsh
(`127.0.0.1:3080`, the Web UI hosting the session) and the production Caddy.
Therefore:

- do not kill dsh or Caddy and do not bind ports 3080/8080 in tests: it breaks
  the session you are working in. Use different ports (13080, 18081).
- `podman` is not available inside the container: `build.sh` runs on the host.
  What is available here: `bash` 5.2, `python3`, `curl`, `jq` and `caddy` (the
  same binary as in production).
- drift check between the folder and the running image (identical = the folder
  is the source of the image):

  ```bash
  diff /usr/local/bin/docker-entrypoint container/entrypoint.sh
  diff /etc/caddy/Caddyfile container/Caddyfile
  ```

## Verification without Podman (local playbook)

From the folder, with no build and no network. Last full run: 2026-11-10 on
dsh 0.2.1-rc.2, all checks passed.

### 1. Syntax and line endings

```bash
bash -n build.sh container/entrypoint.sh
grep -rlc $'\r' . || echo "no CRLF"          # expected: only "no CRLF"
```

### 2. Caddyfile validation (:8080 mode and domain mode)

The `{$VAR}` must be supplied and `XDG_DATA_HOME` must be writable: without it,
`validate` tries to write the local CA into `/home/dsh` and fails with a spurious
error ("permission denied").

```bash
SITE_ADDRESS='dsh.example.com, :8080' AUTH_USER=admin AUTH_PASSWORD_HASH='$2a$14$x' \
DSH_LAUNCH_TOKEN=t DSH_STATIC_SERVE_DIR=/data/static-serve XDG_DATA_HOME="$(mktemp -d)" \
  caddy validate --config container/Caddyfile --adapter caddyfile   # → "Valid configuration"
```

(On a machine without the `caddy` binary, e.g. the dev host, run the same validate and
the functional test inside the image itself: `podman run --rm --entrypoint caddy …`
and `--userns=keep-id:uid=1000,gid=1000` for the mount to be readable.)

### 3. End-to-end functional test of the gate (fake dsh)

The real Caddyfile is run against a fake dsh on 13080, with Caddy under test on
18081 (never 3080/8080: those belong to the running container). The copy replaces
only the upstream address, leaving the `Host: 127.0.0.1:3080` and `Origin`
literals intact — those are what dsh would see in production.

```bash
d=$(mktemp -d)
sed 's/127\.0\.0\.1:3080/127.0.0.1:13080/g; s|Host 127.0.0.1:13080|Host 127.0.0.1:3080|; s|Origin http://127.0.0.1:13080|Origin http://127.0.0.1:3080|' \
  container/Caddyfile > "$d/Caddyfile.test"
cat > "$d/fake-dsh.py" <<'PYFAKEEOF'
import http.server, urllib.parse
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        q = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
        if self.path.split('?')[0] in ('/', '/index.html'):
            if q.get('token', [''])[0] == 'TESTTOKEN':
                self.send_response(200); self.send_header('Set-Cookie', 'dsh_session=abc; Path=/')
                self.end_headers(); self.wfile.write(b'authenticated')
            else:
                self.send_response(401); self.end_headers()
        else:
            self.send_response(200); self.end_headers(); self.wfile.write(b'ok')
    def log_message(self, *a): pass
http.server.HTTPServer(('127.0.0.1', 13080), H).serve_forever()
PYFAKEEOF
python3 "$d/fake-dsh.py" & fake_pid=$!
mkdir -p "$d/serve/prova" "$d/ws"; echo CIAO > "$d/serve/prova/hello.html"
ln -s ../ws/page.html "$d/serve/link.html"; echo PAGINA > "$d/ws/page.html"
SITE_ADDRESS=':18081' AUTH_USER=admin AUTH_PASSWORD_HASH="$(caddy hash-password --plaintext test)" \
DSH_LAUNCH_TOKEN=LAUNCH123 DSH_STATIC_SERVE_DIR="$d/serve" \
XDG_DATA_HOME="$d/data" XDG_CONFIG_HOME="$d/config" \
  caddy start --config "$d/Caddyfile.test" --adapter caddyfile
sleep 1; B=http://localhost:18081
```

Probes and expected outcomes:

| Probe (`curl`) | Expected |
|---|---|
| `-o /dev/null -w '%{http_code}\n' $B/` | 401 with a `WWW-Authenticate: Basic` header |
| `-u admin:wrong -o /dev/null -w '%{http_code}\n' $B/` | 401 |
| `-u admin:test -o /dev/null -w '%header{Location}\n' $B/` | `/?token=LAUNCH123` (302: dsh 401 → token exchange) |
| `-u admin:test -o /dev/null -w '%{http_code}\n' -H 'Origin: https://evil.example' $B/api` | 403 |
| `-u admin:test -o /dev/null -w '%{http_code}\n' -H "Origin: $B" $B/api` | 200 |
| `-u admin:test "$B/?token=TESTTOKEN"` | body `authenticated` |
| `-u admin:test -D- -o /dev/null -H 'X-Forwarded-Proto: https' "$B/?token=TESTTOKEN"` \| `grep -i '^set-cookie'` | ends with `; Secure` |
| `-u admin:test -o /dev/null -w '%header{Location}\n' $B/login` | `/?token=LAUNCH123` (302) |
| `-o /dev/null -w '%{http_code}\n' $B/static-serve/prova/hello.html` (no auth) | 401 |
| `-u admin:test $B/static-serve/prova/hello.html` | body `CIAO` |
| `-u admin:test $B/static-serve/link.html` | body `PAGINA` (symlink followed) |
| `-u admin:test -o /dev/null -w '%{http_code}\n' $B/static-serve/` | 404 (no `browse`) |
| `-u admin:test -o /dev/null -w '%{http_code}\n' -H 'Origin: https://evil.example' $B/static-serve/prova/hello.html` | 403 |

**Manual teardown**: `caddy stop` does NOT work with this configuration
(`admin off` does not expose the admin endpoint); terminate the Caddy under test
with `kill` on the PID printed by `caddy start` — never the child Caddy of the
production entrypoint — then `kill $fake_pid && rm -rf "$d"`.

### The token contract

The entrypoint ↔ Caddy ↔ dsh handshake relies on dsh's startup line
`dsh web: http://…/?token=<launchToken>` (`TOKEN_QUERY="token"`, verified in the
`@deepseek-ai/dsh-client-connection` package of 0.2.1-rc.2). If a new version
changes that format, the entrypoint times out and the container does not start
(crash-loop with `Restart=always`). On every upgrade: first the point-and-shoot
smoke test of item (2) in "Chosen path" (no volumes, ports or data), then the
real restart via systemd; test 3 of the playbook is only for isolating whether
the fault is in the gate rather than in dsh. Rollback is effectively a non-issue
(see "Chosen path"): the canonical build tags only its version, and `:latest`
moves only with `promote` after tests, so production never sees the unverified version.

## Known state (verification of 2026-11-10)

- Headless browser in the image: **variant ready** (`Containerfile.browser`,
  2026-11-10); building it on the host and mounting it into the profile still to
  do. Without the variant Chromium would not start: all ~15 key libraries are
  missing (libnss3, libgbm, libatk, libcups, libasound, libxkbcommon…), zero
  fonts, `/dev/shm` of 63 MB. The `node:24-bookworm-slim` base is fine as is
  (Debian 12 is supported by Playwright/Puppeteer): it only needs dependencies
  added, not a base change. Three possible variants: (A) apt `chromium
  chromium-driver fonts-liberation fontconfig` in the Containerfile, (B)
  `playwright install --with-deps chromium` baked with
  `PLAYWRIGHT_BROWSERS_PATH=/opt/ms-playwright`, (C) an opt-in derived image
  (`Containerfile.browser` with FROM `localhost/dsh-box:latest` + apt as root,
  then `USER dsh`) that keeps the main image light. Runtime constraints in every
  variant: `--no-sandbox` (the setuid helper is inert on a nosuid rootfs;
  `unshare` is blocked, measured), `--disable-dev-shm-usage`, `--user-data-dir`
  under `/workspace` (`/home/dsh` is not writable by the agent's commands). No
  impact on the gate: ports, privileges and invariants unchanged.
- Browser integration level (eval. 2026-11-10, names verified on npm):
  (1) **official** (`docs/subsystems/browser-use.md`): the
  `@deepseek-ai/dsh-browser-use` service + experimental providers
  `@deepseek-ai/dsh-experimental-browser-use-{playwright-mcp,chrome-devtools-mcp,stagehand-native}`;
  **not present in 0.2.1-rc.2** (installed), arrives with the 0.2.2 line
  (`npm latest` of dsh = 0.2.2-rc.1 → `./build.sh next`). The Playwright-MCP
  provider wraps `@playwright/mcp` 0.0.80: the engine is always Chromium, so it
  pairs with one of the dependency variants above.
  (2) **xu1132/dsh-plugin-browser**: a headless Playwright plugin (6 tools),
  installable with the existing `dsh plugin` even in rc.2; supports
  `executablePath` for a system browser; if Playwright has to download the
  browser, `PLAYWRIGHT_BROWSERS_PATH` must point at `/data` (HOME is not
  writable).
  (3) **omdsh-dev/dsh-browser** (Lum1104): a Chrome/Firefox extension that drives
  the user's real browser, pinned to dsh 0.2.1-rc.5; it does not touch the image
  but is incompatible with the current gate: the `chrome-extension://…` Origin
  gets a 403 from `@foreign_origin` and the bridge's WebSocket does not carry
  basic auth; consider it only for the "drive my logged-in browser" use case.
- Chosen path: official (browser-use + Playwright-MCP provider) on top of variant
  C. The production switch **always** goes through systemd/Quadlet (no parallel
  double deployment); the point-and-shoot container is only a smoke test of the
  handshake, before touching production. Sequence:
  (1) host `./build.sh`: the canonical build tags only its own
      `localhost/dsh-box:<version>` and does NOT move `:latest`, so production and
      Quadlet cannot see the new version yet;
  (2) smoke test of the token contract with the point-and-shoot container (no
      volumes, no ports, no data; `--rm` cleans up on its own):
      `podman run -d --rm --name dsh-smoke --env-file ~/.config/dsh/dsh.env
      localhost/dsh-box:0.2.2-rc.2`; within ~60s `podman logs dsh-smoke`
      must show "Caddy listening" — that line appears only AFTER the entrypoint
      has captured the token, so it is itself the check of the contract with the
      new version; the token exchange is verifiable from inside (no ports
      exposed): `podman exec dsh-smoke curl -s -u
      <AUTH_USER>:<AUTH_PASSWORD> -o /dev/null -w '%{redirect_url}\n'
      http://localhost:8080/` → `/?token=…`; then `podman stop dsh-smoke`;
  (3) test passes: `./build.sh promote 0.2.2-rc.2` runs the smoke gate
      (starts `dsh-box-test`, waits for `Caddy listening`, asks) and on `y` moves
      `:latest`; the real
      switch `systemctl --user restart dsh` and `journalctl --user -u dsh`:
      "Caddy listening" and the GUI opening;
  (4) test fails: no rollback needed (`:latest` never moved, production never saw
      the new version); investigate or rebuild; test 3 of the playbook isolates
      whether the fault is in the gate rather than in dsh;
  (5) host `podman build --no-cache -f Containerfile.browser -t
      localhost/dsh-box:browser .` (no `--pull=always`: the FROM points at
      `localhost/`, no remote registry);
  (6) Quadlet to the `browser` tag, `systemctl --user daemon-reload &&
      systemctl --user restart dsh`;
  (7) in the profile (volume /data, so it survives rebuilds and upgrades):
      `dsh plugin add @deepseek-ai/dsh-browser-use
      @deepseek-ai/dsh-experimental-browser-use-playwright-mcp` and config block
  `mode: launch`, `headless: true`,
  `executablePath: /usr/local/bin/chromium-headless` (the wrapper adds
  `--no-sandbox` and `--disable-dev-shm-usage`; the provider exposes no other
  launch flags). Note: the install into the profile goes through pnpm, which
  blocks non-allowed scripts — fine, because with `executablePath` the Playwright
  download is not needed; the provider pins `@playwright/mcp` 0.0.80; in the
  system prompt's `toolOrder` keep the browser tools under `<unlisted-tools>`;
  screenshots require a model route with images, but normal navigation does not:
  the snapshot is the accessibility tree (text), and with a text-only route only
  purely visual content and canvas-based apps stay unreadable.
- Image distribution over the LAN via a registry: **not implemented** (idea
  evaluated, 2026-11-10). Today the whole build/promote flow is local
  (tags in the same host's Podman store, no registry). When it happens: a
  `registry:2` container is enough (Harbor is overkill); reuse `build.sh`'s
  `IMAGE=` with a full name (e.g. `registry.example:5000/dsh-box`), consistent with the
  full-name invariant; with a registry the promotion becomes the **push of the
  :latest tag** (local tags are not global), and the version tag must be pushed
  BEFORE promote to preserve rollback; on the other machines pull +
  `systemctl --user restart dsh`; if HTTP is used it needs an insecure line in
  registries.conf on every machine, and that has to be reflected in the README.
  A registry-free alternative for small fleets: `podman image scp` over SSH.
- `caddy fmt` would remove one extra blank line at `container/Caddyfile:7` (the
  startup logs show the warning "Caddyfile input is not formatted"): cosmetic fix
  deferred; after applying it, rerun test 3.
- `container/entrypoint.sh` and `container/Caddyfile` verified byte-for-byte
  identical to the ones running in the image (no drift).

## Conventions and invariants

- English for the docs and code comments.
- Rootless-first: any new behavior must work without root and with SELinux
  (`:Z`, `--userns=keep-id:uid=1000,gid=1000`), and be reported consistently
  across every surface: `build.sh`, `compose.yaml`, `dsh.container`.
- Caddy credentials (`AUTH_USER`, `AUTH_PASSWORD`, `AUTH_PASSWORD_HASH`) must
  never reach the environment of dsh or the agent: the entrypoint strips them
  with `env -u`.
- dsh's launch token must never appear in the container logs.
- No automatic exfiltration channel: telemetry (A/B) and channel C removed from
  the source; the egress-zero image has no DeepSeek endpoint by default
  (loopback). Re-apply on every upgrade with `hardening/APPLY.sh` (fail-loud).
- In env files values go **without quotes**, including bcrypt hashes.
- Full image names (`localhost/dsh-box`, `docker.io/library/node:...`): Podman
  does not resolve short names in a non-interactive build.
- In an npm install only the scripts of `@deepseek-ai/dsh-subprocess-local`,
  `node-pty` and `koffi` are allowed (`--allow-scripts`).
- `master` is not published on npm: the npm soft build cannot install it; use `latest`, `next`,
  `alpha`, or an exact version.
- CRLF line endings in `container/` are normalized in the image with
  `sed -i 's/\r$//'`: no `.gitattributes` is needed, but do not remove that step.
- Any change to build, startup, or hardening must be reflected consistently in
  the project documentation (`README.md`, and where relevant `EGRESS-ZERO.md`,
  `HARDENING-BUILD.md`, `AGENTS.md`). There is no upstream "main README": this is
  the source of truth.
