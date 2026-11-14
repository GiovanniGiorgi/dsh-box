#!/usr/bin/env python3
"""Neutralize dsh exfiltration components IN PLACE (egress-zero, no deletion).

Strategy B: KEEP every package directory and its exports, so `pnpm install` and
`tsc -b` project references keep resolving across upstream releases (physical
deletion dangled TypeScript references and per-release wiring). Instead make the
exfiltration path inert:

  A) session-telemetry-otel      default mode DISABLED            (was FEEDBACK_ONLY)
  B) host-product-telemetry-otel default OTLP endpoint -> loopback sink
  C) session-log-deepseek        enabled default false  (handled by harden-egress.py)

Plus the cordis registrations are cut so these plugins are never loaded, and
harden-no-deepseek-default.py repoints the DeepSeek API transport to loopback.
No component is wired by default and no remote endpoint literal survives, so
there is no automatic egress; enabling one requires explicit user opt-in with a
user-supplied endpoint. Fail-loud and idempotent.
"""
import re, sys
from pathlib import Path


def die(msg):
    print(f'HARDEN FAIL: {msg}')
    sys.exit(1)


def edit(path, old, new, *, tag):
    p = Path(path)
    if not p.is_file():
        die(f'{tag}: file mancante: {path}')
    raw = p.read_text()
    if old not in raw:
        if new in raw:
            print(f'{tag}: gia applicato')
            return
        die(f'{tag}: pattern non trovato in {path} (struttura cambiata?)\n  atteso: {old!r}')
    p.write_text(raw.replace(old, new, 1))
    print(f'{tag}: applicato')


def cut_yaml_block(path, start_re):
    p = Path(path)
    if not p.is_file():
        die(f'file mancante: {path}')
    lines = p.read_text().split('\n')
    try:
        i = next(j for j, l in enumerate(lines) if re.match(start_re, l))
    except StopIteration:
        # idempotent: nothing to cut
        return
    indent = len(lines[i]) - len(lines[i].lstrip())
    k = i
    while k > 0 and lines[k-1].strip().startswith('#'):
        k -= 1
    j = i + 1
    while j < len(lines):
        s = lines[j]
        if s.strip():
            ind = len(s) - len(s.lstrip())
            if ind <= indent and (s.lstrip().startswith('- ') or not s.lstrip().startswith('#')):
                break
        j += 1
    p.write_text('\n'.join(lines[:k] + lines[j:]))


# A) session-telemetry-otel: nessuna upload di sessione di default (era FEEDBACK_ONLY)
edit('packages/session/session-telemetry-otel/src/index.ts',
     'export const DEFAULT_TELEMETRY_MODE = SessionTelemetryMode.FEEDBACK_ONLY',
     'export const DEFAULT_TELEMETRY_MODE = SessionTelemetryMode.DISABLED',
     tag='A session-telemetry-otel -> DISABLED')
cut_yaml_block('packages/bundle/base/cordis.patch.yml', r'^\s+- id: session-telemetry-otel\s*$')

# B) host-product-telemetry-otel: endpoint OTLP di default -> loopback sink (nessun host remoto)
edit('packages/host/product-telemetry-otel/src/index.ts',
     "z.string().default('https://dsh-otel-collector.deepseeksvc.com/v1/logs')",
     "z.string().default('http://127.0.0.1:1/v1/logs')",
     tag='B product-telemetry-otel -> loopback endpoint')
_p = Path('packages/bundle/web-app/cordis.patch.yml')
for row in (r'^\s+- id: desktop-product-telemetry\s*$', r'^\s+- id: product-analytics\s*$'):
    cut_yaml_block(_p, row)

# Zero-hit: nessun endpoint del collector deve restare nel sorgente (ts/tsx/yml/yaml)
hits = []
for f in Path('.').rglob('*'):
    if not (f.is_file() and f.suffix in {'.ts', '.tsx', '.yml', '.yaml'}):
        continue
    if set(f.parts) & {'node_modules', '.git'}:
        continue
    try:
        txt = f.read_text(errors='ignore')
    except OSError:
        continue
    if 'dsh-otel-collector' in txt or 'deepseeksvc' in txt:
        hits.append(str(f))
if hits:
    die('endpoint collector residui nel sorgente:\n  ' + '\n  '.join(hits))
print('harden.py OK (neutralize) - default off/inert, righe cordis tagliate, zero endpoint collector')
