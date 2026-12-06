# Static pages: `/static-serve/`

Caddy (the gate in front of dsh) also serves static content: pages or whole web
projects that the harness generates, under one URL prefix, behind the same
password as dsh. This document is the full reference; the main README keeps only
a pointer here.

## How it works

| Piece | Where | Role |
|---|---|---|
| Served folder | `DSH_STATIC_SERVE_DIR`, default `/data/static-serve` (inside the `/data` volume → survives rebuilds/upgrades; created by the entrypoint at startup) | the only folder exposed; Caddy serves it at `/static-serve/…` |
| Content | symlinks inside the served folder, usually pointing at `/workspace/…` | what you publish, without copying build outputs |
| Per-SPA config | `<app>.spa.caddy` files inside the served folder | optional deep-link fallback for router-based apps (see below) |
| Gate | the site's existing `basic_auth` + Origin check | applies to static paths exactly as to dsh |

The URL mirrors the link name: link `report-xyz` →
`https://<host>/static-serve/report-xyz/` (a directory URL serves its
`index.html`). There is **no directory browsing**: anything not linked stays 404.
Everything stays under the same password by design; a future public path (e.g.
`/public-serve/`) would need its own block **without** `basic_auth` — deliberate
choice, not implemented.

## Publishing a page or a static build

Generate under `/workspace`, then link (use **relative** targets so they resolve
inside the container and survive host path changes):

```bash
# inside the container (dsh user)
ln -s ../workspace/reports/report-2026-12 /data/static-serve/report-2026-12
ln -s ../workspace/site/index.html /data/static-serve/status.html   # single files work too
```

No restart is ever needed for plain symlinks. If the container starts without
the `/workspace` mount, the links dangle: 404, never a crash.

## SPAs with router deep links (`.spa.caddy`)

A plain `file_server` 404s on reload of a client-side route
(`/static-serve/mioapp/rotta/profonda`). Two things fix that, both belonging to
the project, not to the gate:

1. **base href at build time**, matching the public path — Angular:
   `ng build --base-href /static-serve/mioapp/`
2. **a per-app config file** dropped next to the link; the Caddyfile does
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

Rules: one file per app, named `<app-folder>.spa.caddy`; the folder must be
linked into `/data/static-serve` as above; an empty glob is a no-op; a malformed
file makes Caddy **refuse to start** (fail-loud) — double-check braces.

Caddy parses its configuration **only at startup** (`admin off` is a security
choice of the gate), so adding/removing a `.spa.caddy` requires a restart from
the host:

```bash
systemctl --user restart container-ds-harness     # or: podman restart ds-harness
```

Alternative with zero Caddy involvement: hash routing (`withHashLocation()` in
Angular, base href ending in `#/`) — no file, no restart, `#/` in the URLs.

## The `static-serve` skill (shipped in the image, disabled)

The image carries a skill that teaches the agent this whole mechanism (link,
`.spa.caddy`, base href, restart constraint, honest verification):

- **where**: `/opt/dsh-skills/static-serve/SKILL.md` (COPY of
  `container/skills/`);
- **state**: disabled by default — dsh scans `/data/skills`, not `/opt/dsh-skills`;
- **enable** (from the host, once; the skills watcher picks it up live, no dsh
  restart needed):

```bash
podman exec ds-harness sh -c 'mkdir -p /data/skills \
  && ln -s /opt/dsh-skills/static-serve /data/skills/static-serve'
```

`cp -r` instead of `ln -s` also works and lets you edit the local copy; the link
keeps it pinned to the image version, refreshed by every rebuild. To disable:
remove the entry from `/data/skills`. With a custom agent preset remember the
standing rule: the preset must mount `dsh-skill-filesystem` + `dsh-tool-skill`
(the `standard` preset already inherits them).

## Verifying

- From inside the container, unauthenticated:
  `curl -s -o /dev/null -w '%{http_code}' http://localhost:8080/static-serve/<name>/`
  → `401` means the path is routed through the gate; `404` means Caddy is not
  serving that name (missing link, or a `.spa.caddy` added without restart).
- `403` on a request carrying another site's `Origin:` header is the cross-site
  guard working, not a bug.
- The real check (content, styles, router) belongs to an authenticated browser:
  credentials never reach the agent, so what the agent can prove stops at the
  HTTP status.
