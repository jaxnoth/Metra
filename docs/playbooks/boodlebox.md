---
metraMemory: procedural
defaultContext: false
loadWhen:
  - boodle
  - boodlebox
  - inspect boodle
  - media image
  - research
  - external review
ceiling:
  - One driver run at a time; never auto-retry a POST_SEND_UNRESOLVED send
  - Do not run the full tests/ suite (wiped %LOCALAPPDATA%\Metra on 2026-12-11)
  - Prefer unlimited BoodleBox bots for routine retries; premium models are scarce
---

# BoodleBox lanes

BoodleBox is Metra's headed browser code-reviewer adapter on `box.boodle.ai` (Playwright attach session). It covers **code / diff external review** (default), **research**, and **media image** generation. Plan packs stay on the plan-reviewer adapter - see [inspect-loop.md](inspect-loop.md) (External review lanes) and [Decisions.md](../Decisions.md) (2026-12-15 / 2026-12-16).

Runtime: `%LOCALAPPDATA%\Metra\boodlebox` (`METRA_BOODLEBOX_RUNTIME` overrides). Profile: `<runtime>\profile`. Driver: `tools/boodlebox/boodlebox_driver.py` (Python + Playwright; same BrowseKit / `METRA_COPILOT_PYTHON` as Copilot).

## One run at a time

Every send holds `<runtime>\driver.lock`. A second run prints `BUSY`. No automatic retries after a click: `POST_SEND_UNRESOLVED` means reconcile with `inspect boodle step read-reply -Attempt <id>` or close with `inspect boodle abandon -Attempt <id>` - never resent by the driver.

```powershell
.\metra.ps1 inspect boodle status -Name Metra
.\metra.ps1 inspect boodle session start|stop|status -Name Metra
.\metra.ps1 inspect boodle snapshot -Name Metra
.\metra.ps1 inspect boodle login -Name Metra
```

`session start` opens BoodleBox (not Copilot). Sessions auto-attach on the next command; a session you started stays open after failures so you can `snapshot` / `step`.

## Readiness

`%LOCALAPPDATA%\Metra\boodlebox\readiness.json` records per-lane live acceptance (`review`, `research`, `media`). A lane without `readyUtc` still runs when called by hand and prints `LANE_NOT_READY`. Review auto-fallback and gate eligibility require the **review** lane ready.

Live acceptance (one signed-in driver window, one run at a time):

| Lane | Proof |
|------|--------|
| review | `inspect boodle` plan + diff each reach Accepted / importable review |
| research | `research ... -CrossCheck` with sources and no `DISAGREEMENT` |
| media | `media image` saves at least one validated file into a project |

## Review (code packs)

Default after `inspect prepare-code` / pack ready:

```powershell
.\metra.ps1 inspect boodle diff -Name <Project> [-Bot @chatgpt-6-luna]
.\metra.ps1 inspect boodle plan -Latest -Name <Project>   # emergency / hand only; plans stay Copilot by policy
.\metra.ps1 inspect gate affirm -Name <Project>           # operator only; driver never affirms
```

- **Primary:** manual / required code path. Imported reviews use `reviewKind: primary` and count toward the external review gate.
- **Fallback:** only from a failed Copilot **diff** when `boodlebox.autoFallback` is on and status is one of `COPILOT_REFUSED`, `AUTH_NEEDED`, `REPLY_TIMEOUT`, `DRIVER_ERROR`, `PROJECT_MISSING` (Copilot-side project missing, after local validation passed). Recorded as `reviewKind: fallback` plus `fallbackTrigger`. Plan Copilot failures do **not** fall back.
- Outbound checks run on every send (never-send, secrets scrub, personal-data). Pack identity is bound by submission manifest (hash + gate HEAD); stale packs are refused at import.
- **Diff chat dispose:** after a verified ACCEPTED import, Metra best-effort deletes that disposable `/c/<uuid>` chat (Toggle chat actions -> Delete Chat -> confirm; confirmed gone). On by default; set `METRA_BOODLE_DELETE_AFTER_IMPORT=0` to keep chats. Plan / research / media chats are never auto-deleted. `-NoImport` skips delete.

## Research

```powershell
.\metra.ps1 research "<question>" [-Bot @tavily-web] [-Project Metra] [-File <context>] [-CrossCheck @chatgpt-6-luna] [-CheckOnly]
```

- Writes `<project>/docs/research/YYYY-MM-DD-<slug>.md` with `-Project`, else `<runtime>/research/`.
- Front matter keeps `sources`, `citationsMapped`, `unmappedCitations`, `crossCheck`, `humanVerified: false` (model agreement is not verification).
- Zero sources still saves the file (`NO_SOURCES`). Live acceptance needs `-CrossCheck`, sources present, and no first-line `DISAGREEMENT`.
- `-Project` is research/media only; other Metra commands use `-Name`.

## Media (images)

```powershell
.\metra.ps1 media image "<prompt>" -Project <name> [-Bot @stable-diffusion-3-5] [-Ref <image>] [-Count 1-4] [-AllowScreenshot] [-CheckOnly]
```

- `-Project` is required. Output: `<project>/assets/generated/YYYY-MM-DD-<slug>-<n>.<ext>` plus sidecar `.json` (prompt, bot, refs, chat, attempt, date, sha256). Staging then atomic move; never overwrite.
- Each image URL must be `https`, on `boodlebox.mediaOrigins`, with every redirect hop allowlisted; private/loopback resolves refuse. Magic bytes PNG/JPEG/WebP/GIF, >= 1 KB, 25 MB cap, 30s transfer.
- Default origins (extend when a live host appears): `box.boodle.ai`, `boodleai-public-image-prod.s3.us-east-2.amazonaws.com`, `boodleai-dev-storage.s3.amazonaws.com`.
- `-Ref` / registry `mediaStyleRef`: never-send applies; EXIF/XMP stripped to a staging copy before upload (JPEG/PNG). Screenshot-like names refuse unless `-AllowScreenshot`.
- No `media video` in this branch. Config default `imageBot` is `@nano-banana-pro`; for unlimited retries prefer `@stable-diffusion-3-5` (`@sdxl` has returned in-product errors with no image).

## Outbound boundary (every lane)

Order: never-send list -> secrets scrub -> personal-data check. Any refusal stops the send and names the status (`NEVER_SEND`, `SECRETS_REFUSED`, `PERSONAL_DATA`).

- Defaults refuse `.env*`, keys/certs, `**/private/**`, `*.local.json`, and related globs. Project registry `boodleNeverSend` adds globs; `boodleNeverSendExempt` may lift only folder defaults (e.g. Metra `scripts/private/**`) - never `.env` / key / local config rules (owner decision 2026-12-15).
- `boodleAllowed: false` on a project -> `PROJECT_OPTED_OUT`. Paths must stay inside the registry project root (`PATH_OUTSIDE_PROJECT`).

## Config (`metra.config.json` -> `boodlebox`)

| Key | Default | Notes |
|-----|---------|--------|
| `enabled` | true | Master switch |
| `reviewBot` | `@chatgpt-6.1` | Override with `-Bot` for unlimited bots |
| `researchBot` | `@perplexity` | |
| `imageBot` | `@nano-banana-pro` | |
| `autoFallback` | true | Copilot **diff** only |
| `replyTimeoutSec` | 900 | Generating indicator + 15s stable text + lane terminal check |
| `mediaOrigins` | (see Media) | Exact host allowlist |
| `evidenceReaders` | [] | Extra `DOMAIN\user` allowed to read `<runtime>\evidence` |

## Quota

Premium BoodleBox models are scarce (~5 chats/day). Prefer unlimited bots for routine review/research/media retries when quality allows (examples observed 2026-12-15: `@chatgpt-6-luna`, `@claude55-haiku`, `@tavily-web`, `@stable-diffusion-3-5`, `@boodlebot-lite`, `@llama-4-scout`).

Spend a premium slot when the work warrants it. **`@perplexity`** is not unlimited; use it (or other premium research bots) when answer quality matters more than saving quota. Live research acceptance used unlimited `@tavily-web` + CrossCheck; that does not make Tavily the only research bot. Config default `researchBot` remains `@perplexity`.

## Recovery

| Symptom | Action |
|---------|--------|
| `BUSY` | Wait; or stop the other run / close stuck session |
| `AUTH_NEEDED` | `inspect boodle login` |
| `MODE_UNCONFIRMED` / click timeout on new chat | Welcome/team dialogs intercept clicks; driver dismisses overlays - retry, or `snapshot` and Escape/Close manually |
| `BOT_MISSING` | Confirm handle in picker search (`sdxl`, `stable-diffusion-3-5`, …) |
| `POST_SEND_UNRESOLVED` | `step read-reply -Attempt <id>` or `abandon`; do not resend the same attempt |
| `MEDIA_INVALID` host not on mediaOrigins | Add the live CDN host to `boodlebox.mediaOrigins`, then re-run |
| `EVIDENCE_REFUSED` | Set `evidenceReaders` for the other account that can read the folder (same person as profile owner) |
| Full `tests/` suite | Do not run; scoped: `tests/Metra.InspectBoodle*.Tests.ps1`, `tools/boodlebox/test_boodlebox_driver.py`, `tools/copilot-review/test_copilot_review.py` |

## Related

- [inspect-loop.md](inspect-loop.md) - pack / gate / Copilot plan lane
- [cli-reference.md](cli-reference.md) - command crib
- Plan scar: `plans/boodlebox-lane.plan.md`; handoff: `plans/boodlebox-lane.handoff.md`
