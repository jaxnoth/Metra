# Security

## Do not commit

Keep these local (gitignored). They often contain machine paths, private routing, or operator identity:

- `metra.config.json` (use `metra.config.example.json` or `profiles/sample/`)
- `projects.local.json` (use `projects.local.example.json`)
- `.cursor/rules/metra-persona.local.mdc` (use the example or sample pack)
- `.cursor/rules/metra-humor.local.mdc` (optional; use the example or `profiles/addons/humor-desk`)
- `.cursor/rules/metra-teaching-gentle.local.mdc` (optional; use the example or `profiles/addons/teaching-gentle`)
- `docs/canvas-snapshot.json` (legacy; regenerate with `.\metra.ps1 snapshot` into `%LOCALAPPDATA%\Metra\desk\`)
- `docs/context-pack.md` / `docs/context-pack.json` (legacy; regenerate with `.\metra.ps1 ctx` into `%LOCALAPPDATA%\Metra\desk\`)
- `docs/*.local.md` (operator-private notes)

The tracked pack under `profiles/sample/` is intentional and anonymized. Do not replace it with a live export that contains real usernames, hostnames, or org-private paths.

Tracked Cursor hooks under `.cursor/hooks/` are safe to commit (no secrets). Do not put secrets in `shared/` and then `apply` them across projects. Do not commit TicketTracker caches, Orion inventory dumps, or credential stores into this repo. Never commit API keys or tokens from environment variables.

## Public surface (structural disclosure)

This section covers **structural information** in tracked **public** GitHub trees (Metra product), not credential hunting. Secrets remain covered by Ask scrub and the lists above.

**Work stations are not GitHub trees.** TicketTracker and Codex source and release packages live on a private Azure DevOps organization (`<azdo-org>` / `<project>`). Their campus hostnames and board playbooks are not subject to the Metra public-push InternalTopology bar. The Metra product checkout and any remaining public `github.com` remotes still are. Surveyor stays independent on GitHub and is not a station.

Station consumer token: `%LOCALAPPDATA%\Metra\station-read.local.json` or `METRA_STATION_READ_PAT` (Packaging Read only). Publisher token: process `METRA_STATION_PUBLISH_PAT` only (never the same value as the reader). Do not commit either.

### Classification

| Class | Examples | Tracked public GitHub OK? |
|-------|----------|--------------------|
| PublicSafe | Generic product docs, MIT license, placeholder hosts (`hq.example.ts.net`), synthetic vendors (`VendorX`) | Yes |
| InternalTopology | Org names, AD paths (`DOMAIN\...`), internal hosts/shares, campus security-bypass framed to a named org, full local stack maps, lab MagicDNS ids | No (on public GitHub / Metra product) |
| RestrictedDataMap | HR object maps (datamart/DB census helpers such as `dbo.fn_ExampleLookup`), SSN join recipes, named staff in durable docs, vendor+HR process write-ups that teach where to pull restricted data | No |

Org scars and ticket work maps belong in gitignored locals (`docs/*.local.md`, `docs/decision-registry.json`, `projects.local.json`, station `documentation/work/` when ignored) - not in tracked Metra product docs.

Station-only desk behavior (keep functionality, keep secrets off public GitHub):

| Capability | Tracked | Local (gitignored / AppData) |
|------------|---------|------------------------------|
| Campus Tailscale hosts pin | Engine + example; apply refuses until enabled | `%LOCALAPPDATA%\Metra\tailscale-campus.local.json` or `docs/tailscale-campus.local.json` |
| Routing PreferProject maps | Shared `config/routing-concepts.json` has tokens only | `%LOCALAPPDATA%\Metra\routing\concepts.json` or `config/routing-concepts.local.json` |
| Station package reader PAT | Never | `%LOCALAPPDATA%\Metra\station-read.local.json` or `METRA_STATION_READ_PAT` |
| Station package publisher PAT | Never | Process `METRA_STATION_PUBLISH_PAT` only during publish |

Placeholders for docs and tests: `hq.example.ts.net`, `automation-host`, `DOMAIN\svc.account`, `VendorX`, `dbo.fn_ExampleLookup`, `DM-Sample`.

### Allowlist governance

Deny patterns are the default (`.\metra.ps1 security-audit`). Any allowlist exception in `config/security-surface-allowlist.json` requires all of: `rationale`, `approvedBy`, `sourceFile`, `expiresOn` (ISO date), and usually `patternId`. Incomplete or expired entries do not suppress FAIL. No silent permanent exceptions.

### Audit

```powershell
.\metra.ps1 security-audit
.\metra.ps1 security-audit -Force   # exit 1 when FAIL remains (required before public push)
.\metra.ps1 security-audit -Path C:\path\to\TicketTracker
.\metra.ps1 verify   # includes security-audit FAIL as verify FAIL
```

Scan scope: **tracked files** (`git ls-files`) including `site/**` and `packaging/**` source. Built installer binaries are not scanned; rebuild after scrub.

Deny patterns also cover operator-identifying shapes (Tailscale CGNAT `100.64/10`, Apple hardware UDID, known lab MagicDNS, operator usernames/hosts). Put real station values only in gitignored locals (`%LOCALAPPDATA%\Metra\ios-gate.local.json`, `clients/ios/docs/station.local.md`, `Config/Local.xcconfig`).

### Public push gate

Before **`git push` to a public remote** (GitHub/GitLab) or from the Metra product checkout:

1. `.\metra.ps1 security-audit -Force` must be clean (no non-allowlisted FAIL).
2. For a meaningful ship bite, also run a **security review** that includes identifying-information exposure (same bar as the Cursor security-review pass: secrets, auth, plus names, UDIDs, hostnames, Tailscale addresses, absolute home paths with usernames, device tokens in UI).
3. Git enforcement: `.\metra.ps1 inspect hooks install` installs `scripts/githooks/pre-push`, which blocks public/Metra pushes when security-audit FAIL remains. Emergency skip: `METRA_SKIP_SECURITY_PUSH=1` (operator-owned; do not use for routine public ships).

Agents must not `git push` a public Metra remote until steps 1-2 are satisfied. See [docs/playbooks/public-push-security.md](docs/playbooks/public-push-security.md).

### Stage 2 history rewrite

Forward-only scrub is the default. History rewrite is **not** implied by Stage 1 completion. Proceed only if security review requests purge, public indexing of pre-scrub blobs is evidenced, or consumers accept coordinated re-clone impact.

## Operator commands

`.\metra.ps1 run <command>` executes operator-provided shell text inside selected project folders (via `Invoke-Expression`). That is intentional portfolio tooling - not a sandbox.

- Only pass commands you trust.
- Do not feed untrusted or remote-controlled input into `run`.
- Prefer narrow `-Name` / `-Filter` / `-Root` so a bad command cannot fan out across the whole portfolio by accident.
- Do not expose `run` (or equivalent shell execution) from HTML Ops / Ask / proposal apply.

## Propose-Confirm-Apply (Ops desk vs Host hands)

Architectural covenant for web-originated edits. Product policy: [docs/Decisions.md](docs/Decisions.md) (2026-08-04 Secure Ops). Implementation plan: Cursor `attention_resolve_actions_bcb3e7aa`.

### Invariants

1. The browser never writes the workspace. Metra Ops proposes and previews. The tray Host is the only process that applies.
2. Web-originated change requests are untrusted proposal objects until the user-session Host validates, confirms, applies, and audits them.

Ops may become the desk. Host remains the hands. Desk: route, brief, preview, ask, handoff. Hands: confirm, apply, run, push, shell, privileged side effects.

### Validation ownership

- Slice 3 owns what is legal (shared jail library).
- Slice 4 owns preview (Ops eligibility checks; no project disk write).
- Slice 5 owns truth (Host revalidates, native confirm, apply, audit).

Never treat Ops preview success as apply authority.

### Proposal rules

- After `contentHash` is calculated, the canonical proposal body is immutable. Any change creates a new proposal id, hash, and nonce.
- Required `schemaVersion` (v1 = `1`). Host rejects missing or unknown versions; do not partial-apply future shapes.
- Status: only `draft` -> `pendingApply`; only `pendingApply` may be applied; `applied` / `rejected` / `expired` are terminal.
- Store under `%LOCALAPPDATA%\Metra\proposals\` (immutable body separate from mutable status). Audit denials and successes under `%LOCALAPPDATA%\Metra\apply-audit.log`.
- Replace requires `previousHash` matching the current file. Create must not overwrite an existing file. No replace-if-changed.

### Ops HTTP

Allowed shapes: `POST/GET /api/proposals`, `GET .../diff`, `POST .../request-apply`, `GET .../status`.

Do **not** add an endpoint named `/apply`. Naming matters: HTTP may only request apply; Host performs it after native **Apply once** confirmation (not `window.confirm`).

### Jail (v1 web-originated apply)

Allow (boring text): `.md` `.txt` `.json` `.csv` `.yml` `.yaml` (optional module manifests later; not default).

Deny explicitly: `.exe` `.dll` `.ps1` `.bat` `.cmd` `.msi` `.pfx` `.key` `.pem` `.env`

Deny path patterns including: `.git`, `node_modules`, `bin`, `obj`, `.vs`, `.vscode/settings.json`, `ops-preferences.local.json`, and name patterns for credential/secret/token/password.

Also: single registry project root; no `..` / absolute escape; reject symlink/reparse escape; UTF-8 text; small file count/size caps; no delete/rename/chmod; no git commit/push from apply.

### Reach vs authority (non-loopback)

Default Ops bind is loopback. Opt-in Tailscale (or other non-loopback) bind is for **reach** (view / share / ask), not anonymous write authority. Same-origin Ops UI does not use wildcard CORS; there is no `Access-Control-Allow-Origin: *`.

**Local authority** (`Test-MetraOpsRequestHasLocalAuthority` / `Assert-MetraOpsLocalAuthority`): same-machine (Serve-aware via `Test-MetraOpsRequestIsSameMachine`) or a validated Host-issued `X-Metra-Local-Session`. Transport (loopback, MagicDNS, Serve) is never an authority signal by itself. Host Open may land on the memorable ShareUrl with a `#metraLocalSession=` bootstrap that the client stores and strips; peers without that bootstrap stay Ask-class. Gates refresh, watch, preferences PUT, ask/engine POST, attention mutations, place confirm/correct, settings, updates, open, and profile issue-sync-token. Capture promote passes `HasLocalAuthority` for project-tree writes.

**Ask-class remote** (Tailscale reach, no local-authority gate): `POST /api/ask` (when `client-auth.local.json` allowlist is configured, remote callers need allowlisted WhoIs), GET ask journal/engine, GET/POST capture (create/dismiss/propose), `POST /api/place/upload`, `POST /api/place`, GET place/homes, GET preferences/settings/snapshot/meta.

**Client identity (2026-08-29):** Satellite / remote Ask / future iOS authenticate via **Tailscale WhoIs** (login / node / tags) plus host allowlist (`%LOCALAPPDATA%\Metra\client-auth.local.json`; see `docs/examples/client-auth.example.json`). Empty allowlist is transitional (no extra identity gate). Serve-injected `Tailscale-User-Login` is trusted only when `RemoteEndPoint` is loopback (Serve connects locally); direct Tailscale binds use `tailscale whois` on the peer IP and ignore client-supplied Tailscale-* headers. WhoIs results are cached in-process by IP for 120 seconds.

After a Tailscale-proven first pair (`POST /api/profile/pair`), the host mints a **device capability token** (hash + identity snapshot in `%LOCALAPPDATA%\Metra\client-devices.json`). Clients store plaintext as `syncToken` in `%LOCALAPPDATA%\Metra\profile-sync.local.json` and send `X-Metra-Profile-Sync`. Revoke one device without rotating a global paste secret. Ops Settings lists devices (login / node / lastSeen) and pending pair approvals (local authority).

**Bearer replay:** Device and break-glass sync tokens are long-lived bearers - **possession equals authorization** for that capability class; **replay is accepted**. There is no nonce or short TTL window. Revocation is the control plane. Do not invent a second shared secret derived from Tailscale node keys.

**Break-glass:** `profile issue-sync-token` / Settings Issue break-glass token remains local-authority and authorizes sync without WhoIs when that legacy hash matches.

**Profile roster:** `GET /api/profile/status` returns fingerprint to sync/device-token callers; `satellites`, `devices`, and `pairPending` attach only when the caller has local authority. `GET /api/profile/satellites` and device revoke / pair approve require local authority.

**Request body limits:** default 1 MiB (`Read-MetraOpsRequestBytes`); place multipart upload 10 MiB. Oversize returns HTTP 413.

`POST /api/open` (Open in editor) launches the operator's editor on the desk machine. It never writes files, and it is constrained twice: the path must be an existing folder inside a configured root or the Metra home (`Test-MetraPathWithinRoot`), and the caller must pass locality (`Test-MetraOpsRequestHasLocalAuthority`). `editorCommand` may be a custom executable path by design; Open still does not write. Remote peers get a refusal plus the path.

When bound non-loopback: proposal create and `request-apply` require a local Host-issued session marker (`X-Metra-Local-Session`, file `%LOCALAPPDATA%\Metra\ops-local-session.token`, issued/rotated by Host / Ops start). Safe default: remote peers may view and ask; only the local operator session may request-apply unless a later product decision loosens that. `GET /api/local-session` is loopback-only and rejects Serve-proxied requests so remote callers cannot fetch the marker. Host native confirmation still gates every disk write. Opt-in bind: prefs `bindTailscale` or `Initialize-MetraOpsDeskBinding -BindTailscale`. When Tailscale reach is on, Ops start orchestrates Tailscale Serve so the share URL is HTTPS (secure context); Serve is not required to run Metra on loopback. Funnel is out of scope. Place quarantine uploads (`POST /api/place/upload`) are Ask-class reach into `%LOCALAPPDATA%\Metra\ops-place-quarantine\` only - never project trees; durable homes are not auto-created from Route something. Confirming a recommendation records a pointer to the staged file (id, name, quarantine path) in local place memory so the note can be traced back; the bytes stay in quarantine and are never copied into a project. Unknown or path-shaped attachment ids are ignored.

Static assets: `Invoke-MetraOpsStatic` requires `Test-MetraPathWithinRoot` under `ops/dist` (including SPA fallback `index.html`).

Ask Session Journal (`%LOCALAPPDATA%\Metra\ops\ask-sessions\` plus `index.json`; legacy single-file backup `ask-log.json`) and Capture Inbox (`%LOCALAPPDATA%\Metra\ops\capture.json`) are Ask-class local ledgers (gitignored). Remote/iOS clients may append journal turns and create/dismiss Capture candidates via `/api/ask` and `/api/capture*` - same reach class as Ask and place upload. Ask image intake reuses Place quarantine for staging (permanent rule: `%LOCALAPPDATA%\Metra\ops-place-quarantine\` only - never project trees or the Metra git checkout). The session journal stores image pointers as `{ id, fileName }` only - never path, mime, binary, or base64. Promote into Future Development (local append) is available as Capture promote; tracked policy (`Decisions.md`), OCC render, AGENTS, and project law remain Host/CLI authority. Capture promote to ProjectBacklog or any project-tree file requires Host/CLI/local-session authority (loopback or `X-Metra-Local-Session`); remote clients may create Capture candidates but may not perform project-tree writes. Do not loosen remote Host apply so phone/iOS rewrites tracked files.

### Ask secrets scrub

Defense in depth for users who paste keys or passwords into Ask. Code path (not prompt theater):

1. Scrub high-signal patterns on the prompt and continuity context before `POST /v1/complete`.
2. Scrub engine responses before desk render.
3. Scrub again at Session Journal write (`Add-MetraDeskAskEntry`) so raw matches are never persisted.
4. Cursor sidecar mirrors the same patterns; PowerShell remains authoritative for journal and desk.

Matches become `[REDACTED:<kind>]` placeholders with a short operator notice (kinds + counts only). PEM / private-key blocks set refuse reason `pem_private_key` and do not call the engine. Patterns require labeled or well-known prefixes (`ghp_`, `github_pat_`, `sk-`, `AKIA…`, `Bearer `, `Password=` / `Pwd=`, PEM fences) to protect ticket ids and short git SHAs. Complements Host ProposalJail and answer-only ceilings; does not replace them. Cursor IDE `askInChat` bridge is outside this Ops Ask scrub.

### Ask API keys and engines

- Cursor keys are separated by root. Work and personal keys live in the DPAPI store under `%LOCALAPPDATA%\Metra\keys` (`.\metra.ps1 keys status|set|remove -Root work|personal|claude`), readable only by the Windows user who stored them. Ask, Inspect, Loom, and cursor-build pick the key from the project's root; Ask sends it to the loopback sidecar per request in the `X-Metra-Api-Key` header. The User-scope `CURSOR_API_KEY` (`.\metra.ps1 ask key set|clear|status`) is a last-resort fallback when no DPAPI keys are stored. When Ask, Inspect, or Loom asks for a root whose DPAPI key is missing, it falls back to the other stored DPAPI root (`work` <-> `personal`) before checking env, so operators do not need to manage the User variable. (cursor-build work runs refuse without a stored work key.) Never store any key in `metra.config.json`, repo files, or logs. Status never prints a key.
- Local Ollama / llama.cpp / enterprise Ask use PowerShell `openai_compat` - no Node requirement. Enterprise optional auth via env name in `ask.enterprise.apiKeyEnv` (default `METRA_ASK_ENTERPRISE_KEY`).
- Cursor Ask may use private Node under `runtimes/node` - do not teach consumers to install Node themselves.

### Explicitly rejected patterns

- Ops HTTP writing project files
- Auto-apply Ask output
- Browser-only confirm
- Mutating a hashed proposal body in place
- Replace without `previousHash` / replace-if-changed
- Partially applying unknown `schemaVersion`
- Anonymous non-loopback proposal create or request-apply
- Arbitrary shell / `metra.ps1 run` from the desk as apply
- Quietly building Invoke-Expression with buttons

Large-scale refactors stay editor-first; see operator Future-Development Secure Ops scar.

## Reporting issues

Report security concerns via GitHub Issues on this repository (or your org's private fork process). Do not attach live config, overlays, snapshots, context packs, proposal bodies, or apply-audit logs that include private paths unless you have scrubbed them first.
