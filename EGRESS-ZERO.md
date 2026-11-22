# EGRESS-ZERO — canali automatici di esfiltrazione disinnescati nel sorgente

_(strategia B: **neutralizzare**, non cancellare — vedi §1)_

> Priorità: **disinnescare i canali che inviano dati da soli** (telemetria e
> data-export), così che l'harness, appena avviato, non abbia **nessun** flusso
> automatico verso DeepSeek. **Strategia B (neutralizzare, non cancellare):** i moduli
> restano nel tree (per non lasciare *dangling reference* TypeScript e cablaggi che
> variano a ogni rilascio) ma sono **resi inerti**: default `off`, endpoint OTLP/API
> riportati a un **sink loopback**, riga `cordis` rimossa (mai caricati). Nessuna
> destinazione remota built-in sopravvive; riattivare richiede opt-in esplicito
> dell'utente con endpoint proprio. I **provider/account di modello** (endpoint API) sono
> **configurazioni**: lasciate nel tree perché **inerti se non configurate** — tagliarle
> creerebbe riferimenti pendenti alle configurazioni di default e rischi di boot non
> testabili (vedi §3).
>
> Base: tag `dsh-v0.2.2-rc.5` (`9c2670d`; riverificato il 2026-11-22 su
> rc.5 → `AUDIT-RC5.md`; audit originario su `dsh-v0.2.2-rc.2`). Stage 1 =
> `hardening/harden.py` (validato nel vault), Stage 2 = `hardening/harden-egress.py`
> (taglio canale C), Stage 3 = `hardening/harden-no-deepseek-default.py` (default
> endpoint → loopback). Ri-applicabili con `bash hardening/APPLY.sh` (il clone
> `./dsh/` è escluso da git; la patch pinnata è in
> `hardening/patches/dsh-v0.2.2-rc.5.hardened.patch`).

## 1. Disinnescati nel sorgente (moduli mantenuti, resi inerti)

| Canale | Cosa inviava | Azione sul codice |
|---|---|---|
| **A — Session telemetry OTel** | **l'intera conversazione** a `dsh-otel-collector.deepseeksvc.com` al primo 👍/`/feedback`, *provider-agnostic* (anche solo modelli locali) | moduli **mantenuti**; `DEFAULT_TELEMETRY_MODE` → `DISABLED`; riga bundle `base` rimossa |
| **B — Product analytics** | eventi UI + fingerprint CPU/RAM/OS + `device_id`/`user_id` (profilo desktop) verso lo stesso collector | moduli **mantenuti**; endpoint OTLP di default → `http://127.0.0.1:1/v1/logs` (sink locale); 2 righe bundle `web-app` rimosse |
| **C — session-log-deepseek** | `dsh_session_log` (fino a **8 MiB**) allegato a **ogni** chiamata API DeepSeek ufficiale — **default-ON e nascosto** | moduli **mantenuti**; `enabled` di default → `false`; righe bundle (`base`, `sdk-minimal`) rimosse (mai montato) |

Verifiche meccaniche (falliscono se non vere, dentro gli script):
- **zero** occorrenze di `dsh-otel-collector`/`deepseeksvc` nel sorgente;
- default inerti (`mode DISABLED`, `enabled=false`, endpoint OTLP → loopback);
- canale C **non** montato in nessun bundle.

Stato codice: diff **piccolo e localizzato** (poche righe: default + endpoint + righe
`cordis`), per questo regge meglio i rilasci successivi rispetto alla rimozione fisica.

## 2. Dopo i tagli: nessun flusso *automatico*

Con A/B inerti (default off + endpoint loopback + non caricati) e C disinnescato,
all'avvio (e anche lasciando un 👍) **non parte nulla** verso DeepSeek: non esistono
destinazioni remote built-in e i plugin non sono montati. I modelli funzionano solo con una
**configurazione custom** (endpoint proprio / modello locale). La rete resta comunque
l'ultima cinta (§4): copre anche eventuali canali introdotti da versioni future.

## 3. URL `deepseek`/terzi che RESTANO — e perché NON si tagliano (sono config)

Sono **configurazioni provider**, inerti se non le usi; rimuoverli dal tree rompe i
riferimenti delle configurazioni di default (non ho potuto boot-testare qui). Come si
disinnescano **per configurazione**:

| Dove (hardcoded) | Cosa | Quando (se) parte | Neutralizzazione per config |
|---|---|---|---|
| `agent-default-model` (`provider: deepseek-official`, `model: deepseek-flash`) | modello predefinito dell'harness | il default è "selezionato", ma **non invia nulla** finché il provider `deepseek-official` non ha chiave/endpoint | imposta `agent-default-model` su un tuo provider/pi-ai dalla pagina Modelli, o in un profilo |
| `credentials/deepseek-account` → `platform.deepseek.com` | login/account | **solo** se fai login | non fare login |
| `web/web-deepseek-api`, `web/web-search-deepseek` (default **→ loopback con Stage 3**) | `web_search`/`web_fetch` (`web.searchProvider: deepseek-search-api`) | **solo** se l'agente usa `web_search` e hai puntato `DEEPSEEK_SEARCH_BASE_URL`/`searchBaseURL` a un endpoint | endpoint tuo via `web.searchProvider`/`fetchProvider`, o non usare il tool |
| dipendenza terza `@earendil-works/pi-ai` (`api.openai.com`, `api.anthropic.com`, `openrouter.ai`, …) | catalogo multi-provider | `llm-pi-ai` è **dormiente**: zero route finché non aggiungi una sezione `llm-pi-ai:` (custom) | non configurare quei provider; usa un `baseURL` custom |
| `harness.deepseek.com`, `api-docs.deepseek.com`, `registry.npmjs.org`, `raw.githubusercontent.com` (helper CUA), `huggingface.co` (voice), `translate.googleapis.com` (experimental/translator) | link sparsi (login/docs/plugin/download) | azioni esplicite / pacchetti non nel profilo web | non attivare; per sola-web ometti CUA; rete default-deny |

Le stringhe `*.example`/`*.invalid`/`127.0.0.1`/`w3.org`/`json-schema.org` non sono
uscite: placeholder di test e namespace XML.

**Stage 3 — nessun DeepSeek di default.** I default **funzionali** degli endpoint
sono ripuntati su **loopback** (`http://127.0.0.1:8000`, host configurabile via
`DASH_LOOPBACK_BASE`):
- `llm-deepseek` `PUBLIC_BASE_URL` → `http://127.0.0.1:8000/anthropic`
- `web-search-deepseek` `DEEPSEEK_DEFAULT_BASE_URL` → `…/anthropic/v1`
- `web-deepseek-api` `DEEPSEEK_WEB_API_BASE_URL` → `…/v1/tools`

Così, all'avvio, **nulla** raggiunge `api.deepseek.com`: il provider va verso un
indirizzo inerte (nessun servizio in ascolto → errore di connessione, *fail-closed*).
Chi vuole DeepSeek lo ri-abilita in un layer fidato:
```
DEEPSEEK_BASE_URL=https://api.deepseek.com/anthropic
DEEPSEEK_SEARCH_BASE_URL=https://api.deepseek.com/v1/tools
```
Effetto collaterale **desiderato**: `OFFICIAL_ORIGIN` (derivato da `PUBLIC_BASE_URL`)
diventa il loopback, quindi la lista `/models` "ufficiale" non viene mai richiesta
verso l'esterno. Restano `api.deepseek.com` solo come **display** (testo pagina
Modelli in `locales.ts`, `provider-data.generated` di pi-ai) o su **azione esplicita**
(login `platform.deepseek.com` in `deepseek-account`): nessuno di questi parte da solo.

## 4. Cinta difensiva (indipendente dal codice) — misura durevole

- ENV container (già nel `Containerfile`/`Containerfile`):
  `DSH_TELEMETRY_DISABLED=1`, `DSH_PRODUCT_ANALYTICS_OTLP_URL=http://127.0.0.1:1/`.
- **Rete default-deny**: Podman `--internal` e/o `nft` egress (AUDIT §6.3) — allow solo
  loopback/LAN dei modelli. Un canale nuovo in una versione futura resta bloccato.
- **Smoke test a rete bloccata**: avviare, chat col modello locale, lasciare un 👍 ⇒
  nessun flusso in uscita (`watch -d 'ss -tnp | grep -v 10.89'`).
- A ogni upgrade: `bash hardening/APPLY.sh` (fail-loud = evento di audit).

## 5. Costruire l'immagine senza esfiltrazione

- `Containerfile`: build **da sorgenti** (clone `./dsh` pinnato + stage 1 +
  stage 2), install offline da tarball `file:`, **accettazioni zero-hit** in build
  (fallisce se sopravvive un **endpoint remoto**: `dsh-otel-collector`/`deepseeksvc`
  o un default `api.deepseek.com` nell'artefatto installato).
- `Containerfile` (npm, più semplice): versione **pinnata** (mai `latest`) + ENV anti-
  telemetria; utile ma il removal dei moduli resta la garanzia vera.

## (appendice) variante: inferenza DeepSeek senza endpoint di default

Sostituire in `packages/llm/llm-deepseek/src/config.ts`:
```
const baseURL = config.baseURL ?? environment?.get(BASE_URL_ENV)?.value ?? PUBLIC_BASE_URL
```
con un fallback che **va in errore** se non c'è `baseURL`/`DEEPSEEK_BASE_URL`. Rende
l'endpoint di inferenza **solo custom**. Da applicare **dopo** verifica di boot (tocca
il percorso modello, non i canali di telemetria).
