# AUDIT-RC5 — riverifica dell'hardening su `dsh-v0.2.2-rc.5`

> Data: 2026-11-22 · Base confrontata: `dsh-v0.2.2-rc.2` (`ddac967`) →
> `dsh-v0.2.2-rc.5` (`9c2670d`) · Metodo: diff sorgenti + grep host remoti +
> `APPLY.sh` fail-loud + build reali (npm e canonica) con smoke test.
> Audit precedente (evidenze punto-per-punto): `AUDIT-TELEMETRIA.md`.
> Stato operativo corrente: `EGRESS-ZERO.md`.

## 1. Domanda

L'hardening (stages 1-3) è auditato solo su `dsh-v0.2.2-rc.2`. La versione
`latest` su npm nel frattempo è diventata `0.2.2-rc.5`. Cambiando pin, i canali
di esfiltrazione automatici sono sempre quelli noti, e ne sono comparsi di nuovi?

## 2. Canali noti — esito: INVARIATI

I quattro file bersaglio della neutralizzazione sono **byte-identici** tra
rc.2 e rc.5 (diff vuoto). Default a monte della neutralizzazione, rc.5:

| Canale | File | Default rc.5 |
|---|---|---|
| A — session telemetry OTel | `packages/session/session-telemetry-otel/src/index.ts` | `DEFAULT_TELEMETRY_MODE = FEEDBACK_ONLY` (invariato) |
| B — product telemetry OTLP | `packages/host/product-telemetry-otel/src/index.ts` | `endpoint: 'https://dsh-otel-collector.deepseeksvc.com/v1/logs'` (invariato) |
| C — session-log DeepSeek | `packages/session/session-log-deepseek/src/index.ts` | `enabled: default(true)` (invariato) |
| D — default endpoint funzionali | `llm-deepseek/src/config.ts`, `web-search-deepseek/src/provider.ts`, `web-deepseek-api/src/search.ts` | `https://api.deepseek.com/...` (invariati) |

Gli script `harden.py`, `harden-egress.py`, `harden-no-deepseek-default.py` si
applicano a rc.5 **senza alcuna modifica**; `bash hardening/APPLY.sh` con
`DSH_PIN=dsh-v0.2.2-rc.5` completa con `OK` (stage 1+2+3 + zero-hit).

## 3. Ricerca di canali nuovi — esito: NESSUNO

Tra i due tag cambiano 580 file (+11724/−932), ma:

- **Host remoti nel codice** (`packages/**/*.ts`, `apps/**`): l'insieme degli
  host è **identico** tra rc.2 e rc.5 — nessuno nuovo, nessuno rimosso. Gli
  host DeepSeek fuori dai canali A-D restano solo: fixture/test
  (`*.test`, `platform.deepseek.com.evil`, fixture web), config di publish
  desktop (`download.deepseek.com`, file `.example` non runtime), riga account
  opt-in (`harness.deepseek.com` in `credentials/deepseek-account`, attiva solo
  con login esplicito), testi UI/locales.
- **Un solo package nuovo**: `packages/experimental/deepseek-chat-import` —
  importa ZIP esportati dall'utente dal sito DeepSeek: upload locale al proprio
  Host, **nessuna chiamata di rete**, e non è incluso nei profili spediti.
- Nessuna chiamata `fetch`/`WebSocket` nuova verso host hardcoded rilevata al
  di fuori dei provider già coperti dai default loopback (stage 3).

## 4. Deriva semantica trovata: `searchProvider` (giudizio: inerte, non pericolosa)

Il bundle base rc.5 **rimuove** `config.searchProvider: deepseek-search-api`:
la scelta del provider di web-search non è più fissa ma per-route a runtime
(`packages/web/web/src/index.ts`, `selectSearchProvider`): rotta DeepSeek →
`deepseek-official`, altre rotte → `deepseek-search-api`. Verificato che **non
riapre un canale**:

- la selezione passa da `resolveProvider`, che usa solo provider con
  `available()` vero, e `available()` dei provider DeepSeek richiede API key o
  token account risolvibile;
- senza credenziali non c'è provider usabile → `WebError WEB_PROVIDER_UNAVAILABLE`:
  la ricerca **fallisce senza inviare nulla**;
- gli URL base dei provider sono già ripuntati a loopback dallo stage 3, quindi
  anche con chiave impostata ma senza endpoint esplicito il traffico va a
  `127.0.0.1:8000`.

Nel complesso: più inerte di prima (rc.2 fissava il provider DeepSeek nel
bundle; rc.5 lo rende solo preferenza, sempre gated da credenziali).

## 5. Build e verifica su rc.5 — esito: OK entrambe

- **npm (soft)**: `DSH_VERSION=0.2.2-rc.5 ./build.sh npm` → avvio OK, gate 401/login
  OK, flags effettivi sul processo `dsh` (`DSH_TELEMETRY_DISABLED=1`,
  `DSH_PRODUCT_ANALYTICS_OTLP_URL=http://127.0.0.1:1/`), zero connessioni esterne.
- **canonica (egress-zero)**: `DSH_PIN=dsh-v0.2.2-rc.5` build dal sorgente →
  stages 1-3 applicati in-build, gate di accettazione **zero-hit: OK** (nessun
  endpoint `dsh-otel-collector`/`deepseeksvc`, nessun default `api.deepseek.com`
  nell'artefatto installato), avvio OK, gate + flusso token/login OK (UI 200,
  sessione `dsh-auth-*`), zero connessioni esterne, versione `0.2.2-rc.5`.
- Unica correzione ai script di build, indipendente dalla versione: checkout
  `--force` dello stage 1 (il clone può arrivare sporco da un `APPLY.sh`
  precedente; il `reset --hard` successivo garantisce comunque il pin).

## 6. Decisione

Il pin passa a **`dsh-v0.2.2-rc.5`** (`build.sh`, `Containerfile`,
`hardening/fetch-dsh.sh`, `hardening/APPLY.sh`). Patch pinnata dell'albero
neutralizzato: `hardening/patches/dsh-v0.2.2-rc.5.hardened.patch` (9 file,
strategy B — neutralizzazione in place). La patch rc.2 resta come storico.
Audit della prossima versione: ripetere §2–§4 (diff dei 4 file bersaglio,
grep host, `APPLY.sh` fail-loud, smoke test) prima di muovere `:latest`.
