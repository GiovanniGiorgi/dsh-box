# dsh self-hosted: build durificato da sorgenti e audit continuo delle versioni future

> Destinatari: chi costruisce e mantiene immagini Docker/Podman di
> **DeepSeek Harness (`dsh`)** e vuole eliminare alla radice ogni invio di
> conversazioni/dati personali verso infrastruttura DeepSeek — compiendo da
> **sorgenti git** anziché da npm — e mantenere la garanzia quando il progetto
> viene aggiornato a versioni successive.
>
> Base tecnica verificata su `deepseek-ai/deepseek-harness` master `e8f7b93`
> (0.2.2-rc.2 in preparazione) e su artefatto npm installato 0.2.1-rc.2.
> Evidenze puntuali (file:riga) in appendice: `AUDIT-TELEMETRIA.md`.

> **Stato applicato oggi (2026-11-22).** Base pinnata a **`dsh-v0.2.2-rc.5`**
> (riverifica: [`AUDIT-RC5.md`](AUDIT-RC5.md) — canali invariati, script applicati
> senza modifiche, zero-hit OK; audit originario su `dsh-v0.2.2-rc.2`). I
> script della §3 vivono in `hardening/` e sono **eseguiti** (`bash hardening/APPLY.sh`,
> fail-loud), con la patch pinnata in `hardening/patches/`. Rispetto a questa
> ricetta il progetto aggiunge due passi oltre la rimozione della telemetria (§3.3):
> - **Stage 2** `harden-egress.py`: il canale C `session-log-deepseek` viene
>   **eliminato** (non solo `default:false`, come qui indicato in §3.3‑C);
> - **Stage 3** `harden-no-deepseek-default.py`: default degli endpoint funzionali →
>   **loopback**, così nessun `api.deepseek.com` di default; la configurazione LLM
>   resta visibile e riattivabile via `DEEPSEEK_BASE_URL`.
> Stato e motivazioni: [`EGRESS-ZERO.md`](EGRESS-ZERO.md).

---

## 1. Perché non fidarsi del flusso npm corrente

Il bundle di deploy standard fa `npm install -g @deepseek-ai/dsh@<DSH_VERSION>`
con default **`latest`**. Tre conseguenze strutturali:

1. **Il codice eseguito domani non è quello auditato oggi.** `latest` (o anche
   solo un bump non rivisto) può introdurre nuovi componenti di rete senza
   alcuna modifica locale.
2. **I bundle contengono espressioni `!!js` valutate a boot** nei
   `cordis.patch.yml`: chiunque controlli il pacchetto npm ha esecuzione
   arbitraria nel processo con accesso completo a sessioni, chiavi e filesystem.
   La superficie di fiducia è *l'intero payload npm*, non solo la telemetria.
3. Il plugin manager può installare ulteriore codice dal registry npm a runtime.

Conclusione: la sola configurazione (flag) è una mitigazione *puntale e
versione-specifica*; la mitigazione *strutturale* è compilare da git con
patch di rimozione, pinnando la versione e riproducendo offline la pipeline di
release del progetto stesso.

## 2. Cosa invia dsh, e dove (stato all'audit, v0.2.2-rc.x)

| Canale | Cosa parte | Trigger | Default | Dove si disattiva |
|---|---|---|---|---|
| **A. Session telemetry OTel** | **Intera conversazione** (prompt, risposte, tool output, `session.cwd`), senza redazione + UUID anonimo persistente | 👍/👎, `/feedback`, dialogo feedback, **anche rimozione di un voto** | montato (bundle `base`), `FEEDBACK_ONLY`, endpoint `dsh-otel-collector.deepseeksvc.com` | riga bundle / `DSH_TELEMETRY_DISABLED=1` / **rimozione dal sorgente (§3)** |
| **B. Product analytics** | Eventi UI, fingerprint CPU/RAM/OS, `device_id`, `user_id` | continuo (ogni interazione), batch 30 s | solo profilo `desktop`, **ON** | riga bundle web-app / toggle UI / rimozione |
| **C. `session-log-deepseek`** | `dsh_session_log`: prefisso del log di sessione **fino a 8 MiB per richiesta** | ogni richiesta verso l'API DeepSeek *ufficiale* (route account/official) | **`enabled: true`**, montato in `base` e `sdk-minimal` | config `enabled:false` / **default false nel sorgente** |
| **D. Action-driven** | login `platform.deepseek.com`, API search/fetch, npm registry, modelli HF (voice sperimentale), translator | solo su uso esplicito | — | profilo / non configurare |

Note critiche:
- **Il canale A non dipende dal provider**: anche con soli modelli locali, un
  voto autorizza l'upload dell'intero transcript. È il rischio principale.
- **Il canale C è meno noto ed è attivo di default**: chiunque usi il provider
  DeepSeek ufficiale sta *già* allegando log di sessione alle richieste API.
- I canali A/B non hanno redazione montata: la pipeline esiste, le regole no.

## 3. Build durificato da sorgenti (ricetta operatoria)

Il progetto pubblica tramite `release:pack` in tarball npm; la stessa pipeline,
usata in locale, produce esattamente l'artefatto installabile **senza toccare
il registry per i pacchetti dsh** (verificato:
`scripts/release/verify-packed-install.ts` installa da `file:` deps locali).

### 3.1 Prerequisiti

```
git, Node >= 24.9.0 (corepack attivo), pnpm 11.28.5 via `corepack enable`
```

### 3.2 Fork + pin del tag

```bash
git clone https://github.com/deepseek-ai/deepseek-harness dsh && cd dsh
git checkout dsh-v0.2.2-rc.5          # PINNARE sempre; mai master/latest
# opzionale se i tag sono firmati: git verify-tag dsh-v0.2.2-rc.5
git checkout -B hardened/dsh-v0.2.2-rc.5
```

### 3.3 Patch di rimozione: `harden.py` (fail-loud by design)

Salvare come `hardening/harden.py` nel fork. Ogni rimozione è un'**asserzione**:
se a valle il sorgente cambia forma, lo script **si ferma** — l'errore stesso
è il segnale che l'audit va rifatto (§4).

```python
#!/usr/bin/env python3
"""Rimuove i componenti di esfiltrazione dal sorgente dsh. Fail-loud by design."""
import json, re, shutil, sys
from pathlib import Path

def die(msg): print(f'HARDEN FAIL: {msg}'); sys.exit(1)

def cut_yaml_block(path, start_re):
    p = Path(path); text = p.read_text()
    lines = text.split('\n')
    try: i = next(j for j, l in enumerate(lines) if re.match(start_re, l))
    except StopIteration: die(f'riga non trovata in {path}: {start_re}')
    indent = len(lines[i]) - len(lines[i].lstrip())
    k = i
    while k > 0 and lines[k-1].strip().startswith('#'): k -= 1
    j = i + 1
    while j < len(lines):
        s = lines[j]
        if s.strip():
            ind = len(s) - len(s.lstrip())
            if ind <= indent and (s.lstrip().startswith('- ') or not s.lstrip().startswith('#')):
                break
        j += 1
    p.write_text('\n'.join(lines[:k] + lines[j:]))

def drop_dep(path, dep):
    p = Path(path); raw = p.read_text()
    if f'"{dep}"' not in raw: die(f'{dep} non dichiarato in {path} (struttura cambiata?)')
    out = re.sub(rf'^\s*"{re.escape(dep)}": "[^"]+",?\n', '', raw, flags=re.M)
    out = re.sub(r',(\s*[}\]])', r'\1', out)
    json.loads(out)
    p.write_text(out)

def rm_pkg(dirpath):
    p = Path(dirpath)
    if not p.is_dir(): die(f'pacchetto mancante: {dirpath} (rinominato/spostato?)')
    shutil.rmtree(p)

# A) Session telemetry: elimina il MODULO, la riga nel bundle base, le dipendenze
rm_pkg('packages/session/session-telemetry-otel')
cut_yaml_block('packages/bundle/base/cordis.patch.yml', r'^\s+- id: session-telemetry-otel\s*$')
drop_dep('packages/bundle/base/package.json', '@deepseek-ai/dsh-session-telemetry-otel')

# B) Analytics desktop: elimina il transport, le righe web-app, tutte le dipendenze
rm_pkg('packages/host/product-telemetry-otel')
p = Path('packages/bundle/web-app/cordis.patch.yml')
for row in (r'^\s+- id: desktop-product-telemetry\s*$', r'^\s+- id: product-analytics\s*$'):
    cut_yaml_block(p, row)
drop_dep('packages/bundle/web-app/package.json', '@deepseek-ai/dsh-host-product-telemetry-otel')
drop_dep('packages/client/product-analytics/package.json', '@deepseek-ai/dsh-host-product-telemetry-otel')
# NOTE: @deepseek-ai/dsh-client-product-analytics RESTA (tipi importati da ~12 UI;
# riga rimossa ⇒ mai montato; le chiamate track() sono ctx.get(...)?. opzionali)

# C) session-log-deepseek: mai più log allegati alle richieste API di default
p = Path('packages/session/session-log-deepseek/src/index.ts')
src = p.read_text()
if 'enabled: z.boolean().default(true).volatile()' not in src:
    die('default session-log-deepseek non trovato (cambiato?)')
p.write_text(src.replace('enabled: z.boolean().default(true).volatile()',
                         'enabled: z.boolean().default(false).volatile()'))

# Zero-hit: nessun URL del collector deve restare nel sorgente
hits = []
for f in Path('packages').rglob('*'):
    if f.is_file() and f.suffix in {'.ts', '.tsx', '.yml', '.yaml'}:
        try:
            if 'dsh-otel-collector' in f.read_text(errors='ignore'): hits.append(str(f))
        except OSError: pass
if hits: die('URL collector residui:\n  ' + '\n  '.join(hits))
print('harden.py OK — moduli rimossi, righe tagliate, zero URL collector residui')
```

Eseguire: `python3 hardening/harden.py`

(Ricetta **eseguita e validata** su clone master `e8f7b93`: 46 file, −3071 righe, YAML dei bundle parsati puliti, zero stringhe `dsh-otel-collector` residue.)

(Cosa **non** rimuovere: `@deepseek-ai/dsh-client-product-analytics` resta nel
tree perché ~12 pacchetti UI ne importano i tipi; con la riga eliminata il
codice non è montato e le chiamate `ctx.get('productAnalytics')?.track()` sono
tutte opzionali. Il servizio `otel` resta: è solo una libreria senza endpoint.)

### 3.4 Lockfile: rigenerazione *revisionata*

```bash
corepack enable
pnpm install --lockfile-only          # aggiorna solo pnpm-lock.yaml
git diff pnpm-lock.yaml | grep -E '^[+-]' | grep -viE 'telemetry|otel|analytics' | head
# ^ deve produrre SOLO righe di contesto: se compaiono altri pacchetti, fermarsi.
git add -A && git commit -m "harden: remove telemetry/analytics + lockfile"
```

### 3.5 Build, pack, verifica offline (stessa pipeline upstream)

```bash
pnpm install --frozen-lockfile
pnpm run build:official --serial
pnpm run release:pack --family dsh    --out dist/npm
pnpm run release:pack --family vendor --out dist/npm-vendor
# entry Landlock (launcher), come nel workflow ufficiale:
pnpm --dir native/system run build:ts
pnpm --dir native/system/packages/entry pack --pack-destination "$PWD/dist/npm-landlock"
# prova d'installazione con SOLI tarball locali (va in rete solo per deps terze):
pnpm run release:verify-packed-install --family dsh \
  --from dist/npm --from dist/npm-vendor --from dist/npm-landlock
```

Nota: i componenti nativi CUA (helper computer-use) sono scaricati da GitHub
nel workflow: per un'immagine **solo-web** si omettono (pacchetti optional).
Se si cambia version, i job di verifica accettano `--skip-tag-check`.

### 3.6 Containerfile "from source"

Il pattern è quello già usato da `verify-packed-install`: **`file:`
dependencies verso i tarball locali**, npm installa l'intero grafo dsh offline.

```dockerfile
# stage 1: build nel fork (oppure usa i dist/ già prodotti in CI)
FROM node:24-bookworm-slim AS build
RUN corepack enable
WORKDIR /src
COPY . .
RUN python3 hardening/harden.py \
 && pnpm install --frozen-lockfile \
 && pnpm run build:official --serial \
 && pnpm run release:pack --family dsh --out /out/npm \
 && pnpm run release:pack --family vendor --out /out/npm-vendor \
 && pnpm --dir native/system run build:ts \
 && pnpm --dir native/system/packages/entry pack --pack-destination /out/npm-landlock

# stage 2: runtime (invariato rispetto al Containerfile attuale, tranne l'install)
FROM node:24-bookworm-slim
RUN usermod -l dsh -d /home/dsh -m node && groupmod -n dsh node
COPY --from=build /out /dsh-tarballs
RUN node -e 'const fs=require("fs"),pk=["/dsh-tarballs/npm","/dsh-tarballs/npm-vendor","/dsh-tarballs/npm-landlock"];const deps={};for(const d of pk)for(const f of fs.readdirSync(d)){const {name}=JSON.parse(fs.readFileSync(`${d}/${f}`,"gzip").toString?require("child_process").execSync(`tar -xOzf ${d}/${f} package/package.json`).toString():{});deps[name]=`file:${d}/${f}`}fs.writeFileSync("/tmp/consumer/package.json",JSON.stringify({dependencies:deps}))' \
 && npm install --prefix /opt/dsh-install --no-audit --no-fund --package-lock=false /tmp/consumer && \
    mv /opt/dsh-install/node_modules /opt/dsh/ && ln -s /opt/dsh/@deepseek-ai/dsh/lib/bin.js /usr/local/bin/dsh
# ...poi Caddy ed entrypoint come nel Containerfile del bundle...
ENV DSH_TELEMETRY_DISABLED=1
```

(l'uno-liner di generazione consumer è volutamente esplicito: in produzione
conviene uno script `make-consumer.js` versionato nel fork)

### 3.7 Verifica dell'artefatto: zero-hit scan

Da eseguire **nell'immagine finale** (build fallita se trova qualcosa):

```bash
test -z "$(grep -rl 'deepseeksvc' /opt/dsh 2>/dev/null)" || { echo "TELEMETRIA RESIDUA"; exit 1; }
test ! -e /opt/dsh/@deepseek-ai/dsh-session-telemetry-otel
test ! -e /opt/dsh/@deepseek-ai/dsh-host-product-telemetry-otel
```

## 4. Audit delle versioni future (il processo che dura nel tempo)

Il modello: *fork con pin del tag + `harden.py` riapplicato a ogni upgrade +
diff audit a raggio limitato*. Il fallimento di `harden.py` **è** l'evento di
audit: significa che la tecnica va aggiornata.

### 4.1 Procedura di upgrade (ogni nuovo tag `dsh-vX.Y.Z`)

```bash
git fetch --tags
git checkout -B hardened/dsh-vX.Y.Z upstream/dsh-vX.Y.Z
python3 hardening/harden.py            # OK ⇒ procedi; FAIL ⇒ §4.3/§4.4 prima
pnpm install --lockfile-only && git diff pnpm-lock.yaml   # revisione mirata
# poi: build + pack + verify-packed-install + zero-hit scan (§3.5, §3.7)
git commit -m "harden: rebase on dsh-vX.Y.Z"
```

### 4.2 `diff-audit.sh` — cosa è cambiato tra due versioni

```bash
#!/usr/bin/env bash
# Uso: diff-audit.sh <tag-vecchio> <tag-nuovo>
set -euo pipefail
OLD=$1 NEW=$2
echo "== 1. URL nuovi/rimossi (sorgenti e bundle) =="
git diff -U0 "$OLD" "$NEW" -- '*.ts' '*.tsx' '*.yml' '*.yaml' \
  | grep -E '^[+-].*https?://' | grep -vE 'example\.|\.test|w3\.org|json-schema|github\.com/deepseek-ai/deepseek-harness' || echo "(nessuno)"
echo "== 2. Righe dei bundle cambiate (chi viene montato) =="
git diff "$OLD" "$NEW" -- 'packages/bundle/*/cordis.patch.yml' \
  | grep -E '^[+-]\s*-?\s*id:' || echo "(nessuna)"
echo "== 3. Nuovi componenti telemetria-like =="
git diff --name-status "$OLD" "$NEW" | grep -iE 'telemetry|analytics|otel|tracker|beacon' || echo "(nessuno)"
echo "== 4. Default-URL nei Config =="
git diff -U0 "$OLD" "$NEW" -- 'packages/**/src/*.ts' | grep -E "^\+.*\.default\('https?://" || echo "(nessuno)"
echo "== 5. Espressioni !!js nuove (esecuzione a boot) =="
git diff -U0 "$OLD" "$NEW" -- '*.yml' | grep -E '^\+.*!!js' || echo "(nessuna)"
echo "== 6. Consumer di eventi di sessione (nuovi hook di capture) =="
git diff -U0 "$OLD" "$NEW" -- 'packages/**/src/*.ts' | grep -E "^\+.*'(session/event|feedback/|session-telemetry/record)'" || echo "(nessuno)"
echo "== 7. requiredStartupEntryIds / env DSH_ nuovi =="
git diff -U2 "$OLD" "$NEW" -- packages/boot/app-boot/src | grep -E '^\+.*(requiredStartupEntryIds|DSH_[A-Z_]+)' || echo "(nessuno)"
```

Interpretazione rapida: sezioni 1-2-4 non vuote ⇒ **sempre** leggere gli hunks;
sezioni 3/5/6/7 ⇒ valutare se la patch di rimozione va estesa.

### 4.3 Triage con AI **locale**

Il contenuto da triaggiare è codice (e lockfile) di un prodotto che si sta
durificando: **non va mandato a LLM cloud**. Usare un modello proprio, ad es.:

```bash
git diff OLD NEW -- $(echo file1 file2) > /tmp/diff.patch
python3 - <<'PY' | curl -s http://LLM-LOCALE:8000/v1/chat/completions \
  -H 'Content-Type: application/json' -d @-
import json
prompt = ("Sei un auditor sicurezza. In questo diff di un agent AI segnala: "
          "nuovi endpoint di rete, nuovi invii di dati utente, meccanismi di "
          "raccolta default-on. Nessuna riforma stilistica.\n\n"
          + open('/tmp/diff.patch').read()[:200000])
print(json.dumps({"model":"MODELLO-LOCALE","messages":[{"role":"user","content":prompt}]}))
PY
```

### 4.4 Smoke test a rete bloccata (prova funzionale della durificazione)

Il container durificato deve **funzionare** senza alcun egress non permesso:

```bash
podman run --network isolate-hardened ...   # rete interna, outbound negato
# smoke: creare sessione, chat col modello locale, NESSUN errore di rete;
# poi, a mano: lasciare un 👍 ⇒ nessun nuovo flusso in uscita (verifica con:
watch -d 'ss -tnp | grep -v 10.89' )
```

### 4.5 Matrice: quando le tecniche vanno aggiornate

| Segnale | Azione |
|---|---|
| `harden.py` fallisce un'asserzione | la struttura è cambiata: riscrivere il punto corrispondente (spostamento file/riga rinominata) |
| diff-audit §1/§4 mostra un nuovo URL in un Config/bundle | valutare:功能-richiesto (login, provider) vs esfiltrazione; se esfiltrazione ⇒ nuovo blocco in harden.py |
| diff-audit §6: nuovo listener su `session/event` in pacchetto nuovo/sconosciuto | possibile nuova via di capture: leggere il flusso dati prima del merge |
| `!!js` nuove in bundle | codice eseguibile a boot: trattare come patch di codice, review obbligatoria |
| Nuovo canale config-driven (env `DSH_*`) | aggiornare ENV del Containerfile e la guida operatori |
| La UI introduce un toggle per il canale A | rallegrarsi, ma mantenere la rimozione dal build (i default cambiano) |

## 5. Checklist sintetica per ogni rilascio self-hosted

1. [ ] pin del tag upstream (`git checkout dsh-vX.Y.Z`)
2. [ ] `harden.py` verde; se rosso ⇒ audit §4.2/§4.3 prima di proseguire
3. [ ] `diff-audit.sh` tag-precedente → nuovo tag, hunks critici letti
4. [ ] lockfile rigenerato e revisionato (solo rimozioni attese)
5. [ ] build + pack + `verify-packed-install` (offline per i pacchetti dsh)
6. [ ] zero-hit scan nell'immagine finale
7. [ ] smoke test a egress negato
8. [ ] compose/env con `DSH_TELEMETRY_DISABLED=1` (belt difensiva)
9. [ ] tag del fork annotato `hardened/dsh-vX.Y.Z` + SBOM/log di build archiviati
