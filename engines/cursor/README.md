# Metra Ask Cursor engine (premium path)

Loopback sidecar implementing the Metra Ask contract:

- `GET /health`
- `POST /v1/complete`

Uses `@cursor/sdk` with the **local** runtime. Answer-only posture is enforced in the prompt wrapper.

**Model default:** Cursor Router **Auto Cost** (`auto-smart` + `optimize_for=cost`) when the API key supports it. Keys that cannot use `auto-smart` are adapted at runtime to `default` / another catalog id. Concrete pins such as Inspect `gemini-3.8-flash` are valid on personal and team keys when listed in `Cursor.models.list()`; only true "cannot use this model" responses trigger one create/run fallback. Auth/session errors are surfaced as key problems (not as model unavailability). Pin overrides: `ask.cursor.model` / `inspect.cursor.model` / `.\metra.ps1 ask engine set cursor -Model <id>` (aliases: `auto-cost`, `auto-balance`, `auto-intelligence`; concrete ids: `default`, `gemini-3.8-flash`, `composer-2.5`, …). Per-request key (required): `POST /v1/complete` must carry an `X-Metra-Api-Key` header, and Metra (`Invoke-MetraAskEngine` via `Resolve-MetraCursorKey`) sends the key of the root the caller's project is identified with (work or personal, from `.\metra.ps1 keys set -Root ...`). The sidecar holds no key of its own and does not read `CURSOR_API_KEY`; a request without the header fails `key_missing`. Because work and personal projects share one sidecar, this is what keeps a work run off the personal key and the other way round. `GET /health` reports `perRequestKey: true` (`apiKeyPresent` is always false); check keys with `.\metra.ps1 keys status`. The model catalog is listed with the same key that creates the agent (`Cursor.models.list({ apiKey })`). Trust boundary: the listener binds 127.0.0.1 only and does not authenticate local clients, so any process on the machine can supply a key; the sidecar never logs request headers or key values. The model catalog cache is kept per key fingerprint so a work and a personal key never share a model list. The sidecar spawns with no key, and Metra removes any legacy `CURSOR_API_KEY` from its spawn environment.

Secrets scrub (defense in depth): the sidecar mirrors Metra's high-signal secret patterns on inbound prompt/context and outbound message. PowerShell (`AskSecrets.ps1` + journal write) remains authoritative - do not treat the Node mirror as the only gate.

## Consumer packaging (ladder 1)

Cursor Ask must be **turnkey** when selected - do **not** document "install Node yourself."

| Component | Location |
|-----------|----------|
| Private Node | `runtimes/node/node.exe` (preferred over PATH) |
| Sidecar + deps | `engines/cursor` with `node_modules` prebundled |
| API key | Per root via `.\metra.ps1 keys set -Root work` / `-Root personal` (hidden prompt; sent per request). `CURSOR_API_KEY` is not used; `.\metra.ps1 ask key clear` removes a legacy User value and warns about a Machine value (admin removes it) |

Installer staging allows `engines/cursor/node_modules` and `runtimes/node`. Local Ollama Ask does **not** need this stack. If `runtimes/node` is missing in a checkout, `Get-MetraAskNodePath` falls back to PATH Node (operator desks); treat missing private Node in installer builds as a **bug**, not an open ladder-1 product bite.

```powershell
# Operator/dev only when private Node is absent:
cd engines\cursor
npm install
# Store keys first: .\metra.ps1 keys set -Root work (and -Root personal)
# Prefer: Start-MetraAskEngine (uses Get-MetraAskNodePath); requests carry the key
```

Ops auto-starts the sidecar when `ask.engine=cursor` and Node + deps are ready and at least one root key resolves.

**SDK pin:** `@cursor/sdk` is pinned to **1.7.0** (exact; see `package-lock.json`; needs Node 22.13 or newer). Do not go back to 1.0.26: it keeps the 60-minute sign-in token it gets for a key and does not replace it when a streamed run is refused, so a healthy key fails with `cursor_auth_error` about an hour after first use until the engine restarts. Versions 1.0.27 to 1.0.30 access-violated during local Agent runs on Windows operator desks, so do not bump without a live `POST /v1/complete` smoke, including one run more than an hour after the first. After pull, refresh local deps with `npm ci` under `engines/cursor`. Installer packaging uses `packaging/Stage-MetraCursorAsk.ps1` (`npm ci` when lockfile present). Do not commit `node_modules`.

**Health:** `GET /health` `ok` means operationally usable (consecutive SDK run errors under threshold 2), not merely that the process is listening.

## Evidence context contract (ladder 2)

`POST /v1/complete` accepts a `context` object. PowerShell builds it via `New-MetraAskEvidencePack` before the call. Prefer structured fields; flat aliases remain for cutover.

| Field | Role |
|-------|------|
| `route` | Classify handoff (`where`, `what`, `why`, `forWhom`, `next`, `score`) |
| `evidence.quality` | `adequate` \| `thin` \| `none` (code-computed; not model vibes) |
| `evidence.items[]` | Bounded excerpts (`kind`, `label`, `source`, `excerpt`, `confidence`, `factualSupport`) |
| `evidence.limits` | Locked ceilings: `maxItems=6`, `maxCharsPerItem=400`, `maxTotalChars=2400` |
| `continuity` | Journal summary / recent turns / recall - continuity only unless an item is factual |
| `capability` | `status` (`normal` \| `degraded` \| `unsupported`) + optional `reason` |
| Flat aliases | `where`, `what`, `why`, `forWhom`, `next`, `score`, `sessionSummary`, `recentTurns`, `forceContinuity` |

`buildPrompt` honors `evidence.quality`:

- `thin` / `none` - provisional posture; forbid inventing live Orion/iSupport/host status; prefer one concrete next check
- `adequate` - ground claims in evidence items; journal still not factual unless marked

Honesty short-circuits (`greeting` / `observation` / `park`) never reach this sidecar. Engine-path desk semantics: `answered=true` only when `answerType=grounded`; thin/none cannot ground.

Stable endpoints stay `GET /health` and `POST /v1/complete` - no new routes for the evidence bag.
