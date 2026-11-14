#!/usr/bin/env python3
"""
harden-no-deepseek-default.py — STAGE 3: nessun DeepSeek di DEFAULT.

Filosofia: ciò che non è raggiungibile di default non manda dati. Qui si
ri-punta il default *funzionale* dei provider DeepSeek su un indirizzo di
LOOPBACK, così all'avvio nulla finisce su api.deepseek.com. L'utente che vuole
DeepSeek lo ri-abilita da sé, in un layer fidato, via env:
    DEEPSEEK_BASE_URL=https://api.deepseek.com/anthropic
    DEEPSEEK_SEARCH_BASE_URL=https://api.deepseek.com/v1/tools
(vedi llm-deepseek: baseURL = config ?? env(trusted) ?? <default ora loopback>).

Host di default configurabile via env di build:  DASH_LOOPBACK_BASE (default
http://127.0.0.1:8000). Vengono preservati i path originali (…/anthropic,
…/anthropic/v1, …/v1/tools): cambia solo scheme+host, così l'indirizzo resta
inerte (nessun servizio in ascolto) ma la forma è familiare.

NON tocca (per scelta, sono display o opt-in esplicito):
  - credentials/deepseek-account (login verso platform.deepseek.com: solo al login)
  - ui-settings-models/locales e provider-data.generated (solo testo/metadata UI)
  - la sezione di configurazione LLM (resta visibile e utilizzabile)

Idempotente e fail-loud. Run dal root del clone dsh.
"""
import os, sys
from pathlib import Path

BASE = os.environ.get('DASH_LOOPBACK_BASE', 'http://127.0.0.1:8000').rstrip('/')

def die(msg): print(f'HARDEN-NO-DEEPSEEK-DEFAULT FAIL: {msg}'); sys.exit(1)

def repoint(relpath, old, new):
    p = Path(relpath)
    if not p.exists(): die(f'manca {relpath}')
    t = p.read_text()
    if new in t and old not in t:
        print(f'  · {relpath}: già loopback'); return
    if old not in t: die(f'stringa non trovata in {relpath}: {old}\n    (struttura/costante cambiata?)')
    p.write_text(t.replace(old, new, 1))
    print(f'  ✓ {relpath}\n      {old}\n      -> {new}')

targets = [
    # (file, vecchio, nuovo) — default funzionali di endpoint
    ('packages/llm/llm-deepseek/src/config.ts',
        "export const PUBLIC_BASE_URL = 'https://api.deepseek.com/anthropic'",
        f"export const PUBLIC_BASE_URL = '{BASE}/anthropic'"),
    ('packages/web/web-search-deepseek/src/provider.ts',
        "export const DEEPSEEK_DEFAULT_BASE_URL = 'https://api.deepseek.com/anthropic/v1'",
        f"export const DEEPSEEK_DEFAULT_BASE_URL = '{BASE}/anthropic/v1'"),
    ('packages/web/web-deepseek-api/src/search.ts',
        "export const DEEPSEEK_WEB_API_BASE_URL = 'https://api.deepseek.com/v1/tools'",
        f"export const DEEPSEEK_WEB_API_BASE_URL = '{BASE}/v1/tools'"),
]
print(f'Stage 3: default endpoint -> {BASE}')
for rel, old, new in targets:
    repoint(rel, old, new)

# Accettazione: i tre default funzionali non devono più puntare a api.deepseek.com
bad = []
for rel, _, _ in targets:
    if 'api.deepseek.com' in Path(rel).read_text(): bad.append(rel)
if bad: die('default funzionale ancora su api.deepseek.com:\n  ' + '\n  '.join(bad))
print(f"harden-no-deepseek-default.py OK — nessun endpoint DeepSeek di default "
      f"(default = {BASE}); riattivabile via DEEPSEEK_BASE_URL/…_SEARCH_BASE_URL")
