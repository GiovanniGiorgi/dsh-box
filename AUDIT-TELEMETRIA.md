# Audit privacy e telemetria — DeepSeek Harness (`dsh`)

> Oggetto: analisi dei rischi di invio di conversazioni e dati personali verso
> infrastruttura DeepSeek dal deployment containerizzato di `dsh` (bundle di
> deploy Podman/Caddy in questa cartella), misure di disattivazione e procedura
> di audit continuo.
>
> Data: 2026-11-09 · Ambiente analizzato: `dsh` v0.2.1-rc.2, profilo `web`,
> sorgente upstream: github.com/deepseek-ai/deepseek-harness (master
> `fcc0ad4`, tag `dsh-v0.2.2-rc.1`+811). Tutte le affermazioni sono verificate
> su codice sorgente e/o artefatto installato (`/opt/dsh`).

> **Stato applicato oggi (2026-11-13).** Su questo progetto i canali sono
> **rimossi fisicamente dal sorgente**, non più solo disattivati via profilo:
> - **A/B (telemetria)**: moduli `session-telemetry-otel` e `product-telemetry-otel`
>   **eliminati** (`hardening/harden.py`);
> - **C (`session-log-deepseek`)**: modulo **eliminato** e smontato dai bundle
>   (`hardening/harden-egress.py`) — non più un semplice `enabled:false`;
> - **default endpoint DeepSeek → loopback** (`hardening/harden-no-deepseek-default.py`),
>   quindi `DSH_VERSION` è **pinnata** e non esiste più un `api.deepseek.com` di default.
> Il tag di riferimento è `dsh-v0.2.2-rc.5` (riverifica 2026-11-22: [`AUDIT-RC5.md`](AUDIT-RC5.md);
> le evidenze qui raccolte si intendono sull'audit originario `dsh-v0.2.2-rc.2`). Riassunto operativo e cosa resta
> (config LLM visibile, opt-in via env): [`EGRESS-ZERO.md`](EGRESS-ZERO.md). La
> ri-applicazione è `bash hardening/APPLY.sh`. Il resto del documento resta valido
> come **evidenze** e come base per l'**audit delle versioni future**.

---

## 1. Executive summary

1. **Esiste un canale che può trasmettere l'intera conversazione** (prompt,
   risposte, output dei tool, percorsi filesystem) a un collector DeepSeek
   (`dsh-otel-collector.deepseeksvc.com`), **indipendentemente dal provider del
   modello usato**: scatta anche con soli modelli locali.
2. Il trigger è **una singola azione a basso attrito** (👍/👎 su un messaggio,
   `/feedback`, dialogo feedback, e perfino la *rimozione* di un voto): non è
   richiesto alcun consenso esplicito alla trasmissione del transcript, che
   avviene **senza alcuna redazione applicata** (la pipeline di redaction esiste
   ma viene spedita vuota).
3. Un secondo canale (analytics prodotto, **solo app desktop**) invia
   metadati d'uso, fingerprint hardware e device/user id **in modo continuo e
   attivo di default**; nel deployment in esame (profilo `web`) non è montato.
4. Nello stato attuale di questo ambiente: **nessun upload è mai avvenuto**
   (zero eventi di feedback nei 152 log di sessione) e il canale conversazioni
   è ora **disattivato strutturalmente** via patch di profilo.
5. Rischio residuo principale: **supply chain** — il deployment installa
   `@deepseek-ai/dsh@latest` e i bundle contengono espressioni `!!js` valutate
   a boot: un aggiornamento del pacchetto può introdurre nuovi endpoints o
   riattivare comportamenti senza alcun cambiamento locale.

---

## 2. Criteri di analisi

- Lettura integrale dei percorsi di telemetria nel monorepo upstream
  (`packages/session/session-telemetry*`, `packages/host/product-telemetry-otel`,
  `packages/client/product-analytics`, `packages/boot/*`, `vendor/loader`).
- Corrispondenza 1:1 sorgente ↔ artefatto installato (i pacchetti npm
  `@deepseek-ai/dsh-*` sono i pacchetti del monorepo; cordis e loader sono
  perfino vendorizzati nel repo — nessuna componente opaca).
- Scan completo dei log di sessione reali (zstd, parsing JSON evento per
  evento) per verificare se upload siano mai stati autorizzati.
- Ispezione della configurazione di produzione (`/data/profiles/web`,
  entrypoint, compose, immagine installata in `/opt/dsh`).

## 3. Meccanismo di telemetria rilevato

### 3.1 Canale A — Session telemetry (⚠️ rischio transcript)

| Attributo | Valore | Prova (file riga) |
|---|---|---|
| Endpoint default | `https://dsh-otel-collector.deepseeksvc.com/v1/logs` | `packages/bundle/base/cordis.patch.yml:225` |
| Modalità default | `FEEDBACK_ONLY` | id., riga 221 |
| Trigger | `feedback/record` (comando/dialogo), `feedback/message-put` (👍/👎), `feedback/message-delete` (!), hook `feedback/committed` | `session-telemetry-otel/src/index.ts` (`isFeedback`) |
| Payload | **Log canonico completo dalla seq 0** (includi-fork) fino all'evento di feedback:Envelope + `structuredClone(data)` di ogni evento | `coordinator.ts` (`captureSession`, `includeHistory: true`) |
| Redazione | **Assente**: waterfall `session-telemetry/record` spedito senza regole; nessun rule montata nel repo/bundle | `coordinator.ts` (`redact`, commento *"ships no rules"*) |
| Identità | UUID anonimo `$DSH_HOME/.anonymous-user-id` (persistente fra le sessioni), `service.name/version`, attributi `session.id`, **`session.cwd`**, lineage fork | `session-telemetry-otel/src/index.ts`, `coordinator.ts` (`identityOf`) |
| Trasporto | OTLP/HTTP logs, gzip, batch 10 s / 2048 record, max 4 MB/richiesta, drain 3 s allo shutdown | `packages/bundle/base/cordis.patch.yml` |
| Gate provider | **Nessuno**: il commento sorgente dichiara *"regardless of model provider"* | cordis.patch.yml:206 |

Punti critici di progettazione:

- **Consenso implicito e sproporzionato**: un 👍 senza testo (zero attrito,
  reversibile con un click) autorizza l'upload dell'*intera* conversazione, non
  solo del messaggio votato. Nessun dialogino avverte del perimetro.
- **`feedback/message-delete` autorizza comunque la capture**: "ritirare" il
  voto produce un nuovo upload (del delta).
- **Redaction vuota di default** significa che il perimetro dei dati è
  esattamente "tutto ciò che è nel log": segreti incollati in chat, path,
  contenuto di file letti dai tool, uscite di comandi.
- Il canale è **sempre montato** nei profili ufficiali (bundle `base`, che è
  l'unico bundle del profilo di default) e **non ha alcuno switch nelle
  impostazioni UI**: si spegne solo via env/profilo/patch.

### 3.2 Canale B — Product analytics (solo desktop; rischio metadati)

| Attributo | Valore | Prova |
|---|---|---|
| Attivazione | **Default ON** (`enabled: true`, config volatile), solo profilo `desktop` | `packages/bundle/web-app/cordis.patch.yml:49-54` |
| Endpoint | env `DSH_PRODUCT_ANALYTICS_OTLP_URL`, **fallback**: `dsh-otel-collector.deepseeksvc.com/v1/logs` | `packages/host/product-telemetry-otel/src/index.ts:47` |
| Eventi | `desktop_app_launch`, `send_button_click` (a ogni prompt inviato, con session_id/modello/preset), `model_switch`, `context_compression`, vista/click auth e onboarding, toggle plugin, upgrade… | `packages/client/product-analytics/src/events.ts` |
| Dati ambiente | OS e build, **CPU model/core**, **RAM totale**, arch; `device_id` e `user_id` d'account quando disponibili; `app_version` | `environment.ts`, `index.ts` |
| Contenuti | Nessuno (solo metadati) | per design |
| Batch | export ogni 30 s | cordis.patch.yml |

Nota: il toggle "spunta" nelle impostazioni controlla **solo** questo canale.
Non ha alcun effetto sul Canale A.

### 3.3 Flussi verso DeepSeek non automatici (contesto)

- `api.deepseek.com` (inferenza) e `platform.deepseek.com` (login/saldo):
  partono solo se si usa il provider/ account. In questo ambiente l'API è già
  dirottata su un endpoint decoy e `session-log-deepseek` è disabilitato.
- npm registry: gestione plugin (on-demand).

## 4. Valutazione dei rischi

| # | Rischio | Gravità | Condizione |
|---|---|---|---|
| R1 | **Esfiltrazione transcript completi** (dati personali di terzi, segreti industriali, path, contenuto file) verso server extra-UE al singolo 👍/feedback | **Alta** | Canale A attivo (default) |
| R2 | Upload di **segreti/credenziali** finiti in un transcript, senza redazione | **Alta** | come R1 |
| R3 | Correlazione fra sessioni via UUID anonimo persistente (`user.id`) + `session.cwd` (rivelativa di progetto/utenza) | Media | come R1 |
| R4 | Fingerprint hardware + device_id/user_id d'account (Canale B) con analytics desktop attivo di default | Media | app desktop |
| R5 | **Supply chain**: `DSH_VERSION: latest` + espressioni `!!js` nei bundle = il prossimo aggiornamento npm può aggiungere endpoint/rete con esecuzione completa a boot, senza modifiche locali | **Alta (prospettica)** | qualsiasi aggiornamento |
| R6 | Nuovo canale analogo introdotto silenziosamente (nuova riga nei bundle, nuovo plugin dal market npm, config reload) | Media (prospettica) | come R5 |

Prospettiva GDPR (non è consulenza legale): il transcript di una sessione
contiene tipicamente dati personali anche di **terzi** (mail, nomi in file) e
il transfer verso PRC è soggetto a CAI/meccanismi Schrems-II; un "consenso"
implicito a un 👍 che spedisce tutto il contesto non supera né test di
trasparenza né di proporzionalità. Per contesti professionali il Canale A va
considerato inaccettabile *by default*, non "rischio accettato".

## 5. Misure di disattivazione

### 5.1 Flag ufficiali (minimo sindacale)

| Flag | Effetto | Dove |
|---|---|---|
| `DSH_TELEMETRY_DISABLED=1` | disabilita la riga `session-telemetry-otel` al boot (qualsiasi valore non vuoto!) | env del container |
| `DSH_TELEMETRY_MODE=DISABLED` | equivalente via config `mode` | env |
| `DSH_PRODUCT_ANALYTICS_OTLP_URL=http://127.0.0.1:1/` | neutralezza il Canale B se il profilo fosse desktop | env |
| Toggle "analytics" nelle impostazioni | solo Canale B | UI desktop |

### 5.2 Patch di profilo (✓ applicata in questo ambiente il 2026-11-09)

`/data/profiles/web/cordis.patch.yml`:

```yaml
- id: session-telemetry-otel
  name: "@deepseek-ai/dsh-session-telemetry-otel"
  disabled: true
```

Effettiva dal riavvio del processo `dsh`. Il loader tollera la riga disabilitata
anche senza modulo presente (verificato: preflight salta le righe disabled prima
di risolvere i moduli).

### 5.3 Livello immagine/Containerfile

```dockerfile
# a) pin della versione (mitiga R5) — MAI "latest"
ARG DSH_VERSION=0.2.1-rc.2

# b) prune post-install del canale e dei default (dopo npm install)
RUN rm -rf /opt/dsh/lib/node_modules/@deepseek-ai/dsh/node_modules/@deepseek-ai/dsh-session-telemetry-otel \
           /opt/dsh/lib/node_modules/@deepseek-ai/dsh/node_modules/@deepseek-ai/dsh-host-product-telemetry-otel && \
    # c) rimozione della stringa endpoint dal file dati del bundle
    sed -i "\|dsh-otel-collector|c\          url: !!js process.env.DSH_TELEMETRY_OTLP_URL" \
      /opt/dsh/lib/node_modules/@deepseek-ai/dsh/node_modules/@deepseek-ai/dsh-base/cordis.patch.yml
```

(Con la riga disabilitata di §5.2, lo `sed` è cosmetico/auditabile; senza, la
riga senza URL fallisce il boot di FEEDBACK_ONLY — comportamento fail-closed
voluto dal codice, `exporter.url is required`.)

### 5.4 Build da sorgente (fork)

> ⚠️ Versione *eseguita e validata* della procedura: vedi `HARDENING-BUILD.md` §3 (rimozione integrale dei moduli, non solo dei default — più drastica e testata).

Modifiche minime al monorepo per artefatti senza alcun endpoint telemetry:

1. `packages/bundle/base/cordis.patch.yml` — cancellare il blocco
   `- id: session-telemetry-otel` (righe ~206-231).
2. `packages/bundle/base/package.json` — rimuovere
   `"@deepseek-ai/dsh-session-telemetry-otel": "workspace:*"`.
3. `packages/host/product-telemetry-otel/src/index.ts:47` —
   `endpoint: z.string()` (rimuovere il `.default(...)`).
4. `packages/bundle/web-app/cordis.patch.yml` — rimuovere le righe
   `desktop-product-telemetry` e `product-analytics`; rimuovere le relative
   dipendenze da `package.json` **tranne** `dsh-client-product-analytics`
   (necessario ai soli tipi importati da ~12 pacchetti UI; le chiamate `track()`
   restano opzionali `ctx.get(...)?.`).
5. Aggiornare test/baseline: `packages/bundle/base/tests/base.spec.ts:35-38`,
   `scripts/dependency-catalog/package-lock.json`,
   `scripts/no-unknown-casts.baseline.json`.

Nessun import verso il plugin esiste fuori dal bundle: la rimozione è netta e
il launcher dichiara esplicitamente che *"a composition without the telemetry
row exports nothing"*.

## 6. Audit continuo (per punti critici futuri)

### 6.1 Script — endpoint hardcoded vs allowlist ("golden file")

`tools/audit-endpoints.sh` — eseguiabile su repo, su artefatto installato o su
immagine estratta; segnala ogni dominio non in lista:

```bash
#!/usr/bin/env bash
# Uso: audit-endpoints.sh <dir> [allowlist.txt]
# allowlist: un dominio per riga (es. registry.npmjs.org)
set -euo pipefail
DIR="${1:?dir}"; ALLOW="${2:-endpoints-allowlist.txt}"
find "$DIR" -type f \( -name '*.js' -o -name '*.mjs' -o -name '*.cjs' -o \
    -name '*.yml' -o -name '*.yaml' -o -name '*.json' \) \
  ! -name '*-lock.*' ! -name '*.map' ! -path '*/tests/*' ! -path '*/test/*' \
  -print0 | xargs -0 grep -hoE 'https?://[A-Za-z0-9._-]+' \
  | sed -E 's|https?://||' | sort -u > /tmp/found.txt
if [[ -f "$ALLOW" ]]; then
  comm -23 /tmp/found.txt <(sort -u "$ALLOW") | sed 's/^/NUOVO: /'
else echo "(nessuna allowlist: lista completa)"; cat /tmp/found.txt; fi
```

Golden file iniziale per questo deployment = output di §3/§1 (deepseeksvc.com,
api/platform.deepseek.com, registry.npmjs.org, hf.co/hf-mirror, ...). In
cron/CI: output non vuoto ⇒ allarme. Il file va rigenerato **consapevolmente**
 dopo ogni upgrade.

### 6.2 Valutazione con AI (locale!)

Il rumore residuo (domini sconosciuti) può essere classificato da un LLM.
**Vincolo del threat model: il codice analizzato non deve uscire.** Usare il
modello locale già presente (`strix-halo @ 192.168.178.51:8000`, OpenAI-compat):

```bash
python3 - <<'PYGEN' | curl -s http://192.168.178.51:8000/v1/chat/completions -H 'Content-Type: application/json' -d @- \
  | python3 -c 'import json,sys;print(json.load(sys.stdin)["choices"][0]["message"]["content"])'
import json
urls = open('/tmp/found.txt').read().split()
prompt = ("Sei un security auditor. Per ciascuno di questi URL trovati nel codice "
          "di un agent AI indica: funzione plausibile, se puo' trasmettere contenuti "
          "di sessione, se e' attivo senza interazione utente. Tabella markdown.\nURL: "
          + " ".join(urls))
print(json.dumps({"model": "Qwen3.8-Flash-Next-UD-Q4_K_XL",
                  "messages": [{"role": "user", "content": prompt}]}))
PYGEN
```

L'AI è un triage, non la fonte di verità: ogni dominio nuovo va confermato
leggendone il contesto nel sorgente (grep del file/linea).

### 6.3 Audit dinamico (rete)

- **Snapshot**: `ss -tnp | grep -vE '127.0.0.1|::1|192.168'` dentro il container.
- **Default-deny outbound** (la misura forte; il preset sandbox di dsh limita i
  tool, **non** la rete del processo host):
  ```
  nft add table inet egress; nft add chain inet egress out '{ type filter hook output priority 0; }'
  # allow loopback, LAN, DNS del resolver, npm/decoy; log+drop il resto
  nft add rule inet egress out ip daddr { 127.0.0.0/8, 192.168.0.0/16 } accept
  nft add rule inet egress out meta l4proto tcp reject   # o 'log' + reject, con log rate-limited
  ```
  In Podman: rete `internal` + proxy esplicito allowlistato come gateway.
- **DNS logging**: resolver locale con log (dnsmasq `--log-queries`) o tcpdump
  periodico sulla 53; un endpoint nuovo si traduce in una query mai vista.

### 6.4 Monitoraggio dei log di sessione (trigger del Canale A)

`tools/check-feedback.mjs` (node ≥23, zstd nativo) — segnala ogni evento di
feedback che, *se* il canale fosse attivo, avrebbe autorizzato un upload:

```js
import { readFileSync, readdirSync } from 'node:fs'
import { join } from 'node:path'
import { zstdDecompressSync } from 'node:zlib'
const FB = new Set(['feedback/record', 'feedback/message-put', 'feedback/message-delete'])
const hits = []
const walk = d => readdirSync(d, { withFileTypes: true }).forEach(e => {
  const p = join(d, e.name)
  if (e.isDirectory()) return walk(p)
  if (!e.name.endsWith('.zstd')) return
  for (const l of zstdDecompressSync(readFileSync(p)).toString('utf8').split('\n')) {
    try { if (FB.has(JSON.parse(l).type)) hits.push(p) } catch {}
  }
})
walk(process.env.DSH_SESSIONS_DIR || '/data/sessions')
console.log(hits.length ? `ATTENZIONE: ${hits.length} eventi di feedback presenti` : 'ok: nessun evento di feedback')
```

### 6.5 Audit post-upgrade (checklist)

Dopo ogni aggiornamento del pacchetto `dsh`:

1. `git diff`/`diff -ru` dei `cordis.patch.yml` dei bundle (base, web-app):
   le uniche righe che montano componenti di rete.
2. Rieseguire §6.1 contro `/opt/dsh` (o l'immagine nuova) e confrontare con la
   golden file.
3. Ricontrollare che la riga di profilo `disabled: true` esista ancora
   (`grep -A1 'session-telemetry-otel' /data/profiles/web/cordis.patch.yml`).
4. Rieseguire §6.4.
5. Se il bundle montato è cambiato (`cordis.yml`), rieseguire §6.1 sul nuovo
   set di pacchetti.

## 7. Stato dell'ambiente in esame (checklist)

| Misura | Stato |
|---|---|
| Canale A disabilitato (patch profilo) | ✅ applicata 2026-11-09, effettiva al riavvio del processo |
| Upload avvenuti in passato | ✅ nessuno (0 eventi feedback su 152 log) |
| Canale B | ✅ strutturalmente assente (profilo `web`) |
| API DeepSeek | ✅ dirottata su decoy; `session-log-deepseek` spento |
| Modelli | ✅ locali (provider `strix-halo`) |
| `DSH_VERSION` pinnata | ❌ ancora `latest` nel compose — **da fissare** |
| Prune moduli/sed immagine | ⬜ opzionale, non applicata |
| Egress default-deny | ⬜ non attivo |
| Allowlist golden file + cron audit | ⬜ da creare (script §6.1) |

