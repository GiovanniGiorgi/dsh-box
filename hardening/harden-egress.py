#!/usr/bin/env python3
"""
harden-egress.py - STAGE 2 (egress): disinnescare il canale C IN PLACE.

Il Canale C (`session-log-deepseek`) allega di default il log di sessione (fino
a 8 MiB) a ogni chiamata verso l'API DeepSeek ufficiale. NON cancelliamo il
modulo (manteniamo le esportazioni perche` i project reference TypeScript e il
workspace risolvano su ogni rilascio). Lo rendiamo inerte:

  - `enabled` di default -> false;
  - rimossa la riga `cordis` che lo monta (mai caricato).

Inoltre harden-no-deepseek-default.py riporta la base dell'API DeepSeek a
loopback: anche se qualcuno lo riabilitasse esplicitamente, arriverebbe solo a
un sink locale. Fail-loud e idempotente.
"""
import re, sys
from pathlib import Path


def die(msg):
    print(f'HARDEN-EGRESS FAIL: {msg}')
    sys.exit(1)


def cut_yaml_block(path, start_re):
    p = Path(path)
    if not p.is_file():
        die(f'file mancante: {path}')
    lines = p.read_text().split('\n')
    try:
        i = next(j for j, l in enumerate(lines) if re.match(start_re, l))
    except StopIteration:
        return  # idempotente: niente da tagliare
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


IDX = Path('packages/session/session-log-deepseek/src/index.ts')
if not IDX.is_file():
    die(f'modulo non trovato: {IDX} (struttura cambiata?)')

raw = IDX.read_text()
if 'enabled: z.boolean().default(true).volatile()' in raw:
    IDX.write_text(raw.replace('enabled: z.boolean().default(true).volatile()',
                               'enabled: z.boolean().default(false).volatile()'))
    print('E-C: enabled default -> false')
elif 'enabled: z.boolean().default(false).volatile()' in raw:
    print('E-C: enabled default gia spento')
else:
    die('default di `enabled` non riconosciuto in session-log-deepseek (struttura cambiata?)')

# Rimuovi la registrazione cordis (base + sdk-minimal): il canale non viene montato.
for b in ('base', 'sdk-minimal'):
    cut_yaml_block(f'packages/bundle/{b}/cordis.patch.yml', r'^\s+- id: session-log-deepseek\s*$')
print('E-C: CANALE C disinnescato (enabled=false + cordis tagliato)')

# Accettazioni fail-loud
if 'enabled: z.boolean().default(false).volatile()' not in IDX.read_text():
    die('`enabled` di default non spento')
for b in ('base', 'sdk-minimal'):
    y = Path(f'packages/bundle/{b}/cordis.patch.yml').read_text()
    if re.search(r'-\s+id:\s*session-log-deepseek\b', y):
        die(f'{b}: cordis monta ancora session-log-deepseek')
print('harden-egress.py OK (neutralize) - canale C inerte: default off, non caricato')
