---
name: static-serve
description: Publish a generated page or a whole web project under /static-serve/ of this dsh box — symlink it into the served folder and, for SPAs with router deep links, add a .spa.caddy file; verify, and ask the user to restart the container when Caddy must re-read its config.
---

# Publishing under /static-serve/

Caddy (the gate of this container) serves the folder `/data/static-serve` at
`http(s)://<public-host>/static-serve/`, behind the same basic auth as dsh. You
publish things by placing them — usually as symlinks — inside that folder. You
never copy build outputs into it: link to where they live.

## 1. Plain pages and static builds

Build or generate the project wherever you normally work (under
`/workspace`), then link it in:

```bash
ln -s ../workspace/reports/report-2026-12 /data/static-serve/report-2026-12
ln -s ../workspace/site/index.html /data/static-serve/status.html   # single files work too
```

Use **relative** symlink targets (`../workspace/...`): they resolve inside the
container and survive host-side path changes. The URL mirrors the link name:
`/static-serve/report-2026-12/` serves `index.html` of that directory. There is
no directory browsing: anything not linked stays 404.

## 2. SPAs with a router (Angular, React, Vue…)

Two things are needed, and both belong to the project, not to the gate:

1. **base href at build time**, matching the public path, e.g. for Angular:
   `ng build --base-href /static-serve/mioapp/`
2. **deep-link fallback**, so a reload on `/static-serve/mioapp/rotta/profonda`
   serves the app shell instead of 404. Declare it in a per-app config file
   dropped next to the link — it is imported by Caddy at startup:

```bash
cat > /data/static-serve/mioapp.spa.caddy <<'EOF'
handle /static-serve/mioapp/* {
	root * {$DSH_STATIC_SERVE_DIR}/mioapp
	uri strip_prefix /static-serve/mioapp
	try_files {path} /index.html
	file_server
}
EOF
```

Rules for `.spa.caddy` files: the folder they name must be linked into
`/data/static-serve` as above; one file per app; the name is
`<app-folder>.spa.caddy`. A malformed file makes Caddy refuse to start
(fail-loud by design), so double-check braces.

Alternatively an SPA can use hash routing (`withHashLocation()`, base href
ending in `#/`): no `.spa.caddy` file is needed at all, at the cost of `#/` in
the URLs.

## 3. When Caddy must re-read the config

Caddy parses its configuration at container startup only — its admin endpoint
is deliberately off. Adding, changing or removing a `.spa.caddy` file
therefore requires a container restart, which **you must not do yourself**
(it would kill your own session): tell the user to run, from the host:

```
systemctl --user restart container-ds-harness
```

Plain symlinks (section 1) need **no** restart: they work immediately.

## 4. Verify before announcing the link

- `curl -s -o /dev/null -w '%{http_code}' http://localhost:8080/static-serve/<name>/`
  → `401` means the path is routed through the gate (you are not
  authenticated, which is expected from inside); `404` means Caddy is not
  serving that name (missing link, or the SPA handle was added but the
  container was not restarted).
- `403` on a request you built with an `Origin:` header of another site is the
  cross-site guard, not your bug.
- The real check (content, styling, router) belongs to the user's browser, at
  `https(s)://<public-host>/static-serve/<name>/` with their credentials: you
  cannot see what they see, so hand over the URL and state what you did not
  verify.
