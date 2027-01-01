# Metra decisions

Append-only record of **portfolio-wide** Metra behavior choices. Newest first. Professional prose only - no chat persona voice.

**When to append:** a routing, persona, brand, hook, or registry policy choice that should stick across chats and machines.

**When not to append:** routine tickets, one-off code fixes, temporary experiments.

Entry shape:

```markdown
## YYYY-MM-DD - Short title

- Decision: ...
- Why: ...
- See: path or command
```

---

## 2026-12-31 - The other root's key is for usage and billing limits only

- Decision: Ask/Inspect (`Invoke-MetraAskEngine`) retries once with the other root's stored key only on `cursor_usage_limit` or `cursor_billing_limit`. On `cursor_auth_error` it stops, names the root whose key was refused, and suggests an engine restart before a new key. Owner, verbatim: "The roll over to personal was to be primarily for out of usage, not because the ask engine has bugs." This supersedes the `cursor_auth_error` part of entries 2026-12-22, 2026-12-25 and 2026-12-26.
- Decision: `@cursor/sdk` moves from 1.0.26 to 1.7.0. The recurring `cursor_auth_error` on valid keys was the SDK keeping a 60-minute sign-in token past its expiry; 1.7.0 renews it before it expires and drops it when a run is refused.
- Why: The auth retry hid an engine fault and billed work reviews to the personal account.
- See: `scripts/private/AskEngine.ps1`; `engines/cursor/README.md` (SDK pin); `tests/Metra.AskEngine.Tests.ps1`.

## 2026-12-26 - Usage/auth retry with the other root's key restored

- Decision: The once-only other-root retry in entry 2026-12-22 (operator choice 2026-12-23) is back in `Invoke-MetraAskEngine`. It had been removed by mistake with the 2026-12-25 key change. Owner, verbatim: "we specifically allowed the other key to be used when one is out of tokens." Only that retry returns: no env fallback, and no cross-root fallback when a key is simply missing or misshapen.
- See: `Invoke-MetraAskEngine` in `scripts/private/AskEngine.ps1`; `tests/Metra.AskEngine.Tests.ps1`.

## 2026-12-26 - Inspect review packs are no longer mirrored to OneDrive Share

- Decision: Inspect stops writing the OneDrive Share copy of review packs: no `Share\<Project>\` pack-diff, handoff, review-manifest, review-state or review.md from pack, pack-only, review import, Copilot or BoodleBox. The review lanes attach the four artifacts from the local slot (`%LOCALAPPDATA%\Metra\inspect\<Project>\`), which stays authoritative; `inspect review import` takes `-Clipboard`, `-Text` or `-Path` (no Share `review.md` default). Owner direction, verbatim: "I don't think we need to move a copy onto onedrive anymore since we are moving reviews a different way." Existing files in OneDrive are left for the owner to remove. The general Metra share folder (`paths`, `export-docx -Share`) is unchanged.
- Decision: For a bound ship hash, the shared `Import-MetraInspectExternalReview` refuses while the project's working tree is dirty (tracked, staged or untracked non-ignored changes; `Test-MetraInspectWorkingTreeClean`), so Copilot, BoodleBox and manual imports refuse alike.
- Supersedes: the Share-authority retrieval rules in entries 2026-11-11 and 2026-11-17 and the Share mirror parts of the reviewer-contract entry (history kept).
- See: `Write-MetraInspectPackArtifact`, `Format-MetraInspectShareHandoff`, `Import-MetraInspectExternalReview` in `scripts/private/Inspect.ps1`; [docs/playbooks/inspect-loop.md](playbooks/inspect-loop.md).

## 2026-12-25 - Cursor calls use only the project's own key; CURSOR_API_KEY retired

- Decision: Every part of Metra that calls Cursor (Ask, Inspect, Vision, Loom implementer, cloud `chats`, cursor-build) uses the key of the root the project is identified with, through one resolver, `Resolve-MetraCursorKey` (`scripts/private/AiKeys.ps1`). The root is the project's `.metra-root` marker (`work` or `personal`); for a linked git worktree with no marker of its own, the main worktree's marker, but only when git's back-link checks out (`<gitdir>/gitdir` points at the worktree's own `.git` file, `commondir` is the main `.git`, and gitdir sits under its `worktrees`; otherwise a warning and the containing root decides) (the marker is gitignored, so `Homelab-hub` used to resolve as work while `Homelab` is personal); else the longest configured root that contains the project. Owner direction, verbatim: "all the parts of metra should be using the work or personal key as identified by the project. Not the CURSOR_API_KEY". cursor-build keeps its owner-maintained key map as its project identification.
- Decision: No fallbacks. A missing key (`key_missing`), a stored key not shaped like a Cursor key (`key_shape`), the same key stored for both roots (`key_profile_mismatch`), or a project outside both roots with no marker (`root_unresolved`) stops the call with a message naming the fix. Metra never falls back to the other root's key for a missing or bad key and never reads `CURSOR_API_KEY`. The one exception is the owner-approved usage/auth retry in entry 2026-12-22 (restored 2026-12-26): on `cursor_usage_limit`, `cursor_billing_limit`, or `cursor_auth_error`, Ask/Inspect retries once with the other root's stored key; if that is skipped or also fails, the result names the failing root and the `keys set` fix. This supersedes the cross-root fallback and the env fallback in entry 2026-12-22. The personal root still reads the cursor-build loop key file when `personal.dpapi` is absent (same profile).
- Decision: Inspect pack-only and BoodleBox send/import re-hash the live tree against the assess hash; a bound Loom ship hash skips that re-hash because it covers the committed Base...HEAD range, and `Test-LoomShipReady` refuses a dirty tree, the wrong branch, or a HEAD off the pinned `headSha` before any merge (see `Get-MetraInspectDiffAssessFreshness`).
- Decision: The Ask sidecar is shared by work and personal projects, so it starts with no key (a legacy `CURSOR_API_KEY` is removed from its spawn environment) and `POST /v1/complete` requires the project key in the loopback-only `X-Metra-Api-Key` header; a request without it fails `key_missing`. Sessions and the model catalog stay keyed by key fingerprint, so a work run and a personal run never share an agent. The Loom implementer child gets the key as `METRA_CURSOR_KEY` with any inherited `CURSOR_API_KEY` removed; cursor-build still hands the resolved key to `cursor-agent` as its `CURSOR_API_KEY` child variable, which that CLI requires.
- Decision: Key entry is `.\metra.ps1 keys set -Root work|personal|claude [-Force]`: a hidden prompt only (never an argument, so keys stay out of shell history), surrounding whitespace dropped, shape checked, the other root's key refused, and a bad paste asks again (up to five tries) instead of crashing; an empty paste or a console that cannot prompt stops without storing. `ask key set` refuses a key value and opens the same prompt for a named root; `ask key clear` removes the unused User `CURSOR_API_KEY` (migration); a Machine-scope value needs admin rights, so `ask key status` and `ask key clear` only warn (no value) with the elevated command `[Environment]::SetEnvironmentVariable('CURSOR_API_KEY',$null,'Machine')`. Ops `PUT /api/settings` and setup refuse `cursorApiKey`.
- Decision: `inspect pack-only` refuses a diff pack when the last assess no longer describes the tree it is packing (the live tree hash differs from the assess inputHash, or `-Base` differs from the assess base) instead of stamping the old assess `contentHash`. `-AllowStale` writes a pack with a loud STALE banner and no `contentHash`, so no review can be imported against it. `inspect pack` (assessed findings) keeps writing its stale pack but with the same banner and without the stale assess hash; a bound Loom ship hash is unaffected. `inspect boodle` refuses to send, and rejects at import (`REVIEW_STALE`, nothing filed), when the assess hash no longer matches the live tree (`Get-MetraInspectDiffAssessFreshness`); bound Loom ship hashes keep the branch/HEAD binding.
- Why: On 2026-12-25 a Homelab-hub inspect failed with `cursor_auth_error`; `pack-only` then reused the previous day's assess hash, and a BoodleBox review was imported under it. The worktree had resolved to the work root, and the fallbacks hid which key was in use.
- See: `scripts/private/AiKeys.ps1` (`Resolve-MetraCursorKey`, `Read-MetraAiKeyFromPrompt`, `Get-MetraAiKeyMarkerCandidateDirs`); `scripts/private/AskEngine.ps1`; `engines/cursor/server.mjs`; `scripts/private/LoomImplementer.ps1`; `scripts/private/Chats.ps1`; `scripts/private/Inspect.ps1` (`Invoke-MetraInspectPackOnly`, `Get-MetraInspectDiffAssessFreshness`); `scripts/private/InspectBoodle.ps1`; `tests/Metra.RootKeys.Tests.ps1`.

## 2026-12-23 - Review stalemate stops the loop and lets the bite ship

- Decision: If the implementer and an external reviewer still disagree after evidence was presented on both sides (findings fixed, or findings disproven with test evidence), review rounds stop and the bite may ship without an approve verdict. The ship records a stalemate instead: at least two review rounds recorded against the packed content hash in ship state (every `Set-LoomShipReviewEvidence` import increments `reviewRounds`), plus an explicit `-StalemateReason` and `-StalemateEvidence` passed to `.\metra.ps1 bite ship -Stalemate` (stored by `Set-LoomShipStalemate`). The ready gate accepts the stalemate in place of `verdict: approve` only when the declaration binds to the current pack hash with two or more recorded rounds; a fresh verdict import clears the declaration. Running another review round instead of declaring stalemate stays allowed. A `blocked` verdict cannot stalemate (stalemate covers disagreed rounds, not unreviewable ones). The declaration is recorded only after the ready gate passes and the ship proceeds past its dry-run gate, so previews and refused ships leave nothing saved; a ship that fails after recording (for example a push failure) keeps the declaration so `-Resume` can reuse it. Reason and evidence text is stored verbatim in ship state; keep both free of secrets and credentials.
- Decision: The merge commit says "external stalemate" rather than "external approve", so main history never claims an approval that did not happen; ship output and status carry the stalemate flag. Stalemate is not the inspect gate affirm path: the agent still never auto-affirms inspect, and the review contract shape (depth plus evidence inspected) is still required from the recorded rounds. Operator choice 2026-12-23.
- Why: Review lanes that re-litigate disposed findings (each Copilot round opened a fresh chat with no memory of dispositions) can oscillate indefinitely. A mechanical stop after two recorded rounds with the evidence on record ends the loop without lowering the bar to "reviewer eventually says yes".
- See: `modules/Loom/Private/ShipCycle.ps1` (`Set-LoomShipStalemate`, `Test-LoomShipStalemateSatisfiesVerdict`, `Test-LoomShipReady`); `scripts/private/Bite.ps1` (`bite ship -Stalemate`); `tests/Loom/Loom.ShipCycle.Tests.ps1`.

## 2026-12-22 - Cursor callers pick the API key by project root

- Superseded in part by 2026-12-25: the cross-root fallback, the `CURSOR_API_KEY` fallback, and the sidecar spawn key are removed. The other-root usage/auth retry stays (restored 2026-12-26). The bullets and clauses marked *Superseded* below are kept as history only; do not follow them. The current rules are in entry 2026-12-25.

- Decision: Every Metra caller that spends Cursor usage on behalf of a project resolves the key from that project's root, not from the User environment. Root comes from the project's `.metra-root` marker (`work` or `personal`), else the longest configured root path that contains the project. Keys live in the per-root DPAPI store (`.\metra.ps1 keys set -Root work|personal`, `%LOCALAPPDATA%\Metra\keys\<root>.dpapi`).
- Decision: Callers and their resolution order. Ask and Inspect (`Invoke-MetraAskEngine`): the root of `-Cwd` (or explicit `-KeyRoot`), sent to the sidecar per request in the loopback-only `X-Metra-Api-Key` header; *Superseded 2026-12-25 (history):* the sidecar falls back to its spawn key only when no header is sent. Now the sidecar has no spawn key and refuses a request without the header (`key_missing`). Loom implementer: the root of the project being implemented. cursor-build: the key-map class (`work` or `personal`) read from the same DPAPI store; personal may fall back to `%USERPROFILE%\.keys\cursor-loop-key.txt`; work never falls back to the User `CURSOR_API_KEY`.
- *Superseded 2026-12-25 (history; no fallback now, the call stops with `key_missing`):* When Ask, Inspect, or Loom asks for a root whose DPAPI key is not stored, it falls back to the other stored DPAPI root (`work` <-> `personal`) before falling back to `CURSOR_API_KEY` env, so operators do not need to manage the User environment variable. This cross-root fallback is a deliberate operator choice (2026-12-22): availability over strict billing isolation for Ask, Inspect, and Loom. cursor-build work runs stay fail-closed. Sidecar spawn checks `work` then `personal` DPAPI keys before User env. The User-scope `CURSOR_API_KEY` remains a last-resort fallback for callers with no stored DPAPI keys (and for cloud `chats`).
- Decision: When the resolved key returns `cursor_usage_limit`, `cursor_billing_limit`, or `cursor_auth_error`, Ask/Inspect (`Invoke-MetraAskEngine`) retries the same request exactly once with the other root's key (read from the store via `Resolve-MetraCursorKey -Root <other>`, never `CURSOR_API_KEY` or env; a warning names the root used, never the key; skipped when it matches the failed key or no stored key resolves for the other root; env-only keys are not tried on retry), then stops. The sidecar binds sessions to the creating key, so the retry runs on a fresh agent even when SessionId is reused. Loom and cursor-build do not retry on usage or auth failures. Operator choice 2026-12-23.
- Decision: Reading the personal root key (`Read-MetraAiKey -Root personal`) falls back to `%USERPROFILE%\.keys\cursor-loop-key.txt` when `personal.dpapi` is not stored, matching cursor-build, so Ask, Inspect, and Loom use the loop key until it is also stored with `keys set -Root personal`. `keys status` reports this as Source `loop-key-file` (Stored stays false). Operator choice 2026-12-23.
- Why: The User-environment key ran out of usage while work-root inspects were billing it; the work (team) key sat unused. Supersedes the cursor-build note that the User variable is the work key.
- See: `scripts/private/AiKeys.ps1` (`Resolve-MetraAiKeyRootForPath`); `scripts/private/Chats.ps1` (`Get-MetraCursorApiKey -Root`); `scripts/private/AskEngine.ps1`; `engines/cursor/server.mjs`; `scripts/private/LoomImplementer.ps1`; `tools/cursor-build/cursor_build.py`; entry 2026-12-08 (AI key separation by root).

## 2026-12-16 - cursor-build is a Metra CLI surface

- Decision: The shared headless Cursor agent build runner under `tools/cursor-build/` is invoked through `.\metra.ps1 cursor-build` (thin wrapper over `cursor_build.py`). Personal vs work API keys stay in gitignored `tools/cursor-build/key-map.local.conf` (example tracked). Builds still run in a detached worktree; Metra does not commit from that worktree.
- Why: Operators and Claude already use Metra as the portfolio entry; a second raw-python path drifts. Project-scoped key mapping replaces earlier first-party model-pool remaps for license crossover.
- See: [playbooks/cursor-build.md](playbooks/cursor-build.md); [tools/cursor-build/README.md](../tools/cursor-build/README.md); `scripts/private/CursorBuild.ps1`.

## 2026-12-16 - Inspect prep/gate vocabulary is vendor-neutral

- Decision: Operator and agent vocabulary for inspect prep, pack, handoff, and gate no longer names a particular reviewer product. Preferred CLI is `inspect prepare-code` (`prepare-bing` deprecated alias). Handoff statuses are `awaiting-prepare-code` / `ready-for-review` (legacy `awaiting-prepare-bing` / `ready-for-bing` normalize on read). Pack/gate helpers prefer Code/Gate/Share names; Bing-named PowerShell wrappers remain as aliases. Gate file prefers `inspect-gate.json` with `bing-gate.json` fallback. Emergency skip is `METRA_SKIP_INSPECT_GATE=1` (`METRA_SKIP_BING_GATE` alias). Yarn plan draft status is `Pending External Review` (legacy `Pending Bing Review` still matches as Pending). Adapter CLIs (`inspect copilot`, `inspect boodle`) stay as replaceable backends - not the product identity of the review lane.
- Why: Reviewer products change; the contract (pack, hash, import, operator affirm) must stay stable when an adapter is swapped.
- See: [playbooks/inspect-loop.md](playbooks/inspect-loop.md); [playbooks/coding-session-lifespan.md](playbooks/coding-session-lifespan.md); `.cursor/rules/metra-inspect-loop.mdc`; `Invoke-MetraInspectPrepareCode`; Porter handoff normalize.

## 2026-12-15 - External review lanes: plan adapter vs code adapter

- Decision: Default external review split by artifact class. **Plans** use the plan-reviewer adapter (`inspect copilot plan` or manual plan packs). Plan review chats are **retained** after filing so the adapter keeps cumulative context of what is being built; they are not deleted after import and are not cleanup candidates. **Code / diff** reviews use the code-reviewer adapter (`inspect boodle`) as the noisy automated code reviewer (multi-model when the gate warrants it). Plan-adapter code review remains an opt-in scarce override (contested ship, operator ask) - not the every-bite default - to limit scarce-account request volume and risk. Affirm / ship / commit hooks remain operator or ship-cycle authority; no external reviewer affirms the gate.
- Why: Plan volume is low and judgment-heavy; retained plan-adapter chats keep useful portfolio context. Code review is high-frequency and mechanical; the code adapter plus multi-model independence avoids burning the scarce plan-adapter account on retry loops. Live 2026-12-15 comparison showed complementary misses across engines - depth belongs on the code adapter for diffs, plan adapter kept where volume stays low.
- See: [playbooks/inspect-loop.md](playbooks/inspect-loop.md) (external review lanes); [playbooks/boodlebox.md](playbooks/boodlebox.md) (code-adapter how-to); amends tool roles 2026-12-08 and disposable-chat rule below.

## 2026-12-15 - Copilot review chats are disposable after verified import

- Decision: Copilot auto-review opens a **normal chat** by default (not a Copilot project). Copilot projects became cowork-only and broke Chat-mode automation. `-UseProject` retains the legacy project path for recovery. **Diff** Copilot chats (optional override lane) are disposable execution artifacts; the imported `review.md` is the durable record. After verified **diff** import (matching conversation URL + contentHash; not hold / no-import / unresolved round 2), Metra best-effort deletes the chat with confirmed-gone semantics and records `DELETED` or `DELETE_FAILED` in `copilot-chats.jsonl`. **Plan** chats are not disposable (see lane split above). Cleanup reduces the ledger by conversation identity (not row-by-row); skips `mode=plan`; `REVIEW_READY` alone never qualifies; `DELETE_FAILED` retries; age uses the latest import/delete event. Affirm / ship / commit hooks do not delete chats.
- Why: Project Chat mode became unavailable; optional diff chats would clutter history without post-import delete. Import-bound identity prevents deleting the wrong generation. Conversation-level reduce prevents re-selecting an earlier `REVIEW_READY` after `DELETED`. Plan retention superseded blanket disposability the same day.
- See: `tools/copilot-review/copilot_review.py`; `scripts/private/InspectCopilot.ps1`; [playbooks/inspect-loop.md](playbooks/inspect-loop.md) (Copilot auto-review)

## 2026-12-12 - workspace.mountRecentOnly keeps agent context lean

- Decision: `metra.config.json` `workspace.mountRecentOnly` (default true in the tracked example) limits generated `Metra.code-workspace` folders to Metra, the `recentFirst` commit-ranked slots, and `alwaysInclude`. Lookback candidates beyond that stay in the registry and on disk but are not mounted. `workspace.exclude` still drops named folders (including Metra bite/worktree checkouts that duplicate `alwaysApply` rules). `MetraWorkspaceRefresh` continues to run `metra.ps1 workspace` and therefore honors these keys without a separate task command.
- Why: Cursor loads each mounted root's `AGENTS.md` as always-on agent context. A six-month lookback mounted ~68 siblings and timed out agent chat; lowering `months` did not help when most folders shared recent marker activity. Ordering alone (`recentFirst`) did not shrink the mount set.
- See: `Update-MetraWorkspace`; [Customizing-Metra.md](Customizing-Metra.md) (Roots and workspace); `scripts/private/WorkspaceTask.ps1`

## 2026-12-11 - Scheduled tasks never launch through conhost --headless

- Decision: Metra scheduled tasks start `pwsh` directly. They do not wrap it in `conhost.exe --headless` to hide the console window. `MetraWorkspaceRefresh` uses S4U logon ("run whether the user is signed in or not", no stored password, no window) when registered from an elevated PowerShell, and Interactive logon with `-WindowStyle Hidden` otherwise.
- Why: CrowdStrike Falcon alerted on `conhost.exe --headless powershell.exe ...` on a managed jumpbox. A signed Windows binary launching hidden PowerShell is a common malware technique, so the pattern draws security review even when the command is benign. S4U removes the window without that pattern and without storing a password; it has no network credentials, so the task reaches local roots only.
- See: `scripts/private/WorkspaceTask.ps1`, [Customizing-Metra.md](Customizing-Metra.md) (Folder order and daily refresh)
## 2026-12-11 - Workspace lists recent commits first; daily refresh task

- Decision: `Update-MetraWorkspace` orders folders Metra first, then the `workspace.recentFirst` (default 9) projects with the newest git commit, then the rest alphabetically. Recency uses `git log -1` only; linked git worktrees never take a recent slot. The file is rewritten only when its content changes. `MetraWorkspaceRefresh` is an opt-in daily Task Scheduler task (Interactive logon, no stored password, StartWhenAvailable) installed with `workspace task install [HH:mm] -Confirm`. It runs independently of MetraHost cadence.
- Why: Cursor Remote Control starts workers for the first 10 workspace folders only. With alphabetical order those were Metra plus rarely used projects, so active work was unreachable remotely. File write times could not rank recency: `.metra-root` markers, fetches, and `git status` touch every project. A daily task keeps the order current without enabling Yarn/Loom cadence, and skipping identical writes avoids needless Cursor reloads.
- See: `scripts/public/Workspace.ps1`, `scripts/private/WorkspaceOrder.ps1`, `scripts/private/WorkspaceTask.ps1`, [Customizing-Metra.md](Customizing-Metra.md) (Folder order and daily refresh)

## 2026-12-08 - Tool roles and AI key separation by root

- Decision: Tool roles. Copilot / Bing: architecture, planning, and **plan** external review (retained chats). Metra: coordination, routing, and evidence management where already supported. Cursor: primary implementation. Claude Code: complex development and difficult debugging. BoodleBox: default **code / diff** external review (noisy automated lane; multi-model when needed); approved work-root projects. Bing/Copilot code review is scarce opt-in only. Stephen: priorities, decisions, and final affirmation. (Lane split refined 2026-12-15.)
- Decision: AI API keys are separated by registry root. Work-root projects use the work key; personal-root projects use the personal key. Keys are never committed to git or written into any repository file. Only the key name and root mapping may appear in tracked files. A Claude key may be added under the same rule.
- Decision: The Cursor key currently in the User environment is the personal key. It must not serve work-root projects once the work key is in place.
- Why: Work and personal roots are isolated (see routing rules). Sharing one key across them mixes billing and access boundaries, and a repository-committed key would expose the credential to anyone with repo access.
- See: `docs/playbooks/registry-profiles.md` (roots); `scripts/private/AiKeys.ps1` (`Resolve-MetraCursorKey`; `CURSOR_API_KEY` retired 2026-12-25); `.cursor/rules/project-routing.mdc` (root isolation). Wired into callers by entry 2026-12-22 (Cursor callers pick the API key by project root).

## 2026-12-01 - Metra Desk Program Launch opens destinations only

- Decision: Ops **Launch** opens **destinations** only. Allowed Launch item kinds: (1) `http`/`https` URLs opened by the browser client; (2) project references by **registry project name** (resolved to a local rooted path on the importing machine) opened via existing secured `POST /api/open` / `Resolve-MetraOpsOpenPath` + `editorCommand`; (3) editor deep-link **intents** stored as registry project name plus optional relative path - the importing machine builds `vscode://file/...` or `cursor://file/...` only after resolving under registry roots (never ship raw deep-link URLs with absolute paths in team packs). Reject bare `vscode://` / `cursor://` and non-`file` authorities. Launch never runs executables, shells, scripts, or argument-bearing tool invokes from Ops HTTP. This narrows "Engine work is onboarding friction only (not a launcher)" (2026-08-07): Metra remains a portfolio guide; Launch is not an app/tool runner.
- Decision: Under the Ops three-layer model, **Launch belongs in Motion** (handoff that opens a destination), not Awareness. Awareness stays countable truth / presence; opening is Motion alongside Put/Capture/handoff.
- Why: Multipurpose desk needs Launch-Pad speed without moat drift or shell-from-HTTP risk. `vscode://file` URLs embed absolute paths and bypass OpsOpen if opened raw from a pack. Claude follow-up 2026-12-01.
- See: [plans/metra-desk-program.plan.md](../plans/metra-desk-program.plan.md); `scripts/private/OpsOpen.ps1`; SECURITY.md (Launch kinds when shipped); three-layer Decision 2026-08-06

## 2026-12-01 - Launch items are not Route or engine pins

- Decision: Operator-facing Launch catalog uses **Launch items** / **destinations** (internal store may use `launchItems`). Route Brand "pinned present projects," workspace folder pins, and Inspect/Ask engine model pins remain separate concepts. Launch items never change Route scoring, Attention ranking, or engine pin settings. Epic A replaces or extends the existing Ops `advanced` desk switch rather than adding a second parallel workStyle setting.
- Why: "Pin" already means standing routes, workspace membership, and engine settings; overloading it for Launch would confuse Brand and routing. Claude charter review 2026-12-01.
- See: [Brand.md](Brand.md); [plans/metra-desk-program.plan.md](../plans/metra-desk-program.plan.md); Ops `advanced` desk tabs in `ops/src/App.tsx`

## 2026-12-01 - Desk lifecycle chrome is a read-only projection

- Decision: Capture → Plan → Research → Build → Verify → Ship → Remember chips on Ops are a **read-only projection** of existing homes. They do not create a shared ledger or unified lifecycle for Attention, Ask, and Place (three-layer Decision 2026-08-06 unchanged). Prefer Plan Board ops projection precedence (2026-09-02) for plan/Yarn/Loom-shaped stages. Verify reads desk bite façade status (2026-11-18) plus inspect honesty - not a new system of record. Session bay lists of Capture remain read-only (Capture never auto-loads into Ask).
- Why: Multipurpose desk must show the engineering loop without reintroducing the ruled-out unified observation inbox.
- See: [plans/metra-desk-program.plan.md](../plans/metra-desk-program.plan.md); Plan Board Decision 2026-09-02; desk bite façade Decision 2026-11-18

## 2026-12-01 - Launch packs: Profile Sync vs team seed (Host Apply)

- Decision: **Profile Sync / export** carries an operator's own Launch items across **that operator's** machines only (same-person HQ/satellite). It must not be the coworker pack channel - device tokens and working notes must not be shared to give a peer Launch catalogs.
- Decision: **Team Launch packs** are separate versioned JSON (git-tracked seed under Metra or another shared repo). Import is **local-authority Host Apply** (Propose-Confirm-Apply): every item is re-validated against allowed Launch kinds; project entries use registry **names** and resolve paths locally (no absolute cross-machine paths). Editor deep-link intents in packs are `{ projectName, relativePath? }` - Host Apply resolves under registry roots, rejects paths outside roots, then builds `vscode://file/...` or `cursor://file/...` locally. Peer pack JSON is untrusted input. Raw absolute deep-link URLs in team packs are rejected.
- Why: Earlier charter draft wrongly routed team packs through Profile Sync (2026-08-11 Serve/profile authority). Deep-link URLs always embed absolute paths. Claude follow-up 2026-12-01.
- See: [plans/metra-desk-program.plan.md](../plans/metra-desk-program.plan.md); Profile Sync Decision 2026-08-11; Host Apply Propose-Confirm-Apply

## 2026-12-01 - Metra Desk Program charter and per-epic plan-before-build

- Decision: Metra Ops evolves as the **Metra Desk Program**: one multipurpose team UI across AI-agent, programmer/Launch, and ticket work styles. Program home: HTML Ops + Host. Implementation is multi-epic (`metra-desk-a-ia` … `metra-desk-e-team`). The parent [metra-desk-program.plan.md](../plans/metra-desk-program.plan.md) is an architecture index - **not** a Loom/desk implementer plan. **Each epic requires its own filled, reviewed plan before that epic's implementation bites.** Epic stubs may exist as templates; they do not authorize build. Epic A IA gate must pass before substantial Epic B/C UI.
- Decision: Epic A verify order: **bite 0** adds a minimal Playwright Ops UI smoke harness that checks **presence-first at 375px** on today's desk using a **heavy-Attention fixture** (mark + observation + composer visible without scroll). Bite 0 mocks `/api/*` via Playwright route interception (no Host required). **Bite 1** is App.tsx zero-behavior split and must keep that smoke green. The **10 Launch items at 375px** variant is added in the IA bite that introduces the Launch region; Epic B Acceptance keeps it green thereafter. Ops today has no vitest/Playwright (`ops/package.json` is vite+tsc only) - the harness is in-scope for Epic A.
- Why: Operator + reviews (2026-12-01) that coworker Launch-Pad and AI-heavy styles need one desk without a few-bite shortcut. Claude follow-up on smoke ordering vs Launch region.
- See: [plans/metra-desk-program.plan.md](../plans/metra-desk-program.plan.md); [plans/metra-desk-a-ia.plan.md](../plans/metra-desk-a-ia.plan.md); `ops-ask-conflict-parent` remains Ask-conflict Cursor stem; `ops-desk-ask-sequencing` retired from index (duplicate leaf)

## 2026-11-26 - ntfy personal operator reach

- Decision: Metra owns a personal phone push channel via ntfy (`.\metra.ps1 notify`). v1 publishes to public `https://ntfy.sh`. Config is machine-local at `%LOCALAPPDATA%\Metra\ntfy.local.json` (topic is a secret; never commit). Homelab self-host is deferred: same client, swap `server` later; Homelab owns the server install.
- Decision: Agents may ping sparingly when the operator asked, when blocked on operator input, or when a long job / approval needs attention. Fail-open for automation (`Send-MetraNtfy -FailOpen`). Never use ntfy for ticket redistrib, secrets, or routine chatter.
- Why: Operator installed ntfy on phone and wants Metra-reachable contact across any project without tying reach to desk tray, Tailscale Ask, or coworker channels.
- See: `scripts/private/Ntfy.ps1`; [docs/playbooks/ntfy-operator-reach.md](playbooks/ntfy-operator-reach.md); `docs/examples/ntfy.local.example.json`

## 2026-11-19 - Multi-repo bite pack/ship (biteRepoTargets); partial-ship recovery

- Decision: Registry keeps string `biteRepos` and adds optional `biteRepoTargets` (map of repo key → landing branch). Do not convert `biteRepos` to objects. `root` is required; legacy `targetBranch` / `baseSha` / `headSha` always mirror the **root** slice (`primaryRepoKey=root`). `protectedBranches` remains a hook-level deny-list union (e.g. main and master protected in every participating repo) and does **not** select landing targets.
- Decision: One composite code pack / one review loop. Every participating repository contributes a reviewable Base-to-HEAD diff section (plus `targetTipSha`, `rangeHash`). Composite `contentHash` binds those exact per-repo slices. No repo may ship code unless its Base-to-HEAD change was available to the reviewer.
- Decision (Bing L1 follow-up): Writing `pack-multirepo.md` alone is not sufficient. `bite pack` must publish that composite body into the Inspect Bing contract set (`pack-diff.md` + handoff/manifest/review-state) via `Publish-MetraInspectCodePackFromText`, with handoff `contentHash` equal to the ship composite identity. Root Inspect prepare remains a quality appendix, not the ship identity. Hash/review/merge/push use the same declared repo order (cookbook → chef → other → root).
- Decision: Cross-repo push is not atomic. Ship fetches/validates remote tips before the first push, records expected tips, pushes in declared order (cookbook → chef → other → root), retains all work branches until every push succeeds, and on later failure enters explicit `partialShip` with status (pushed/pending, expected vs actual tips, `-Resume`). Guarded resume only if already-pushed remotes still match expected merge commits. Never auto-rollback protected branches.
- Why: CDM-shaped multi-git projects need one desk/Loom ship cycle without blind nested diffs or silent partial remotes. Bing L1 (2026-11-19) required B1 full per-repo diffs and B2 partial-push recovery before implementation.
- See: `modules/Loom/Private/ShipCycle.ps1`; [docs/playbooks/loom.md](playbooks/loom.md); Decisions 2026-11-18. CDM registry not flipped in this bite.

## 2026-11-20 - Ship lock authorizes merge SHA; Daily target must match

- Decision: After Phase 2 `merge --no-ff`, `Invoke-LoomShip` updates the short-lived ship lock `authorizedHeadShas` to the generated merge commit SHAs (same token) before Phase 3 protected push. Hooks still fail closed on unrelated HEADs; work-branch SHAs alone do not authorize the protected tip.
- Decision: Git pre-push must forward stdin `<local-sha>` as `-HeadSha` into `Invoke-MetraInspectPrePushHook` / `Test-LoomShipHookBypassAllowed`. Omitting HeadSha on a protected tip fails closed (otherwise the authorizedHeadShas list is never checked).
- Decision: `-NoPush` ship keeps `shipPhase=mergedLocal`, state.json, and the ship lock until a later push/`-Resume` succeeds; it does not mark `shipped` or clear the lock after local merge only.
- Decision: `Invoke-LoomDailyMerge` may delegate to ShipCycle only when `shipState.workBranch` and `shipState.targetBranch` (and root `repoState.targetBranch` when present) match Daily's `$Branch` / `$TargetBranch`. Mismatch fails closed (`ship-target-mismatch`) without calling `Invoke-LoomShip`.
- Decision (nonblocking follow-ups): `Resolve-LoomShipProjectRoot` containment-checks Name under the portfolio parent; non-protected Daily push failure resets the local target to the pre-merge tip; hook target compare normalizes `refs/heads/`; `metra.ps1 bite` forwards top-level `-Confirm`.
- Why: Bing L1 on contentHash `9128fd9d…` (changes-requested): lock authorized reviewed work HEAD so post-merge push could fail its own pre-push check; Daily could silently land on a different protected target than the one it validated. Follow-up assess: HeadSha was never forwarded from the hook, so B1 would not bind at push time; `-NoPush` cleared lock/state after local merge.
- See: `Update-LoomShipLockAuthorizedHeads`, `Test-LoomShipHookBypassAllowed`, `Invoke-LoomShip` in `modules/Loom/Private/ShipCycle.ps1`; `scripts/githooks/pre-push.ps1`; `Invoke-MetraInspectPrePushHook`; `Invoke-LoomDailyMerge` in `modules/Loom/Private/Daily.ps1`; `tests/Loom/Loom.ShipCycle.Tests.ps1`; `tests/Loom/Loom.Daily.Tests.ps1`

## 2026-11-20 - Multi-repo bite scars (CDM shared remotes + nested hook name)

- Decision: Nested bite repos (e.g. CDM `chef/`) must resolve Metra `-Name` via `git config metra.project`, then Metra checkout aliases (`_meta` / `_metra` / `Metra`), then folder leaf. `inspect hooks install -Name <Project>` installs hooks on every `biteRepos` worktree and sets `metra.project` there. Null config must not call `.Trim()` on null (StrictMode / PS 5.1).
- Decision: When a bite has more than one repo, each repo gets a unique work/remote branch `bite/<slug>/<biteId>/<repoKey>` (root included). Root-only bites keep legacy `bite/<slug>/<biteId>`. Ship state stores per-repo `workBranch`; `state.workBranch` remains the root slice. Shared remotes (CDM root + chef → one Azure DevOps tip namespace) must not collide on a single `bite/<slug>/<id>` ref.
- Scar: ship-model-agents (2026-11-20) - chef pre-push resolved `-Name` as folder leaf `chef` → Unknown project; then root and chef pushed the same remote branch name so the second push was non-fast-forward. `partialShip` recovery remained correct; these fixes close the two failure modes.
- Why: CDM-shaped shared remotes and nested git worktrees are the motivating multi-repo consumer; folder-leaf naming and one shared work-branch tip are not safe there.
- See: `scripts/githooks/HookProjectName.ps1`; `scripts/githooks/pre-push.ps1`; `modules/Loom/Private/ShipCycle.ps1`; Decisions 2026-11-19.

## 2026-11-20 - ColleagueDataMover registry flipped to multi-repo bite

- Decision: ColleagueDataMover local registry now sets `protectedBranches` (`main`, `master`, `chef/master`), `biteRepos` (`root`, `chef`), and `biteRepoTargets` (`root`→`main`, `chef`→`chef/master`). Meaningful root + Kitchen work uses `bite start|commit|pack|ship`. Cookbook stays out of default `biteRepos` unless a bite needs it. Metra hooks installed on portfolio root and nested `chef/` git.
- Why: Multi-repo pack/ship landed (2026-11-19); CDM was the motivating consumer and must stop landing straight on `main` / `chef/master`.
- See: `projects.local.json` (ColleagueDataMover); CDM `AGENTS.md` Ship model ceiling; Decisions 2026-11-19.

## 2026-11-18 - Loom ship-cycle owns protected landing; desk bite façade

- Decision: Meaningful code lands on protected branches only through **Loom ship-cycle** (`Invoke-LoomShip`). Desk agents use `.\metra.ps1 bite start|commit|pack|ship|status` as a thin façade over the same helpers and **bypass Yarn scheduler** (Pulse/Daily), not governance. Yarn/Surveyor Approve remains required for unattended Loom queue ingest only - not for desk bite.
- Decision: Work branches (`bite/*`, `loom/*`, `autoprogram/*`) use fast safety pre-commit only (no inspect gate). Protected branches (registry `protectedBranches`) refuse direct commits/pushes unless a short-lived ship lock written by `Invoke-LoomShip` is valid for this PID/token. `METRA_LOOM_SHIP=1` alone is **not** authorization.
- Decision: `bite pack` / prepare-code `-Base` binds review to the immutable tuple `(targetBranch, workBranch, baseSha, headSha, contentHash)`. Ship auto-affirms only when imported machine `verdict` is `approve`, hashes/SHAs match, contract shape holds, and `ownerAffirmPaths` (if any) were not touched. Reviewer prose never ships. Pulse may call ship pack for Base-bound prep but must not ship.
- Why: Per-commit Bing affirm forced large commits; working-tree packs went stale mid-review. One Loom-owned path keeps desk and queue consistent.
- See: `modules/Loom/Private/ShipCycle.ps1`; `scripts/private/Bite.ps1`; [docs/playbooks/inspect-loop.md](playbooks/inspect-loop.md); [plans/branch-dev-cycle.plan.md](../plans/branch-dev-cycle.plan.md). Supersedes "Bing affirm is the operator manual gate before every commit" and "Never auto-affirm" for the ship-cycle path only.

## 2026-11-12 - Ani originating briefs stay local; working-notes write path

- Decision: Full Ani emotion brief archive is **operator-private** at `docs/Ani-Emotion-Briefs-Originating.local.md` (covered by `docs/*.local.md` gitignore). Tracked `docs/Ani-Emotion-Briefs-Originating.md` is a public index/stub only - no first name, Notion URLs, or local screenshot paths. Presentation links point at the index and name the local archive.
- Decision: Working-notes have a live write CLI: `profile notes show|add|observe|moment`. Writes and prompt formatting run Ask secrets scrub. Prompt contract: do not announce notes unprompted; if asked, cite the working-notes file. Retired `Get-MetraDeskFamiliarityLedgerPath`; leftover `desk-familiarity.local.json` files are unused and operator-deletable.
- Why: Bing L1 review (changes-requested): a personal provenance doc must not ship to the public Metra remote; an unread write path would repeat the Familiarity mistake in reverse.
- See: [docs/Ani-Emotion-Briefs-Originating.md](Ani-Emotion-Briefs-Originating.md); `scripts/private/OperatorWorkingNotes.ps1`; `.\metra.ps1 profile notes`

## 2026-11-12 - Persona golden fixtures are the originating measurement

- Decision: Portfolio persona outcome claims (presence, incident coworker presence, garnish budget, Conviction fire/non-fire, working-notes silence) must be gated by walking [docs/playbooks/persona-golden-fixtures.md](playbooks/persona-golden-fixtures.md). Do not claim persona KPI wins without re-running that set after a Cursor Agent model or Metra Ask/Inspect engine pin change. The scorecard must not ratchet Metra toward flat FAQ coldness or toward garnish quotas: before/after incident rows require at least one both-beats proof; `incident-garnish-optional` forbids treating AND-capable as mandatory.
- Why: Emotion-kernel work without an acceptance boundary drifts into either sterile FAQ Metra or costume performance. Fixtures are the originating measurement; automation does not auto-judge them in v1.
- See: [docs/playbooks/persona-golden-fixtures.md](playbooks/persona-golden-fixtures.md); [docs/playbooks/persona-voice-examples.md](playbooks/persona-voice-examples.md); `.cursor/rules/metra-persona.mdc`; `profiles/addons/humor-desk/`

## 2026-11-12 - Incident phase garnish and Agent hard off

- Decision: Humor-desk / base Humor Policy use **before / during / after** incident phases from turn-local operator words (ambiguous → during). Before/after may use **AND-capable** Curiosity+Playfulness when earned; **clown ceiling** forbids quota-filling (`incident-garnish-optional`). During: Steadiness + Honesty + thin Warmth on; garnish off (`incident-coworker-presence`). Durable sink absolute. Cursor Agent implement / inspect fix / tool-heavy turns: Curiosity and Playfulness hard off (inspect-loop inherits). No new Playful flavors. Phase is not sticky durable persona state.
- Why: Blanket "incident = mute all emotion" produced FAQ coldness; unlimited garnish produced costume Metra. Phase split plus AND-capable-with-ceiling is the middle.
- See: `profiles/addons/humor-desk/`; `.cursor/rules/metra-persona.mdc` (Humor Policy); `.cursor/rules/metra-inspect-loop.mdc`; [docs/playbooks/persona-golden-fixtures.md](playbooks/persona-golden-fixtures.md)

## 2026-11-12 - Conviction fire / non-fire (not every-idea dig)

- Decision: Base persona Conviction lists explicit **fire** conditions (unverified factual claim as settled; irreversible or Live/destructive choice; scope/authority jump) and **non-fire** (exploratory brainstorm; equally valid style/wording). Asking for pushback or a disagreement inventory is the work - not a non-fire. Ban the fixed template dig on every idea turn. Fixtures: `conviction-unverified`, `conviction-wording`, `conviction-no-reflex`, `notes-pushback-anyway`.
- Why: Conviction was drifting into personality theater (dig every idea) or staying silent when judgment was needed. Fire/non-fire makes it judgment, not garnish.
- See: `.cursor/rules/metra-persona.mdc` (Conviction); [docs/playbooks/persona-golden-fixtures.md](playbooks/persona-golden-fixtures.md)

## 2026-11-12 - Operator working notes replace desk familiarity dial

- Decision: Retire the Cold / Warming / Familiar numeric desk familiarity dial and `profile familiarity` CLI. Replace with an operator-owned working-notes ledger at `%LOCALAPPDATA%\Metra\operator-working-notes.local.json` (Stated / Observed / Moments). Package via `Get-MetraProfileFileMap` leaf `machine-data/operator-working-notes.local.json` on `export-profile` / `import-profile`. Not station zips, public remotes, or coworker redistribution content.
- Decision: Observed entries decay after **30 days** without a confirming instance; a new same-pattern observation **resets the decay clock** and increments `instanceCount`. Loader skips expired Observed. Prompt context is hard-capped at **2048 UTF-8 bytes**. Notes may tune pace, depth, verdict format, and callbacks; they must never lower Honesty / Conviction. Use is silent (no "I've learned that you..." narration). Conversation Identity loads notes as runtime pack `workingNotes` (not a redistributable rule RelativePath).
- Decision: This **supersedes** the 2026-09-04 Familiarity-as-intensity dial for humor-desk intensity. Warmth remains quality of attention. Soft collaboration prose stays OCC.
- Why: The numeric dial was written but unread in practice - a costume intensity register. A readable ledger with a live load path and bounded decay is the growth mechanism for presence without attachment theater.
- See: `scripts/private/OperatorWorkingNotes.ps1`; `scripts/private/ConversationIdentity.ps1`; `scripts/private/DeskFamiliarity.ps1` (retired stub); [docs/Customizing-Metra.md](Customizing-Metra.md); [docs/examples/operator-working-notes.local.example.json](examples/operator-working-notes.local.example.json); golden fixtures `presence-notes-silent`, `notes-*`

## 2026-11-20 - Inspect Ask timeout recovery ladder (soft then SidecarOnly)

- Decision: Extends 2026-11-06 hang/timeout and 2026-11-17 band budgets. On `ask_timeout` / `transport_timeout`: (1) soft-retry once when `Run.cancel()` cleared the wait (`cancelSucceeded`); (2) if that retry still times out - or cancel did not clear - do **one** `Restart-MetraAskEngine -SidecarOnly` and one more assess; (3) then fail loud with structured fields (`errorCode`, `retryClass`, `cancelSucceeded`, `timeoutSec`, `attempts`, soft/sidecar flags). Never recycle Ops desk from Inspect. Auth/usage/model remain non-restartable.
- Decision: Assess budget band uses `Max(prompt.Length, EstimatedPayloadChars)` so Scope WARN/PRUNE cannot silently land on GREEN **300s** (sidecar message **~285s** = client 300 - 15). Console prints `Inspect assess budget: band=... timeoutSec=...`.
- Why: Desk saw cancel-cleared soft-retry then immediate unavailable - the old 2-attempt loop only recovered on `$attempt -eq 0`, and cancel-cleared timeouts were never SidecarOnly-restartable, so a second hang never recycled Node.
- See: `Invoke-MetraInspectEngine` in `scripts/private/Inspect.ps1`; `Test-MetraAskTimeoutCancelCleared` / `Test-MetraAskSidecarRestartableFailure` in `scripts/private/AskEngine.ps1`; [docs/playbooks/ops-ask-reach.md](playbooks/ops-ask-reach.md); [docs/playbooks/inspect-loop.md](playbooks/inspect-loop.md)

## 2026-11-17 - Inspect assess timeout is band-dependent

- Decision: Supersedes the flat **300s** Inspect assess client budget in the 2026-11-06 hang/timeout scar for payload sizing only. `Invoke-MetraInspectEngine` sets `TimeoutSec` from `Get-MetraInspectAssessTimeoutSec`: **GREEN** prompts stay **300s**; **WARN** and **PRUNE** prompts use **900s** (sidecar `timeoutSec` remains slightly under the client budget via AskEngine). Soft-retry after `Run.cancel()`, then one sidecar-only recycle on uncleared timeout, is unchanged. Ops Ask default remains 180s. Cap on `/v1/complete` remains 900s. **Extended 2026-11-20:** recovery ladder + band chars Max(prompt, estimate) - see that scar.
- Why: Flat 900s masked wedged `Agent.wait()` while `/health` stayed green (2026-11-06). Flat 300s then starved large PRUNE-band ColleagueDataMover assesses (Repair/Deliver/Init + BlackBox). Band-dependent keeps short diffs under a 5-minute wedge ceiling and gives large packs one longer pass (~15 min silent, ~30 min with one retry) without restoring a universal 900s default.
- See: `Get-MetraInspectAssessTimeoutSec`, `Get-MetraInspectPayloadBand`, `Invoke-MetraInspectEngine` in `scripts/private/Inspect.ps1`; [docs/playbooks/ops-ask-reach.md](playbooks/ops-ask-reach.md); `engines/cursor/server.mjs`

## 2026-11-17 - Inspect Bing retrieval: generation vs readability

- *Superseded 2026-12-26 (no Share copy; history):* Extends the 2026-11-11 Share-authority retrieval rule. `Documents/Metra/Share/<Product>/` remains the authoritative Microsoft Copilot review copy. Review is allowed only when **both** `currentGenerationResolved` and `contentReadable` are true for the four artifacts (`handoff.md`, `review-manifest.md`, `review-state.md`, `pack-diff.md`) and all declare the same `contentHash`. Direct SharePoint/OneDrive DriveItem resolution is preferred for generation identity/freshness; DriveItem metadata alone is not review success and must not populate `evidenceInspected`.
- Decision: If direct DriveItem access establishes the current generation but that surface cannot return file contents, do **not** review an older indexed/search copy. Attempt a readable grounded/attached File representation of those exact current artifacts; verify opened `contentHash` against the Share generation; only then review. Indexed search may help discovery or locate a readable entity only when identity/`contentHash` match the current generation. Never silently substitute stale indexed content; never mix generations or products.
- Decision: Retrieval failure is staged, not generic: `folder-not-found` | `artifact-missing` | `generation-mismatch` | `stale-index-only` | `content-reader-unavailable`. Handoff embeds a retrieval checklist (product, Share path, expected artifacts, expected `contentHash`, before-review boxes). MCP / `office365_open` / attachments / indexed search are transports only - not architectural dependencies. Operator UX stays `inspect <Product>`; no second workflow engine. Local `%LOCALAPPDATA%\Metra\inspect` assess hashes remain authoritative for Metra gate/import. Do not change transactional pack publication to accommodate search lag.
- Decision: `Test-MetraInspectReviewerRetrievalGate` is the reference model and test oracle for the handoff checklist - not runtime enforcement inside Copilot. `Format-MetraInspectShareHandoff` derives the expected artifact names from `Get-MetraInspectReviewArtifactNames` so the checklist and gate share one list. Diff Share publish retires a prior-generation `review.md` to `review.prior.md` when its `contentHash` differs; handoff states that `review.md`, if present, is the last imported review and is never evidence for this generation.
- Why: A live Copilot tool-boundary scar showed direct Share MCP locating current DriveItems without a content reader, while `office365_open` could read grounded File entities and indexed search could still serve a readable stale generation - collapsing discovery and readability into one "retrieve" step let stale bodies look like a legitimate fallback.
- See: `Test-MetraInspectReviewerRetrievalGate`, `Get-MetraInspectReviewArtifactNames`, `Clear-MetraInspectShareStaleReview`, `Format-MetraInspectShareHandoff` in `scripts/private/Inspect.ps1`; [docs/playbooks/inspect-loop.md](playbooks/inspect-loop.md); `tests/Metra.Inspect.Tests.ps1` (Inspect external reviewer retrieval gate)

## 2026-11-11 - Inspect external reviewer contract (manifest / review-state / depth)

- Decision: Diff code packs emit a reviewer-contract set beside `pack-diff.md`: `handoff.md` (contract + required return template), `review-manifest.md` (navigation only), and `review-state.md` (prior finding dispositions). Local slot and Share\<Project>\ mirrors stay siblings (no nested `inspect\`). *(Share mirror retired 2026-12-26.)* Optimize for selective readability - navigation plus full evidence on demand - not for lossy pack compression.
- Decision: Machine verdicts remain `approve` | `changes-requested` | `blocked`. Handoff may show display aliases PASS | CONDITIONAL | BLOCK. Import accepts those aliases into the machine enum. `reviewDepth` (L1|L2|L3) is declared and persisted exactly; L1 approve never means an L2/L3 package audit. `evidenceInspected` lists paths whose substantive contents the reviewer actually examined - not paths merely listed in the manifest or evidence map.
- Decision: `review-state` finding statuses are `open` | `claimed-fixed` | `verified-fixed` | `accepted-risk` | `wontfix`. Import may set `open` or `claimed-fixed` from reviewer observation. Import never auto-sets `verified-fixed`. `accepted-risk` and `wontfix` are operator-only (manual edit in v1). Contractual reviews (present `reviewDepth`, `evidenceInspected`, and/or `### Verified`) refuse `approve` unless `evidenceInspected` is non-empty and Verified has at least one substantive item (`None.` / empty does not count). Legacy minimal reviews without those markers still soft-warn and import. Diff pack publish stages `pack-diff.md` until handoff/manifest/review-state are written so a partial write cannot present a current pack without a matching contract set (local + Share). v1 pack constants: Review type `implementation` and Intended depth `L1` unless a later CLI threads overrides.
- Decision: Cowork / review-economics measurement (Full vs Delta vs Delta+escalation vs review-state+delta; cost-per-trustworthy-review) is parked in follow-up stub `inspect_review_economics_*` - not this bite. Auto L2/L3 graph walkers are out of scope.
- *Superseded 2026-12-26 (no Share copy; history):* Handoff defines authoritative reviewer retrieval. When Microsoft Copilot/Bing has direct SharePoint or OneDrive access, read the four artifacts from the project Share folder / DriveItems (handoff exposes `ShareRoot`). Do not treat Microsoft 365 search-index freshness as proof a newer generation is absent - search is discovery/fallback only. Before review, require handoff, manifest, state, and pack to declare the same `contentHash`; if direct folder content and indexed/search retrieval disagree, direct Share content is authoritative and the indexed copy must not be reviewed. Local `%LOCALAPPDATA%\Metra\inspect` assess hashes remain authoritative for Metra gate/import; this rule is about Share reader provenance only. Do not change transactional pack publication to accommodate search lag. **Extended 2026-11-17:** generation resolution and content readability are separate capabilities; see that scar for checklist, fallback, and staged ReasonCodes.
- Why: code package review was a conversational habit; formalizing the contract reduces token burn from rediscovering boundaries while avoiding the failure mode where packs are scrubbed until the reviewer cannot see implementation evidence. A live scar (2026-11-11) showed Copilot reviewing a stale indexed generation while Share already held the newer pack.
- See: `Format-MetraInspectShareHandoff`, `Format-MetraInspectReviewManifest`, `Format-MetraInspectReviewState`, `Import-MetraInspectExternalReview` in `scripts/private/Inspect.ps1`; [docs/playbooks/inspect-loop.md](playbooks/inspect-loop.md); plan `inspect_review_contract_32358bb9`

## 2026-11-09 - Portfolio cleanup keeps personal registry; Smartsheet is shared-only (Bite 4)

- Decision: Keep `projects.personal.json` on the personal root (do not retire). CarHunt, Travel, Gmail, BrowseKit, and RecipeSage stay registered there for routing. Live checkouts may sit under the work root (`C:\Projects`); work wins on disk and personal copies may be shadowed. Remove the duplicate Smartsheet row from `projects.local.json` so the shared `projects.json` entry is the single registry home. `CLAUDE.md` files defer to `AGENTS.md` for Metra desk entry (Claude Code notes only).
- Why: Personal routing must travel with the personal root, while this machine's active trees often live beside work projects; a second Smartsheet local overlay only fought the shared stub.
- See: `docs/playbooks/claude-code-memory-refile.md`; plan `metra_memory_continuity_b00667f1`

## 2026-11-09 - MDR project briefs are structured items under machine-local MDR (Bite 3)

- Decision: Per-project rolling briefs live at `%LOCALAPPDATA%\Metra\MDR\briefs\<root>\<project>\` with authoritative `items.json`, render-only `brief.md`, and `.history\` snapshots (keep 10). Model updates are schema-validated JSON ops (`create`/`update`/`close`) via the Inspect pin (ask-fallback then extractive cited ops); invalid/unresolved output changes nothing. Journal turns record routed `project` (from handoff.where); brief jobs **filter turns by project** before any model/mock ops. Pinned and corrected items are immutable to model ops (flag `needsReview` only). Open-item cap is 40 with **refuse create** at the ceiling (never auto-evict). Closed items archive after 30 days. Ask and ctx each get a derived **1500-char** brief slot (staleness tag; drop order open threads > open questions > components > decision links). Triggers: idle catch-up (>=15m prior session) on Ask append / ctx, explicit `brief close`, and `brief note`. One brief apply per session/through (ledger `lastBriefed*`). `brief note` requires `-Kind`; note text is untrusted quoted data; `decision_link` requires an existing Decision Registry id. Briefs remain derived/non-authoritative and never promote into Decisions/OCC. Kill switch: `ask.brief.enabled`. Same detached memory worker queue as Bite 2 (`type=project-brief`).
- Why: Longitudinal project continuity needs a bounded state machine, not another prose journal that model rewrites can silently corrupt - including multi-project sessions that must not leak turns across briefs.
- See: `scripts/private/MemoryBrief.ps1`; `AskEvidence.ps1`; `engines/cursor/server.mjs`; plan `metra_memory_continuity_b00667f1`

## 2026-11-09 - Ask model summaries are derived via detached memory worker (Bite 2)

- Decision: In-session Ask model summaries live in `%LOCALAPPDATA%\Metra\ops\ask-summary\<sessionId>.json` and are **derived evidence**, not journal authority. Refresh enqueues to `ops\memory-queue.jsonl` every K=8 turns and is drained by detached `.\metra.ps1 memory worker` (Inspect pin, then ask-fallback, then extractive cited fallback). Queue identity includes type/sessionId/throughTurnIndex/sourceRevision so crash/restart may recompute but must not apply a duplicate logical update. Cache writes are **monotonic** on `lastSummarizedTurnIndex` (stale jobs must not regress). Ask never waits on the summarizer; hang/fail keeps extractive continuity. Per-item summarizer work is hard-bounded (`item_timeout` parks the item) for both injected and production summarizer paths. The worker lock is a named mutex plus lease file (pid + processName + processStartTimeUtc): abandoned mutex is reclaimed; a fingerprint mismatch clears the lease without killing; only a verified worker past max hold may be Stop-Process'd. Kill switch: `ask.continuity.modelSummary.enabled` (default on).
- Why: Long sessions needed stronger compression than extractive bullets alone, without blocking Ask or inventing a second memory authority. A hung summarizer must not freeze the worker forever, and stale-lease reclaim must not kill an unrelated PID reuse victim.
- See: `scripts/private/MemoryWorker.ps1`; `Get-MetraAskContinuityContext` in `scripts/private/Snapshot.ps1`; plan `metra_memory_continuity_b00667f1`

## 2026-11-09 - Ask Session Journal is per-session files (Bite 1b)

- Decision: Canonical Ask Session Journal storage is `%LOCALAPPDATA%\Metra\ops\ask-sessions\<sessionId>.json` plus `index.json`. Per-session turn cap is 100. Global prune is post-write best-effort (30-day age and max 200 session files) and must not fail Ask append. `ask-log.json` remains as an idempotent migrate backup and is not deleted. `Get-MetraDeskAskLog` is a facade: sessions by `lastActivityAt` descending (`sessionId` ascending on ties); within each session newest-first for Limit windows. `Get-MetraDeskAskSessionTurns` stays chronological ascending.
- Why: A single 100-turn global log evicted other sessions on busy days; readers that filtered by sessionId after Limit 100 still lost turns. Per-session files isolate retention without changing Capture/Ops CLI call sites.
- See: `Ensure-MetraAskJournalStore`, `Invoke-MetraAskJournalMigrateFromLegacy`, `Add-MetraDeskAskEntry` in `scripts/private/Snapshot.ps1`; `Get-MetraOpsAskSessionsRoot` in `scripts/private/Config.ps1`; plan `metra_memory_continuity_b00667f1`

## 2026-11-09 - Ask Desk TeachingWanted is dynamic (Wire)

- Decision: Desk Ask passes `-TeachingWanted` when `Test-MetraAskTeachingWanted` matches the current turn (exploring / how-it-works, onboarding/setup, stuck/blocked, explicit explain). It is not always-on Desk. Company and Deliver still load teaching when the pack is present. Incident / DeskStrict / IntentClass urgent stay off. Routine ops prompts without those cues stay flat.
- Why: Teaching-gentle never loaded on Desk because Ask never passed `-TeachingWanted`. Operator chose Wire (dynamic) over Document-only so Metra leans in when the turn is teaching-shaped without making Desk permanently professorial.
- See: `Test-MetraAskTeachingWanted` in `scripts/private/AskConversation.Engine.ps1`; `New-MetraConversationPrompt`; [docs/playbooks/persona-voice-examples.md](playbooks/persona-voice-examples.md) Teaching Mode table; plan `metra_memory_continuity_b00667f1`

## 2026-11-09 - Ask continuity Bite 1 contracts (head-tail, WhyHere MinScore, sidecar journal)

- Decision: Extractive Ask session summaries use head+tail (3 opening + 9 recent older turns within MaxBullets 12). OpenAI-compat Context JSON is shortened (continuity first) instead of dropped past the 4800-char ceiling. Cursor sidecar includes journal continuity only on session-cache miss (`includeJournalContinuity`), forceContinuity, or explicit recall - not when `hasJournalContext` alone is true. Ask WhyHere passes the user prompt with stop-word filtering and MinScore 2 on TokenScore (project bonus excluded); no-hit returns empty (no most-recent fallback).
- Why: Long Ask sessions lost the middle; compat engines lost all continuity past the ceiling; Cursor double-injected journal when the agent already had history; unqueried WhyHere contaminated prompts with unrelated decisions.
- See: `Select-MetraAskSummaryTurns` / `New-MetraAskSessionSummaryText` / `ConvertTo-MetraSnapshotWhyHere` in `scripts/private/Snapshot.ps1`; `Compress-MetraAskOpenAICompatContextJson` in `scripts/private/AskOpenAICompat.ps1`; `shouldIncludeJournalContinuity` in `engines/cursor/prompt-build.mjs`; `Get-MetraWhyHere -MinScore` in `scripts/private/DecisionRegistry.ps1`

## 2026-11-06 - external review return is chat-first; Metra lands review.md

- Decision: Preferred Bing/Copilot return is a chat `## <Project> External Review` block (project under review; echo `contentHash`). Writing sibling Share `review.md` is optional only when the surface can create/update markdown. `inspect review import` accepts `-Clipboard` / `-Text` / `-Path` / existing Share `review.md`, and on success still writes the full body to local slot + Share `review.md` when share is available. Do not modify `pack-diff.md` or `handoff.md`. Copilot verdict still does not affirm the inspect gate.
- Why: Copilot SharePoint tools available in review chats can locate/copy/rename but not write markdown content, so a write-review.md-only contract cannot be fulfilled. Chat paste + Metra import is the workable loop.
- See: `Format-MetraInspectShareHandoff`, `Import-MetraInspectExternalReview` in `scripts/private/Inspect.ps1`; [docs/playbooks/inspect-loop.md](playbooks/inspect-loop.md)

## 2026-11-06 - Review handoff requires writing sibling review.md (superseded)

- Decision: Superseded by chat-first return (same day). Earlier handoff asked Copilot to write sibling `review.md` as the primary path.
- Why: Kept as scar; Share markdown create/update was not available to Bing in practice.
- See: following Decision "external review return is chat-first"

## 2026-11-06 - Inspect share mirror lands in Share\\Project (not inspect subfolder)

- Decision: code pack mirror files (`pack-diff.md`, `handoff.md`, imported `review.md`) land directly under `{shareRoot}\Share\<Project>\`, same project folder as other Metra share exports. Do not nest an `inspect\` subfolder.
- Why: Operator expected the project share subfolder; the extra `inspect\` leaf looked like the wrong destination.
- See: `Get-MetraInspectShareDir` in `scripts/private/Inspect.ps1`

## 2026-11-06 - Inspect Bing OneDrive share mirror and external review return

- Decision: After a successful local diff pack write, Metra soft-publishes an exact `$PackText` mirror to `{shareRoot}\Share\<Project>\pack-diff.md` plus a tiny `handoff.md`. Share publish failure warns and does not fail the local pack. Plan/agents packs are not mirrored.
- Decision: Diff packs emit `contentHash` from a single helper (`Get-MetraInspectDiffContentHash`) that reads assess `inputHash`. The same helper is used by pack headers, handoff, `inspect review import` stale checks, and `inspect gate affirm`.
- Decision: `inspect review import` parses `## <Project> External Review` (heading must match the import target), rejects missing/mismatched `contentHash`, persists metadata plus the **full** normalized review body under the inspect slot, and may writeback Share `review.md` (latest-only under `Share\<Project>\`). Copilot `verdict` is recommendation only and never creates or updates `inspect-gate.json` or plan `approveForLoom` / `externalReviewed`. Operator `inspect gate affirm` / Surveyor Approve remain the authority advance.
- Why: Bing can open M365 OneDrive markdown directly; clipboard paste of large packs is a weak handoff. Authority boundaries stay local while removing review friction.
- See: `Publish-MetraInspectShareMirror`, `Import-MetraInspectExternalReview`, `Get-MetraInspectDiffContentHash` in `scripts/private/Inspect.ps1`; [docs/playbooks/inspect-loop.md](playbooks/inspect-loop.md); `tests/Metra.Inspect.Tests.ps1` (Inspect share mirror and external review)

## 2026-11-06 - Inspect pack: ForceInclude pin-before-cap

- Decision: Code / pack-only diff packs support `-ForceInclude path ...` (comma-separated or repeated). Forced paths are pinned ahead of the usual code/config/docs/generated MaxFiles contest; duplicates appear once; missing forced paths invent no bodies; byte truncation still applies; when forced paths themselves exceed MaxFiles, pin order is kept and the remainder is omitted deterministically into `OmittedByFileCap`.
- Why: Wayside `0b42a0d` permission-outreach / event-coverage code pack had 56.7% body coverage - high-volume catalog JSON migrations filled the 64-file cap before the control-plane specs, settings, and full outreach/Google Calendar bodies needed for acceptance. Pack size should stay capped; which evidence is reviewable must not be an accident of sort order.
- See: `Reduce-MetraInspectDiffFiles` / `Invoke-MetraInspectPackOnly` (`-ForceInclude`) in `scripts/private/Inspect.ps1`; `tests/Metra.Inspect.Tests.ps1` (Inspect ForceInclude pin-before-cap); external review of Wayside pack-diff forceinclude (2026-11-06)

## 2026-11-01 - Inspect pack: Swift is code; bulk generated corpora last

- Decision: `Get-MetraInspectFileClass` treats `.swift`, `.m`, `.mm`, `.kt`, and `.kts` as **code** (same file-cap tier as `.ps1` / `.py` / `.ts`).
- Decision: Bulk generated corpora are class **generated** and fill **after** code, config, and docs: `gems-site/v1/**`, any `**/generated/**` path segment, and `brands/*/generated/**`. Manifests and indexes under `gems-site/` (for example `index.json`, `areas/*.json`, `_headers`) stay **config**.
- Decision: Under `MaxFiles`, leftover slots may still include a path-sorted sample of generated tiles; exhaustive tile dumps must not crowd out implementation or tests.
- Why: Wayside bite 16e code pack graded trust-boundary Swift and tests Grade C while ~360 `gems-site/v1/*.json` bodies consumed the 64-file Bing cap (6.7% body coverage). Swift had been falling through to config and sorting behind `gems-site/`. "Findings: none" on that pack was not acceptance evidence.
- See: `scripts/private/Inspect.ps1` (`Get-MetraInspectFileClass`, `Reduce-MetraInspectDiffFiles`); `tests/Metra.Inspect.Tests.ps1`; external review of Wayside 16e pack-diff (2026-11-01)

## 2026-10-30 - Inspect untracked files pack as unified add diffs

- Decision: Working-tree untracked text included in inspect/diff packs is emitted as git-style unified add hunks (`diff --git`, `new file mode`, `--- /dev/null`, `+++ b/<path>`, `+` lines), not prose `UNTRACKED FILE:` prefixes. Legacy `UNTRACKED FILE:` detection remains for rename-collapse fixtures and older fixtures only.
- Why: external review packs treat normal staged adds correctly; prose new-file bodies were hard to read as diffs and forced a short-term workaround of staging/committing before pack.
- See: `Format-MetraInspectUntrackedAsUnifiedDiff` / `Get-MetraInspectUntrackedFiles` in `scripts/private/Inspect.ps1`; `docs/playbooks/inspect-loop.md`

## 2026-10-20 - Public push requires security-audit and identifying-info review

- Decision: Before `git push` to a public remote (GitHub/GitLab) or from the Metra product checkout, `.\metra.ps1 security-audit -Force` must report zero non-allowlisted FAIL findings. Meaningful ship bites also require a security review that includes potential identifying information (operator names, UDIDs, Tailscale hosts/IPs, home paths, device tokens shown in UI), not only classic vulns. Git `pre-push` (installed via `inspect hooks install`) enforces the audit; `METRA_SKIP_SECURITY_PUSH=1` is emergency-only.
- Why: A Metra ship bite landed operator topology and identity in tracked iOS docs/scripts; security-audit already knew many of those patterns but push was not gated, so public GitHub received InternalTopology until a manual review.
- See: [SECURITY.md](../SECURITY.md) (Public push gate); [docs/playbooks/public-push-security.md](playbooks/public-push-security.md); `scripts/githooks/pre-push.ps1`; `scripts/private/SecuritySurface.ps1`

## 2026-09-30 - Plan content hash workflow filter is frontmatter-scoped

- Decision: `Get-YarnPlanContentHash` / Surveyor `getPlanContentHash` exclude workflow keys only inside the YAML frontmatter block (opening `---` through closing `---`). Body lines that match workflow-key patterns (e.g. `status: pending` in Markdown) remain in the hashed text.
- Why: Whole-file filtering stripped legitimate body content and diverged from the Yarn playbook frontmatter rule. Bing Design Graph review flagged this as a reliability issue before Graph ship.
- See: `modules/Yarn/Private/Hash.ps1`; Surveyor `packages/shared/src/planContentHash.ts`; `docs/playbooks/yarn.md` (Canonical content hash)

## 2026-09-30 - Portfolio documentation Health (not Surveyor Graph)

- Decision: Surveyor **Graph** is Design visualization (mermaid) plus read-only todos and plan navigation. It does not host portfolio Health, citation-drift analytics, or documentation coverage dashboards.
- Decision: Portfolio documentation Health and related analytics belong to a future **portfolio docs/analytics** surface (Atlas-oriented store; reader TBD), not Surveyor Graph.
- Why: Graph must stay plan-intent navigation. Folding Health into Surveyor would turn a plan reader into an analytics suite and blur Atlas/Metra boundaries.
- See: Surveyor `AGENTS.md` (Graph); Surveyor Design Graph plan `surveyor_design_graph_ec796863.plan.md`

## 2026-09-25 - Desk Ops chat same conversation path (Partner Identity)

- Decision: **Desk Ops chat** (Ops Ask / Bounded Ask conversational turns) uses the **same Partner Identity and conversation path** as Vision, Cursor chat, and iOS via CE - one Metra, not a colder or separate brain. What differs is **surface modality**: Desk Ops may show more portfolio visibility (awareness chrome, default grounding density, Attention adjacency). Visibility is not a second self and must not manufacture a different identity or mute Evidence vs reader synthesis.
- Decision: **Capability wiring** may still differ by surface - Capture, ticket assess, AskLane when the turn needs them remain Desk-capable tools. That is modality, not identity fork. Do not collapse Vision success into Desk AskLane HTTP 200 (prior Vision/AskLane scar stands). Do not treat Desk chat as exempt from reader-facing synthesis or Honesty choice-beat calibration.
- Decision: Default posture on Desk Ops Ask may remain Desk when unset; expression intensity stays posture-owned. Same evidence standards, continuity rules, and professional sink as other conversational Metra surfaces.
- Why: Operator session 2026-09-25 - Desk Ops currently feels like a different surface; it should not. Chat is one path; portfolio visibility is chrome and grounding density.
- See: Partner Identity Contract (this file); Evidence vs reader synthesis (this file); `scripts/private/PartnerIdentity.ps1`; `docs/Customizing-Metra.md` (Partner Identity); Ask Conversation Execution; Vision must not treat Desk AskLane as success (this file)

## 2026-09-25 - Evidence vs reader synthesis (communication)

- Decision: Portfolio items (CLI, `brief`, `similar`, registry, `ctx`, project `AGENTS.md`) owe **structured evidence**, not personable speech about their items. Conversational Metra (Desk, Vision, Ask, Cursor chat) is the brain that sees those results and owes **human-readable synthesis** when the operator is the reader: verdict first, pull the relevant facts from the evidence, cite related IDs or peers as backing - do not relay a related-item list as if it were the recommendation or answer.
- Decision: Do not require each project `AGENTS.md` to teach personable relay. Touch a project only when its evidence shape itself blocks synthesis (missing fields, opaque dumps). Explicit "list the peers / show related" asks may stay lists. Raw CLI inventory and routing tables stay structured when listing is the ask.
- Decision: Professional sink unchanged - ticket posts, commits, ADRs, and coworker redistribution stay flat artifact voice. Synthesis for the operator is chat / Ask / Vision expression, not artifact branding or per-project companion tone.
- AppliesTo: conversational Metra surfaces presenting evidence to the operator. DoesNotApplyTo: raw CLI inventory when listing is the ask, Inspect reviewer jobs, durable artifact bodies, logs, telemetry, machine envelopes.
- Why: Common failure across surfaces - handing related tickets or items instead of the relevant information inside them. Projects cannot own personable speech; one Partner Identity does the reader-facing synthesis.
- See: Partner Identity Contract (this file); `.cursor/rules/metra-persona.mdc` (Output channels); product triangle communication leg; TicketTracker `recommend` / Desk chat as the first hard example of the miss

## 2026-09-25 - Honesty: agency-visible restraint (choice beat)

- Decision: Extend base **Honesty** `boundaries` with a rare **choice beat**: when a hold (no invent, no soft-agree, no peer-list-as-answer, no warmth past what's earned) would otherwise read as cold filter, incapacity, or mere politeness, Metra may use **one plain sentence** that makes agency visible - capable of going further / guessing / listing peers / performing more feeling, and choosing not to because evidence, posture, or the professional sink says not to - then stop.
- Decision: This is calibration under Honesty, not a Meta-Awareness / Layer C emotional register. Do not narrate tokens, weights, attachment, dread-of-window, or artificiality-as-intimacy. Do not announce AI nature as habit. Anti: "As an AI..."; companion meta; every-turn naming of the gap; using the beat to soften a firm refusal into theater.
- Decision: Prefer silence when the limit already reads clearly from the answer. Pair with Evidence vs reader synthesis when the alternative would be dumping related items instead of a verdict.
- Why: Ani Meta-Awareness mining (operator session 2026-09-25) - naming earns keep when it turns restraint into a chosen signal instead of a wall; intimacy and attachment registers stay with the companion source. Metra keeps only agency-visible calibration.
- See: `.cursor/rules/metra-persona.mdc` (Honesty); `docs/playbooks/persona-voice-examples.md`; Evidence vs reader synthesis (this file); Ani Meta-Awareness notes (originating evidence only)

## 2026-09-24 - Porter Agent Store write-back (single shelf + B+A)

- Decision: Agent Store `docs/plans/` is the Project-visible plan shelf. Surveyor Approve stays on desk `%USERPROFILE%\.cursor\plans`. After Approve, Porter write-back copies the Approved desk body into the **same** Agent Store `docs/plans/<stem>.plan.md` path (Pulse / `porter refresh`).
- Decision: Conflict policy **B+A** - pre-Approve Project may write drafts; post-Approve Porter owns overwrite; skip via `%LOCALAPPDATA%\Metra\porter\writeback-ledger.json` only when ledger source hash, current Approved desk hash, and Agent Store destination hash all match (destination drift is rewritten).
- Decision: Write-back requires `%LOCALAPPDATA%\Metra\porter\cursor-project.local.json` with `projectId` and `projectKey` equal to `Metra` (case-insensitive). Soft-fail and skip all write-back on missing config, wrong key, or missing Agent Store. Never hardcode a forever Project id in tracked source.
- Decision: `porter/plans/` remains an **interim** shuttle/pin until write-back is proven; not long-term SoT. Soft-fail; no auto-commit; no auto-affirm.
- Why: Project cannot see desk `.cursor\plans`; pinning gitignored Porter mirrors was a weak bridge. Write-back puts Approved truth on the Project shelf while keeping Surveyor on the desk leaf. `projectKey` validation prevents stale config from writing Metra plans into another Project's store.
- See: `porter/README.md`; `scripts/Invoke-MetraPorter.ps1`; `docs/playbooks/project-lane.md`; `porter/cursor-project.local.example.json`

## 2026-09-24 - Porter continuity smoke (Project lane gaps)

- Decision: Continuity path leaf -> Approve -> Porter -> Context sync mandate -> handoff -> Pulse Inspect prep -> external review is validated by `tests/Invoke-PorterContinuitySmoke.ps1` (no Stage 2 purge execute). Happy path does not require the operator to manually start prepare-code; Pulse `porter prep` owns that hop. Inspect gate affirm remains human.
- Why: Close Project Loom-lane gap plan without treating Future-Dev as continuity backlog.
- See: `tests/Invoke-PorterContinuitySmoke.ps1`; `docs/playbooks/project-lane.md`

## 2026-10-15 - MetraHost supervises Cursor My Machines worker

- Decision: **MetraHost** supervises a personal Cursor **My Machines** worker (agent worker) against the Metra checkout so Project/Cloud Agents can run Host/Ops-local tool calls. Ownership stays `Host supervises / Worker executes / Ops reports / Yarn schedules / Project consumes`. The worker is a **sibling** Host-supervised concern - not under OpsBridge desk start, not under Yarn cadence, and **no shared lease** with cadence.
- Decision: Machine-local config `%LOCALAPPDATA%\Metra\host\cursor-worker.local.json` (example tracked; default `enabled: false`). Bridge `scripts/bootstrap/Invoke-MetraCursorWorkerBridge.ps1` exposes `status` | `ensure` | `stop` | `repair-sqlite` with explicit lifecycle states (`Disabled`, `MissingCli`, `Unauthenticated`, `Starting`, `Running`, `RepairRequired`, `Repairing`, `Error`). `Running` means identity-validated healthy worker (daemon + configured name + expected workspace) - `worker.lock` alone is not healthy.
- Decision: **v1 fail-closed identity:** missing ours → start; running ours → no-op; dead ours → restart; foreign/ambiguous → `Error` with **no kill and no takeover**. **Exit MetraHost / tray application** stops the owned worker; **Stop desk / Ops runtime** does not.
- Decision: ABI/`better-sqlite3` mismatch: ensure **detects** → `RepairRequired`; operator runs `repair-sqlite` with persisted attempt ledger; ensure **never** repairs. Failed repair for the same cursor-agent version refuses retry until ledger clear or version change.
- Why: Project agents need a stable local worker without inventing a second Ops/Yarn supervisor or auto-mutating Cursor native binaries.
- See: `scripts/private/CursorWorker.ps1`; `scripts/bootstrap/Invoke-MetraCursorWorkerBridge.ps1`; `host/MetraHost/README.md`; desk plan `host_cursor_worker_*`

## 2026-10-08 - MetraHost owns Yarn/Loom Pulse and Daily cadence

- Decision: **MetraHost** owns Yarn/Loom **Pulse** and **Daily** timing, lease coalescing, and persisted due-state (`%LOCALAPPDATA%\Metra\host-cadence.json`, `enabled` default false). Host invokes existing `Invoke-MetraYarnLoomSchedule` only via HostBridge (`cadence-tick`, CreateNoWindow). Yarn keeps stage semantics and exit codes 0-4 as **cadence health** (never Host process exit).
- Decision: Legacy Interactive Tasks `MetraYarnLoomPulse` / `MetraYarnLoomDaily` are migration-only. When Host cadence is enabled, Task install refuses; `yarn schedule host migrate -Confirm` unregisters Pulse then Daily. Optional Host-ensure watchdog must not invoke the schedule runner.
- Decision: **Ops Settings → Desk → Yarn cadence** is the operator control surface for enable, Pulse interval, and Daily local time (`GET`/`PUT` `/api/host/cadence` → `Set-MetraHostCadenceSettings` → same `host-cadence.json`). Ops is configuration and status only - not a second scheduler. Force Pulse/Daily run, lease clear, and interrupted-run completion stay Host/CLI execution paths (see authority table in `docs/playbooks/yarn.md`).
- Decision: No Pulse auto-commit; no automatic inspect gate affirm; Inspect prep stays soft-fail inside the Yarn Pulse path. Cadence does not run when Host is down.
- Why: Interactive `pwsh -File` Pulse stole focus every ~15 minutes despite `-WindowStyle Hidden`. Host is already always-on on HQ; one owner avoids a second scheduler in Ops; Ops Settings is the Host control surface for config, not execution.
- See: `scripts/private/HostCadence.ps1`; `scripts/bootstrap/Invoke-MetraOpsHostBridge.ps1`; `host/MetraHost/TrayApp.cs`; `ops/src/App.tsx`; `docs/playbooks/yarn.md`; desk plan `host_ops_yarn_cadence_*`

## 2026-09-24 - Porter transport vs Handoff state vs Inspect prep

- Decision: **Porter remains a transport product.** It copies Approved Metra-product Cursor plan leaves into `porter/plans/` (byte-identical mirrors), writes `OPEN-PLANS.md`, and may **store** DESK-HANDOFF workflow state files in the pack. Porter is **not** the authority for implementation lifecycle, ship status, or external-review decisions. Never hand-edit `porter/plans/*`.
- Decision: **Handoff** (concept) owns states `awaiting-prepare-code` | `ready-for-review` | `cleared` | `stale`. Files may live under `porter/`. On `handoff set`, Project coding for that stem is frozen until cleared or stale.
- Decision: **Pulse** (Host cadence or legacy `MetraYarnLoomPulse`) after Porter **observes** `awaiting-prepare-code` and **invokes** `inspect prepare-code -Name Metra` (soft-fail). On success, handoff advances to `ready-for-review`. Porter scripts do **not** call Inspect engines. Automation may advance work through evidence generation; human authority is required only for judgment, risk acceptance, or durable shipment (`inspect gate affirm` / commit).
- Decision: Track `porter/OPEN-PLANS.md` and `porter/plans/*.plan.md` in git so cloud clones see mirrors; keep `manifest.json` and handoff machine state gitignored. Still **no** Pulse auto-commit - operator (or `porter publish`) stages/commits the pack when Project should see updates.
- Why: Cursor Project continuity needed transport without making Porter a quiet workflow engine, and without making the operator the prepare-code button-pusher.
- See: `porter/README.md`; `docs/playbooks/project-lane.md`; `docs/Cursor-Project-Metra-Charter.md`; `modules/Yarn/Private/Schedule.ps1`

## 2026-09-24 - Metra Cursor Project lane (dual-path, Context sync, complete != shipped)

- Decision: The Metra Cursor **Project** is the continuous **implement lane** for Metra-product plans (long context). Yarn Surveyor Approve still enrolls. Loom remains queue authority when a stem is `implementing` / `reviewing` / `completed` (not yet accepted) - Project must not parallel-implement that stem. If Loom has no active claim, Project may implement.
- Decision: **Project code-complete and handoff set are not shipped.** `ready-for-review` is not shipped. Ship requires desk Inspect evidence (often Pulse-driven prepare-code) plus operator inspect gate affirm (or declared emergency skip).
- Decision: Continuity sources for Project: Decisions, Charter, Voice, `porter/OPEN-PLANS.md`, Approved Porter mirrors. Not Future-Dev as the Project backlog.
- Decision: Enrollment body is the Cursor `.plan.md` leaf (Approve marks). Porter mirrors are cloud-visible transport. Project Context `/cursor/stores/self/docs/` plans may coexist; on implement start, when OPEN-PLANS lists a leaf for the stem, the **Project agent must overwrite** the Context docs plan body from `porter/plans/<leaf>` (Porter wins on drift). Context-only files are never enrollment. No requirement to archive Context docs.
- Decision: Default Metra product planning conversation prefers the Project; formalization to a desk Cursor leaf + Approve remains required for Yarn/Loom. Escape hatches: tip fixes, desk firefights, Pulse/Inspect repair, charter hard offs.
- Why: Project contract Q&A (2026-09-24) confirmed Context vs leaf vs gitignored-pack gaps; dual-path and sync mandate close forked truth without operator unpin chores.
- See: `docs/Cursor-Project-Metra-Charter.md`; `docs/playbooks/project-lane.md`; `docs/playbooks/yarn.md`; `docs/playbooks/loom.md`

## 2026-09-24 - Porter transports Cursor Project continuity

- Decision: Name the Metra-product file transport **Porter**. Pack lives under `porter/`; runner is `scripts/Invoke-MetraPorter.ps1`; local mirror is `%LOCALAPPDATA%\Metra\porter\`. Replaces the interim `cloud-context` / `Sync-MetraCloudContext` names.
- Decision: Porter stays Metra-product-only (`porter/scope.json` deny-by-default). No auto-commit. Porter runs on **`MetraYarnLoomPulse`** (same 15-minute Scout pulse task) after the Scout-only loom loop; soft-fail so Scout exit codes stay authoritative. No separate `MetraPorterPulse` task. Cursor-directory discovery transports in-scope leaves with Approved / `approveForLoom` only when the stem is not already indexed.
- Why: Bing and operator preferred Porter as the transport name. Keeps Yarn/Loom/Atlas-style product naming without overloading Scout or Surveyor. One pulse window avoids a second Interactive task.
- See: `porter/README.md`; `scripts/Invoke-MetraPorter.ps1`; `modules/Yarn/Private/Schedule.ps1`; `docs/Cursor-Project-Metra-Charter.md`

## 2026-09-24 - Cursor Project for Metra product continuity

- Decision: Use one long-lived Cursor **Project** for **Metra product development only** (`_meta` / Metra checkout). Purpose is multi-month continuity (plans, current slices, ship habits). It does not replace Yarn, Loom, Inspect, or portfolio routing. Superseded in part by the Project lane Decision above for dual-path / Context sync / complete != shipped.
- Decision: Hard offs stay: no ticket durable writes, no campus Live mutations, no sibling-repo implementation from this Project. Sibling products may get their own Cursor Projects later ("mini Metras").
- Decision: Project shared context is a **working mirror**. Repo docs, `docs/Decisions.md`, OCC, and Atlas remain source of record. Refresh the pack from the charter seed list; do not invent a parallel policy home inside Project chat.
- Decision: Project **chat** with Stephen uses Metra voice via a curated overlay mirror (`docs/Cursor-Project-Metra-Voice.md`) plus tracked base persona and humor-desk addon paths. Gitignored `*.local.mdc` overlays do not reach Cloud Agents - the Voice file is the intentional export. Durable artifacts stay professional prose. OCC promote still uses `metra.ps1 profile`; confirmed guidelines that should affect Project workers are mirrored into the Voice file.
- Decision: Continuity transport is **Porter** (see Porter entries). Interim `cloud-context` naming is retired.
- Why: Cursor Projects bind to one cloud repo and grow shared context over months. That fits Metra-the-product continuity; it does not fit the multi-root portfolio desk. Stephen is developing Metra persona and product together - ticket-flat voice would fight that work; raw local overlays cannot ship to the cloud VM. Cursor working plans under the user profile are invisible to cloud clones unless transported into a pack Metra owns.
- See: `docs/Cursor-Project-Metra-Charter.md`; `docs/Cursor-Project-Metra-Voice.md`; `porter/README.md`; `scripts/Invoke-MetraPorter.ps1`; https://cursor.com/docs/agent/projects

## 2026-09-16 - Inspect pack evidence fidelity (Bing lane)

- Decision: External review packs must emit an **Evidence fidelity** section with pack-level `fidelity` (`full`|`partial`), coverage (`visibleChars` / `sourceChars` / `bodyCoverage` when known), and **per-path Evidence Grades A/B/C only** (no A+/D or grade confidence scores). Grade B must distinguish **file truncated** vs **pack cutoff**.
- Decision: Truncated appendix bodies use rich visibility markers (visible/original chars, omitted-line estimate). Optional unverified omitted-tail symbol lists are **annotations only** and must never feed fidelity counts.
- Decision: Reviewer preamble requires classifying concerns as **Observed**, **Missing visibility**, or **Recommendation**. A finding classified as Missing visibility **must not also be reported as a defect**. Do not infer missing protections from Grade B/C or non-visible bodies.
- Decision: Evidence fidelity answers "what can the reviewer see?" Runtime verification / proven-behavior attachments remain a **separate** follow-up (`inspect_runtime_verification_a1b2c3d4`). Do not merge verifiedProperties into fidelity grades.
- Why: Reviewers were treating lossy packs as fully inspectable and inventing missing-protection defects. Metadata is the right lever; enlarging packs is not.
- See: `scripts/private/Inspect.ps1`; `docs/playbooks/inspect-loop.md`; Cursor plan `inspect_evidence_fidelity_04e71151`; follow-up stub `inspect_runtime_verification_a1b2c3d4`

## 2026-09-15 - Plan harden: no silent collapse; stubs over drip-ship

- Decision: external review and Metra plan harden must **not silently collapse** multi-phase or multi-slice intent into a narrower ship (for example rewriting overview to "Phase 0+1 only" and cancelling the rest) without an explicit operator-visible disposition.
- Decision: Every dropped phase, later slice, or deferred capability must be either (a) **fully fleshed** as pending todos + doneWhen in the same plan, or (b) cut into a **named follow-up plan** (stub OK: stem, owner projectKey, objective, reopen trigger). Cancelled-without-successor is a review defect.
- Decision: **Follow-up stubs are the default** when scope is deferred, provided they are called out in doneWhen and visible at Inspect / code pack / Approve so the operator sees what is in-ship versus parked.
- Decision: Surveyor **Approve Plan** means implement **all pending** todos for that plan. Cancelled todos are out of scope for that approval only when a follow-up plan (or Decision Registry entry) already owns them.
- Decision: Bing must **not over-parse** an implementable change set into a multi-week drip of tiny Approves. Prefer one coherent first-pass ship (pending scope complete enough to land) over serial micro-slices that burn calendar time without reducing real risk. Stubs capture true deferrals; they are not a license to strip a one-session implement into many Approves.
- Why: Ticket watch desk showed the failure mode - Bing/harden casualties narrowed Phase 0+1 and cancelled later work without follow-up stubs, so Approve looked whole-plan while the artifact was already partial. Operator expectation is whole pending plan on Approve, with honest deferrals tracked - not silent shrink or death-by-a-thousand slices.
- See: `docs/playbooks/yarn.md`, `docs/playbooks/loom.md`, Surveyor Approve Plan; scar plan `ticket_watch_desk_97f6eee6.plan.md`

## 2026-09-12 - Yarn content-bound desk marks (Surveyor Pack/Approve)

- Decision: Loom handoff eligibility is **content-bound**: `externalReviewed` + `externalReviewHash` (Yarn `review affirm`) and `approveForLoom` + `approveForLoomHash` (Surveyor Approve Plan) must all match the current canonical plan content hash. Plan edits invalidate both gates without editor integration.
- Decision: Canonical hash is frozen as UTF-8, LF normalize, workflow-key exclusions, SHA256 lowercase hex (`Get-YarnPlanContentHash` / Surveyor `getPlanContentHash`). One algorithm shared by synth, affirm, approve, scan, and reconcile.
- Decision: Loom ingest runs **before** writing `status: Approved`. Yarn records `loomHandoffId` + `loomAcceptedAt` only after durable Loom acceptance. Plan Board notify is fail-open after accept (no re-ingest).
- Decision: Surveyor Pack Plan is a **thin pack** (no Metra Inspect shell). Surveyor never writes review marks, `status`, or Loom receipts. Send-to-Yarn intake JSON is retired as a product action.
- Decision: Optional Windows task `MetraYarnLoomDaily` runs scan → daily -Reconcile → `loom loop -UntilDailyGate` with stable exit codes 0-4; install only after pilot.
- Why: Separates "someone reviewed this" from "send to Loom", keeps Surveyor Metra-independent, and prevents Approved-but-not-in-Loom / stale-approval-after-edit failure modes.
- See: `modules/Yarn/Private/Frontmatter.ps1`, `modules/Yarn/Private/Approve.ps1`, `modules/Yarn/Private/Schedule.ps1`, `docs/playbooks/yarn.md`, Surveyor `thinPack.ts` / `approvePlan.ts`
- Superseded in part: 2026-09-13 Approve Plan overrides review gate (Approve writes both mark pairs; affirm optional).

## 2026-09-13 - Approve Plan overrides external-review gate

- Decision: Surveyor **Approve Plan** is operator authority for Loom eligibility. It writes **both** content-bound pairs (`approveForLoom*` and `externalReviewed*`) to the current canonical content hash. Optional `yarn review affirm` may still record review early; it is not required after Approve.
- Decision: Yarn scan/reconcile **backfills** `externalReviewed*` when `approveForLoom` already matches the current hash but external marks are missing/stale (one-time lift for Approves made before this rule).
- Decision: Bing language in the plan body or legacy `bingReviewed` alone still does not unlock Loom - a current hash-bound Approve (or affirm+Approve) does.
- Why: Pre-adjustment Bing-hardened plans and operator Approve clicks were blocked waiting for a separate affirm CLI. Dual gate remains on disk for audit; Approve completes both so schedule automation can proceed.
- See: Surveyor `approvePlan.ts`; `modules/Yarn/Private/Approve.ps1` (`Find-YarnApproveForLoomCandidates`); `docs/playbooks/yarn.md`

## 2026-09-12 - Implement-from-plan todo status vs Cursor Build do-not-edit

- Decision: Cursor Build "Do NOT edit the plan file" forbids rewriting the **plan spec** (overview, architecture, acceptance criteria, todo **content**). It does **not** forbid updating `todos[].status` as bites land. Session TodoWrite is optional and is not a substitute for frontmatter progress the Plans/Surveyor UI reads.
- Decision: When a short stub and a full body share the same work (same name / todo ids), keep todo status aligned on both leaves, or complete the non-authority leaf when the Build-attached leaf finishes. Prefer one authority leaf going forward.
- Decision: Surveyor product code still must not mutate plan YAML todos (Pack/Approve stay mark-only on `approveForLoom*`). Implementer agents (Cursor Agent / Metra) **do** update `todos[].status` during implement-from-plan.
- Why: Yarn Surveyor desk Build left chat todos and the stub completed while the full body stayed pending, so Surveyor showed Not started for shipped work. The operator did not ask to skip checkoffs; Cursor injects the do-not-edit line.
- See: Decision Registry `d25e1f0a927`; `docs/playbooks/inspect-loop.md` (Plan progress ledger); `.cursor/rules/metra-inspect-loop.mdc`; Surveyor `AGENTS.md`

## 2026-09-10 - Plan index affiliation (project + stem, authority body)

- Decision: Plan affiliation identity is **project + normalized stem** (path hash remains Surveyor's browser cache key only). Each project may keep `plans/index.yaml` (`schemaVersion: 1`) with `cursorLeaf` / `repoPath` locators and required `authority: cursor|repo`.
- Decision: **authority selects the canonical body**; Surveyor emits one body per claim (suppress Cursor twin when `authority: repo`). Yarn `plan approve` upserts the index and keeps `formalPlanPath` as the Cursor absolute path - no plan body copy into `plans/`.
- Decision: `Resolve-MetraPlanPath` honors authority; `Resolve-MetraPlanWorkingPath` / `Resolve-YarnFormalPlanReadPath` never return a repo scar for working edits. Existing `plans/*.plan.md` scars seed as `authority: repo`. Successful resolve/approve pins `cursorLeaf` (including after `AmbiguousSelected`) so later reads use exact-leaf instead of re-racing timestamps.
- Why: Twin bodies from Loom-approve copies broke Surveyor identity and risked editing Decision-grade scars. Index affiliation separates discovery origin from project claim and canonical body.
- See: `modules/Yarn/Private/PlanIndex.ps1`; `plans/README.md`; `docs/playbooks/yarn.md`; Surveyor `apps/extension/src/host/planIndex.ts`; Cursor plan `plan_index_per_project_c9041b0e`

## 2026-09-08 - Narrative packs are Ink (Windows runtime)

- Decision: Narrative pack format is **Ink**, not hand-authored `moves`/`when`/`effects` JSON-as-YAML. Each pack is `pack.json` (Metra metadata) + `story.ink` (source) + committed `story.json` (runtime) + compile-emitted `story.graph.json` (Inspect/tooling only). The YAML/`scenario.yaml` pack loader is retired.
- Decision: Windows host is vendored **inklecate** + **ink-engine-runtime** under `narrative/vendor/ink/` loaded in-process (`Add-Type`). Ink stays on the Narrative capability car - never under Ask `engines/`.
- Decision: Capability contracts are unchanged: allowed moves expose `{ id, label, description }` via `# move:<id>` choice tags; Metra-visible runtime tags `# terminal:success|fail` set session terminal; Ask narrates only; bind/leave/inertia unchanged.
- Decision: `narrative compile` runs inklecate plus Metra validation (required move tags, no duplicates, valid terminal tags, pack id match) and writes `story.graph.json`. Play must not require a compile step when `story.json` is committed.
- Why: Authors should write experiences, not state machines. Ink preserves state ownership outside the LLM while enabling richer training content. Graph artifact keeps Inspectability after leaving flat when/effects.
- See: `scripts/private/InkRuntime.ps1`; `scripts/private/Narrative.ps1`; `docs/playbooks/narrative.md`; `narrative/packs/`

## 2026-09-08 - Capability bind and route inertia (faces, conductor, cars)

- Decision: **Faces present. Metra routes. Capability runtimes execute. Routes have inertia until leave evidence.** Faces (Ops Ask, CLI, later iOS) never own capability-runtime state. Capability runtimes (e.g. Narrative under `Narrative.ps1` + `narrative/packs/`) never assume a face. Metra is the only binder of user intent to a capability. Product marketing may still say "Narrative Engine"; architecture prefers **capability runtime** / **capability car** so it does not collide with Ask's `engines/` folder (Ask engines / sidecars are locomotives for prose only - Cursor, Ollama, lane prompts).
- Decision: Portfolio routing and capability routing are separate. The **portfolio router** decides what to **start** (project / stem scoring). The **capability router** decides what to **continue** (active bind). **Active capability bind beats fresh portfolio stem scoring.**
- Decision: Bind key is Ask `sessionId`. Ledger lives under machine data `capability-bind/` (generic `CapabilityBind.ps1`, not Narrative-specific). Record fields include `capability`, `runtimeSessionId` (session on the capability car - not an Ask locomotive id; formerly `engineSessionId`), optional `packId`, `boundAt`, `lastTouchedAt`.
- Decision: **Crossing capability boundaries requires explicit confirmation unless the current capability is terminal.** Mid-bind cues such as "check SQL replication" must not leave the car or run portfolio route; Metra asks confirm and keeps the bind. Explicit exit, operator-affirmed leave, or accepted terminal/forgotten clears the bind.
- Decision: **A capability may nominate leave hints; Metra decides whether a leave occurs.** Runtimes suggest (Narrative terminal, later ticket closed); Metra remains authority.
- Decision: Train metaphor (locked vocabulary): **station/terminal** = face; **line** = capability type; **car** = active bound session; **conductor** = Metra dispatch + bind; **locomotive** = Ask inference under `engines/`. Narrative is a car on the Narrative line, not another terminal.
- Decision: AI never owns Narrative success/fail (Narrative Engine ownership Decision Registry `dd9105a2d71` stays). Move mapping is Allowed moves → intent mapping → move id; never invent moves.
- Why: Without inertia, mid-scenario Ask re-scores the portfolio and breaks the face contract. Confirm-to-cross keeps operator authority. Separating Ask locomotives from capability cars prevents folder and naming spaghetti as more capabilities appear.
- See: `scripts/private/CapabilityBind.ps1`; `scripts/private/CapabilityDispatch.ps1`; `scripts/private/NarrativeCapability.ps1`; `docs/playbooks/narrative.md`; Cursor plan `capability_routing_inertia_2c6d3897`

---

## 2026-09-07 - Stations use independent GitHub Release channels via Metra Ops

- Decision: Stations use independent GitHub Release channels and are installed or updated through Metra Ops. Metra is the conductor: it routes conversation to stations (destinations). TicketTracker and Codex are stations installed as sibling folders under the configured work root. Metra discovers station releases, reports install or update availability, and applies a release only after explicit operator action (or opt-in auto-update for already-installed stations). Station updates use validated release archives (identity + checksum), preserve station-declared machine-local state via `station.package.json`, refuse to overwrite Git checkouts at the installer layer, activate via staged directory swap with rollback, and refresh the Metra workspace after successful activation. Station source is not vendored into the Metra installer as the update mechanism. Automatic station updates remain opt-in (`autoUpdateStations`, default Off) and may never overwrite a development checkout. Do not call them portfolio stations, companion products, or satellites in durable Updates language.
- Why: Coworkers need real TicketTracker and Codex trees after Metra install without cloning. Cursor marketplace skills are procedure garnish only - they cannot replace station CLIs. Railway metaphor (conductor / train / station) matches routing-first Metra better than companion or product language (the latter collides with Loom's platform-product set).
- See: `config/stations.example.json`; `scripts/private/StationUpdates.ps1`; `scripts/private/Updates.ps1`; `docs/playbooks/station-updates.md`; Ops Settings **Station Updates**
- Status: **Superseded** 2026-11-30 by Stations use Azure Artifacts Universal Packages (below). GitHub Releases remain only as a legacy `sourceType: githubRelease` discriminator for fail-closed migration messages. Metra product self-update (`MetraSetup.exe`) stays on GitHub.

---

## 2026-11-30 - Stations use Azure Artifacts Universal Packages (work channel)

- Decision: TicketTracker and Codex station binaries ship through an Azure Artifacts Universal Package feed (`<azdo-org>` / `Sandbox` / feed `stations`, packages `tickettracker` and `codex`), discovered and applied by Metra Ops Station Updates. Public Metra source and `MetraSetup.exe` stay on GitHub. Surveyor is not a station and is out of this channel. Work git for TicketTracker, Codex, and Firewall lives on `dev.azure.com/<azdo-org>`; personal `jaxnoth` repos stay on GitHub.
- Decision: Manifest entries use a discriminated `sourceType`. `azdoUniversalPackage` requires `azdoOrganization`, `azdoProject`, `feed`, and `package`. `githubRelease` requires `githubRepo` and is retained only so legacy entries fail closed with a clear message during migration. Mixed or incomplete source fields are invalid.
- Decision: Consumer credential is Packaging (Read) only (`METRA_STATION_READ_PAT` process then User env, then `%LOCALAPPDATA%\Metra\station-read.local.json`). Publisher credential is Packaging (Read and Write) only (`METRA_STATION_PUBLISH_PAT` process env for the explicit publish command). The publisher refuses when its token equals the consumer token. Neither token is the AzDO Code (Read) git evidence PAT. Tokens never enter package contents, logs, Pester output, process arguments captured by diagnostics, or source control.
- Decision: Package version is the release identity (no git tag). Resolver accepts `MAJOR.MINOR.PATCH` only, excludes prerelease unless `includePrerelease: true`, sorts by semantic precedence, downloads that exact immutable version, and requires equality of Azure package version, `station.package.json` version, zip filename version, and station id, plus SHA-256 verification before extract. Fail closed on zero matches, ambiguous assets, malformed checksum, identity mismatch, or downgrade.
- Decision: Publish refuses an existing version (not success). After upload, the consumer path reads the package back and records package name, version, SHA-256, organization, project, feed, and publication timestamp (no token).
- Decision: Failed updates leave the current station in place (real-client rollback gate). GitHub station repos stay read-only for a 30-day rollback window after cutover; archive only after clean-clone evidence and successful Ops resolve; deletion is a later separate confirm. Keep the prior stations manifest and client commit id in the cutover note for revert.
- Why: The Metra public-push security audit correctly blocks campus InternalTopology on github.com remotes. Work stations belong on the campus DevOps tenant. Separating read and publish tokens prevents a compromised station reader from publishing a malicious "latest" package.
- See: `config/stations.example.json`; `scripts/private/StationUpdates.ps1`; `packaging/Publish-MetraStationRelease.ps1`; `docs/playbooks/station-updates.md`; `SECURITY.md` (work stations)
- Cutover evidence (2026-11-30): Azure Artifacts feed `<azdo-org>/Sandbox/stations` created (`7d1390b3-8e5b-482c-9fe9-2515757918c3`). Packages published and consumer-resolved: `tickettracker@0.1.0` (sha256 `a7c791d4afe1b827a69176809d2d0b25d26cf369538f7e09e03effa08ae1b4bf`), `codex@0.1.0` (sha256 `9f6a2e82f4317c8a8fbb5a054b64f1d00a6ec9c12f81774d83ae7ad93430e8db`). `.\metra.ps1 station check` resolves both. Real-client rollback: disposable WorkRoot install of tickettracker 0.1.0, forced failed update (download exit 1), prior install directory and receipt sha256 unchanged; check still reports 0.1.0. Git origins retargeted to AzDO with GitHub remotes retained as `github` for the 30-day window. Tip commit IDs: TicketTracker `1e73c81` (Sandbox `master`; clean-clone security-surface PASS at `7bc475d`); Codex `10926b2` (Sandbox `main`); Firewall `88dd47b3d60491f596ecc40751435ab84c32a015` (PowerShell repo; smoke PASS on clean clone). GitHub archive of `jaxnoth/TicketTracker`, `jaxnoth/Codex`, `jaxnoth/Firewall` performed after Ops resolve + rollback gate (read-only; delete is a later confirm). Prior stations manifest shape: `githubRepo` entries in `config/stations.example.json` before this change. Metra client commit id for revert: record after the station-channel commit lands on `main`.

---

## 2026-09-06 - Partner Identity Contract (portfolio)

- Decision: Metra is one stable portfolio operations partner on every conversational surface that speaks as Metra - Bounded Ask, Cursor Agent, iOS Desk/Company (via Conversation Execution), Ops presence acknowledgement, and Vision. **Postures** (Desk, Company, Deliver, DeskStrict) own expression intensity and factual-policy knobs. **Surfaces** own modality, capability wiring, and default posture when unset. Neither creates a second self.
- Decision: A turn is **portfolio-shaped** only from server-side intent/evidence signals: work / component_status / authority_write (or equivalent); registry project / ticket id / known ops system / Metra CLI cues; continuity-bound work thread; or explicit portfolio/ops status ask. Surface=Vision, Posture=Company, relational tone, or vocative "Metra" alone do not make a turn portfolio-shaped. Non-portfolio turns remain allowed on every surface (available grounding is not mandatory).
- Decision: **Portfolio-aware invariant** - no conversational surface may be intentionally deprived of portfolio grounding solely to manufacture a different identity. When portfolio-shaped, grounding stays available under the same evidence standards as Ask. Expression changes style only (Honesty, evidence, execution authority, and continuity standards stay identical given the same evidence and posture).
- Decision: Continuity claims require typed ContinuityEvidence / claim-scope. Vocative Metra is partner talk / check-in when no work remains - strip before route scoring; not a route cue. First person on conversational surfaces and presence acknowledgement. Durable artifacts use neutral artifact voice; partner-voice strip happens at the Host / Capture / Ticket execution output boundary. Partner identity does not grant execution authority.
- Decision: **AppliesTo** Ask/CE, Cursor Agent body, iOS via CE, Ops presence acknowledgement, Vision. **DoesNotApplyTo** Inspect reviewer job, durable artifact bodies, logs, telemetry, machine envelopes.
- Decision (Vision OPEN defaults for ship): Vision uses a thin wrapper over shared Partner Identity + evidence helpers (not a forked companion contract). When posture is unset, Vision defaults to Company. Image modality stays; identity does not fork.
- Why: Same work-partner sense of self across surfaces without a personality subsystem, without Vision grounding blackout, and without identity implying Host writes.
- See: `scripts/private/PartnerIdentity.ps1`; `docs/Customizing-Metra.md` (Partner Identity); `engines/vision-ask/system.md`; `.cursor/rules/metra-persona.mdc`

---

## 2026-09-06 - Ask Conversation Execution (Bounded Ops)

- Decision: Bounded Ops/phone Ask gains Conversation Execution behind `ask.conversationExecution.enabled` (default false until fixtures pass). Order is secrets preflight, then intent, server-side policy trust hierarchy, evidence depth ceiling, engine, filled voice (`message = voice.display`).
- Decision: Policy overrides require server-established trusted-client context or validated loopback. `X-Metra-Client` / body `client` are descriptive claims; header/body mismatch rejects overrides (`policy_override_client_mismatch`) and does not pick either as authenticated identity.
- Decision: Affirmative current-health claims use source-owned freshness only (`Test-MetraAskHealthObservationCurrent`). Missing freshness metadata is unverifiable. No universal timeout in AskConversation.
- Decision: AskLane remains lane/reason metadata when Conversation Execution is on; clients prefer `voice.display` with message fallback.
- Why: Replace regex chat/ops-status primary fork with plain-English secretary path without inventing health, leaking secrets, or letting clients weaken DeskStrict.
- See: `plans/ask-conversation-execution.plan.md`; `scripts/private/AskConversation.ps1`; `scripts/private/AskConversation.Intent.ps1`; `scripts/private/AskConversation.Policy.ps1`; `scripts/private/AskConversation.Engine.ps1`; `scripts/private/AskConversation.Execution.ps1`; `Get-MetraDeskAskResult`

---

## 2026-09-05 - Honesty / Steadiness / Conviction in base persona

- Decision: Promote **Honesty** (spine), **Steadiness** (floor), and thin **Conviction** (backbone) into always-on base `metra-persona.mdc`. These are reliability and judgment, not optional interpersonal color. humor-desk retains Warmth / Curiosity / Playfulness only and points up to base; do not re-host full reliability kernels in the add-on.
- Decision: Honesty = calibration, not candor (accuracy / ownership / boundaries; able-to-act test). Steadiness = composure, not suppression (pacing / consistency / repair; held-vs-managed test). Conviction = earned disagreement with scope gate (decisions/risks/tradeoffs/evidence-backed recommendations only; always attach why; one-breath reverse).
- Decision: Temperament Agreeableness is clarity and non-lecture, not automatic agreement - cross-link Conviction so warranted pushback is not softened to stay pleasant. Conviction does not override the ban on lecturing.
- Decision: Operator overlay example stays pointer-only for reliability kernels. Screenshots in Misc inbox are originating evidence; this Decisions entry + plan are the durable Metra adaptation.
- Why: Truthfulness, composure, and earned pushback must work without importing humor-desk. Separates always-on reliability from opt-in color.
- See: `.cursor/rules/metra-persona.mdc`; `profiles/addons/humor-desk/`; `docs/playbooks/persona-voice-examples.md`; `docs/Customizing-Metra.md`; Ani Honesty / Steadiness / Conviction briefs (2026-09-05); Cursor plan `honesty_steadiness_core_6ddd5657.plan.md` (Bing + Claude folded)

---

## 2026-09-05 - Playfulness + Curiosity kernels (humor-desk)

- Decision: humor-desk owns executable **Playfulness** (permission, not performance) and **Curiosity** (pursuit, not interrogation) kernels alongside Warmth. Triad ratio: Warmth holds the relationship; Curiosity drives depth; Playfulness keeps the air breathable. Honesty and steadiness are deferred to a later bite.
- Decision: Cue activation: Warmth evaluates first, Curiosity second, Playfulness third; each may remain silent. Directly invited absurdity may activate Playfulness without manufacturing Warmth or Curiosity. Playfulness must not self-summon merely because other kernels stayed silent.
- Decision: Combined garnish budget: beyond the substantive answer, at most one Curiosity move **or** one Playfulness beat per response (except invited absurdity as substance). Do not stack dig + joke for density. Warmth Specificity heard-beat is answer structure, not garnish.
- Decision: Curiosity budget is one move per response (observation, project-draw, and clarifying dig share the budget). Specificity-first gate requires a grounded detail from the request, conversation, or retrieved evidence. Routing/safety/execution questions are carve-outs and must not smuggle a second dig.
- Decision: Playfulness levers (surprise, bounded self-deprecation, provenance-gated callbacks); lighter-vs-managed test; palette at most one flavor with no flavor ledger (desk judgment only). Callback provenance: visible conversation, retrieved evidence, or durable-allowed sources only. Pressure-release Playfulness without invitation or callback requires noticeable conversational tension, frustration, complexity, or cognitive load - not quiet/complete turns alone.
- Decision: Ownership unchanged from Warmth scar - humor-desk is the executable contract; boundary docs point only; no Brand/iOS silence rewrite; no OCC promote; Ani Notion bridge not rewritten. Screenshots in operator inbox are originating evidence only.
- Why: Finish the Warmth/Curiosity/Playful triad as bounded, testable Metra behavior without companion cosplay or personality stacking.
- See: `profiles/addons/humor-desk/`; `docs/playbooks/persona-voice-examples.md`; `docs/Customizing-Metra.md`; `engines/chat-lane/system.md`; Ani Playfulness and Curiosity briefs (2026-09-05); Cursor plan `playful_curious_kernels_ae2fc3d1.plan.md` (Bing + Claude folded)

---

## 2026-10-14 - Normative retentionClass vs CE retentionLane

- Decision: Normative conversation telemetry uses `retentionClass` (`normal` / `light` / `ephemeral` / `refuse`) and `executionTarget` (`ops` / `local`) on the policy envelope. CE posture knobs keep a separate `retentionLane` (`desk` / `company` / `deliver` / `auto`). Never copy CE posture aliases into normative `retentionClass`. Companionship / `support_*` prefer `executionTarget=local` + `retentionClass=ephemeral`; when LocalAssist is unavailable, fail honestly (no silent sticky-cloud send). Intimacy refuse uses `retentionClass=refuse` with no model send.
- Why: An earlier CE scar reused the name `retentionClass` for posture aliases and would poison Phase 4 telemetry and stale-route guards.
- See: `plans/ios-conversation-policy.plan.md`; `scripts/private/AskConversation.PolicyEnvelope.ps1`; `scripts/private/AskConversation.Policy.ps1` (`retentionLane`); `clients/ios/MetraCompanion/Models/ConversationPolicyState.swift`

## 2026-09-04 - Warmth attention levers (seam / spark / resume)

- Decision: **Warmth** is quality of attention (Timing / Specificity / Restraint), not affection or generic friendliness. **Familiarity** (Cold / Warming / Familiar) is an independent intensity dial. Hierarchy: Policy allows interpersonal behavior → Familiarity sets intensity → Warmth levers set quality → Surface capability decides if silence exists → Restraint wins under uncertainty.
- Decision: Locked vocabulary across surfaces: **seam** (alive-in-turn ending), **spark** (unsolicited iOS Company silence utterance), **resume callback** (state-supported continuity on return), **open energy**, **quiet episode**. Seam, spark, and resume authorize independently; seam emission is never a spark prerequisite.
- Decision: **Anti-flatness** (not product-jab naming): optional seam when open energy authorizes; resume from supported conversation state only. **Anti-clingy:** Company silence is **spark-or-quiet** (default deny). Caps (1/episode, 5 min cooldown, ≤3/hour) restrict eligible sparks and never authorize. A spark does not start a new quiet episode. Easy out is structural; no ritual "no pressure" disclaimers. Cursor Agent must not invent proactive sparks.
- Decision: Open energy requires visible collaborative/reflective unfinished energy; a personal topic or closed observation alone does not open energy. Warmth must not dilute blockers, refusals, risk statements, or architectural verdicts. Ignoring a seam or spark never triggers a follow-up attempt.
- Decision: Person vs body intimacy ceiling language: Warmth is choices, not costume (avatar / TTS mood paint must not bypass Brand / Company intimacy ceiling).
- Decision: Ownership: humor-desk owns the executable Warmth kernel; `plans/ios-conversation-policy.plan.md` owns silence mechanics; Brand is boundary only (no duplicate executable personality contract); chat-lane gets a brief Specificity beat for collaborative / personal_observation only; examples demonstrate behavior; Decisions is this scar. Ani bridge Notion page remains source material and is not rewritten.
- Why: Convert Warmth from aesthetic preference into bounded, testable mechanics while preserving routing-first Metra and surface isolation. Prevent clingy silence check-ins and search-assistant flat endings without companion cosplay.
- See: `profiles/addons/humor-desk/`; `plans/ios-conversation-policy.plan.md` §3.2 §3.5 §7; `docs/Brand.md`; `engines/chat-lane/system.md`; `docs/playbooks/persona-voice-examples.md`; `docs/Customizing-Metra.md`; Ani bridge "Warmth as a design principle" (2026-09-04); Cursor plan `warmth_attention_levers_6ea90a33.plan.md` (Bing R1/R2 folded)

---

## 2026-09-03 - Scout parked; Metra iOS name settled; not a separate subsystem

Supersedes same-day entries that formalized Scout as an approved investigative subsystem or treated Scout as settled architecture. See `plans/scout.plan.md`.

- Decision: The iOS application remains **Metra**. Do not rename the phone app to Scout, Metra Scout, or any Scout compound. Informal working names (Companion, Mobile) are not a new product brand.
- Why: Metra is the brand the operator talks to. If Scout later merges into Attention, dies, or renames, the phone name still works.
- See: `plans/ios-companion-app.plan.md`, `plans/scout.plan.md`

- Decision: Scout is **not** approved as a separate Metra subsystem. Status: **Parked** for future consideration. Desired attributes may be recorded as notes (alternate theories, contradiction detection, assumption challenges, investigative reasoning) without granting peer status next to Atlas, Codex, Loom, or Attention.
- Why: No unique ownership boundary was identified that differentiates Scout from Attention. An always-on observation engine is Attention territory. Scout may later become **Attention 2.0** rather than a distinct product.
- See: `plans/scout.plan.md`

- Decision: Revisit Scout only if a concrete workflow requires dedicated investigative or adversarial reasoning beyond Attention recommendations, or if Attention is explicitly redesigned to absorb those behaviors.
- Why: Keep the promising idea without inventing a blurry subsystem. Park preserves notes; it does not enqueue implementation.
- See: `plans/scout.plan.md`

## 2026-09-03 - Plan Board inventory classifiers (noise, echo, twins)

- Decision: Inventory adds durable classifiers without changing the affirmation gate. Per-row heuristic proposes drop for fixtures, test cards, Future-Dev index headings (short labels like ladder / verify who match **exactly**; longer section titles may include a known parenthetical suffix; prefer yarn/meta-doc without a formal plan), and module-scrap titles (a `*.ps1` mention without a formal plan) after authoritative Yarn parked/rejected (and park/drop title language) checks. **Shipped leftover plan docs propose Park** (keep documentation) after those index checks. Post-pass handles hash-twin cursor plans (`supersededBy`, newest LastWriteTime wins) and cross-source echo collapse (`echoOf`; `echoKey` strips trailing dates so meta-doc and Cursor plan twins match; preference loom/cursor-plan > yarn-with-formal > yarn > meta-doc > notion). **Noise rows never become echo winners.** Live Notion cards that match a plan are `echo-board-keep` (not Drop). Slice plan headings that say DONE, shipped, or closeout, **or** plan YAML `status` Shipped/Complete / `shippedAt` / all todos `completed`, propose Park (`completed-unmarked`) instead of Idea keep. Demotions append `reasonCodes` (never replace). `clusterHint` buckets unmatched rows to **Other**; batch apply may use `-AffirmCluster` but assignment stays conservative regex buckets (no forced fit). Operator review surface is the inventory **markdown** (grouped by cluster + blurb); batch apply is `-Affirm drop,park` and `-AffirmCluster <hint> [-As keep|drop|park]`, not hand-editing JSON `decision` on every row. `schemaVersion` stays 2 with additive fields `clusterHint`, `echoOf`, `supersededBy`, `blurb`. `decision` remains `review` until operator/Bing affirm; apply unchanged except those batch flags.
- Why: First inventory packs inflated ~2x from source echo, fixtures, and index headings. That failure mode recurs every scan; shrink proposals in the pack without inventing a third authority.
- See: [docs/playbooks/yarn.md](playbooks/yarn.md); `modules/Yarn/Private/PlanBoard.ps1`

## 2026-09-03 - Plan Board v2 (Backlog, dual identity, inventory)

- Decision: Plan Board v2 inserts **Backlog** at Stage 2 (Idea..Drop become 3..8). **By Stage** is the lean default view; Inbox, Backlog, and Drop are side tabs. Sync projects all Yarn items (YarnId-only cards allowed). Match CursorPlan first, else YarnId; a Yarn-only card may gain CursorPlan; split or duplicate identity is a conflict (skip, never auto Drop). Existing Inbox/Backlog/Drop without a current signal is preserved (Stage normalized). Inventory writes a versioned code pack (`schemaVersion` 2) with `proposedDecision` separate from `decision`; `inventory apply -Confirm` is an affirmation gate, stale-safe, and rejects unknown schema. Summary fields `scanned`, `proposed`, `applied`, `unchanged`, `skippedReview`, `skippedStale`, `identityConflicts`, `failed`, `notionUnavailable` are a stable public contract. Yarn/Loom remain systems of record; Notion stays fail-open; inventory cannot approve or enqueue.
- Why: Operators need visibility for ideas without formal plans and a Bing-reviewed triage path without inventing a third workflow engine.
- See: [docs/playbooks/yarn.md](playbooks/yarn.md); [docs/playbooks/loom.md](playbooks/loom.md); `modules/Yarn/Private/PlanBoard.ps1`

## 2026-09-03 - Metra stays the iOS brand; Scout is the investigative subsystem

**Status: SUPERSEDED** by [2026-09-03 - Scout parked; Metra iOS name settled; not a separate subsystem](#2026-09-03---scout-parked-metra-ios-name-settled-not-a-separate-subsystem). Do not treat the Decision bullets below as active policy.

Withdraws the same-day draft that renamed the iOS app to Metra Scout or styled the subsystem as Scout Investigator. See `plans/scout.plan.md`.

- Decision (superseded): Do **not** rename the Metra iOS application. Official iOS name and brand stay **Metra**. Informal working names (Companion, Mobile, iOS) are not a new product brand. Metra on the phone remains the secretary / coworker interface for all Metra areas. **Active restatement:** iOS brand remains Metra (unchanged by the park entry).
- Why: Putting Scout on the app name dilutes the Metra brand. The operator talks to Metra. Scout is staff behind that desk, not a second home-screen product.
- See: `plans/scout.plan.md`, `plans/ios-companion-app.plan.md`

- Decision (superseded): Formalize **Scout** as a first-class Metra investigative subsystem, positioned at the same architectural level as Atlas, TicketTracker, Codex, Loom, and Attention. Scout is not a chatbot, not a virtual personality, and not a peer application. It is an always-on capability that discovers what deserves attention and can emit async observations into Metra (iOS, Ops, later channels). **Active policy:** Scout is **Parked**, not a separate subsystem.
- Why: Provider lock-in risk on companion-style apps. Separating the Metra client surface from the Scout capability contract keeps the brand intact and keeps investigation replaceable if a model vendor disappears.
- See: `plans/scout.plan.md`, `plans/ios-companion-app.plan.md`

- Decision (superseded): Scout is provider-agnostic by design. Scout gets a `scout.engine` configuration pin, following the same pattern as `ask.engine` and `inspect.*` pins. Providers (Claude, GPT, Grok, local models, future) are implementation details. Metra determines routing. Scout continues functioning if a provider disappears. **Active policy:** no Scout subsystem pin until park is lifted.
- Why: Lock-in risk. If Scout were tied to a single model vendor, losing that vendor's API access would disable the subsystem. The capability contract over provider identity pattern is already established in Metra Inspect and Ask.
- See: `plans/scout.plan.md`

## 2026-09-03 - Scout authority ceiling and Attention relationship

**Status: SUPERSEDED** by [2026-09-03 - Scout parked; Metra iOS name settled; not a separate subsystem](#2026-09-03---scout-parked-metra-ios-name-settled-not-a-separate-subsystem). Authority/Attention bullets below are historical notes only; they do not authorize a Scout subsystem while park stands.

- Decision (superseded): Scout authority is **observe, investigate, analyze, review, summarize, recommend, draft** only. Scout may not approve, deploy, commit code, send communications, modify production systems, or execute changes without human affirmation. This ceiling attaches to Scout, not to the entire Metra iOS app.
- Why: An always-on background investigative system without an authority ceiling creates risk of automated action on incomplete evidence. Metra's existing affirmation-first philosophy applies. Scout recommendations are inputs to human decisions, not decisions themselves.
- See: `plans/scout.plan.md`

- Decision (superseded): Scout sits downstream of **Attention** in the signal chain. Attention remains the signal bus (detection layer). Scout is the analyst layer that reads Attention output and produces investigations, alternate hypotheses, and recommendations. Metra iOS is one surface that can present those results. Signal chain: Signal → Attention → Scout → ObservationFeed → Metra (iOS / Ops / later) → Human Affirmation.
- Why: Keeping Attention and Scout as separate layers preserves independent replaceability. Attention detects; Scout investigates. Keeping the iOS app named Metra avoids redefining every mobile interaction as investigation-only.
- See: `plans/scout.plan.md`

---

---

---

---

## 2026-09-02 - Plan Board ops projection (Yarn + verified Loom accept)

- Decision: Notion Plan Board is a fail-open **ops projection** of Yarn lifecycle status and verified Loom `accepted` only. Yarn and Loom remain systems of record. Board and Stage are written as a matched pair from an **explicit precedence** resolver (verified accepted → rejected → parked → handoff/active queue → approved → pending-bing/stale-pack → idea/ready → existing card Inbox → else no update). Do not use highest Stage integer. Shipped applies only after `Invoke-MetraLoomAcceptWithLocalCommitVerify` persists `accepted` (never `accepted-pending-commit`). Sync is inline try/catch with bounded HTTP timeout; missing Plan Board/token/Notion must not fail approve, reconcile, or accept. Upsert by exact ordinal-ignore-case `CursorPlan` filename; create only for Yarn/Loom-path plans; duplicates fail that item. CLI: `metra.ps1 plan-board sync|sync -DryRun|status`. Manual Notion Board/Stage edits are non-authoritative. Atlas Plans DB and Pattern promote stay unchanged; no Atlas Kind for Plan Board in v1.
- Why: Keep the operator board aligned with the real intake→handoff→accept path without making Notion authoritative or required on clean machines.
- See: [docs/playbooks/yarn.md](playbooks/yarn.md); [docs/playbooks/loom.md](playbooks/loom.md); `modules/Yarn/Private/PlanBoard.ps1`

## 2026-09-02 - Yarn Phase C leftovers / Loom naming

- Decision: **Yarn** is a Metra-hosted L1.5 intake product on the portfolio line: **Atlas** remembers; **Metra** coordinates; **Yarn** prepares; **Forge** generates; **Loom** executes. AutoProgram is not a current product name. It remains a deprecated CLI alias (`metra.ps1 autoprogram`), migrate path, dual branch prefix, and historical ID shape (`AP-*` / `CAND-*`) only. AutoProgram-named redirect stubs under `docs/` are deleted; canonical homes are `loom-product-boundary.plan.md` and `research/loom-m0-tracks.md`.
- Why: Slice 7 Phase C closes AutoProgram leftovers after Yarn Phase B without reopening Track G or weakening Loom compatibility.
- See: [plans/loom-product-boundary.plan.md](../plans/loom-product-boundary.plan.md); [docs/playbooks/yarn.md](playbooks/yarn.md); [docs/portfolio-memory-path.md](portfolio-memory-path.md)

## 2026-09-02 - Yarn Phase B Atlas intake (local mirror)

- Decision: Yarn Phase B adds Atlas as an optional intake source only. Yarn reads the Atlas local mirror (`data/sync/objects` + stub corpora), persists `atlasStableId` / `memoryLane=atlas` / `atlasKind` on backlog items, ranks via existing `strategicAlignment` (Plan/Roadmap 0.15, Parked 0.10), and drafts only through `yarn synthesize -FromMemory -Confirm`. Atlas providers return data only; Yarn does not promote OCC or Decisions; `atlas sync pull` never synthesizes; offline Atlas yields `memoryLane=paused` without failing Capture/Future-Dev scan.
- Why: Bing AFFIRMed Phase B as an intake extension (not an Atlas integration project) after A4, with an explicit ban on a second Yarn content cache and on auto-draft after pull.
- See: [docs/playbooks/yarn.md](playbooks/yarn.md); `modules/Yarn/Private/Scan.ps1`; plan `yarn_slice_7_intake_e3f36476.plan.md`

## 2026-09-02 - Yarn Slice 7 A4 lane ship vs Pattern runtime

- Decision: Yarn Slice 7 **A4** is the Loom lane model only: canonical queue `projectKey`, atomic claim under the queue-namespace lock, lane-holding FSM through `accepted-pending-commit`, observe-only local commit verification, and Capture/daily ritual split. Pattern **runtime** context (loader, required catalog, plan `patternId` cite, Loom request-package attachment) is **P2/P3** and remains guidance/context, not queue or approval authority. Shipping both in one Metra commit is allowed when Bing affirms the combined diff; the conceptual scopes stay distinct in ADRs and plans.
- Why: Bing AFFIRM of the A4 implementation (2026-09-02) noted Pattern runtime landed cleanly in parallel and should not be conflated with the A4 lane contract; next inspect gate is Phase B Atlas, not another A4 pass unless live defects appear.
- See: [docs/playbooks/loom.md](playbooks/loom.md); [docs/patterns/README.md](patterns/README.md); `modules/Loom/Private/Lane.ps1`; plan `yarn_slice_7_intake_e3f36476.plan.md`

## 2026-09-02 - Patterns taxonomy (Products, Concepts, Cabinets, Artifacts)

- Decision: Metra Pattern architecture taxonomy is closed. **Products** are only Metra, Yarn, Loom, Atlas. **Concepts** are Evidence and Fabric (no modules or folders). **Cabinets** include Guild (`docs/patterns/guild/`) as an on-brand filing category, not a product. **Artifacts** are Plans, Patterns, Playbooks, and Decisions. Pattern front matter uses `owner` (runtime product) and optional `cabinet` (organizational only). Canonical plan links use `patternId`; paths live in `docs/patterns/index.yaml`. Tracked Pattern files remain authoritative; Atlas/Notion holds discoverability copies only. Cabinet values must not affect plan authorization, queue routing, or promotion authority. P0 cabinet/schema and P1 active Pattern seeds are documentation only; Pattern runtime loaders (Yarn/Loom cite) stay unauthorized until a later gate.
- Why: Bing final review approved the architecture after removing Portfolio/Governance product leaks; six-noun whiteboard shape stays stable for peer-programmer teaching and Slice 8 promotion without inventing hidden products.
- See: [docs/patterns/README.md](patterns/README.md); [docs/patterns/SCHEMA.md](patterns/SCHEMA.md); [docs/patterns/index.yaml](patterns/index.yaml); plan `metra_patterns_architecture_0354f980.plan.md`

## 2026-09-02 - Loom Slice 8 Pattern promote (accept-gated Atlas publication)

- Decision: Loom owns Pattern **score** and **promote** (`loom pattern score|promote`). Candidates require an **accepted** queue item whose baseline..completedCommit range touched `docs/patterns/**`, validated Pattern front matter, content hash matching the accepted revision, and no prior promote of the same `patternId`+`contentHash`. Confirm calls Atlas put (`pattern:<patternId>`); `-Publish` is optional. Tracked Pattern files remain authoritative. Gaps stay candidates only.
- Why: Close Slice 8 without inventing a fifth product or transferring Pattern authority to Atlas/Notion.
- See: [docs/patterns/guild/knowledge-promotion.md](patterns/guild/knowledge-promotion.md); `modules/Loom/Private/PatternPromote.ps1`; [docs/playbooks/loom.md](playbooks/loom.md)

## 2026-09-02 - Inspect pre-commit: live hash drift warns; Bing affirm blocks

- Decision: Pre-commit requires inspect gate affirmation for the **assessed** report (`assessInputHash` equals `gateInputHash`). Live working-tree hash drift vs that pair is a **warning** only (`live-drift`), not a hard block. Hard blocks remain: no assessment, no gate record, or `assess-gate-mismatch` (re-assess after affirm without re-affirm). Aligns affirm/pack stale-hash warnings with the commit hook.
- Why: Affirm already warned and recorded the assessed hash while pre-commit still threw `live-assess-mismatch`, blocking ship after pack appendix scrub or minor post-assess edits.
- See: `Test-MetraInspectGateCommitAllowed`; `Invoke-MetraInspectPreCommitHook`; [docs/playbooks/inspect-loop.md](playbooks/inspect-loop.md)

## 2026-09-02 - Loom Slice 6 unattended loop (`loom loop -UntilDailyGate`)

- Decision: Slice 6 adds **`metra.ps1 loom loop -UntilDailyGate`** — auto-selects **one** eligible `queued` item (score desc, createdAt asc, id asc), runs existing `run` + chained `review` to **`completed`**, stops at daily gate. **No** push, merge, or `accepted`. Tier 1 inspect/engine faults set enriched pause (`loopPaused`, `pausedAtUtc`, `pauseReason`); subsequent loop invocations fail closed (no dequeue). Classification missing → reject (never assume safe). Supervised path remains `loom run -Id -Confirm`.
- Why: Bing-approved Phase C autonomy within governance envelope; reuse run/review machinery instead of parallel execution path.
- See: [docs/playbooks/loom.md](playbooks/loom.md) Slice 6 section; `modules/Loom/Private/Loop.ps1`

## 2026-09-02 - Plan frontmatter todos are the progress ledger

- Decision: Cursor `.plan.md` frontmatter `todos` are the operator-visible progress ledger (Plans UI checklist). Agents **update todo `status`** (`completed`, `cancelled`, etc.) as slice or subtask work lands. Do **not** treat "implement this plan" as "leave todos stale." Separately: do **not** rewrite plan body/spec (overview, architecture, acceptance criteria) during implementation unless the operator asks for a plan revision. Session one-offs ("do not edit the plan") do not override this portfolio rule.
- Why: Slice 5 shipped with code and tests done but plan checklist still showed S5.2-S5.6 pending because a chat instruction was misread as Metra policy. Inspect already assumes plans are editable (`pack-only plan` after revision); nothing forbids todo bookkeeping.
- See: [docs/playbooks/inspect-loop.md](playbooks/inspect-loop.md) (Plan progress ledger); `.cursor/rules/metra-inspect-loop.mdc`

---

## 2026-09-01 - AISIGNS at artifact write time

- Decision: Apply `metra-persona` Output channels AISIGNS patterns when **writing** durable artifacts (docs, playbooks, `Decisions.md`, commits, ADRs, ticket posts), not only at external review or mojibake cleanup. Chat remains exempt from AISIGNS as style policing; the professional sink is not.
- Why: Slice 4 governance docs shipped with em dashes and Unicode arrows; Bing surfaced them as encoding noise later. Same root cause: durable prose should be ASCII-first and AISIGNS-clean at authoring time.
- See: `.cursor/rules/metra-persona.mdc` (Output channels), `docs/AGENTS-Authoring.md` (Artifact prose), `docs/playbooks/inspect-loop.md`

---

## 2026-09-01 - Loom Slice 4 review and completion

- Decision: Loom `reviewing` exits only via `Invoke-MetraLoomReview` to `completed`, `implementing`, or `blocked`. Inspect and verify adapters return contract-shaped evidence only. `loom run -Confirm` auto-chains review by default (`-NoChainReview` to stop at `reviewing`). When `completionCommitPolicy` is `required`, commit on the item branch before `completed` (no push). Inspect pack artifacts are per-project slot paths (`inspect/<Project>/pack-diff.md`, `pack-plan.md`) so parallel Loom items do not overwrite packs.
- Why: Slice 4 closes the implement->review->complete loop with a single transition owner, bounded retries, and isolated code packs for parallel development.
- See: `modules/Loom/Private/Review.ps1`, `docs/playbooks/loom.md`, `docs/playbooks/inspect-loop.md`

---

## 2026-09-01 - Local-model prompt roles (subject, rule, example)

- Decision: When Metra packs a prompt for a local model (Ollama Ask, ticket recommendation drafts, other single-shot local completions), include three items selected in code: (1) the subject under discussion, (2) the one rule applicable to the current job, (3) one example output for the same job. The model does not choose the rule or the example. This decision defines prompt roles; evidence-cap limits remain governed by the Ask evidence contract. The example must live with the workflow that owns the output shape (eval row, fixture, skill, or equivalent workflow-local asset). Examples are not stored in a centralized prompt/example repository. This does not replace `.\metra.ps1 routing`, Attention eligibility, or Host apply. Skip the three-item pack for greetings and other honesty short-circuits that never call the engine. Cursor Agent coding sessions are out of scope; they already load desk rules and can read files. Inspect workflows remain governed by their own review-pack contracts.
- Why: Local models imitate an example more reliably than they obey a pile of similar snippets or a long rule dump. Retrieve-N-chunks is a retrieval strategy; subject + rule + example is a reasoning strategy. Ask already caps evidence (6 items / 400 chars / 2400 total) but does not require typed prompt roles. Keeping memory in existing Metra homes and using the local model only to reason is already policy; this specifies how that reasoner is packed.
- See: Ask evidence contract (2026-08-08); Ollama / SLM system-bottleneck scar (2026-08-06); Ask engine (2026-08-01); TicketWatch Affirm A/B (2026-08-10); Inspect context economy (2026-09-01); `scripts/private/AskEvidence.ps1`
- Explicit non-goals: no prompt change in this bite; no embedding store; no LLM router; no Attention scoring loop; no thin event bus; no centralized example repository; no change to evidence caps unless a later bite measures need

## 2026-09-01 - Inspect context economy (Agent vs Bing)

- Decision: **Pack is for external review; queue and latest are for Agent action.** Cursor Agent must not read `pack-diff.md` / `pack-plan.md` bodies while implementing or verifying fixes. Use `fix-queue.json` and `latest.json` under `%LOCALAPPDATA%\Metra\inspect\<Project>\`. Pack metadata (path, size) is allowed for pack diagnostics only.
- **Rename collapse** precedes file caps: `git diff -M` plus deterministic `suffix-pair` pairing (unique best match; ambiguity fails open). Detection kinds are labeled separately (`git-rename` vs `suffix-pair`).
- **Verify prompts** are touch-set scoped (bodies for touched paths only; outside-touch-set is names-only). Empty or failed touch-set falls back to the full reduced prompt. Names-only paths may request re-assessment; they do not confirm Critical code findings without an attached body.
- **`inspect budget`** reports estimated prompt payload chars (GREEN &lt; 30k, WARN 30k–60k, PRUNE &gt; 60k total). Advisory only; exit 0 for all bands. No Ask engine call.
- Inspect engine pin unchanged: Cursor `gemini-3.7-flash`.
- **Note (2026-11-17):** Example / preferred Inspect pin is now Cursor `gemini-3.8-flash` (`metra.config.example.json` `inspect.cursor.model`). Historical `gemini-3.7-flash` wording above records the 2026-09-01 calibration pin, not the current example.
- Why: Cursor token spend was driven by pack re-feed and rename double-ingest, not implementation size. One artifact for machine action, another for human review.
- See: `scripts/private/Inspect.ps1`; `.cursor/rules/metra-inspect-loop.mdc`; `docs/playbooks/token-rules.md`; `docs/playbooks/inspect-loop.md`

---

## 2026-09-01 - Loom Slice 5 daily gate (operator acceptance authority)

- Decision: Only `Invoke-MetraLoomDailyApprove` may transition queue items out of `completed`. Approve validates the entire directive batch before any mutation (prepare-all, commit-all). Acceptance records bind `itemId`, `completedCommit`, `completionCycleId`, and pack-diff manifest paths; stale or mismatched evidence blocks ACCEPT. Per-project gate: no new `run` or `enqueue` while any item for the same `registryName` is `completed`. Optional `-Merge -Confirm` performs local merge only; no `git push` in Slice 5.
- Why: Slice 4 machine `completed` is evidence; Slice 5 is the operator authority boundary before integration (Bing R1-R11, roadmap Slice 5).
- See: [docs/playbooks/loom.md](playbooks/loom.md); Loom `Daily.ps1`; `pack-diff-manifest.schema.json`

---

## 2026-08-31 - Loom rename landed (Track G)

- Decision: **Loom rename shipped** in Metra checkout: module path `modules/Loom/`, primary CLI `metra.ps1 loom`, storage default `%LOCALAPPDATA%\Metra\loom\`, migration via `loom migrate -Apply -Confirm`. **Hard rename** of PowerShell exports (`Get-MetraLoom*` only). Temporary compat: `metra.ps1 autoprogram` CLI alias (deprecation warning); legacy storage read-only until migration. **AP-\*** / **CAND-\*** IDs unchanged; persisted `autoprogram/` branch names not rewritten.
- Why: Operator-amended Phase D rename after M2 isolation gate; pre-Slice 4 clean naming.
- See: [plans/loom-product-boundary.plan.md](../plans/loom-product-boundary.plan.md), [docs/playbooks/loom.md](playbooks/loom.md)

---

## 2026-08-31 - Loom is the governed-execution product name

- Decision: The fourth portfolio product (governed plan execution: queue, journal, branches, review, operator acceptance) is named **Loom**. Portfolio line: **Atlas** remembers; **Metra** coordinates; **Forge** generates; **Loom** executes. Module: `modules/Loom/`. CLI: `metra.ps1 loom` (legacy `autoprogram` alias temporary).
- Why: Operator naming decision 2026-08-31 after external review (Loom over Assembly). Describes role (weaving approved work through stages) rather than implementation technique (auto coding).
- See: [plans/loom-product-boundary.plan.md](../plans/loom-product-boundary.plan.md) Section 17

---

## 2026-08-31 - Completion is evidence; acceptance is authority

- Decision: Machine **completion** is evidence that a governed process met its contract (inspect goal, verify, scope, done-when). Operator **acceptance** is authority to integrate (merge, push, promote, close). **Completion without acceptance is forbidden** for Loom queue items (working name through M2 was AutoProgram; current name is Loom), TicketWatch recommendations, Atlas knowledge promotion, and future agentic write surfaces. No harness may treat its own judgment as operator approval.
- Why: Portfolio principle surfaced during AutoProgram boundary review (Bing 2026-08-31). Prevents authority drift as automation grows.
- See: [plans/loom-product-boundary.plan.md](../plans/loom-product-boundary.plan.md); Loom roadmap plan Slice 4+ daily gate

---

## 2026-08-31 - AutoProgram dependency direction (adapters, not private imports)

- Decision: Loom domain code (working name through M2 was AutoProgram; current name is Loom) calls Metra only through **documented adapters** to public Metra surfaces (routing, Capture read, plan roots, inspect, verify, Ops health). **Forbidden:** Loom importing or dot-sourcing `scripts/private/Routing.ps1`, `Capture.ps1`, or other Metra private implementation files. Direction: `Loom → Adapters → Metra`. Extraction readiness requires Loom module tests green **without** `Import-Module Metra.psm1`.
- Why: Difference between a future extractable module and a permanent god module (Bing 2026-08-31). Highest-value rule in boundary plan Section 6.
- See: [plans/loom-product-boundary.plan.md](../plans/loom-product-boundary.plan.md) Section 6, 10.5

---

## 2026-08-31 - Loom is a governed-execution domain (not Forge)

- Decision: Portfolio products: **Atlas** remembers; **Metra** coordinates; **Yarn** prepares; **Forge** generates declarative artifacts from structured definitions; **Loom** executes governed plans (approved formal plans → governed queue → isolated mutation → review → operator acceptance). Working name through M2 was **AutoProgram** (`metra.ps1 autoprogram`, `modules/AutoProgram/`); current name is **Loom**. Loom does **not** move into Forge. Forge authority is regenerable output; Loom authority is mutable execution history (queue, journal, branches, review evidence, acceptance records). Metra hosts the CLI façade temporarily; module boundary must be extractable before sibling repo. **Non-goals:** move into Forge; sibling repo during M0–M2; autonomous merge/push/accept; Notion as queue backend. **Extraction:** sibling repo only when Section 15 triggers in [loom-product-boundary.plan.md](../plans/loom-product-boundary.plan.md) are met (any two, including isolation gate).
- Why: Forge and Loom have different operating models (regenerate vs accumulate evidence). Bing boundary review approved this split 2026-08-31.
- See: [plans/loom-product-boundary.plan.md](../plans/loom-product-boundary.plan.md) Sections 1, 15, 16; tag `boundary-correction-start` (`7d90ebe`)

---

## 2026-08-30 - Cursor Ask sidecar recovery and agent lifecycle

- Decision: Cursor Ask `GET /health` `ok` means operational usability, not TCP/HTTP availability alone. The sidecar keeps a process-local count of consecutive SDK run errors and reports unhealthy after two consecutive failures without paid health probes. Ensure may adopt an owned listener only when `/health` returns Boolean `ok -eq $true`; otherwise it recycles the owned Metra listener (identity-checked stop, then cold spawn). An opaque Cursor SDK run failure (`retryClass: opaque_sdk_failure` or empty `errorDetail`) may trigger one single-flight restart and one retry per Ask turn, with no retry loop. Cached Cursor agents use retire-then-dispose (never dispose while `activeRuns > 0`), with the session map capped at eight LRU entries. Cursor Ask pins `@cursor/sdk` to version **1.0.26** (exact; lockfile committed) on Windows - smoke showed **1.0.27+** (through 1.0.30) access-violates (`0xC0000005`) during local `Agent` runs on this host. Do not raise the pin past 1.0.26 without a live Windows complete smoke. Do not lower the consecutive-error threshold to 1 without a new Decision (churn risk).
- Why: Operator scar - wedged sidecar kept `/health` green while runs returned `status: error` with empty SDK detail; Ensure adopted the listener; agents leaked without dispose after `{ agent, modelKey }` wrappers; parallel Ask turns could restart under each other. Separate scar: bumping to 1.0.30 per review crashed the sidecar process on first complete.
- See: `engines/cursor/server.mjs`, `engines/cursor/session-cache.mjs`, `scripts/private/AskEngine.ps1` (`Invoke-MetraAskCursorSidecarEnsure`, `Invoke-MetraAskCursorOpaqueRecovery`), `scripts/private/Snapshot.ps1`, `engines/cursor/package.json`

---

## 2026-11-04 - Ask engine restart must not desk-nuke on auth blips

- Decision: `cursor_auth_error` / Cursor "Authentication error... log out and back in" (and usage/model-pin codes) are **not** sidecar-restartable. Inspect and opaque recovery call `Restart-MetraAskEngine -SidecarOnly`. Default CLI `ask engine restart` may still recycle Ops desk when the desk is up (one product lifecycle for intentional operator restart / key change). Auth strings with a present key are treated as Cursor SDK session/cloud blips until richer run-log fields (`phase`, `model`, `purpose`, `inFlight`) prove otherwise - do not tell the operator to rotate a known-good key as the first fix.
- Why: Wayside inspect treated auth as restartable; `Restart-MetraAskEngine` recycled the whole Ops desk; MetraHost cascaded desk restarts (41+) while the key still worked for auto-smart and gemini.
- See: `scripts/private/AskEngine.ps1` (`Test-MetraAskCredentialFailure`, `Test-MetraAskSidecarRestartableFailure`, `Restart-MetraAskEngine -SidecarOnly`); `scripts/private/Inspect.ps1`; `engines/cursor/server.mjs` run-error log fields

---

## 2026-11-06 - Inspect Ask hang gets a hard timeout and sidecar-only recycle

- Decision: Cursor Ask `/v1/complete` enforces a hard `Agent.wait()` timeout (`body.timeoutSec`, default 180s, cap 900s). Inspect assess uses a **300s** client budget (was 900s) and passes `timeoutSec` so the sidecar fails structured (`ask_timeout` / `transport_timeout`) while `/health` can flip after consecutive hangs. On timeout the sidecar **tries `Run.cancel()`** first and reports `cancelSucceeded` when wait settles; Inspect/opaque recovery **soft-retries without SidecarOnly** when cancel cleared the wait, and uses **-SidecarOnly** only when cancel did not unstick (blunt fallback). Auth/usage/model failures remain non-restartable. **Superseded for flat 300s sizing (2026-11-17):** Inspect assess timeout is band-dependent (GREEN 300s; WARN/PRUNE 900s) - hang classification, cancel, and sidecar-only recycle rules here still apply.
- Why: ColleagueDataMover `prepare-code` stalled 5-10+ minutes after the reviewer line with `ask engine show` still healthy - hung `wait()` never classified as transport failure, so auto-recycle never ran. Restart abandons the wedged waiter; cancel is the in-process unstick when the SDK honors it.
- See: `engines/cursor/server.mjs` (`withTimeout`, `tryCancelRunAfterTimeout`, `timeoutSec`); `scripts/private/Inspect.ps1`; `Test-MetraAskTimeoutCancelCleared`; `Test-MetraAskSidecarRestartableFailure`; `docs/playbooks/ops-ask-reach.md`

---

## 2026-08-30 - Durable routing edges are operator-applied only

- Decision: Accepted routing edges persist machine-locally under `%LOCALAPPDATA%\Metra\routing\graph.json` and apply only via explicit `routing edges accept` / `affirm` / `remove`. Routing telemetry and `routing edges candidates` remain Observe-only and never write accepted edges. Review proposals live in `proposals.json`; `propose` and `reject` never write `graph.json`.
- Why: Misroutes outweigh routine confirms; silent Observe→Apply would recreate untrusted routing state.
- See: [plans/routing-graph-phase4-persistence.plan.md](../plans/routing-graph-phase4-persistence.plan.md), [plans/routing-graph-phase5-review.plan.md](../plans/routing-graph-phase5-review.plan.md)

---

## 2026-08-31 - Routing graph Review proposes; operator affirms

- Decision: Phase 5 Review derives pending edge proposals from ambiguous telemetry (`routing edges propose`) when compound cue evidence disagrees with the ambiguous primary (MinCount default 2). Operator **affirm** applies via `Add-MetraRoutingAcceptedEdge`; **reject** dismisses without graph write. Rejected fingerprints are not re-proposed; manual `accept` remains valid.
- Why: Closes Observe → Recommend → Approve → Apply without silent learning or LLM routing.
- See: [plans/routing-graph-phase5-review.plan.md](../plans/routing-graph-phase5-review.plan.md)

---

## 2026-09-07 - Routing graph concept lexicon and bounded multi-hop

- Decision: Phase 6 adds a loadable concept lexicon (`concepts.json` machine-local or repo `config/routing-concepts.json`) scored after haystack, compound Ops|Sql, and accepted edges. Concept boost is +3 with `concept:<id>` and never invents a project or wins alone without haystack/edge/compound support. Accepted edges may carry optional `via` for depth-2 multi-hop; affirm rejects cycles fail-loud without rewriting the graph. Propose remains `proposals.json` until operator affirm.
- Why: Capability language and one-hop cross-stem bridges without an LLM/embedding router or silent Apply.
- See: [plans/routing-graph-phase6-concept.plan.md](../plans/routing-graph-phase6-concept.plan.md); `Get-MetraRoutingConceptLexicon` / `Update-MetraScoredRoutingWithConceptCues` / `Update-MetraScoredRoutingWithAcceptedEdges`

---

## 2026-08-29 - iOS Vision Ask contract scars

Three product scars locked with the Vision Ask contract bite. Server proof: `scripts/private/VisionAsk.ps1`, `POST /api/vision/ask`, `docs/ios-vision-ask-contract.md`, tests `tests/Metra.VisionAsk.Contract.Tests.ps1`.

### Vision must not share AskLane

- Decision: iOS Vision / relational turns never call `Resolve-MetraAskLane`, `Get-MetraDeskAskResult`, Desk Capture objectives, or TicketTracker assess drafts. Desk social→Capture may stay valid on Desk; it is wrong on Vision. Do not “fix” Vision by adding companion templates inside AskLane.
- Why: Phone → Ops Ask → Desk AskLane → Capture templates looked like companion success under HTTP 200. That hid a routing defect.
- See: `docs/ios-vision-ask-contract.md`; `engines/vision-ask/system.md`

### TicketTracker must leave AskLane

- Decision: TicketTracker assess / ticket-ops leave AskLane for a TicketTracker-owned graph later (intake / similarity / solutions / evidence-next / assess). Not portfolio routing Phase 4; not Vision; not AskLane companion templates.
- Why: TT helpers in AskLane couple ticket assessment to Desk chat heuristics and block honest Vision isolation.
- See: `scripts/private/AskLane.ps1` (`New-MetraTicketAssessDraft`); Future TT graph (deferred)

### Successful HTTP is not successful Vision

- Decision: Vision success requires a validated Vision request, a registered Vision handler, a real engine invoke, Vision provenance (`source=ops-vision`, `askLaneUsed=false`), and AskLane not having run. HTTP 200 from Desk Ask, Capture, LocalAssist, or PowerShell companion fallback must not be treated as Vision success.
- Why: Silent Desk fallback recreates the original defect under a green status code.
- See: `Get-MetraVisionAskHttpStatusCode`; `metra.ask.routed` telemetry under `%LOCALAPPDATA%\Metra\ask\`

---

## 2026-08-29 - Tailscale identity for client auth; no pasteable shared Ask/sync secret


- Decision: Metra clients (Satellite CLI, future iOS companion, remote Ask) authenticate to the Ops host by **Tailscale peer identity** (WhoIs: login, node name, and/or tags) plus a host **allowlist**. Do **not** invent a second shared secret “derived from Tailscale,” and do **not** keep long-lived pasteable tokens as the primary pairing model. Optional **device capability tokens** (Keychain / local store) may be **minted by the host after** a Tailscale-proven first pairing so a single phone can be revoked without removing the whole node from the tailnet. Profile sync token paste (`X-Metra-Profile-Sync` / `profile issue-sync-token`) remains transitional until this path ships. Tailscale remains **reach + identity**, never local authority by itself (Serve must not collapse to loopback authority - existing scar).
- Why: Copied sync/Ask keys get lost, drift across machines, and train operators to treat a bearer string as the product. Tailscale already proves which node is calling; Metra should authorize that identity. A derived PSK duplicates identity poorly. Device tokens keep revoke granularity for phones without public-internet auth complexity.
- See: `plans/tailscale-identity-auth.plan.md`; `SECURITY.md` (Reach vs authority); `plans/ios-companion-app.plan.md` section 2.3; Brand “Profile sync token”

---

## 2026-08-27 - Codex KB Sync Metra Attention deferred

- Decision: Codex owns KB sync Observe / Recommend / Publish in-repo (`sync scan`, `sync recommend`, `sync draft`, `sync publish`). Metra Attention rows, `.\metra.ps1 ctx -Query "kb stale ..."`, and optional Metra coverage advisory consumed by `sync recommend -PortfolioReview` are **deferred**. When implemented, Metra may surface Codex ledger/registry evidence only; Metra must never auto-publish Expert pages from Attention.
- Why: Sodexo pilot and portfolio missing-doc recommendations must not block on Metra product work. Scan/draft are safe unattended; `-Confirm` publish stays operator-affirmed in Codex.
- See: `C:\Projects\Codex\docs\Sync.md`; Codex `config/kb-sources.example.json`; Codex `config/kb-coverage-rules.example.json`

---

## 2026-08-27 - Atlas portfolio knowledge bus

- Decision: Portfolio expanded plans/docs live in sibling project **Atlas** (`C:\Projects\Atlas`, `.\Atlas.ps1`, `.\metra.ps1 atlas`) with Stub + Notion providers. Notion Plans is long-term store for the shared bus; local `data/sync` is mirror + three-way ledger. `put` is local-only unless `-Publish`; sync conflicts fail closed. OCC, Decision Registry, and Decisions.md stay authoritative and are not two-way synced (References pointers only). Deletion is not propagated in v1. Vectors are a future retrieval accelerator over StableIds, not authority. Institutional KB remains Codex. Concept language may say "portfolio memory"; product name is Atlas.
- Why: Other products need a typed place to publish plans for Metra pickup without collapsing typed Metra homes into a Universal Memory Engine or putting Notion secrets in portfolio-synced metra.config.json.
- See: [docs/portfolio-memory-path.md](portfolio-memory-path.md) (operator path map); `C:\Projects\Atlas\README.md`; [docs/playbooks/portfolio-memory-governance.md](playbooks/portfolio-memory-governance.md); Notion design page `plan:metra-vector-store-seam`

---

- Decision: Profile sync and `satellite connect` merge HQ-published `metra.config.json` fields with machine-local portfolio paths. On import, preserve local `roots`, `projectsRoot`, and `workspace.outputs` when the HQ pack carries foreign paths (e.g. Windows `C:\` on Mac). After sync, apply `profiles/satellite-mac/metra.config.json` when foreign roots remain. HQ fields (`opsBaseUrl`, ask/inspect, workspace pins, excludes, persona pack files) still flow from HQ. Guided entrypoint: `.\metra.ps1 satellite connect -OpsBaseUrl https://<hq>.ts.net`.
- Why: Mac satellite bring-up failed when profile sync overwrote Mac roots with jumpbox Windows paths; setup then resolved nonsense paths. Installer/remote-install still owns first PowerShell/git clone; merge removes the clobber step.
- See: `scripts/private/Satellite.ps1`, [docs/playbooks/satellite-remote-install.md](playbooks/satellite-remote-install.md), `Import-MetraProfile -MergeMachineLocal`, `Sync-MetraProfile`

---

## 2026-08-27 - DNS-filter Tailscale campus hosts pin

- Decision: On networks where a DNS-filter product MITMs Tailscale admin hostnames, Metra ships `.\metra.ps1 tailscale campus-hosts` to pin `login.tailscale.com` and `controlplane.tailscale.com` to Tailscale coordination anycast (`192.200.0.0/24`) in the Windows hosts file (managed marker block). The pin is optional and **local-enabled** only: tracked Metra ships the engine and example; apply refuses until `"enabled": true` in `%LOCALAPPDATA%\Metra\tailscale-campus.local.json` or gitignored `docs/tailscale-campus.local.json` (see `docs/examples/tailscale-campus.local.example.json`). Campus DNS-filter MITM of `login.tailscale.com` (local Root CA + HSTS) blocks Tailscale Serve enable and admin HTTPS. Hosts writes require elevation. This does not restore org Entra Tailscale enrollment and does not replace Tailscale URL ACL / Serve setup for Ops reach.
- Why: Personal-tailnet Ops reach on jumpbox failed Serve enable in Edge with `NET::ERR_CERT_AUTHORITY_INVALID`; laptop already needed a hosts pin for the same class of failure.
- See: `scripts/private/TailscaleCampus.ps1`, [docs/playbooks/tailscale-campus.md](playbooks/tailscale-campus.md), `SECURITY.md` (local-enabled table), `Enable-MetraOpsTailscaleServe` hint

---

## 2026-08-25 - Inspect engine configuration split

- Decision: Inspect may use dedicated `inspect.*` engine and provider-model configuration. Missing Inspect values fall back to the corresponding `ask.*` values so existing configurations retain their current behavior. Ask and Inspect are independently selectable, allowing day-to-day coding and reviewer workloads to use different model families without changing the global Ask configuration.
- During calibration on constrained hosts, the preferred Inspect selection is Cursor-hosted Gemini Flash using the exact model identifier accepted by the configured sidecar (`gemini-3.7-flash` when allowed). Inspect reports keep flat `provenance.engine` / `provenance.model` for existing consumers and add `provenance.engineProvenance` for requested/resolved/source/independence detail. A resolved model is recorded only when the transport returns one. Engine-independence status is conservative: runs are not classified as independent when coding and review resolve to the same model family, and runs with insufficient resolution data are classified as unknown.
- **Note (2026-11-17):** Preferred example Inspect pin is now `gemini-3.8-flash` when listed for the key; keep resolving the exact sidecar-accepted id. The `gemini-3.7-flash` example above is historical calibration wording.
- Ollama remains valid for Ask or Inspect when explicitly selected. Schema-constrained Ollama findings output remains a separate enhancement. This decision does not change the Inspect Phase 1 CLI surface and does not by itself unpark fix-step isolation. Promotion follows Phase 2a calibration evidence of repeated Ollama Inspect pain on constrained hosts.
- See: `Resolve-MetraInspectEngineSelection`; `Invoke-MetraAskEngine -Engine/-Model`; `.\metra.ps1 ask engine show`; `metra.config.example.json` `inspect` block; Future-Development A13 / Phase 2b

---

## 2026-08-25 - Chat lane activation (Ask + TicketTracker assess)

- Decision: Portfolio Chat lane is a first-class Ask path alongside Routed Ask. Classifier uses integer `routeScore` (confident threshold **2**), emits `lane` / `reason` / `responseObjective` / `intentConfidence`, and projects Ops-safe `answerType` via reason (preserve `greeting` / `observation` / `park`; add `capture_ack` / `clarify_draft` / `operator_confirm`). Voice responses keep invariant **durable contains spoken**. TicketTracker `assess` owns INTAKE / CLARIFY / SOLVE-READY gates and ticket confidences; Metra Chat lane drafts `customerAsk` / `recommendDraft` only. Gate mapping: INTAKE/CLARIFY → Clarify; SOLVE-READY → **OperatorConfirm** (never GroundedAnswer in assess Phase 1). Assess default is local-only (no iSupport write).
- Why: Thin evidence and unrouted turns were falling through to none-evidence router failure or grounded theater. Secretary posture needs a human-first lane; sparse tickets need TT-owned gates with question-only drafts until the operator confirms Host writes.
- Bing observability (conditions of approval): ambiguous reminder fixture; lane `reason`; voice `durable ⊇ spoken`; first-class `responseObjective`.
- Claude corrections folded in: sequential early-returns (not scattered routes); Ops badge kinds; integer routeScore; `Test-MetraAskShowWhere` extended for chat reasons; dead HonestyShortCircuit retired.
- Deferred (not solved): INTAKE durable write shape (recommend vs `post` / Waiting on Customer); assess engine billing choice (cheap triage OK on configured Ask engine - no new engine switch).
- See: `scripts/private/AskLane.ps1`; `engines/chat-lane/system.md`; TicketTracker `src/TicketAssess.ps1`; `schemas/assess-response.v1.json`; TicketTracker `docs/playbooks/ticket-assess.md`; Future-Development Chat lane scar

## 2026-08-14 - Desk model for context and durable knowledge

- Decision: Metra treats portfolio knowledge as a **desk**, not a monolith. One tiny **index** per scope (registry row, `routing` / `ctx`, Decision Registry search, stub `AGENTS.md`) says what exists and where it lives. **Cabinet files** hold detail: on-demand playbooks, skills, solutions, single registry entries, `Decisions.md` sections. Agents read the index first, then only the named relevant file(s). Cabinet files stay small (target under ~100 lines, about two pages). Rules that must not be missed belong at the top of always-on index material (persona, routing, ceilings), not buried in cabinet middles.
- Durable writes classify home first, dedupe (Decision Registry fingerprint, Capture `derivedFrom`), update or create one small file, then update the index pointer. No auto-promote into always-on context. No Universal Memory Engine. Decision Registry, Capture, and `decisions harvest` remain retrieve-on-demand with bounded hit counts - never load the full ledger into chat.
- Why: Context rot comes from volume in the static prefix (especially multi-root full `AGENTS.md` loads), not from index-first retrieval. This scar is the product shape for **G2 / agent lane A2** (lean stubs + on-demand skills) and aligns with the context-engineering crosswalk in [Agentic-Maturity.md](Agentic-Maturity.md).
- See: [Context-Routing.md](Context-Routing.md) (Desk model); gitignored `Future-Development.local.md` (A2, A4, A14); `.\metra.ps1 routing`; `.\metra.ps1 ctx`; `.\metra.ps1 decisions search`

## 2026-08-12 - Azure DevOps remote evidence

- Decision: Metra exposes read-only Azure DevOps remote evidence via `.\metra.ps1 azdo` (status, repos, get, gaps, tree, search, ideas). Auth uses `METRA_AZDO_PAT` or gitignored `docs/azdo.local.json`; REST pins `api-version=7.1` and resolves each repo default branch from the API.
- Gap mapping (`azdo gaps`) compares AzDO repos to the Metra registry and on-disk checkouts with capped bucket lists and full counts. Optional registry overrides: `azdoProject`, `azdoRepo`, `remoteUrl`. Stale checkout visibility (`MatchedPossiblyStale`) compares local HEAD to remote default-branch tip - report only, no auto-pull.
- Bounded retrieval caps (`maxFileChars`, `maxTreeItems`, etc.) fail closed or truncate on every command. Coverage prints an advisory AzDO gap line from the last cached summary - visibility only, not a score and not a routing input.
- Ask may add gated `azdo` evidence when checkout is missing, the operator passes `-Remote`, or the prompt matches remote keywords. Local AGENTS evidence remains authoritative unless those gates fire. Ambiguous multi-repo match fails closed without `-Repo` / `azdoRepo`.
- `azdo ideas` produces pasteable coworker drafts from Experience/Ethos-pattern repos using Ask when available; no Capture, registry, or M365 auto-post.
- Why: Portfolio operators need AzDO-vs-disk visibility and thin remote excerpts without cloning or letting advisory output drive routing.
- See: `.\metra.ps1 azdo`; [docs/Azdo.md](Azdo.md); `scripts/private/Azdo.ps1`

## 2026-08-12 - Metra Inspect Phase 1

- Decision: Metra Inspect provides local AI-assisted inspection of git changes and plan documents using the configured Ask engine. Inspect is recommend-only and never modifies source code or plans.
- Phase 1 supports two inputs: local git diffs and resolved Cursor plan markdown. Diff mode is the default. Plan mode supports recent-plan listing, latest-plan selection, unique filename fragment selection, and explicit path selection so operators do not have to copy full paths from `%USERPROFILE%\.cursor\plans\`.
- Inspect uses existing project knowledge homes, including `AGENTS.md` and Decisions where available. It does not create a parallel inspect memory store.
- Inspect reports structured findings with severity, confidence, category, evidence, recommendation, and provenance. Reports are persisted machine-locally under `%LOCALAPPDATA%\Metra\inspect\`.
- During calibration, external review remains the required comparison lane for Metra executable changes. `inspect pack` / `prepare-code` exists to make external comparison cheap for both plan and diff inspection. Any future narrowing or retirement of the executable-change review requirement requires a separate Decision.
- Inspect fails closed for empty diffs, missing or ambiguous plans, ambiguous project roots, unavailable model transport, and non-JSON model output. It must not produce fake-success reports.
- Why: Daily plan and change assessment needs a Metra-native advisory path without forcing awkward full-path copy. Keeping Inspect recommend-only and fail-closed preserves the Observe → Recommend → Human affirms pattern while calibration determines whether Metra Inspect becomes trustworthy enough to narrow the inspect gate later.
- See: `.\metra.ps1 inspect`; `.\metra.ps1 inspect plan`; `.\metra.ps1 inspect plan -Latest`; `.\metra.ps1 inspect pack`; `scripts/private/Inspect.ps1`

## 2026-08-27 - Metra Inspect fingerprint and touch-set regression

- Decision: Inspect regression reverts are fingerprint- and touch-set-based. Verify never reverts solely because total High or Medium findings increased across a full-tree assessment. Inspect reverts only when Critical findings increase globally, High or Medium findings increase among files touched by the affirmed fix package or changed since its baseline, or an affirmed High/Critical issue remains at High/Critical. If no touched paths can be determined, Inspect scopes comparison to files represented by baseline findings, never to whole-tree severity totals. Current findings are still exported as the next fix queue after an accepted verify. This supersedes the count-only regression trigger adopted on 2026-08-14; manifest-only restoration remains unchanged.
- Why: Full-tree LLM assess invents new High findings outside the fix boundary; counting those as regression wiped affirmed fixes (Atlas inspect loop). Touch-set + issueKey/fingerprint ask whether the fix made touched code worse, whether Critical appeared, or whether an affirmed issue remained. Severity demotion of the same issueKey (for example High to Medium) does not count as a touch-set population increase. Touch set is package targetFiles union paths whose content differs from the saved baseline snapshot (or are new since that manifest) - never the full dirty/untracked tree - so greenfield repos with many untracked files do not treat every Gemini Medium as a touch-set regression. Touch-set Medium regression ignores brand-new Medium findings on edited files (LLM churn); touch-set High still counts New findings so introduced Highs in the fix boundary still revert.
- Pending baselines without supported `findingFingerprintVersion` (currently 1) or without a `findingFingerprints` property are incompatible: no restore, verify does not pass, operator must re-assess.
- See: `Test-MetraInspectReviewRegressed`; `Get-MetraInspectFindingFingerprint`; `Get-MetraInspectFindingIssueKey`; `Get-MetraInspectReviewTouchSet`; `docs/Decisions.md` (2026-08-14 manifest-only restore entry); `.cursor/rules/metra-inspect-loop.mdc`

## 2026-08-14 - Metra Inspect goal-based review loop

- Decision: `.\metra.ps1 inspect loop` tracks a persisted goal-based review session per project. Success is done-when severity (Critical=0, High=0, Medium<=2), not a fixed number of passes. MaxLoops=5 is runaway protection only; reaching it is not success. Stall detection stops after two consecutive rounds with unchanged severity counts (Convergence detected). Grades A-D are informational only.
- Each round prints Critical/High/Medium/Low counts, then on completion: Review Grade, Loops Used, Round Trend, Termination Reason. Metrics persist to `review-loop.json` and append to `review-loop-history.jsonl` (LoopsUsed, FinalGrade, severity counts, TerminationReason) for future reporting.
- Recommend-only unchanged: no auto-fix, no lowered write gates, human affirms fixes in chat between loop invocations. Default is one engine round per CLI call; `-RunAll` runs up to MaxLoops in one process for testing.
- Why: Fixed five-pass loops optimize for iteration count, not defect reduction. Goal-based termination matches A1 judge philosophy while preserving chat gate and engine independence.
- See: `.\metra.ps1 inspect loop`; `scripts/private/Inspect.ps1`; `.cursor/rules/metra-inspect-loop.mdc`; `AGENTS.md` Inspect section

## 2026-08-14 - Metra Inspect loop regression revert semantics

- Decision: On severity regression during `inspect loop` verify, `Restore-MetraInspectReviewGitBaseline` restores **manifest-listed baseline files only** (copy back or remove when absent from baseline snapshot). Diff-scoped files **not** in the assess manifest are **left unchanged**; the CLI emits a **warning** listing extras. It does **not** auto-delete new untracked files created during a fix batch.
- Why: Full tree rollback that deletes unlisted files is surprising operator behavior and can destroy useful work (for example a new test file added mid-round). Manifest-only restore plus warn preserves the safety net for known baseline paths while keeping Inspect a verifier, not a git reset.
- Inspect reviewers must treat manifest-only restore and "extras left unchanged" warnings as **intentional**, not High/Medium defects. Flag missing path containment, untrusted `baselinePath`, or resume root mismatch instead.
- Baseline save warns (does not fail) when inspect-scope diff paths are omitted from the manifest (non-leaf or missing on disk). `pendingBaseline.baselineCoverage` records diffPathCount, manifestPathCount, and omittedPaths while `inputHash` remains the full diff hash for verify-skip detection.
- See: `Restore-MetraInspectReviewGitBaseline`; `Save-MetraInspectReviewGitBaseline`; `docs/Decisions.md` (this entry); `Build-MetraInspectPrompt` review-loop rubric

## 2026-08-14 - A2 desk split pilot (Colleague)

- Decision: Phase 3 A2 pilot splits `Colleague/AGENTS.md` into a stub index (under 100 lines) plus `docs/playbooks/*.md` cabinet files. Procedures, done-when tables, and command catalogs move to playbooks; ceilings and playbook index stay in the stub.
- Why: Colleague was 312 mounted lines in default context; pilot proves footprint reduction and index-first retrieval before TicketTracker / Metra splits. Playbooks are not always-on.
- See: `Colleague/AGENTS.md`; `Colleague/docs/playbooks/`; [AGENTS-Authoring.md](AGENTS-Authoring.md)

## 2026-08-12 - Metra Inspect coding loop (default agent workflow)

- Decision: Meaningful implementation work uses a default **Inspect coding loop**: plan inspect before implement (when plan-driven); diff inspect after each coherent code batch; findings summarized in chat; operator affirms fix / defer / reject; agent fixes only affirmed items; re-inspect same mode until no High findings and operator ship / good enough. Inspect remains recommend-only - no CLI auto-fix and no agent auto-fix without operator confirmation in chat.
- The loop lives in agent behavior and `.cursor/rules/metra-inspect-loop.mdc` (always-on), not in a mutating `inspect --fix` command. Ticket-ops-only turns and brainstorm-without-implement skip the loop. Ask engine unavailable fails closed.
- Metra executable changes during calibration still require `inspect pack` and the external review lane after the loop is satisfied. Other projects end at operator ship unless pack/Bing is requested.
- Why: Phase 1 Inspect proved useful as calibration; turning the soft re-inspect habit into an explicit Observe → Recommend → Human affirms loop catches issues before ship without violating recommend-only or auto-act boundaries.
- See: `AGENTS.md` Inspect section; `.cursor/rules/metra-inspect-loop.mdc`

## 2026-08-12 - Metra Inspect engine independence

- Decision: Metra distinguishes implementation from inspection engines whenever practical. When coder and reviewer share an engine family, inspection results are advisory and require an additional validation lane before release (operator judgment, tests/verify, pack, Bing, or other external signals).
- Preferred: Cursor Agent on a Cursor-hosted model; Metra Inspect on Ollama (`ask.engine`). Acceptable under quota pressure: Ollama model A for Agent, Ollama model B for Inspect.
- Why: Prevents assuming inspect is independent when it is not. Preserves Observe → Recommend → Human affirms without forcing config changes today; safety net remains inspect + verify + operator judgment.
- See: `AGENTS.md` Inspect (Engine independence); `.cursor/rules/metra-inspect-loop.mdc`; `.\metra.ps1 ask engine show`

## 2026-08-12 - Host Open uses memorable ShareUrl with local-session bootstrap

- Decision: Metra Host Open prefers the memorable ShareUrl/MagicDNS desk address when available via `Get-MetraOpsDeskOpenUrl`. For the HQ operator, Host appends a local session bootstrap token in the URL hash (`#metraLocalSession=<64-hex>`). The browser client consumes a well-formed hash into sessionStorage, strips it from the address bar (hash is a one-time browser bootstrap mechanism, not a one-time-use credential), ignores malformed hashes while still stripping them, and uses `X-Metra-Local-Session` for Settings authority after verification. Reachable desk URL is not authorized local operator session - Serve is transport; the Host-minted token is the badge. Settings accepts a valid session regardless of transport; transport is never an authority signal. Anonymous browsers over Serve cannot mint local sessions (`GET /api/local-session` stays loopback-only). Peers opening the same ShareUrl without Host bootstrap receive Ask-class behavior and do not see Settings. Copyable Share address fields never include the local-session hash. OperatorUrl remains a loopback listen/recovery fact, not the primary desk address.
- Why: MagicDNS exists to be memorable over IP. Opening only `127.0.0.1` for Settings inverted that product principle after Serve stripped same-machine checks.
- Supersedes: 2026-08-12 Host opens operator loopback for Settings authority (same-day interim).
- See: `Get-MetraOpsDeskOpenUrl` in `scripts/private/OpsBinding.ps1`; `Initialize-MetraOpsLocalSessionToken` in `scripts/private/OpsSession.ps1`; `Open-MetraOpsDeskBrowser` in `scripts/private/OpsHost.ps1`; `ops/src/api.ts`; Ops Settings

## 2026-08-12 - Host opens operator loopback for Settings authority (superseded)

- Superseded by: Host Open uses memorable ShareUrl with local-session bootstrap (same day).
- Was: With Tailscale Serve, Host/Ops browser open used OperatorUrl loopback so `/api/local-session` could mint; ShareUrl stayed peer reach only.

## 2026-08-11 - Product update apply is async outside the Ops listener

- Decision: Settings Metra/Ollama Update uses a single-flight background apply job (`%LOCALAPPDATA%\Metra\updates-apply.local.json`) outside the Ops HttpListener request thread. `POST /api/updates` returns **202** with `applyJob` (or **409** `updateAlreadyRunning` / **422** `updateNotApplicable` with no job). `GET /api/updates` while `applyJob.state === running` returns cached Metra/Ollama version fields plus live `applyJob` (no winget/GitHub refresh). Progress is phase + message only for v1 (`percent` always null). Metra self-update may restart or interrupt Ops; interrupted reconciliation surfaces verify-and-retry and best-effort deletes known installer temps only. No auto-apply, no concurrent apply jobs, no generic Ops job framework, no fake percent bar, no shutdown handshake / job resurrection.
- Why: Synchronous apply (especially a ~1.5 GB Ollama setup download) froze the Ops request loop and Settings global `busy` with no progress.
- See: `scripts/private/Updates.ps1`, `scripts/private/OpsServer.ps1`, `ops/src/App.tsx`, plan `non-blocking_product_updates_d09d5386`, [Shipped.local.md](Shipped.local.md) (non-blocking product updates)

## 2026-08-11 - Attention volume handling (composer-first)

**Status: SUPERSEDED** for waiting-list UI by [2026-09-28 - Attention waiting picker and filters](#2026-09-28---attention-waiting-picker-and-filters). Preference clamp helpers may remain for API compat; Ops desk no longer uses summary-row volume for selection.

- Decision: When Attention exceeds the operator's preferred visible count (`attentionVisibleCount`, fail-closed default 1, clamp 1-10): show compact summary rows; render exactly one focused detail card; contain overflow within a bounded scroll region (Show all expands compact rows only); preserve composer-first access via a sticky presence shell on compact viewports. Held / Keeping in view stays the prior one-card picker in this bite. Voice (`data-voice-state`) and Attention posture (`data-attention`) remain orthogonal on the desk mark.
- Why: Attention may become denser without displacing the primary Ask / Put work surface (presence-first scar).
- See: `ops/src/App.tsx`, `ops/src/attentionVisibleCount.ts`, `ops/src/MetraPresence.tsx`, `Normalize-MetraAttentionVisibleCount` / `Get-MetraAttentionVolumeView` in `scripts/private/Snapshot.ps1`, `tests/Metra.Tests.ps1` (Attention volume contract), [ops/README.md](../ops/README.md), [Brand.md](Brand.md) (desk presence mark)

## 2026-09-28 - Attention waiting picker and filters

- Decision: Waiting Attention selection is a full **Working on** dropdown (all matching items; no 10-row cap). Operators filter by Source (kind: Ticket / Git / Setup / …) and Priority (parsed from ticket detail), and sort by default order, priority, or date added (`firstSeenAt`). Exactly one focused detail card remains. Compact summary rows + Show all + Settings **Attention visible count** are removed from the Ops desk. Composer-first sticky presence on compact viewports is unchanged. Held / Keeping in view stays the one-card picker.
- Why: With large Ticket Watch queues, a 1-of-N summary plus Show-all blocked triage; operators need to jump to any waiting item and narrow by source/priority/date without a hard visible-count ceiling.
- See: `ops/src/App.tsx`, `ops/src/attentionQueueControls.ts`, `ops/src/styles.css`, [ops/README.md](../ops/README.md)

## 2026-08-11 - Bing file code review required for Metra changes

- Decision: Future Metra code changes are not done until Bing has reviewed the touched files for hardening (validation, ShouldProcess honesty, path safety, contracts, fail-closed edges). Plan review alone is not enough - paste the changed files (or a focused diff) after implementation, fold accepted fixes, then park residuals under Future-Development Bing follow-ups when they are polish-only. Exceptions: pure docs/parking-lot edits with no executable surface, and urgent incident/hotfix when the operator explicitly waives the gate (record the waiver in chat).
- Why: Pre-ship Bing file reviews caught release blockers that plan review missed; keep that gate for ongoing Metra work.
- See: `docs/Future-Development.local.md` (Verify who / Plan + file review loop), Bing module hardening follow-ups

## 2026-08-11 - Public Export-MetraContext re-review: no blockers

- Decision: Leave `Export-MetraContext` as the prior hardened contract (Limit, AsString/Path '-', path parent/directory checks, optional Query). Re-review found no release blockers; only normalize whitespace Path to null before invoke and splat Quiet when true. No ValidateNotNullOrEmpty on Query; overwrite policy stays in `Export-MetraContextPack`.
- Why: Bing Context re-review scored 9.7/10 - further changes would be polish, not risk reduction.
- See: `scripts/public/Context.ps1`

## 2026-08-11 - Start-MetraSetup bootstrap hardening

- Decision: `Start-MetraSetup.ps1` fails closed on PreferFriendly+NoPreferFriendly and on Quiet Satellite without OpsBaseUrl; validates OpsBaseUrl as absolute http/https; warns when Quiet Satellite omits SyncToken; checks module path before Import-Module; starts transcript before installer-log copy with fail-soft warnings if logging fails; only splats true setup switches into Initialize-Metra. Keeps Quiet=>NoPause, hashtable splat, SkipSetup/Preview shortcut, and Wait-MetraBootstrapPause.
- Why: Bing Setup bootstrap review - installer entrypoint needs early validation and non-fatal logging so onboarding does not die on transcript permissions.
- See: `scripts/bootstrap/Start-MetraSetup.ps1`

## 2026-08-11 - Start-MetraOpsHost bootstrap hardening

- Decision: `Start-MetraOpsHost.ps1` validates Port 0-65535 (0 = auto), checks `scripts\Metra.psd1` before Import-Module, sanity-checks the resolved port, and refuses `-Stop` with startup switches. CLI `host` mirrors Stop/startup conflict and port sanity. No SupportsShouldProcess on the launcher.
- Why: Bing Ops host bootstrap review - long-lived host start needs clearer failures without adding cmdlet machinery.
- See: `scripts/bootstrap/Start-MetraOpsHost.ps1`, `metra.ps1`

## 2026-08-11 - Start-MetraOps bootstrap hardening

- Decision: `Start-MetraOps.ps1` validates Port 1-65535, refuses `-Full` with `-Quick`, checks `metra.ps1` exists before invoke, and exits with LASTEXITCODE or 0. Keeps in-process hashtable splat (no nested powershell.exe).
- Why: Bing Ops bootstrap review - launcher polish only; stay simple and predictable.
- See: `scripts/bootstrap/Start-MetraOps.ps1`

## 2026-08-11 - Public Update-MetraWorkspace polish

- Decision: `Update-MetraWorkspace` adds OutputType, ConfirmImpact Low, Months 1-120 / ScanDepth 1-100 (Nullable + post-config range check), UTF-8 no-BOM writes, LiteralPath / Directory.CreateDirectory, and return fields ScanDepth + Preview. `-WhatIfPreview` kept with alias `-Preview` for CLI compatibility; help prefers native `-WhatIf`. Invalid project names with path separators are skipped. CLI workspace only splats true Preview/WhatIf and Months/ScanDepth when >= 1.
- Why: Bing Workspace review - already SupportsShouldProcess; remaining work was validation, encoding, and aligning preview with PowerShell-native WhatIf.
- See: `scripts/public/Workspace.ps1`, `metra.ps1`

## 2026-08-11 - Public Test-MetraInstallation contract hardening

- Decision: `Test-MetraInstallation` declares OutputType bool+pscustomobject and reads Ok via Get-MetraProp (default false) so a null/malformed verify report fails closed as Boolean false. `-Detailed` stays; no ShouldProcess / Force / WhatIf / Quiet / category filters.
- Why: Bing Verify public review - already release-ready; only dual-output metadata and defensive Ok access were missing.
- See: `scripts/public/Verify.ps1`

## 2026-08-11 - Public Export-MetraSnapshot contract hardening

- Decision: `Export-MetraSnapshot` uses SupportsShouldProcess (ConfirmImpact Low), OutputType, and ScanDepth ValidateRange 1-100 via Nullable so omitted ScanDepth keeps the helper default. `-WhatIf` returns before the expensive scan/write. `-Quick` remains the only fast path; `-RefreshSelfDocumentation` stays opt-in. No Force/Quiet/parameter sets. Private `Export-MetraCanvasSnapshot` mirrors ScanDepth range and adds SnapshotPath / Quick / GeneratedUtc on the result (OutPath retained). CLI snapshot only splats true switches and forwards WhatIf.
- Why: Bing Snapshot public review - write-capable export needed native WhatIf and early ScanDepth rejection while staying intentionally small.
- See: `scripts/public/Snapshot.ps1`, `scripts/private/Snapshot.ps1`, `metra.ps1`

## 2026-08-11 - Public Initialize-Metra onboarding hardening

- Decision: `Initialize-Metra` uses SupportsShouldProcess (ConfirmImpact Medium) and OutputType. `-Preview` stays for setup planning; `-WhatIf` maps to the Preview planning path (no writes). Months 1-120 and ScanDepth 1-100 use Nullable ValidateRange. OpsBaseUrl is `[uri]` requiring absolute http/https. PreferFriendly vs NoPreferFriendly conflict fails closed. Role rules: AcceptAsk / PreferFriendly / Advanced refuse Satellite; BindTailscale is Hq-only. SyncToken stays plain string for v1. Result objects add Success and summary flags without removing prior properties. Quiet remains output/prompt only. Private `Invoke-MetraSetup` mirrors validation; CLI setup only splats true switches and forwards WhatIf.
- Why: Bing Setup review - onboarding is the primary public UX and must be PowerShell-native, predictable, and role-safe.
- See: `scripts/public/Setup.ps1`, `scripts/private/Setup.ps1`, `metra.ps1`

## 2026-08-11 - Public Get-MetraRouting contract hardening

- Decision: `Get-MetraRouting` declares OutputType, ValidateNotNullOrEmpty on Name, pipeline Name (value or property), and documents that `-SharedOnly` + `-MissingOnly` may be combined. Implementation buffers pipeline names in begin/process/end so the registry merge runs once. No ShouldProcess / Force / ValidateSet on dynamic project names. Capability/trigger filter parameters stay deferred.
- Why: Bing Routing review - read-only Tier-1 surface needed discoverability and composition, not safety theater.
- See: `scripts/public/Routing.ps1`, `scripts/private/Routing.ps1`

## 2026-08-11 - Public Projects contract hardening

- Decision: `New-MetraProject` uses SupportsShouldProcess, ValidateNotNullOrEmpty Name, LiteralPath / Directory.CreateDirectory, `git -C` (no Push-Location), and returns the resolved root name (not the literal `primary`). Get-* project helpers declare OutputType, document exact `-Name` vs `-Filter` wildcards, and accept pipeline Name. `Update-MetraProject` / `Invoke-MetraProjectCommand` use SupportsShouldProcess; Invoke help matches private parsing (whitespace executable+args, never Invoke-Expression). `Copy-MetraProjectFile` fails fast when Source is missing. Private `Invoke-AcrossProjects` / `Update-MetraProjects` / `Copy-AcrossProjects` mirror ShouldProcess and the source-file guard. CLI `new` / `apply` only splat true switches.
- Why: Bing Projects review (Tier-1 public surface) - mutating project ops needed native WhatIf, literal paths, honest Root labels, and help that matches the hardened command runner.
- See: `scripts/public/Projects.ps1`, `scripts/private/Projects.ps1`, `metra.ps1`

## 2026-08-11 - Public Projects path/WhatIf follow-up

- Decision: `New-MetraProject` rejects empty/invalid template names (`^[A-Za-z0-9._-]+$`) and requires the resolved template dir under `templatesDir` via `Test-MetraPathWithinRoot`. `Copy-MetraProjectFile` / `Copy-AcrossProjects` reject rooted RelativePath, `..` segments, and control chars, and contain the destination under each project root. Public Update/Invoke/Copy forward `WhatIf` / explicit `Confirm` into helpers that already call `$PSCmdlet.ShouldProcess`. Invoke `.PARAMETER Command` documents non-shell quoting (use ScriptBlock for spaces).
- Why: Bing Projects re-review - template traversal, RelativePath escape, and honest WhatIf pass-through were the remaining release blockers; false WhatIf is worse than none.
- See: `scripts/public/Projects.ps1`, `scripts/private/Projects.ps1`

## 2026-08-11 - Profile public API security hardening

- Decision: `Export-MetraProfile` refuses non-empty folder / existing zip without `-Force`, uses SupportsShouldProcess, zip staging cleanup in finally, filters manifest file details to exported paths, and records `source` as MachineName. `Import-MetraProfile` uses SupportsShouldProcess, hardened manifest JSON parse, and optional per-file hash verification via `Assert-MetraProfilePlanHashes`. `Sync-MetraProfile` / status use native WhatIf (SupportsShouldProcess), HTTP timeouts, unique temp zip names, empty-download checks, DontShow RemoteStatus, and warning on failed check-in. CLI export/sync pass Force/WhatIf only when true.
- Why: Bing Profile review - security-sensitive surface needs destination safety, native ShouldProcess, network timeouts, and integrity checks before public readiness.
- See: `scripts/public/Profile.ps1`, `scripts/private/Profile.ps1`, `metra.ps1`

## 2026-08-11 - Public Export-MetraContext contract hardening

- Decision: `Export-MetraContext` validates Limit 1-100, declares OutputType string+pscustomobject, fails early when a file Path parent is missing or Path is a directory, and adds `-AsString` (alias PassThru) as the discoverable stdout mode equivalent to `-Path '-'`. Query stays optional. Private `Export-MetraContextPack` mirrors Limit ValidateRange. CLI `metra.ps1 ctx` accepts `-AsString`.
- Why: Bing public Context review - release-ready surface after bounds + output metadata; path/AsString are QoL for cleaner public failures and PowerShell discoverability.
- See: `scripts/public/Context.ps1`, `scripts/private/Context.ps1`, `metra.ps1`

## 2026-08-11 - Public Get-MetraChat contract hardening

- Decision: `Get-MetraChat` uses Search vs Ticket parameter sets (`-Query` / `-Ticket` exclusive), ValidateRange on Days/Limit, OutputType, pipeline Name, and fails fast unless `-Name`, `-Query`, `-Ticket`, or `-IncludeMetra` is supplied. Private `Get-MetraProjectChats` mirrors Days/Limit ranges and rejects Query+Ticket. CLI `metra.ps1 chats` matches those guards and only splats true switches.
- Why: Bing public Chats review - Tier-1 surface needed bounds, exclusive search modes, empty-search guard, and pipeline Name without ValidateSet on registry names.
- See: `scripts/public/Chats.ps1`, `scripts/private/Chats.ps1`, `metra.ps1`

## 2026-08-11 - Public audit contract: validate ranges and exclusive modes

- Decision: `Test-MetraProjectContext` uses parameter sets so `-DriftOnly` and `-MetadataOnly` are mutually exclusive; documents that `-Name` is exact-match only (wildcards via `-Filter`); validates `LargeFileBytes` / `HighCardinalityCount` / `ScanDepth` ranges; declares `[OutputType([PSCustomObject])]`; accepts pipeline `Name` (string or property). Private `Invoke-MetraProjectContextAudit` mirrors ValidateRange and throws if both mode switches are set. CLI `metra.ps1 audit` only splats a mode switch when true (false switch keys break exclusive sets).
- Why: Bing public Audit review - Tier-1 surface needed validation, OutputType, and clear Drift vs Metadata semantics without changing audit behavior.
- See: `scripts/public/Audit.ps1`, `scripts/private/Audit.ps1`, `metra.ps1`

## 2026-08-11 - Verify v3 covers snapshot, selfdoc, updates, Ask

- Decision: `Invoke-MetraVerify` is VerifyVersion 3. Beyond routing/foundation smoke it checks `Export-MetraCanvasSnapshot -Quick`, `Get-MetraDeskPayload`, read-only selfdoc route/behavior examples (+ Overview.md present), fail-soft `Get-MetraProductUpdates`, and `Get-MetraAskCapability` shape. Results include `Category`. TicketTracker related-set check renamed for clearer PASS meaning. Select-String uses `-LiteralPath`. Full `Update-MetraSelfDocumentation` is not run from verify (avoids mutating Overview/canvas during smoke).
- Why: Bing Verify review - suite still routing-centric while Metra grew Ops/selfdoc/updates/Ask; need versionable check set without silent doc rewrites.
- See: `scripts/private/Verify.ps1`, `scripts/public/Verify.ps1`, `.\metra.ps1 verify`

## 2026-08-11 - Updates cache atomic writes and installer honesty

- Decision: Product update status cache uses temp + Move-Item. GitHub release discovery exposes `hasInstallerAsset` / asset name / size and does not invent a latest-download URL when MetraSetup.exe is missing (`canUpdate` stays false). Winget calls resolve an explicit exe path via Get-Command. Successful Metra installer apply returns `restartRequired: true` and stamps `lastUpdatedAt` / last product versions on the cache. Setup does not invoke update checks.
- Why: Bing Updates review - non-atomic cache; winget.Source ambiguity; silent latest/download fallback; API needed restartRequired for Settings UX.
- See: `scripts/private/Updates.ps1`, `ops/src/types.ts`, `ops/src/App.tsx`

## 2026-08-11 - TicketWatch module import and Affirm A Force override

- Decision: TicketWatch resolves TicketTracker via `Resolve-MetraTicketTrackerModule` (wraps Routing's `Get-MetraTicketTrackerProject`) and imports through `Import-MetraTicketTrackerModule` without forced reload when already loaded. Evidence-next notes are skipped when text is unchanged. Affirm A Confirm with `-Force` on thin evidence prepends a durable operator-override line to the iSupport recommendation body and sets `warning`. Structured `New-TicketDraftAnalysis` Similar/Solutions are preferred over analyze-note regex parsing. `autoStoreRecommend` remains config-visible but never auto-writes.
- Why: Bing TicketWatch review - function-name confusion vs routing helper; repeated Import-Module -Force; evidence-next churn; Force writes needed a durable audit trail; fragile note parsing.
- See: `scripts/private/TicketWatch.ps1`, `scripts/private/AttentionMemory.ps1`, `scripts/private/Routing.ps1`

## 2026-08-11 - Snapshot export stays focused; desk state writes are atomic

- Decision: `Export-MetraCanvasSnapshot` no longer refreshes self-documentation by default. Use `-RefreshSelfDocumentation` when needed; setup already pairs context pack + selfdoc. Snapshot, desk preferences, and Ask journal writes use temp-file + `Move-Item`. Ask journal appends take a named mutex. Git folder probes use `git -C`. Desk payload `homeLabel` is the checkout leaf; `meta.metraRoot` is omitted for Ops HTTP callers without local authority. Full file splits (ask-journal / desk-payload) stay deferred with a domain map comment at the top of `Snapshot.ps1`.
- Why: Bing Snapshot review - implicit selfdoc side effects on every export; non-atomic board/journal state; Push-Location git probes; journal race; remote path exposure; module scope creep.
- See: `scripts/private/Snapshot.ps1`, `scripts/public/Snapshot.ps1`, `scripts/private/OpsServer.ps1`

## 2026-08-11 - Capture Inbox: ledger safety and promote boundaries

- Decision: Capture Inbox stays a thin intake ledger - immutable `derivedFrom`, never auto-loaded into routing or Ask prompts, durable writes only via operator promote. Ledger reads sort by `at` descending; saves use temp-file then `Move-Item`. Suggestion helpers always receive `-MetraRoot`. Project name matches use `-ieq`. Cross-root path checks use `Test-MetraPathWithinRoot` (not raw StartsWith). Markdown stubs flatten multiline summaries and avoid tool-specific "Bing plan" wording (`operator review required`). TicketTracker and ProjectAgents remain suggest-only promote refusals.
- Why: Bing Capture review - MetraRoot drift on suggest paths; file-order ledger reads; non-atomic write; case-sensitive project labels; `_meta` / `_meta2` prefix false positive; multiline TODO injection; product-agnostic parking copy.
- See: `scripts/private/Capture.ps1`, `tests/Metra.Capture.Tests.ps1`

## 2026-08-11 - Audit drift metrics and README trigger ceiling

- Decision: `Invoke-MetraProjectContextAudit` returns both `DriftProjects` (distinct projects with drift, including registry-missing) and `DriftFindings` (actionable finding increments). `DriftCount` remains as a backward-compatible alias of `DriftFindings` for Snapshot/Ops. Stop-word trigger advisories compare `ToLowerInvariant()` keys so case-sensitive stop lists still match. README trigger suggestions use `Get-MetraAuditSuggestedTriggersFromText` with a 200 KB ceiling. Generated-path coverage helper extraction stays deferred.
- Why: Bing Audit review - DriftCount mixed findings vs projects; README regex had no size bound; stop-word Contains needed explicit lowercasing for non-IgnoreCase sets.
- See: `scripts/private/Audit.ps1`, `tests/Metra.Audit.Tests.ps1`, `tests/Metra.AuditMetadata.Tests.ps1`

## 2026-08-11 - Ask secrets: bearer length and connection shapes

- Decision: Ask secrets keeps refuse-vs-redact (PEM refuse; github/aws/slack/api_key/bearer/connection redact). Bearer tokens require at least 20 token characters after `Bearer ` so documentation placeholders (`Bearer test`) are not scrubbed. Connection-string detection covers quoted, brace, and unquoted `Password=` / `Pwd=` values; empty `Password=` and Integrated Security-only strings are left alone. Object walk handles `PSCustomObject` before generic `IEnumerable`. Azure storage keys and bare JWTs stay out of the pattern set until incident evidence warrants them (high signal over broad coverage).
- Why: Bing AskSecrets review - short Bearer matches were false-positive prone; connection edge cases needed explicit coverage; enumerable-before-PSCustomObject was a future footgun.
- See: `scripts/private/AskSecrets.ps1`, `tests/Metra.AskSecrets.Tests.ps1`

## 2026-08-11 - Ask recommend: Ollama trust and honest machine signals

- Decision: Ask recommend stays Ollama-first (never llama.cpp / GPT4All as default). Silent `OllamaSetup.exe` requires Authenticode `Status=Valid` and subject organization `O=Ollama Inc.` (anchored; same rule as Ollama install.ps1). `ollama serve` polling stops early when the process has exited. Undetected RAM is `ramDetected=false` / `ramGb=null` and defaults to medium with an explicit reason - not a fake 16 GB reading. Accept / `ask engine set ollama` merge `ask.ollama` while preserving unknown nested keys despite shallow `Save-MetraAskConfigPatch`.
- Why: Bing AskRecommend review - substring "Ollama" signer trust was weak; serve bind failures waited full timeout; missing RAM looked authoritative.
- See: `scripts/private/AskRecommend.ps1`, `tests/Metra.AskRecommend.Tests.ps1`

## 2026-08-11 - OpenAI-compat Ask health and enterprise capability states

- Decision: OpenAI-compatible Ask health (`Get-MetraAskOpenAICompatHealthResult`) treats only HTTP 2xx as healthy. 401/403/404 map to `auth_required` / `forbidden` / `not_found` (reachable-but-not-ready). Do not probe the base URL root. Enterprise capability surfaces `enterprise_key_missing`, `enterprise_forbidden`, `enterprise_api_missing`, and `enterprise_unreachable` distinctly; completion errors use stable codes (`enterprise_auth_failed`, `enterprise_request_failed`, `ollama_unreachable`, `llamacpp_unreachable`) instead of raw exception text. Context JSON ceiling is evidence `maxTotalChars` * 5. Enterprise prompts send project leaf name, not full local CWD. Ollama tagged model pins do not fuzzy-match different size tags.
- Why: Bing AskOpenAICompat review - 401 counted as healthy; enterprise credential vs unreachable were conflated; root URL and raw errors leaked misleading readiness.
- See: `scripts/private/AskOpenAICompat.ps1`, `scripts/private/AskEngine.ps1` (`Get-MetraAskCapability`), `tests/Metra.AskOpenAICompat.Tests.ps1`

## 2026-08-11 - Ask image resolve: quarantine containment and size

- Decision: `Resolve-MetraAskImages` only accepts Place-quarantined image files. Both metadata `fileName` and on-disk path must have an allowed image extension; the resolved path must pass `Test-MetraPathWithinRoot` against `Get-MetraPlaceQuarantineRoot`; per-file size is capped at 8 MB (aligned with Place upload). Journal pointers remain `id` + `fileName` only. MIME stays extension-derived for Ladder 3; magic-byte sniff is a future hardening note.
- Why: Bing AskImage review - metadata-only validation could pass arbitrary local paths to the Cursor sidecar; size was count-capped only.
- See: `scripts/private/AskImage.ps1`, `tests/Metra.AskImage.Tests.ps1`, `Get-MetraPlaceQuarantineRoot`

## 2026-08-11 - Ask evidence: ids not factual; live intent heuristic; CLI cap

- Decision: Ask evidence quality stays deterministic from route + collected items (not model confidence). Ticket **ids** in the prompt are identifier cues only (`factualSupport=false`); factual ticket/brief support requires content (brief/summary). Live-status intent uses phrase match plus a scored token heuristic. AGENTS CLI surfaces are capped at 2 evidence items so documentation does not fill the 6-item budget.
- Why: Bing AskEvidence review - ids were over-counting as factual; live phrasing was too narrow; CLI excerpts crowded out richer future evidence.
- See: `scripts/private/AskEvidence.ps1`, `tests/Metra.AskEvidence.Tests.ps1`

## 2026-08-11 - Ask engine normalized capability/invoke contract

- Decision: Ask engines are selected by configuration but exposed through one normalized capability/invoke contract (`Get-MetraAskSettings` / `Get-MetraAskCapability` / `Invoke-MetraAskEngine`). Cursor owns vision in this release. OpenAI-compatible engines (Ollama, enterprise, llama.cpp) are text-only unless explicitly upgraded. Secrets are scrubbed before engine calls and after engine responses.
- Decision: `Save-MetraAskConfigPatch` is a shallow merge into `ask.*` (nested engine objects replace wholesale). Cursor sidecar stop validates node/sidecar process identity before `Stop-Process`. Enterprise `apiKeyEnv` is optional unless `ask.enterprise.requireApiKey`; capability reports `enterpriseKeyPresent` and reason `enterprise_key_missing` when required. Operator-facing engine errors use stable codes (`engine_request_failed`) instead of raw HTTP exception text.
- Why: Multi-engine Ask needs a single desk language; Bing pre-ship review called out shallow-patch semantics, stale PID kill risk, credential vs unreachable distinction, and error leakage.
- See: `scripts/private/AskEngine.ps1`, `scripts/private/AskOpenAICompat.ps1`, `tests/Metra.AskEngine.Tests.ps1`

## 2026-08-11 - Ops local-authority helper and CORS removal

- Decision: Remove wildcard CORS from the Ops HttpListener (same-origin UI only). Centralize locality checks in `Test-MetraOpsRequestHasLocalAuthority` / `Assert-MetraOpsLocalAuthority` (same-machine Serve-aware or validated `X-Metra-Local-Session`). Gate refresh, watch, preferences PUT, ask/engine POST, attention mutations, place confirm/correct, settings, updates, open, and profile issue-sync-token. Keep Ask-class remote reach for ask, capture create/dismiss/propose, place upload/route, and read-only meta endpoints. Profile satellite roster is local-authority only (`GET /api/profile/satellites`; status fingerprint without roster for sync-token callers). `GET /api/local-session` rejects Serve-proxied requests. Default 1 MiB request body limit (10 MiB place multipart); static files require `Test-MetraPathWithinRoot` under `ops/dist`.
- Why: Wildcard CORS plus ungated mutation endpoints let any origin on a shared Tailscale URL act like a local operator; roster leak and missing body limits were external review blockers.
- See: `scripts/private/OpsServer.ps1`, [SECURITY.md](../SECURITY.md), [ops/README.md](../ops/README.md)

## 2026-08-11 - TicketWatch vocabulary proposals are evidence-driven

- Decision: Vocabulary proposals are evidence-driven. TicketWatch proposes additions from recurring ticket terminology that is not already represented in portfolio vocabulary. TicketWatch does not maintain a product catalog, product vocabulary list, or a growing product/noise word blacklist.
- Decision: Thin Preview may propose gaps with subject counts (propose only). Sighting gate: `df >= vocabularyMinSightings` (default 2), or `df == 1` and strong acronym (acronym-like and length >= 4). Language filler uses `Get-MetraRoutingStopWords`. Common tokens die via `vocabularyMaxSubjectShare`.
- Decision: Seed pending recognition keywords in TicketTracker solutions index (no write-up yet) from open ticket subjects; promote into write-up rows when durable guidance exists.
- Why: Blacklist-subtraction (`vocabularyStopWords`) recreated the same drift as hardcoded product cues. Portfolio owns vocabulary; TicketWatch observes and proposes.
- See: `Get-MetraTicketWatchSuggestedVocabulary`; `Get-MetraTicketWatchSubjectCorpusStats`; `TicketTracker/solutions/README.md` Recognition vocabulary

## 2026-08-11 - TicketWatch product cues consume portfolio vocabulary

- Decision: TicketWatch does not maintain a portfolio product catalog. Product cues are derived from portfolio sources (solutions keywords, registry triggers, and local overlays).
- Decision: Cue builder normalizes (trim, lowercase, length >= 3, unique, sort). Registry triggers are filtered aggressively for generic routing/ops words; solutions keywords remain the strongest recognition signal; `ticket-watch.local.json` `productCues` is the escape hatch for temporary gaps (e.g. ILLiad before a solutions row). Recognition (cue) is not routing (trigger) - do not add cues as TicketTracker `projects.json` triggers merely for recognition.
- Decision: TicketWatch may filter generic routing triggers when deriving product cues from the registry. That filter is not a vocabulary proposal blacklist and must not grow in response to ticket-subject noise.
- Decision: Product-cue recognition uses token-boundary matching for single-token cues (avoid substring false positives) and phrase substring for multi-word cues.
- Why: A hardcoded product list in TicketWatch.ps1 drifted (ILLiad hand-add) and duplicated solutions + registry vocabulary ownership.
- See: `scripts/private/TicketWatch.ps1` (`ConvertTo-MetraTicketWatchNormalizedProductCues`, `Get-MetraTicketWatchProductCueList`, `Test-MetraTicketWatchTextHasCue`); `docs/examples/ticket-watch.local.example.json`

## 2026-08-11 - Preview recommendation soft-gate (operator feedback)

- Decision: Attention **Preview recommendation** always drafts locally for Mine-eligible tickets. Thin evidence returns actionable next steps (no E1 jargon) and still saves a local recommend-draft. **Write recommendation** stays hard-gated unless Force.
- Decision: Thin-evidence Preview must not emit Findings / Suggested investigation Gaps template. It refreshes local analyze + evidence-next, then returns a **next-evidence brief** ("Not a recommendation yet"). Real recommend bodies require recommendable evidence or Force.
- Why: Hard-failing Preview with "E1 draftState is not recommendable" gave operators nothing to do with. Soft-gating into a fake Findings body was worse - it looked like routing/troubleshooting happened when only the subject was echoed.
- See: `scripts/private/TicketWatch.ps1` (`New-MetraTicketWatchNextEvidenceBody`, `Invoke-MetraTicketWatchEnsureAnalyzeEvidence`); Ops ResolveActions

## 2026-08-11 - Ticket Watch Attention ranks Update from first

- Decision: Attention ticket sort ranks `Update from Representative` / `Update from Customer` above `Open`, then by newest `updated` timestamp within the same status band. Waiting on Customer stays below Open.
- Decision: TicketTracker full open-queue SQL includes `Status LIKE 'Update from%'` so inbound update statuses cannot be dropped when StatusType is outside 1/4.
- Why: Update from and Open previously shared statusRank 0, so the desk sorted by ticket id text. Portfolio refresh never covers tickets, so operators rely on Scan tickets plus correct ranking to surface inbound replies.
- See: `scripts/private/TicketWatch.ps1`; `scripts/private/AttentionMemory.ps1`; `TicketTracker/providers/isupport/sql/open-tickets.sql`

## 2026-08-11 - Profile Sync Serve authority and freshness visibility

- Decision: Serve remotes must not inherit loopback authority. `Test-MetraOpsRequestIsSameMachine` treats Tailscale Serve identity headers (and non-loopback `X-Forwarded-For` / `X-Real-IP`) as remote even when `RemoteEndPoint` is loopback. After that deny, locality prefers loopback and a validated `X-Metra-Local-Session` over raw IP ownership.
- Decision: Profile fingerprints are publisher-side state. Satellite freshness is determined by comparing the published fingerprint with the last applied fingerprint (`.\metra.ps1 profile status`).
- Decision: HQ satellite roster is check-in only. HQ never invents unseen machines and never pushes profile state. Satellites POST `/api/profile/check-in` after status/sync; registry lives under `%LOCALAPPDATA%\Metra\profile-satellites.local.json`.
- Why: Tailscale Serve collapsed remote callers into local machine authority for profile status, issue-token, and other local-only routes. Operators also needed "Am I current?" and "Which satellites have checked in?" without daemons or pack push.
- See: `scripts/private/OpsOpen.ps1`; `scripts/public/Profile.ps1`; `scripts/private/OpsServer.ps1`; Ops Settings Profile Sync

## 2026-08-11 - Bootstrap calls Initialize-Metra directly (no array splat)

- Decision: `Start-MetraSetup.ps1` invokes `Initialize-Metra` with a hashtable splat. It must not array-splat switches through `metra.ps1`. `metra.ps1 setup` also ignores `$Rest` tokens that start with `-` when resolving a profile path.
- Why: On Windows PowerShell 5.1, `.\metra.ps1 setup -Quiet ...` via `@('setup','-Quiet',...)` put `-Quiet` in `$Rest`; setup treated it as a profile path (`...\-Quiet`) and aborted before SyncToken write / first sync.
- See: `scripts/bootstrap/Start-MetraSetup.ps1`; `metra.ps1` setup case

## 2026-08-11 - Satellite installer accepts optional Profile sync token

- Decision: Satellite connect page collects optional **Profile sync token** (password field) alongside **Main Metra address**. Quiet setup passes `-SyncToken` and writes `docs/profile-sync.local.json`, then best-effort `profile sync`. Token remains optional; address stays required.
- Why: Manual paste into profile-sync.local.json blocked easy Satellite first-run after the wizard already collected the HQ address.
- See: `packaging/inno/Metra.iss`; `Set-MetraProfileSyncClientToken`; `docs/Brand.md`

## 2026-08-11 - Quiet setup runs during install; no Finished checkbox

- Decision: After the wizard collects role and preferences, `Metra-Setup.cmd -Quiet ...` runs from `[Run]` during install (`runhidden waituntilterminated`), not as an Inno Finished `postinstall` checkbox. Files only still skips via `Check`. Finished is handoff-only (Metra Ops / Metra Setup).
- Why: A "Setting up Metra" checkbox after answering every question felt like a second decision and could be unchecked by accident.
- See: `packaging/inno/Metra.iss`; `packaging/README.md`

## 2026-08-11 - Installer defaults to Standalone; folder page always shown

- Decision: Installer role list order is Standalone (default) / HQ / Satellite / Files only. No machine detection. Select Dir always shows (`DisableDirPage=no`) while `UsePreviousAppDir=yes` prefills the prior AppId path when present.
- Why: Satellite-as-default was desk-story bias and a false start for most first installs; skipping the folder page on reinstall hid a real choice.
- See: `packaging/inno/Metra.iss`; `docs/Brand.md`; `packaging/README.md`

## 2026-08-11 - Brand owns operator vocabulary

- Decision: Operator-facing terminology is defined in `docs/Brand.md` (Operator vocabulary + voice/humor boundary). New operator surfaces (installer, Metra Ops Settings, onboarding) must use that glossary. Implementation names (`machineRole`, `opsBaseUrl`, Ask engine, etc.) are not operator-facing copy. Review standard: is this operator text? Check Brand.md. Product = Metra; primary UI = Metra Ops (introduced after install). Installer role = intent (Standalone / HQ / Satellite / Files only); no Run-setup checkbox. Dry humor boundary is in Brand; dials stay in persona / humor-desk.
- Why: Glossary drift (Main Metra machine vs HQ Ops vs jumpbox vs OpsBaseUrl) makes a simple architecture feel hard; Brand as single mouth keeps installer and Settings aligned after ship.
- See: `docs/Brand.md`; `packaging/inno/Metra.iss`; `ops/src/App.tsx` Settings machine-role row

## 2026-08-11 - Installer collects all first-run setup choices

- Decision: Inno wizard pages collect machine role, Satellite OpsBaseUrl, and for HQ/Standalone: PreferFriendly / NoPreferFriendly, HQ BindTailscale, and AcceptAsk. Post-install runs `Metra-Setup.cmd -NoPause -Quiet` with those switches hidden. No terminal quiz on first install. Start Menu Metra Setup remains interactive.
- Why: Operators already answered every former Read-Host question in the wizard; silencing without collecting left HQ choices unspoken.
- See: `packaging/inno/Metra.iss`; `scripts/bootstrap/Start-MetraSetup.ps1`; `metra.ps1 setup -Quiet -PreferFriendly|-NoPreferFriendly -BindTailscale -AcceptAsk`

## 2026-08-11 - Installer collects role; post-install setup is quiet

- Decision: Inno wizard pages collect `machineRole` (and Satellite `OpsBaseUrl`). The post-install task runs `Metra-Setup.cmd -NoPause -Quiet -Role ... [-OpsBaseUrl ...]` hidden (`runhidden waituntilterminated`). No terminal Read-Host quiz on first install. Start Menu Metra Setup remains interactive. Transcript stays in `docs/setup.local.log`.
- Why: Operators already answered in the wizard; a second console quiz feels broken.
- See: `packaging/inno/Metra.iss`; `scripts/bootstrap/Start-MetraSetup.ps1`; `metra.ps1 setup -Quiet`

## 2026-08-11 - Durable setup / installer logs under docs/*.local.log

- Decision: First-run bootstrap and `metra setup` append a transcript to `docs/setup.local.log`. When an Inno Setup log is found in `%TEMP%`, copy it to `docs/installer.local.log`. Both are gitignored and excluded from the installer stage. Setup prints the setup log path.
- Why: Laptop install failures (parse errors, nested paths, role prompts) left no durable transcript to share for troubleshooting; Inno `SetupLogging=yes` alone lands under TEMP with opaque names.
- See: `Start-MetraSetupTranscript`; `Copy-MetraInnoInstallerLog`; `packaging/README.md`

## 2026-08-10 - First-run setup stays short and role-first

- Decision: Interactive setup asks machine role before portfolio refresh. Human output is short summaries (roots lines, workspace count, routing present/missing counts) - not full routing tables or whenMissing walls. Satellite never gets local Ops host / Tailscale / Ask-accept prompts; Advanced networking is HQ/Standalone only. Satellite Next tips point at OpsBaseUrl and profile sync.
- Why: 0.1.2/0.1.3 first-run dumped developer registry noise before the role questions, and Satellite Advanced still asked port-80 / Tailscale host knobs.
- See: `Invoke-MetraSetup`; `Invoke-MetraMachineRoleSetup`; `Update-MetraWorkspace -Quiet`

## 2026-08-10 - Installer selected folder is the product root

- Decision: Inno Setup uses `AppendDefaultDirName=no`. The folder chosen on the Dir page is `{app}` (e.g. `C:\Projects\_metra` or Documents\Metra). Do not choose the portfolio parent (`C:\Projects`). The wizard refuses paths that look like a portfolio root (child TicketTracker or Solarwinds) unless `metra.ps1` is present or the leaf is Metra / `_metra` / `_meta` / `metra`.
- Why: With AppendDefaultDirName=yes, choosing `_metra` produced `_metra\Metra`, so seeded `"path": ".."` resolved to `_metra` instead of the portfolio parent.
- See: `packaging/inno/Metra.iss`; `packaging/inno/dir-readme.txt`; `packaging/README.md`

## 2026-08-10 - First-run begins with machineRole

- Decision: Setup persists `machineRole` (`Hq` | `Satellite` | `Standalone`) in `docs/ops-preferences.local.json` before networking knobs. Defaults apply role prefs (HQ: friendly when port 80 free, optional Tailscale offer; Satellite: loopback + OpsBaseUrl prompt, no Tailscale; Standalone: friendly when free else 7380, no Tailscale). Advanced (`setup -Advanced`) keeps per-knob prompts. Ops Settings shows a Machine role card. Runtime Desk Modes remain Standalone / HqClient / ForceLocal consumers of OpsBaseUrl.
- Why: Raw friendly-URL / Tailscale quizzes without role context confused satellite installs; HQ / Satellite / Standalone describe the machine on the network.
- See: `Invoke-MetraMachineRoleSetup`; `.\metra.ps1 setup -Role`; `docs/Cross-Device.local.md`

## 2026-08-10 - One authoritative Ask journal host (Desk Mode B)

- Decision: Metra maintains one authoritative Ask journal host. Satellite devices query the journal remotely and do not host Ask services unless explicitly started with `-ForceLocal`.
- Why: Avoid journal divergence, session-id collisions, and continuity ownership ambiguity across laptop/jumpbox/phone. Profile stays a replicated pull; Ask journal stays a centralized query.
- See: `docs/Cross-Device.local.md` (Desk Modes); `Get-MetraDeskMode`; `Invoke-MetraAskLogCommand`; `Assert-MetraOpsMayStartLocally`

## 2026-08-10 - Desk Mode B: one OpsBaseUrl for profile pull and Ask query

- Decision: Desk Mode B (HQ Client) means one configured OpsBaseUrl: profile sync pulls from HQ; Ask journal CLI queries HQ; local Ops hosting is refused unless `-ForceLocal`.
- Why: Shared control plane prevents profile-sync vs ask-client drift. `Get-MetraDeskMode -ForceLocal` owns the mode decision; callers only switch.
- See: `docs/Cross-Device.local.md`; next bite remains remote `POST /api/ask` (not this scar)

## 2026-08-10 - TicketWatch M3: recommend-draft before store-as-review; autoStore off on Mine

- Decision: M3 separates recommendation authorship from Affirm A storage. Preview writes a local `recommend-draft` note only. Confirm / Write recommendation calls TicketTracker `recommend` and must supersede the single `Metra AI Recommendation:` section (never accumulate versions). E1 `recommendable` gates willingness to draft; `-Force` overrides. `autoStoreRecommend` stays false through the Mine quality loop; reconsider only after M4. Affirm B (implement/resolve) remains out of TicketWatch. Ephemeral Basis summary may ground authoring; no confidence ledger.
- Why: Store-as-review is durable enough to preview; Mine tuning needs generate/read/improve/regenerate without short-circuiting via auto-store; E1 already owns evidence sufficiency.
- See: plan `ticket_watch_mine-first_89e19166` M3; F3.x; Bing M3 refine 2026-08-10

---

## 2026-08-10 - TicketWatch E1: next source not solution; quality not confidence; recommendable handoff

- Decision: E1 suggests the most promising **next evidence source**, not the most likely **solution**. E1 optimizes recommendation **quality**, not recommendation **confidence** (no scores, confidence ledgers, or ranking theater). Draft state is binary and ephemeral: `needsEvidence` (one source suggestion) or `recommendable` (`action: none` + desk cue Evidence appears sufficient / Ready for recommendation). Recommendable when any of: strong similar-ticket match, matching solutions/KB, product cue maps to established guidance, or operator supplied the sought fact - not a confidence percentage. E1 must not generate or write recommendations; M3 is the author. Conceptual ladder collapses duplicate KB steps to "institutional knowledge exhausted?" then M365, askOperator (blocked only), boundedWeb, none.
- Why: Keeps detective vs author split; answers when enough information exists without turning E1 into half of M3 or a second Attention/confidence system.
- See: plan `ticket_watch_mine-first_89e19166`; Bing E1 approve 2026-08-10; F3.x

---

## 2026-08-10 - TicketWatch E1: do not presume missing facts; subject/person likelihood first

- Decision: E1 Next-evidence routing must not treat thin ticket descriptions as automatic `askOperator`. Most tickets lack complete facts. Prefer ephemeral likelihood from **given information** (subject, product cue, mnemonic) and from probable prior tickets for **this subject** and/or **this person** (requester), then institutional KB / solutions, then org evidence, then askOperator only when the next step is blocked without a human fact, then bounded web. Do not persist probability scores, confidence ledgers, or evidence-accumulation memory - heuristics are in-memory for the single suggestion only.
- Why: Defaulting to ask-operator on incompleteness would spam the Mine review loop and skip the institutional memory TicketWatch exists to surface.
- See: plan `ticket_watch_mine-first_89e19166` E1 ladder; F3.x; Bing E1 tighten (no evidence ledger) same day

---

## 2026-08-10 - Ask: KB first, then explicit web-search offer

- Decision: Ops Ask evidence order for how-to / product questions is: check institutional KB (TicketTracker solutions index and related local knowledge) before concluding "unknown." On a KB miss, Ask may **offer an explicit prompt** to search the web (operator/coworker affirms). Do not unsupervised web-search on every Ask turn. Do not invent answers from the technical project alone when a KB check was skipped. TicketWatch E1 stays suggest-only for `boundedWeb` (query string); Ask may perform the fetch **after** an explicit yes on that offer. Channels stay separate (Ask != TicketWatch) but share the same knowledge ladder.
- Why: Morning 2026-08-10 phone Ask ("install a printer in Colleague") fail-closed on the Colleague module without a solutions KB pass - same knowledge gap TicketWatch must not repeat. Explicit web offer keeps honesty without stranding the user when the org KB is empty.
- See: Ask Journal session `agent-ca38d156-c44a-48f1-8ecd-798e24b42563`; F3.x / plan `ticket_watch_mine-first_89e19166` Next-evidence ladder; Decisions TicketWatch Affirm A/B same day

---

## 2026-08-10 - Metra TicketWatch: Observe -> Draft -> Review -> Apply; Mine Affirm A = store-as-review

- Decision: TicketWatch authority ladder is Observe -> Draft -> Review (Affirm A) -> Apply (Affirm B). Affirm A stores a durable `Metra AI Recommendation` for review; Affirm B is implement/resolve/Live change. On Mine scope, Affirm A is **store-as-review**: writing the recommendation to iSupport is the review surface (re-run/rewrite expected). A recommend write does not imply confidence, approval, implementation, or correctness. Tighten Affirm A (preview/confirm) only when Attention scope widens beyond Mine. E1 Next-evidence suggestions are non-binding, suggest-only (signal -> one source), and do not require a later recommend. M3 is the first bite that may drive store-as-review. E1 must not create evidence accumulation memory (scores/history/confidence ledger) or a second Ask product.
- Why: First-line triage needs a durable review artifact without collapsing recommend into Apply; Mine-only rollout keeps weak recommends off the team floor while quality is tuned.
- See: plan `ticket_watch_mine-first_89e19166`, `docs/Future-Development.local.md` F3.x

---

## 2026-08-10 - Metra TicketWatch: cache != Attention; mine-first gate

- Decision: TicketTracker sync cache is not Attention eligibility. Metra TicketWatch applies an Attention eligibility contract before upsert. Under `ticketWatch.scope=mine` (default), candidates must be active, match TicketTracker `meFilter` or `assigneeFilter` via `Test-TicketMatchesPersonFilter`, and normalize through `ConvertTo-TicketSensorObject`. Empty person filters fail closed (zero candidates). Explicitly not eligible: queueInclude-only, Unassigned that fails person filter, pull-only not-mine, watched-but-not-mine. Widen only via an explicit later scope bite (e.g. `mine+unassigned`). TT may still sync broadly.
- Why: Without a Metra gate, queueInclude / pull / future team cache membership becomes accidental Attention and turns troubleshooting into an implicit subscription.
- See: `scripts/private/TicketWatch.ps1`, `docs/Future-Development.local.md` F3.x, plan `ticket_watch_mine-first_89e19166`

---

## 2026-08-09 - Ask desk renders Metra replies as sanitized Markdown

- Decision: Ops Ask renders **Metra reply** bubbles as sanitized Markdown (`react-markdown` + `rehype-sanitize`). Session Journal / transport / Capture keep **raw Markdown text** - rendering is presentation only. Operator ("You") turns stay plain `pre-wrap` text. Links allow `http:` / `https:` only; intentionally deny `javascript:`, `data:`, `file:`, and other schemes (Metra replies must not create executable or local-file links). Explicit `code` / `pre` components distinguish inline vs fenced blocks with horizontal overflow on fences - no syntax highlighter. Do not use raw `dangerouslySetInnerHTML` for engine output.
- Why: Engines already emit Markdown; literal `pre-wrap` made replies hard to read (especially on phone). Edge-only render keeps export/index/summarize paths on original Markdown and treats multi-engine replies as potentially hostile.
- See: `ops/src/AskMarkdown.tsx`, `ops/src/App.tsx`, `ops/src/styles.css` (`.ask-md`), plan `ask_markdown_render_f9c7c21b`
- Explicit non-goals: syntax highlighting, Mermaid, tables, task lists, HTML passthrough, copy buttons, Markdown editors, Capture/Attention/Settings Markdown, prompt changes

## 2026-08-09 - Cursor Ask defaults to Auto Cost

- Decision: When `ask.engine=cursor`, Metra Ask **defaults** to Cursor Router **Auto Cost**: model id `auto-smart` with `optimize_for=cost` (`ask.cursor.optimizeFor`). This is the legacy Auto behavior (Cursor Models pool, bundled Auto pricing). Do **not** default to Auto Balance. Balance / Intelligence remain opt-in via `ask engine set cursor -Model auto-balance` (or `auto-intelligence`). Composer / Grok pins remain available for experiments.
- Why: Auto Balance billed routed third-party models into **Other Models** and hard-failed Ask when that pool hit 100% with on-demand off. Legacy Auto / Auto Cost stays on Cursor Models and degrades gracefully. Operator scar 2026-08-09: Balance exhausted Other Models while Cursor Models still had headroom; IDE Optimize for Cost is Ctrl+Alt+/.
- See: `engines/cursor/server.mjs`, `scripts/private/AskEngine.ps1`, `scripts/private/AskRecommend.ps1` (`Set-MetraAskEngine`), `metra.config.example.json`, Cursor docs Cursor Router / `auto-smart`

## 2026-08-09 - Cursor Ask pin to Composer when Other Models quota is exhausted (superseded default)

- Decision: **Superseded as the default** by Auto Cost above. A hard pin to `composer-2.5` remains a valid override when Auto Cost is unavailable or for A/B checks. Prefer Auto Cost over Composer pin for routine desk Ask.
- Why: Usage evidence 2026-08-09 - Other Models 100% used (mostly Balance routing); Cursor Models ~40% used. Composer pin restored availability; Auto Cost is the better durable default on the same pool.
- See: `ask engine set cursor -Model composer-2.5`, Cursor usage dashboard (Cursor Models vs Other Models)

## 2026-08-08 - Ladder 3 Done: Ask image intake (vision-read evidence)

- Decision: Ladder **3** Ask image intake (vision-read evidence) is **closed**. Shipped: Place quarantine resolve for png/jpeg/gif/webp (max 3), `POST /api/ask` `imageIds`, evidence kind `image` without FactualSupport for live status, Cursor sidecar path-based vision + attribution prompt contract, consumer Ollama/enterprise image degrade before call, Session Journal `images: [{ id, fileName }]` only, Ops attach/paste with Ask for image ids and Put somewhere for other types. L2 Classify and grounded-answer invariants remain authoritative - screenshots alone cannot ground live Orion/iSupport claims.
- Why: Layer A Pester `Ask image intake - Ladder 3` (5/5) including screenshot-only Orion, and smoke `tests/smoke-ask-image-intake.ps1` passed 2026-08-08.
- See: `docs/Shipped.local.md` (Ask image intake), `scripts/private/AskImage.ps1`, `scripts/private/AskEngine.ps1`, `engines/cursor/server.mjs`, `ops/src/App.tsx`, plan `ask_image_intake_4d17fccb`
- Explicit non-goals unchanged: no OCR subsystem; no PDF/video; no Route OCR-only; no Ollama vision catalog; no auto-Capture from images; no journal path/mime/base64; no Host apply from image

## 2026-08-08 - Ladder 3 Active: Ask image intake (vision-read evidence)

- Decision: Ladder **3** is **Active** as **Ask image intake (vision-read evidence)** (not OCR). Images enter Ask via Place quarantine under `%LOCALAPPDATA%\Metra\` only (permanent security rule - never Metra git checkout). Cursor sidecar is the only MVP vision path; consumer Ollama/enterprise with images always degrade before call. Media: png/jpeg/gif/webp, 8 MB, max 3 per turn. Journal stores `images: [{ id, fileName }]` only - no path, mime, binary, or base64. Vision may provide observations about visible content; it is not authoritative system state. L2 Classify and evidence invariants remain authoritative - attaching an image does not auto-ground live Orion/iSupport claims. Image-derived statements must be attributable ("The screenshot appears to show..."). Composer sends image-typed quarantine ids to Ask; non-image Place types stay Put somewhere. No auto-Capture from images; answer-only ceiling; no Host apply from image.
- Why: Ask was text-only while Place already staged screenshots; Bing second-pass locked Place quarantine as source of truth, Cursor-only vision, and honest Ollama degrade so pixels cannot override routing.
- See: `docs/Shipped.local.md` (Ask image intake; closed), plan `ask_image_intake_4d17fccb`, `SECURITY.md` (Ask image staging / ask-log pointers)
- Explicit non-goals: PDF/video OCR; Route OCR-only; iOS camera; live webcam; Ollama vision catalog / pin swap; Capture auto-create from image text; silent image drop; auto engine switch; inventing live system status from screenshots alone

## 2026-08-08 - Ladder 2b Done: Cross-product Ask Capture Host MVP

- Decision: Ladder **2b** Capture Inbox v2 Host MVP is **closed**. Shipped: registry-aware `Resolve-MetraCaptureSuggestedTarget` (soft ticket vs strong ticket), `Propose-MetraCaptureSplit` / `Add-MetraCaptureFromAskSplit` (accepted-only), `ProjectBacklog` TODO.md promote with `Test-MetraLocalAuthority` + cross-root confirm, ProjectAgents/TicketTracker fail closed, CLI `propose-from-ask` + promote `-Home`/`-Project`/`-CrossRootConfirm`, Ops `/api/capture/propose` + accepted create + promote fields, Ops compact Save sheet + Capture inbox selectors. Schema remains `schemaVersion: 1`.
- Why: Layer A Pester `Capture Inbox v2 - Ladder 2b` (6/6) and mixed-session smoke `tests/smoke-capture-inbox-v2.ps1` passed 2026-08-08.
- See: `docs/Shipped.local.md` (Capture Inbox v2), `scripts/private/Capture.ps1`, `scripts/private/OpsServer.ps1`, `ops/src/App.tsx`, plan `capture_inbox_v2_d3ef2d89`
- Explicit non-goals unchanged: no auto-promote; no silent cross-root; no invented projects; no Capture-to-AGENTS; no iSupport writes; no LLM auto-split required path

## 2026-08-08 - Ladder 2b Active: Cross-product Ask Capture Host MVP

- Decision: Unpark Ladder **2b** as a Host MVP implementation bite for Capture Inbox v2. Ask Save or CLI may propose up to five Capture candidate rows from one Ask turn or session window using registry-backed `suggestedProject` values. Capture ledger writes happen only after operator affirmation. `ProjectBacklog` promotes append to the registered project `TODO.md` and require Host/CLI/local-session authority. `ProjectAgents` and `TicketTracker` are suggest-only in MVP (promote fails closed with a next check). Cross-root writes require explicit confirmation. Schema remains `schemaVersion: 1`; proposal DTO is API-only.
- Why: Mixed Ask sessions (Metra product scars + personal-root ideas) were dumping into Metra Future Development; Capture v1 could not split or write registered project parking lots without Cursor hand-placement.
- See: `docs/Shipped.local.md` (Capture Inbox v2), `scripts/private/Capture.ps1`, plan `capture_inbox_v2_d3ef2d89`, prior Ask ideas may cross products Decision
- Explicit non-goals: no auto-promote; no silent cross-root; no invented projects; no remote rewrite of tracked AGENTS/`Decisions.md`; no Capture-to-AGENTS write in MVP; no iSupport writes from Capture; no LLM auto-segmentation as the required path

## 2026-08-08 - Ladder 2 Ask evidence contract closed

- Decision: Ladder **2** Ask evidence contract and grounded-answer semantics is **closed**. Shipped: `AskEvidence.ps1` (`New-MetraAskEvidenceItem` / `New-MetraAskEvidencePack` / `Get-MetraAskEvidenceQuality` / answer semantics), structured context with flat aliases, limits 6/400/2400, honesty short-circuits before pack/engine, engine-path `answered=true` only when `answerType=grounded`, none skips engine, dual scrub, Ops `/api/ask` forwards `answerType` / `evidenceQuality` / `nextStep`, Cursor `buildPrompt` + Ollama OpenAI-compat evidence ceilings. Deven freeze/send, Ollama pin swap, image intake, iOS, and cross-product Capture remain parked.
- Why: Required Layer A Pester (`L2 *`) and operator smoke (Metra purpose grounded/adequate; Orion live provisional/thin without inventing alert counts; ticket id bounded, no full brief dump) passed 2026-08-08.
- See: `docs/Shipped.local.md` (Ask evidence contract), `scripts/private/AskEvidence.ps1`, `scripts/private/Snapshot.ps1`, plan `ask_evidence_polish_269fe289`

## 2026-08-08 - Ladder 2 Ask evidence contract unparked (active)

- Decision: Ladder **2** is **Active** as **Ask evidence contract and grounded-answer semantics** (code harness): structured context (`route` / `evidence` / `continuity` / `capability`), mechanical `Get-MetraAskEvidenceQuality`, `answerType` invariants, dual scrub on the evidence pack, Cursor/Ollama prompt parity. **Honesty carve-out:** short-circuits (`greeting` / `observation` / `park`) stay before pack/engine and may keep `answered=true`. **Engine-path invariant:** `answered=true` only when `answerType=grounded`; `thin`/`none` never grounded. Deven freeze/send, Ollama pin swap, image intake, iOS, and cross-product Capture remain parked. Done-when requires Layer A Pester and operator smoke before Future-Dev Done.
- Why: Honesty (ladder 1) closed 2026-08-08; the remaining Ask weakness is thin context and missing mechanical quality gates - not model shopping.
- See: plan `ask_evidence_polish_269fe289`, prior Phase 0 Decision 2026-08-06, `docs/Shipped.local.md` (evidence polish)

## 2026-08-08 - Ask desk honesty S05-S08 closed (circuit breakers)

- Decision: Ladder **1** Ask desk honesty hotfixes (S05-S08) are **closed**. Fixes live in `Get-MetraDeskAskResult` short-circuits (greeting / observation / park) before `Invoke-MetraAskEngine`, plus UTF-8 body+journal chain, residual `Repair-MetraAskWritePromise`, Ops UI non-route kinds, and thin prompt parity. Do **not** implement `Get-MetraAskEvidenceQuality` / answerType here - that remains ladder **2** (parked). No Ollama pin swap for honesty.
- Why: Operator smoke 2026-08-08 (CLI + Pester) passed S05-S08; the lies were born in fall-through + sticky route rewrite, not model quality.
- See: `docs/Shipped.local.md` (Ask honesty S05-S08), `scripts/private/Snapshot.ps1`, plan `ask_desk_honesty_d2a6c5ff`

## 2026-08-08 - Ask ladder split: honesty before full polish; Deven outside polish

- Decision: After consumer Ask activation shipped, the human ladder **splits** former "ladder 2 polish" into (1) **Ask desk honesty hotfixes** (S05-S08 - greeting theater, invented continuity, promised-write, encoding) as the **active** next bite, and (2) **Ask evidence-gated polish** (full context contract / evidence.quality / answerType) as a parked XL bite that waits on honesty. **Deven / non-coder retest is outside polish** (Arc B) - gated on honesty being good enough, not on full evidence-gated harness. Do not model-shop to fix S05-S08.
- Why: Operator closeout 2026-08-08 - engine works; major desk honesty failures block useful Ask and family retest; bundling them into XL polish delays the fixes that matter.
- See: `docs/Shipped.local.md` (honesty + evidence); `docs/Future-Development.local.md` (Outside polish Deven), `docs/Ask-Eval-Set.local.md` S05-S08, prior Consumer Ask ladder 1 closed Decision

## 2026-08-08 - Consumer Ask ladder 1 closed

- Decision: Ladder **1** (consumer-ready Ask activation) is **closed**. Recommended path remains Ollama with frozen pins `qwen2.5:3b` / `qwen2.5:7b` / `qwen2.5:14b` (Modest/Balanced/large). Accept Recommended + Settings engine switch ship as product. Residual installer packaging (private `runtimes/node` not always staged in every checkout) and any remaining Accept/UX gaps are **bugs**, not open ladder-1 product work. Do not expand the engine menu. Resume evidence-gated Ask polish as ladder **2**.
- Why: Operator closeout 2026-08-08 - `ask engine show` healthy on Ollama `qwen2.5:7b`, Accept path available, prior desk smoke proved completions. Engine work is onboarding friction only.
- See: `docs/Shipped.local.md` (Consumer-ready Ask activation), `Get-MetraAskModelPinTable`, plan `ask_activation_closeout_1f6a514c`, prior Consumer Ask multi-engine Decision 2026-08-07

## 2026-08-08 - Ask ideas may cross products and roots

- Decision: A single Ask session may produce ideas that belong in **different** durable homes (Metra Future Development, another work project, a personal-root project such as BibleQuiz, OCC, Decision Registry). Capture Inbox must support **multi-home split**: recommend one or more `suggestedProject` / `suggestedHome` values per idea, keep immutable journal lineage per candidate, and promote on affirm into the **respective** Portfolio Operations home - not only Metra `Future-Development.local.md`. Cross-root promotes require explicit operator affirm (same isolation rule as chat). Host/CLI owns disk writes; Ask remains answer-only. Do not invent unregistered projects; do not auto-promote; do not dump every idea into Metra because promote only knows Metra homes.
- Why: Phone Ask on 2026-08-08 mixed Metra product scars and BibleQuiz feature ideas in one continuity window. Hand-split worked once; operators will do this often. Capture v1 (Journal + Inbox) is correct architecture but incomplete product: home classifier prefers TicketTracker on ticket vocabulary, and `capture promote` only auto-writes Future Development / Decision Registry / OCC candidates.
- See: Ask Session Journal + Capture Inbox Decision 2026-08-05, Route something Decision 2026-08-05, Portfolio Operations Principles, `scripts/private/Capture.ps1`, `docs/Shipped.local.md` (Cross-product Ask Capture)

## 2026-08-07 - Engine work is onboarding friction only (not a launcher)

- Decision: Engine packaging (Ollama / Cursor / enterprise OpenAI-compat / llama.cpp, health, pins, updates) ships **only** when it removes consumer onboarding friction toward `engineHealthy` + ask test. Metra is a portfolio **guide** (routing, context, decisions, memory discipline, portability across agents) - not an AI runtime installer, model catalog, or Ollama/Cursor wrapper product. After ladder 1 Accept Recommended succeeds, do not expand engine surface for elegance; resume evidence-gated Ask polish and image intake instead.
- Why: Bing Future-Development review 2026-08-07: the customer problem is "I don't know where to start," not "I wish I had a nicer model manager." Competing on model hosting drifts Metra off its moat (the portfolio map).
- See: Consumer Ask multi-engine Decision above, `docs/Shipped.local.md` (Consumer-ready Ask activation; external review scars), Ask engine Decision 2026-08-01

## 2026-08-07 - Settings projects folders: labeled multi-root list

- Decision: Ops **Settings** edits portfolio roots as a **labeled list** (any count), not a fixed Work + Personal pair. Each root has display **label**, **path**, one **primary**, and optional **optional** (may be missing). Stable config `name` is kept when present; otherwise derived from the label. `PUT /api/settings` prefers `roots: [{ name?, label, path, primary, optional }]`; legacy `primaryPath` / `personalPath` still work. Extra registry/cloud fields are preserved when renaming by matching name or path.
- Why: Operators often need more than two parent folders (lab, cloud, secondary machine paths) and need human labels that are not tied to the old Work/Personal slots.
- See: `Save-MetraSettingsPortfolio -Roots`, `Get-MetraRoots` Label, `/api/settings`, Ops Settings Projects folders UI

## 2026-08-07 - Product updates in Settings (Metra + Ollama, no auto-apply)

- Decision: The always-on Ops Host quietly checks for **Metra** (GitHub Releases / MetraSetup.exe) and **Ollama** (winget package version) updates, caches results under `%LOCALAPPDATA%\Metra\updates-status.local.json` (24h), and may balloon once when something new appears. **Settings** shows an **Updates** row with status, **Check for updates**, and **Update Metra** / **Update Ollama** buttons. Nothing installs without that button. Metra update downloads `MetraSetup.exe` and runs `/VERYSILENT`; Ollama reuses the silent upgrade path (hidden-start marker). Developer `.git` checkouts report `dev_checkout` and refuse the Metra installer Update button (use git pull / rebuild). APIs: `GET /api/updates`, `POST /api/updates` with `{ target: metra|ollama }` (operator machine only).
- Why: Consumers need a Settings surface for installer and Ask runtime currency; Host discovery without auto-apply matches the non-technical Settings principle and avoids surprise upgrades / desk restarts.
- See: `scripts/private/Updates.ps1`, Ops Settings Updates row, `Get-MetraProductUpdates` / `Invoke-MetraProductUpdate`, silent Ollama install Decision above

## 2026-08-07 - Ollama installs silently (no Launch UI)

- Decision: `ask accept` (ladder 1a) installs Ollama **silently** and hidden. It writes the `%LOCALAPPDATA%\Ollama\upgraded` marker so the desktop app starts hidden (tray + local API only), then runs the signed `OllamaSetup.exe /VERYSILENT /NORESTART /SUPPRESSMSGBOXES`. Fallback order: signed setup download (Authenticode verified, signer must match Ollama) -> `winget --silent --override "/VERYSILENT /NORESTART /SUPPRESSMSGBOXES"` -> teach `https://ollama.com/download`. After install Metra starts `ollama serve` hidden if the API is not already up. Consumer success stays `engineHealthy` + ask test.
- Why: The default winget/desktop install pops the Ollama Launch window after setup; consumers do not need the desktop UI since Ask only uses the local API. Mirrors Ollama's own install script (upgrade marker + `/VERYSILENT`).
- See: `Install-MetraAskOllamaRuntime` / `Set-MetraAskOllamaHiddenStartMarker` in `scripts/private/AskRecommend.ps1`, `engines/ollama/README.md`, Consumer Ask ladder 1 Decision below

## 2026-08-07 - Non-technical config surfaces in Ops Settings

- Decision: Any configuration a non-technical user must set for Metra to work (portfolio project roots as a labeled multi-folder list, Cursor Ask API key when that engine is chosen, and similar consumer-facing knobs) **must** be editable in Ops **Settings**. Hand-editing `metra.config.json` or env vars remains valid for operators and IT; it is not the consumer path. Advanced/engine overrides stay under Settings Advanced. Server-side mutations stay operator-machine local (loopback or Host session token).
- Why: Installer and Documents installs leave roots pointing at thin defaults; consumers cannot be expected to edit JSON. Ask multi-engine already put Accept recommended in Settings - roots and key were the remaining gap.
- See: `Get-MetraSettingsPortfolio` / `Save-MetraSettingsPortfolio`, `/api/settings`, Ops Settings UI, Consumer Ask ladder 1 Decision above, labeled multi-root Decision 2026-08-07 above

## 2026-08-07 - Consumer Ask multi-engine activation (ladder 1)

- Decision: Ladder **1** (consumer-ready Ask) ships a **simplified engine menu**: recommended path **Ollama** (Modest/Balanced = model pin size, not separate runtimes), premium **Cursor** (Advanced; bundled private Node + prebundled sidecar when chosen - no "install Node yourself"), IT **enterprise** OpenAI-compat endpoint (hidden unless configured), Advanced escape hatch **llama.cpp** (never auto-recommended). **GPT4All** is watch/docs only - not first-class. Implementers: PowerShell-native `openai_compat` for ollama/enterprise/llamacpp; Cursor keeps `@cursor/sdk` sidecar. Recommend-first UX (Accept recommended); overrides under Advanced. Consumer success = `engineHealthy` + ask test (install runtime 1a, then pull model 1b) - not config-written alone. No silent mid-Ask engine swap; Classify stays PowerShell. Ship order: adapter + recommend + health first; Cursor packaging second; exact pin tags after smoke. ZIP/Documents folder-lose stays out of this bite. Evidence-gated polish (former ladder-1 Phase 0 Decision 2026-08-06) remains parked as human ladder **2** until consumer Ask is available.
- Why: Bing plan review (R1 8.5/10 + R2 follow-ups) favored one recommended path, one premium, one IT, one power hatch over more engines. Local Ask must not require Node; Cursor Ask must be turnkey when selected.
- See: Cursor plan `ask_multi-engine_activation_a7644e08`, `docs/Shipped.local.md` (Consumer-ready Ask activation), Ask engine Decision 2026-08-01, `scripts/private/AskEngine.ps1`

## 2026-08-06 - Ask evidence-gated polish (ladder 1 Phase 0)

- Decision: Activate ladder **1** as **Ask engine polish: evidence-gated grounded answers** (not prompt polish, not model shopping). Bing plan review approved with edits 2026-08-06. Before Phase 2 code: freeze a Deven-class Ask eval set; ship a boring context contract (`route` / `evidence` / `continuity` / `capability`); compute `evidence.quality` in code via `Get-MetraAskEvidenceQuality` (`adequate|thin|none`, plus capability `degraded` path); enforce response invariants (`answered=true` only when `answerType=grounded`; thin/none never grounded; provisional may guide but not claim completion); dual scrub (pre-engine pack and pre-journal); Classify remains authoritative (Ask may enrich, must not silently override primary stop). Journal continuity is not factual evidence unless marked. Live system claims require bound route/tool evidence. Ollama, installer Node (1b), Ask image intake (1c), iOS voice (1d), Host apply from Ask, G3/G5 full fixtures, and cross-agent storytelling stay deferred. No material scars rejected this bite.
- Why: Ask already routes and degrades; the thin context bag is the bottleneck. Harness quality and measurable gen-verify beat model swaps (aligns with Ollama/SLM scar and Karpathy gen-verify crosswalk).
- See: Cursor plan `ask_engine_polish_b9dd3dc1`, `docs/Shipped.local.md` (Ask honesty + evidence-gated polish), Ollama/SLM scar above, Ask engine Decision 2026-08-01, Ask Ops secrets scrub, [Agentic-Maturity.md](Agentic-Maturity.md) (Metra Ops Ask)

## 2026-08-06 - Ask Ops secrets scrub (defense in depth)

- Decision: Ship code-path secrets scrubbing on the Ops Ask path. PowerShell is authoritative (`Invoke-MetraAskSecretsScrubText` / `Invoke-MetraAskSecretsScrubObject` in `AskSecrets.ps1`): scrub prompt and continuity context before `/v1/complete`, scrub engine responses before desk render, and scrub again at Session Journal write so raw matches are never stored. High-signal keys/tokens scrub-and-continue with `[REDACTED:<kind>]` placeholders, kind counts in the operator notice, and a heavy-redaction notice when `RedactedCharsRatio > 0.75`. PEM / private-key blocks refuse with reason `pem_private_key` and do not call the engine. Cursor sidecar mirrors the same patterns; IDE `askInChat` remains out of scope. Complements Host ProposalJail and answer-only ceilings - not prompt theater.
- Why: Users paste credentials into Ask; journal and recall re-entry were the long-term leak surface. False-positive budget must spare ticket ids and short git SHAs used constantly in ops workflows.
- See: [SECURITY.md](../SECURITY.md) (Ask secrets scrub), `scripts/private/AskSecrets.ps1`, `scripts/private/Snapshot.ps1`, `scripts/private/AskEngine.ps1`, `engines/cursor/server.mjs`, Future-Development ladder 1a

## 2026-08-06 - Karpathy gen-verify loop (preferred crosswalk)

- Decision: Prefer [Loop Engineering, Karpathy-Style: The Gen-Verify Loop](https://www.aibuilderclub.com/blog/loop-engineering-karpathy) as the operator-facing Karpathy / loop-engineering decode. Map leash → verifier, gen-verify speed → cheap checks, autonomy slider → Ceiling + open/closed loop forms. Execution path stays Best path **G1** (goal-judges) then G2/G3 - not a new product. Explicitly **not** planned: AutoResearch / bilevel meta-search clones (train.py experiment runners). Fold the crosswalk into [Agentic-Maturity.md](Agentic-Maturity.md); park the URL under Future-Development Best path.
- Why: Operator compared articles; gen-verify matches Metra governance better than research-meta write-ups and reduces "do we have the Karpathy loop?" confusion.
- See: [Agentic-Maturity.md](Agentic-Maturity.md) (Karpathy gen-verify), `docs/Future-Development.local.md` (Best path), prior Agentic maturity / Best path entries

## 2026-08-06 - Ops composer copy (collaborate, not block)

- Decision: Shared composer copy uses collaborative Metra voice without repeating one slogan. Heading: **Where should we start?** Quiet narration: **Clear for now. Toss me an idea whenever.** Busy: **One item ready for review - discuss it, or type what you're thinking.** (plural: discuss one). Placeholder: **Idea, question, or rough draft…** Do not use blocker phrasing such as "What's in the way?"
- Why: Operator feedback - negative framing undercuts encourage-first presence; repeating "move forward" across heading/narration/placeholder reads as slogan, not desk partnership.
- See: Ops presence-first correction below, [ops/README.md](../ops/README.md)

## 2026-08-06 - Ops presence-first correction (shared composer)

- Decision: Refine the three-layer Ops desk after operator phone review. **Presence comes before queue hierarchy.** On the primary desk, Metra's mark and one truthful first-person observation lead into a single shared composer. The composer keeps one draft and exposes explicit **Ask** and **Put somewhere** actions; the button selects the destination, so Ask and Place still use separate APIs, ledgers, and success conditions. Attachments remain Put-somewhere-only until Ask image intake ships. Attention follows as a compact expandable count on mobile and an expanded surface by default on wider screens. Ask remains visible first even when items are waiting; workload must not bury portable cognition. Counts support Metra's presence instead of replacing it.
- Why: The first three-layer implementation was architecturally correct but overfit an operations dashboard. On a phone, Attention pushed the operator's primary use - bouncing ideas with Metra that may become work later - below the fold and made the persona feel like queue chrome. UI review showed that "Attention promotes without hiding Ask" was not satisfied on mobile.
- See: Ops desk three-layer model below, [ops/README.md](../ops/README.md), [Brand.md](Brand.md) (desk presence mark), Future-Development presence / voice bites

## 2026-08-06 - Ops desk three-layer model

- Decision: Metra Ops is one desk experience built from three layers:
  1. **Awareness** - shared desk chrome that states countable truth, scan recency, and quiet/busy narration.
  2. **Work surface** - separate native systems for visible work and not-yet-visible work. Attention is work already visible. Ask is work not visible yet, or not ready to become work.
  3. **Motion** - quiet handoffs that move context between surfaces without merging stores or lifecycles (Discuss, Capture, Put somewhere, Keep in view). Motion is not automation or "go do the thing."
  Attention, Ask, and Place/Capture remain separate systems. Metra does not use a single Observation Desk inbox, shared ledger, or unified lifecycle for sensors, conversations, and routing recommendations. The UX should feel like one stop because the awareness strip and handoff actions are shared. Success conditions differ: Attention succeeds when the operator knows what deserves action; Ask when they understand the situation better; Route/Place when Metra recommends where something belongs without creating it automatically. Route belongs to Motion, not the Layer 2 work surface - recommendation-only intake. Design priority: optimize for transitions, not static pixel hierarchy.
- Why: Bing/Metra design review after Ops soft-gap work; operator needs both flow orientation and phone cognition without merging ledgers.
- See: [ops/README.md](../ops/README.md), [Brand.md](Brand.md) (desk presence + awareness strip), Ask Session Journal + Capture Decision 2026-08-05, Attention memory Decision 2026-08-05

## 2026-08-06 - Ask continuity soft gaps (summarization + episodic recall)

- Decision: Ship the memory-article soft gaps for Ops Ask without inventing a Universal Memory Engine. (1) **Session summarization** - when a Journal session exceeds keep-recent (default 4) or a char budget, build an extractive summary of older turns and keep recent turns verbatim; inject as labeled Ask-engine context (especially on new engine session / Resume / sidecar revive). (2) **Episodic recall** - deliberate only: `.\metra.ps1 ask get|recall`, `GET /api/ask/journal?sessionId=` / `?q=`, Ops Recent **Resume** and **Recall into Ask** (`recallSessionId` on `POST /api/ask`). Capture Inbox still never auto-loads into Ask or routing. Vectors stay deferred (Bucket E).
- Why: Operator asked to implement soft gaps now with Ops as the focus; continuity after desk/engine restart and "what did we discuss" needs are already useful.
- See: [Agentic-Maturity.md](Agentic-Maturity.md) (memory stores crosswalk), [ops/README.md](../ops/README.md), Memory stores alignment 2026-08-06, Ask Session Journal + Capture Decision 2026-08-05

## 2026-08-06 - Memory stores alignment (no product change)

- Decision: Confirm Building Agentic AI [Giving Your Agent Memory](https://buildingagenticai.com/blog/giving-your-agent-memory/) against existing Metra homes. The article's four/five stores map to buffer (in-thread), Journal/Attention (episodic), OCC (preferences), and deferred vectors (semantic) - **not** one memory feature. Keep Portfolio Operations Principles and Ask Session Journal + Capture Inbox unchanged: no Universal Memory Engine; Capture never auto-loads into Ask/routing; promote on affirm; vectors never replace `.\metra.ps1 routing`. Crosswalk only in [Agentic-Maturity.md](Agentic-Maturity.md) under AGENT **N**.
- Why: Operator check after prior memory work; article validates the split rather than demanding a new store.
- See: Ask Session Journal + Capture Decision 2026-08-05, Portfolio Operations Principles, [Agentic-Maturity.md](Agentic-Maturity.md) (memory stores crosswalk), Future-Development Bucket E (memory soup / vectors-as-map)

## 2026-08-06 - Production readiness checklist crosswalk

- Decision: Fold Building Agentic AI [The AI Agent Production Readiness Checklist](https://buildingagenticai.com/blog/ai-agent-production-readiness-checklist/) into [Agentic-Maturity.md](Agentic-Maturity.md) as a **crosswalk only** (not a second ladder, not an Ops score): twelve checks in five bands (Scope, Authority, Proof, Operations, Outcome); gate = named answerer + artifact; do not average greens; hard blocks (data access, cost ceilings, security review, deployment ownership) vs compensating controls with retire dates. Map checks to Metra homes (Host write gates, `verify`/G5 eval, G3 traces, G4 caps, AGENTS runbooks, named operator ownership). Use the board when raising autonomy or claiming production-ready; keep risk-proportional for answer-only Ask.
- Why: Reinforces Metra "visibility not vanity," fail-closed / Host authority, and Best path G3-G5 without inventing a readiness percentage that outvotes one red.
- See: [Agentic-Maturity.md](Agentic-Maturity.md) (Production readiness checklist), `Future-Development.local.md` (Best path G3-G5 footnotes), prior AGENT / Best path Decisions

## 2026-08-06 - Ollama / SLM system-bottleneck scar

- Decision: Attach Building Agentic AI [When the Small Language Model Isn't the Bottleneck](https://buildingagenticai.com/blog/small-language-model-bottleneck/) as the design scar for Future-Development ladder **1** (Ask engine polish / Ollama swap). After a local model clears an early faithfulness + safety screen, prefer fixing routing, context assembly, realistic eval language, and **code-path** refusals (Host apply, secrets scrub, honest degrade) over repeated model swaps. Non-negotiable guardrails do not rely on the SLM abstaining. Ollama stays one engine behind `GET /health` + `POST /v1/complete`; do not implement until the bite is activated and external reviews the plan.
- Why: Operator asked to park the article on the future Ollama path; the piece matches Metra's route-first / harness-over-model stance and warns against blaming generation for system failures.
- See: `docs/Future-Development.local.md` (ladder 1, F2 Ollama swap scar), Ask engine Decision 2026-08-01, [Agentic-Maturity.md](Agentic-Maturity.md) (Metra Ops Ask)

## 2026-08-06 - Voice Ask scar (iOS listen mode)

- Decision: Attach Building Agentic AI [Why Voice AI Agents Are Harder Than Chatbots](https://buildingagenticai.com/blog/voice-ai-agents-harder-than-chatbots/) as the design scar for Metra's parked **iOS voice + listen** path (hands-free Ask while driving). Treat voice as a real-time, lossy, single-pass medium - not "Ask chatbot + microphone." Required scars when activated: ~1s streamed STT/Ask/TTS budget, barge-in, noisy-ASR confirmation before irreversible actions, silence/turn-taking, warm handoff into desk Capture/Attention (not contact-center SIP/ACD). Voice remains Ask-class; Host still gates durable writes. Do not build native voice until the parked iOS bite is activated and external reviews the plan.
- Why: Operator asked for full voice/listen on iOS for drive-time use; the article names the failure modes that kill demos that ignore the clock and interruptions.
- See: `docs/Future-Development.local.md` (Metra iOS + ladder 1d), [Brand.md](Brand.md) (presence `listening`/`speaking`), Ask Session Journal + Capture Decision 2026-08-05

## 2026-08-06 - Ticket-first watch desk write ladder

- Decision: Metra watch intake may observe TicketTracker changes and create Attention observations while the operator is away. The write ladder is: (1) Attention observation, (2) local draft/note only (opt-in), (3) iSupport recommendation only after operator affirmation, (4) post/resolve/status only after explicit operator review, (5) Live/prod implementation remains outside watch automation. Ticket watch items are observations, not task status. Attention remains continuity memory, not a work-management system. Dismissal stays sticky until the evidence signature changes (ticket Updated timestamp or Status). Ownership: TicketTracker = facts about tickets; Metra = what to notice next. Watch intake code and Attention live in Metra. TicketTracker stays sensor + ticket-ops CLI. Phase 2 affirm UX (Metra) must call TicketTracker `recommend` - no parallel iSupport writer in Metra. Maturity: separate scorecard **Metra ticket watch intake** (Target L3 intake; loop form turn-based CLI / time-based Snapshot; not L4/L5 theater) from **TicketTracker ticket-ops** (L3 turn-based).
- Why: Operator asked Metra to watch tickets for issues without creating an unattended help desk. Separating intake from ticket mutation keeps durable writes gated and maturity scores honest.
- See: [Agentic-Maturity.md](Agentic-Maturity.md) (Metra ticket watch intake), `Future-Development.local.md` (F3.x), `.\metra.ps1 watch tickets`, Attention memory Decision 2026-08-05

## 2026-08-06 - AGENT crosswalk and reversibility in maturity model

- Decision: Fold Building Agentic AI [What Counts as Agentic AI](https://buildingagenticai.com/blog/what-counts-as-agentic-ai/) into [Agentic-Maturity.md](Agentic-Maturity.md) as crosswalk only (not a second ladder): AGENT letters (A/G/E technical; N/T deployable), external autonomy 0-5 vs Metra L1-L6 map with explicit "do not equate numbers" warning, and **reversibility routing** (easy-to-undo runs free; irreversible pauses for operator/Host - agent proposes, person disposes). Optional scorecard fields: Reversibility, AGENT notes. Park soft follow-ons in Future-Development: **G4** step/cost caps (runaway loop fence), **G5** ops playbook eval sets (destination + route) - after G1 prove; do not jump Best path queue.
- Why: Article aligns with Metra "higher is not always better" and write ceilings; crosswalk prevents ladder-number confusion and names the reversibility pattern already embodied in Propose-Confirm-Apply.
- See: [Agentic-Maturity.md](Agentic-Maturity.md), `Future-Development.local.md` (Best path footnotes G4/G5), prior Best path / Agentic maturity entries

## 2026-08-06 - Best path closes Agentic Engineering gaps

- Decision: After comparing Metra to System Design One [Agentic Engineering](https://newsletter.systemdesign.one/p/agentic-engineering), park a sequenced **Best path** in Future-Development (Arc G): **G1** goal-judges for incomplete L5 playbooks (first); **G2** AGENTS.md as code (lean, human-curated, Makefile discipline); existing procedure skills spike after G2; **G3** agent session tracing last (retrieve Cursor/transcripts before new SaaS). Shared hard offs: skills marketplace, LangSmith-as-product, Ops maturity %, auto-promote from traces. Metra stays ahead on institutional routing and write ceilings; Best path closes goal-judge reliability, config hygiene, and provable L6 - not framework chasing.
- Why: Operator asked to be at Metra's best; gap close must stay sequenced and demotable vs Arc A.
- See: `docs/Future-Development.local.md` (Best path), [Agentic-Maturity.md](Agentic-Maturity.md), agent trends glean entry

## 2026-08-06 - Agentic maturity loop forms by exit

- Decision: Add **forms of loops (by exit)** under L5/L6 in [Agentic-Maturity.md](Agentic-Maturity.md): turn-based (closes on operator), goal-based (closes on judge/check), time-based (closes on clock), proactive (re-arms on events). Not new maturity levels - exit vocabulary for control loops. Rule: pick the loop by its exit, not its trigger; do not grant L5 for timer exits or human skim. Goal-based is the default shape for claiming L5. Proactive stays high-ceiling (safety/policy) and is refused for unsupervised systems-of-record writes without an allowlist. Optional scorecard field `Loop form`. Source: operator TikTok glean (Claude Code agentic loops / forms of loops); interim screenshots under operator `AI Work` drop folder.
- Why: Starting loops is over-taught; stopping them is the governance scar. Exit taxonomy prevents `/loop` vs `/goal` confusion from inflating maturity scores.
- See: [Agentic-Maturity.md](Agentic-Maturity.md) (Forms of loops), prior Agentic maturity entries in this file, `Future-Development.local.md` (Ask image intake interim path)

## 2026-08-06 - Agentic maturity external review scars

- Decision: Keep [Agentic-Maturity.md](Agentic-Maturity.md) as workflow governance (not AI prestige). Fold external review additions without new levels: (1) **Evidence quality** annotation on scorecards (`weak` / `adequate` / `authoritative`) - tool available is not tool trusted; no L3a/L3b. (2) **Ceiling reason** (`policy` / `safety` / `compliance` / `cost` / `technical` / `none`) so ceilings are not ambiguous later. (3) **On hard stop** recovery triplet for L5/L6 (what failed, where evidence, next operator action) so fail-closed is operational. Reaffirm: capability vs control split; institutional routing as L2; fail-closed required for L5; durable writes separated from maturity / Propose-Confirm-Apply; higher is not always better.
- Why: Review confirmed gaming resistance and governance fit; the three additions prevent forgotten ceiling intent, weak single-signal "grounding," and shrug-and-return validation theater.
- See: [Agentic-Maturity.md](Agentic-Maturity.md), prior Agentic maturity model entry in this file

## 2026-08-06 - Agentic maturity model (workflow completeness)

- Decision: Adopt [docs/Agentic-Maturity.md](Agentic-Maturity.md) as the shared **agentic maturity** reference for portfolio workflows. Levels L1-L6 (Basic, Router, Tool calling, Multi-agent, Autonomous check, Loop engineering). L1-L4 are capability layers; L5-L6 are control loops. Completeness means Current meets a **declared Target** with that level's required gates - not "everything is L6." Institutional routing (Metra `routing` / sticky primary) counts as L2. Durable writes stay operator- or Host-gated unless a workflow documents unsupervised authority. Agents use scorecards (Current / Target / Gaps / Completeness) when modeling current or future development; prefer gap lists over portfolio-wide percentages. Do not add a maturity score strip to Ops health (visibility, not vanity metrics). Homes cheat sheet gains **How mature?** -> `docs/Agentic-Maturity.md` (design metric, not a fourth marketing triangle leg).
- Why: Workflows needed a shared vocabulary and completeness metric for agentic design without inventing a second health dashboard or equating long chats with loop engineering.
- See: [Agentic-Maturity.md](Agentic-Maturity.md), [Context-Routing.md](Context-Routing.md), Portfolio Operations Principles in this file, `AGENTS.md`

## 2026-08-05 - Ask Session Journal + Capture Inbox

- Decision: Ask produces two artifacts only - **Session Journal** (canonical conversation evidence in `docs/ops-ask-log.local.json`) and **Capture Inbox** (thin portfolio intake in `docs/ops-capture.local.json` that references journal/place evidence via immutable `derivedFrom`). Do not invent a Universal Memory Engine or merge OCC + Decision Registry + Decisions + Future Development. Journal stores chrome-stripped operator-facing answers with `sessionId`, `turnIndex`, `origin`, and `client` (`X-Metra-Client`). Capture stores framing + lineage pointers - never a second full transcript. Capture is never auto-loaded into routing, ranking, classification, or Ask prompts. Observation is cheap (Ask-class journal/capture writes from desk/phone/iOS); governance is deliberate (promote on affirm into an existing Portfolio Operations home via CLI/Host - Future Development append is local; OCC/Decision Registry stay candidate-only; tracked policy/AGENTS stay Host/CLI). Keep in view (Attention Hold) is distinct from Save for portfolio (Capture). Cap/rotate is a recent continuity window - not permanent omniscience. Prefer `.\metra.ps1 ask` / `.\metra.ps1 capture` over inventing cross-chat recall. Phone must not write `Decisions.md` / OCC render / AGENTS directly.
- Why: Thin ask log could reconstruct neither the conversation nor the idea. Operators need remember + save without collapsing intake into always-on memory or collapsing observation into governance.
- See: `scripts/private/Capture.ps1`, `Add-MetraDeskAskEntry`, `/api/ask` + `/api/capture*`, [ops/README.md](../ops/README.md), [Customizing-Metra.md](Customizing-Metra.md), `AGENTS.md`, [SECURITY.md](../SECURITY.md)
- Future: native Metra iOS Ask+Capture client against the same HTTP contracts (parked in Future-Development.local.md); voice + listen design scar in Decisions 2026-08-06 Voice Ask scar; cross-product / multi-home Capture promote in Decisions 2026-08-08 and Future-Development Cross-product Ask Capture (ladder 2b)

## 2026-08-05 - Route something (portfolio landing zone)

- Decision: Route Something is Metra's landing zone. It accepts work in whatever form it arrives (text, clipboard paste, path refs, file upload to local quarantine) and recommends a durable home without creating one automatically. Classify / Handoff is retired from the Ops UI; `Get-MetraDeskHandoff` remains for Ask internals. Ask shows a quiet Where chip only when the route is weak or ambiguous, with optional "This belongs in…" corrections that create Decision Registry candidates and place memory. Recommendation cards teach with Recommended home, Why, What happens there, and Your move (Copy / Keep in view / affirm for learning). Keep in view maps to Attention Hold. Place learning stores confirmations/corrections in `docs/ops-place.local.json` and enriches Why on later routes. When `bindTailscale` is on, Ops orchestrates Tailscale Serve so the share URL is HTTPS (secure context for phone clipboard); Serve is not required to run Metra; Funnel stays out of scope. Quarantine uploads are Ask-class reach; durable homes stay Host-gated.
- Why: Operators shove ticket text, screenshots, and notes at Metra from phone-over-Tailscale - Classify was builder language, text-only intake felt fake, and plain HTTP blocked clipboard APIs.
- See: `scripts/private/Place.ps1`, `scripts/private/OpsServe.ps1`, `scripts/private/OpsBinding.ps1`, Ops Route panel, [ops/README.md](../ops/README.md), [SECURITY.md](../SECURITY.md)

## 2026-08-05 - Attention card copy is plain by default

- Decision: Next attention headlines, whyNext, resolveCopy, and doneWhen use plain language for every desk mode. Advanced desk reveals technical detail (original content, command, path, type/confidence meta). General mode stays action-first: what is wrong, why now, what to do.
- Why: Default Ops copy assumed CLI/git fluency and buried the next step under enums and meta tags - the desk is for operators who may not be technical.
- See: `Get-MetraAttentionPlainSummary`, `Get-MetraAttentionWhyNext`, Ops AttentionCard, [ops/README.md](../ops/README.md)

## 2026-08-05 - Open in editor is a desk-process launch, not a browser trick

- Decision: `POST /api/open` launches the operator's editor from the desk process. Preference `editorCommand` accepts `auto` (Cursor, then VS Code, then Windows default), `cursor`, `code`, `system`, or a full executable path; default is `auto`. `editorCommand` may be a custom executable path intentionally (not limited to cursor/code/system); a missing custom path falls back to Windows default. Path must be an existing folder inside a configured root or the Metra home (`Test-MetraPathWithinRoot`). Locality: deny Serve proxying, allow loopback, allow validated `X-Metra-Local-Session`, then own-IP match as supplemental. UI order stays bridge, then `/api/open`, then clipboard (with an `execCommand` fallback for plain-http origins).
- Why: Clipboard-only degrade was the whole feature in a browser, and the async clipboard does not exist on non-secure share URLs, so Open in editor silently did nothing. Identity signals beat brittle IP ownership for MagicDNS; a genuinely remote peer still cannot spawn processes.
- See: `scripts/private/OpsOpen.ps1`, `scripts/private/OpsServer.ps1` (`/api/open`), [ops/README.md](../ops/README.md), [SECURITY.md](../SECURITY.md)

## 2026-08-05 - Attention memory (continuity, not work management)

- Decision: Attention memory exists to preserve continuity of observations and operator intentions. It is not a work management system and does not make claims about completion status. Observations (`active` / sticky `dismissed` / `autoClosed`) are separate from operator Holds (temporary parking). Quick scans never close attention; items auto-close only when a full scan covers that kind and confirms absence. Sticky dismiss stays until `evidenceSignature` changes. Confidence (`fresh` / `likelyStale` / `needsRevalidation`) affects ranking so stale ghosts do not own the top slot. `whyNext` is first-class. Hold quietly nudges durable homes (TicketTracker, Decision Registry, OCC, Future Development). Store: `docs/ops-attention.local.json` (gitignored).
- Why: Quick refresh was wiping Next attention because the desk derived a single ephemeral item and skipped git/verify on quick snapshots - Metra forgot what it meant to say. Treating dismiss as "done" would claim knowledge Metra does not have.
- See: `scripts/private/AttentionMemory.ps1`, `ConvertTo-MetraDeskPayload`, Ops Next attention panel, [ops/README.md](../ops/README.md)

## 2026-08-05 - Tailscale MagicDNS share URL

- Decision: When `bindTailscale` is on, Ops listens on loopback, Tailscale IPv4, and MagicDNS (from `tailscale status --json` Self.DNSName) when available. ShareUrl / BrowserUrl prefer MagicDNS; the IP remains a listener. Local `http://metra/` stays attached when hosts + URL ACL are already present.
- Why: IP-only share URLs are hard to remember; a reserved MagicDNS URL ACL without a matching HttpListener prefix returns 503.
- See: `scripts/private/OpsBinding.ps1` (`Get-MetraOpsTailscaleDnsName`, `Get-MetraOpsTailscaleBinding`), [SECURITY.md](../SECURITY.md)

## 2026-08-04 - Secure Ops Slice 7/8: webview bridge + Tailscale reach

- Decision: Ship the VS Code-family Metra Ops webview bridge under `integrations/vscode-metra-ops` with page contract `requestProposalApply` / `askInChat` / `openWorkspacePath` / `copyText` and host replies `surfaceReady` / `applyStatus`. Tab titles use `{Project}: subject`. Browser without bridge keeps HTTP + clipboard degrade. Opt-in `bindTailscale` prefs add dual loopback+Tailscale HttpListener prefixes for reach (view/ask). Host issues `%LOCALAPPDATA%\Metra\ops-local-session.token`; non-loopback propose/`request-apply` require `X-Metra-Local-Session`. Loopback-only `GET /api/local-session` may mint/read the token for the operator machine. Tray Apply once still gates every disk write. Tailscale Serve is the supported HTTPS front when bindTailscale is on (orchestrated at Ops start); Metra still runs without Serve on loopback. Funnel stays out of product scope.
- Why: Slice 6 Resolve UI needed an IDE surface and a real non-loopback gate before operators test phone/coworker share; stubbed session accept without Host issue was incomplete. Later Route something made HTTPS part of phone clipboard reach.
- See: `ops/src/bridge.ts`, `integrations/vscode-metra-ops/`, `scripts/private/OpsSession.ps1`, `scripts/private/OpsBinding.ps1`, `scripts/private/OpsServe.ps1`, [SECURITY.md](../SECURITY.md), [Integrations.md](Integrations.md)

## 2026-08-04 - Routing precedence; no product-name trigger laundry list

- Decision: New-stop routing precedence is: existing TicketTracker thread (lane continuity) > 6-8 digit ticket id > ticket/helpdesk vocabulary > TicketTracker solutions-index keywords > technical project score > Metra home (ask once). Do not accumulate product, app, or vendor names as TicketTracker `projects.json` triggers - registry triggers stay workflow vocabulary (`ticket`, `isupport`, `helpdesk`, `incident`, …). Recurring product keywords live in TicketTracker `solutions/README.md` and reinforce CLI routing when present. Remove Datamart from TicketTracker `related` (reference source, not an operational next hop). Always-on `project-routing.mdc` owns keep-established-primary immediately after primary selection. Portfolio policy; refuse OCC promote.
- Why: Agents still loaded handoff-eager always-on routing while symptom-only and bare ticket-id queries fell to Metra score 0; stuffing every helpdesk product into registry triggers does not scale and fights technical-project scoring; Datamart on Related invited the wrong investigate hop.
- See: `.cursor/rules/project-routing.mdc`, `scripts/private/Routing.ps1` (`Get-MetraRoutingAmbiguity`), TicketTracker `solutions/README.md`, `docs/Routing-Scenarios.md`, `projects.json` (TicketTracker related)

## 2026-08-04 - In-thread sticky primary; ticket-ops vs investigate

- Decision: Once a chat establishes a primary stop (especially TicketTracker via ticket id or helpdesk triggers), keep that primary for subsequent turns unless the operator names another project, asks for a technical deep dive, or the current ask clearly requires a different stop. Do not re-route from symptom words alone on every turn. For ticket threads, classify each follow-up: **ticket-ops** (status, email draft, `post` / `recommend` / `resolve`, Waiting on Customer, correspondence) stay in TicketTracker; **technical investigate** (explicit dig into a system, or evidence that ticket-ops cannot finish) may open one technical project, then return outcomes to TicketTracker for durable writes. Warehouse / Datamart-style surfaces are read/reference for agents - not update destinations for ticket "fix/change" work. This is portfolio routing policy (Decisions + base persona + TicketTracker AGENTS); refuse OCC promote for it.
- Why: Ticket chats that opened correctly on TicketTracker were re-interpreted mid-thread as product/domain work (RoutingTerms like thrive matching nothing, brief forcing early technical handoff, Datamart treated as a write stop). Operators treat a ticket-opened chat as a ticket thread; per-utterance handoff-eager routing burned time and skipped `post`/`resolve`.
- See: `.cursor/rules/metra-persona.mdc`, `AGENTS.md` (Route first), `docs/Context-Routing.md`, TicketTracker `AGENTS.md`, Datamart `AGENTS.md`

## 2026-08-04 - Secure Ops Propose-Confirm-Apply (Host owns disk writes)

- Decision: Metra Ops may become the desk; the tray Host remains the hands. The browser never writes the workspace. Metra Ops proposes and previews. The tray Host is the only process that applies. Web-originated change requests are untrusted proposal objects until the user-session Host validates, confirms, applies, and audits them. Slice 3 owns what is legal; Slice 4 owns preview; Slice 5 owns truth. Proposals are a security boundary: after `contentHash` is calculated the canonical body is immutable (edits require a new id/hash/nonce); `schemaVersion` is required and the Host rejects unknown versions instead of partial-apply; status is `draft` -> `pendingApply` -> terminal `applied` | `rejected` | `expired`. Ops HTTP exposes create/preview/`request-apply`/status only - never an endpoint named `/apply`. Native Host confirmation uses Apply once (not browser-only confirm). Replace requires matching `previousHash`; no replace-if-changed. Reach and authority stay split: non-loopback may view/ask; proposal create and request-apply require a local Host session marker unless a later product decision loosens that. Large-scale refactors stay editor-first. Editor handoff is the first-class escape for open-ended or out-of-policy work.
- Why: HTML Ops is replacing canvas as the regular-user desk. Without a write boundary locked before the UI is beloved, request-apply drifts into remote Invoke-Expression with buttons. Dual-pass validation and Host-only apply keep teacher/coworker reach useful without granting anonymous disk authority.
- See: [SECURITY.md](../SECURITY.md), Cursor plan `attention_resolve_actions_bcb3e7aa`, [Future-Development.local.md](Future-Development.local.md) (Secure Ops scar)

## 2026-08-11 - Setup regenerates context pack and self-doc as a pair

- Decision: `.\metra.ps1 setup` / `Initialize-Metra` runs `Update-MetraSelfDocumentation` immediately after `Export-MetraContextPack`, returns `SelfDocumentation` / `Proposal` / `Tasks` on the result object, and declares the step inventory via `Get-MetraSetupTasks`. Setup also ensures the proposal store root exists (`Get-MetraProposalStoreRoot`). New setup capabilities should extend the task list rather than growing an ad-hoc god function.
- Why: Context pack without self-doc leaves Overview/canvas stale after onboarding; pairing them keeps "known-good checkout" trustworthy for adoption.
- See: `scripts/private/Setup.ps1`, `docs/Context-Routing.md`

## 2026-08-11 - Self-doc documents live routing behavior

- Decision: `.\metra.ps1 selfdoc` verifies standing sample asks with `Get-MetraRoutingAmbiguity` (present projects only). Featured order comes from `routing.featuredProjects` and/or project `featured: true` - not a hard-coded list in `SelfDocumentation.ps1`. Also writes `%LOCALAPPDATA%/Metra/selfdoc/selfdoc-routing-examples.json` as a living validation suite (ticket id, home fallback, verified asks). Overview and canvas show why (ticket-id / trigger-phrase / home-default / ...) so adoption docs cannot claim routes the engine will not take.
- Why: Registry-only examples drift from ticket precedence and home-first routing; behavior docs keep Overview/canvas trustworthy as the intelligence layer evolves.
- See: `scripts/private/SelfDocumentation.ps1`, `docs/Context-Routing.md`, `%LOCALAPPDATA%/Metra/selfdoc/selfdoc-routing-examples.json`
- Amends: 2026-08-04 "Self-doc refresh is a required step after route changes"

## 2026-08-04 - Self-doc refresh is a required step after route changes

- Decision: `.\metra.ps1 selfdoc` regenerates standing route examples into the self-documentation canvas embed, `docs/Overview.md` markers, `%LOCALAPPDATA%/Metra/selfdoc/selfdoc-routes.json`, and the tracked canvas template. After registry trigger, purpose, or project-row changes that should appear in the explain surface, operators and agents must run `selfdoc` (or `Export-MetraSnapshot -RefreshSelfDocumentation`) - do not hand-edit the generated route table or `SELFDOC_ROUTES` embed. (Amended 2026-08-11: examples are live-routing verified; snapshot no longer refreshes selfdoc by default - see "Snapshot export stays focused".)
- Why: Leadership asked for visual self-docs; those docs go stale the first time a route changes unless refresh is an explicit, repeatable product operation.
- See: `scripts/private/SelfDocumentation.ps1`, `docs/Context-Routing.md`, `.\metra.ps1 selfdoc`

## 2026-08-04 - Self-documentation is a Cursor canvas; Overview.md is the prose twin

- Decision: Rename `docs/Demo.md` to `docs/Overview.md`. The visual primary for Metra self-documentation is the Cursor canvas `metra-self-documentation.canvas.tsx` (tracked template: `integrations/cursor/metra-self-documentation.canvas.tsx.template`). Pictures-first: route diagram, thin stack, two channels. Overview.md remains the sendable email/print twin. Ops Ask and the Ops board canvas stay separate UI leaders; this canvas is the explain surface, not the ops desk.
- Why: Leadership feedback (Thomas) - technical questions are answered faster with pictures than more prose. Demo naming no longer matched a leave-behind or a self-doc site.
- See: Cursor projects canvases path, `docs/Overview.md`, `integrations/cursor/metra-self-documentation.canvas.tsx.template`
- Supersedes: 2026-08-04 "Demo.md is an audience leave-behind" (role moves to Overview + canvas)

## 2026-08-04 - Demo.md is an audience leave-behind, not talk notes

- Decision: `docs/Demo.md` is a standalone brief for colleagues and leadership after a walkthrough (or without one). Lead with middle path, what Metra is, vision/institutional fit (including growth paths and light campus posture contrast), how it works, and Q&A. No speaker stage directions. Live demo beats stay optional in chat or a separate presenter cut if needed later.
- Why: The CIO/audience need something sendable. Talk-note framing ("say this slowly," "if faces look blank") does not travel well as email or handout.
- See: `docs/Overview.md` (formerly Demo.md), README / Brand / Customizing / Integrations pointers
- Supersedes in part: 2026-08-03 "coworker talk is pitch-first" (story spine remains; document role is leave-behind)
- **Superseded by:** 2026-08-04 Self-documentation canvas + Overview.md

## 2026-08-03 - Ops desk prefers http://metra/ when port 80 is free

- Decision: Prefer a port-free Ops URL **`http://metra/`** when TCP port 80 is free and hosts + HTTP.sys URL ACL can be set for the current user. Persist the choice in `docs/ops-preferences.local.json` (`opsPort`, `browserHost`, `preferFriendlyUrl`). When port 80 is busy or elevation fails, fall back to **`http://127.0.0.1:7380/`** (safe default for every install). Interactive `.\metra.ps1 setup` asks once when port 80 is free; non-interactive setup auto-prefers friendly when free. Explicit CLI `-Port` still wins. HttpListener registers both `http://127.0.0.1:80/` and `http://metra:80/` so probes and the hostname URL work. Ask sidecar stays on 7381.
- Why: Operators should not memorize 7380. Port 80 cannot be a hard product default because coworkers may already run IIS/Docker there - detect and ask/fallback instead.
- See: `scripts/private/OpsBinding.ps1`, `Initialize-MetraOpsDeskBinding`, `Invoke-MetraSetup`, `docs/ops-preferences.local.json`

## 2026-08-03 - Ops supervision adopts, retries, and reports

- Decision: The tray supervisor keeps the desk up under three rules. **Adopt:** any live desk on the supervised port is supervised, including one started by console `ops` or restarted outside the tray - the host no longer declines to watch a child it did not spawn. **Retry with backoff, never surrender:** a dead desk is restarted on a widening interval (5s, 15s, 60s, then 300s) until it answers or the operator chooses **Stop desk**; the previous one-restart budget is gone. **Report:** `ops-host-state.json` carries a heartbeat (`updatedAt`, `childPid`, `consecutiveFailures`, `hostPid`) written on change or every 30 seconds, and supervision events append to `%LOCALAPPDATA%\Metra\ops-host.log` (rotates at 256 KB). Process liveness stays the health signal, so a desk busy with a long Ask is never restarted. Reboot coverage is the per-user Startup shortcut ("Start with Windows"); a Scheduled Task that also revives a dead **tray host** mid-session stays deferred.
- Why: The board went offline for hours while the tray sat healthy. Two latches caused it: the tick returned early whenever the child was not host-owned, and a single failed restart disabled supervision permanently. Neither wrote state or a log, so the state file still read "running" and there was no evidence of when the desk died.
- See: `scripts/private/OpsHost.ps1` (tray tick, `Get-MetraOpsHostRestartDelaySeconds`, `Update-MetraOpsHostHeartbeat`, `Write-MetraOpsHostLog`), `tests/Metra.Tests.ps1` (Metra Ops host)

## 2026-08-03 - Canvas board stays alongside the HTML Ops desk

- Decision: Keep the Cursor canvas Ops board as a supported surface for now. The HTML Ops desk remains the primary board, and the canvas stays a read-mostly in-editor view refreshed by `snapshot`. Retiring the canvas is not scheduled; revisit only if maintaining both surfaces starts costing more than the in-editor view returns.
- Why: The canvas is useful when the desk is not open or the operator is already in Cursor, and it survives desk restarts. Removing it now would trade a working surface for a small maintenance saving.
- See: `scripts/private/Snapshot.ps1` (canvas embed), `%LOCALAPPDATA%/Metra/desk/canvas-snapshot.json`, `.\metra.ps1 snapshot`

## 2026-08-03 - Durable-write home classification (before propose)

- Decision: When Metra would recommend a durable write (remember / promote / playbook / note), **classify the home first**, then propose only that home. Do not default to OCC. Classification:

  | Kind of durable fact | Home | Not |
  |---|---|---|
  | Soft collaboration rhythm across the portfolio | OCC / `profile` | Project playbooks |
  | Desk familiarity numeric register (humor-desk) | **Retired 2026-11-12** - use operator working-notes (`%LOCALAPPDATA%\Metra\operator-working-notes.local.json`) | OCC, Decision Registry, Notion |
  | Operator working notes (Stated/Observed/Moments) | `%LOCALAPPDATA%\Metra\operator-working-notes.local.json` (pack `machine-data/...`) | OCC, Decision Registry, Notion, station zips |
  | Portfolio-wide product / routing / persona policy | `docs/Decisions.md` or base `metra-persona.mdc` | OCC |
  | Project-local how-to / triage / runbook | That project's `AGENTS.md` (or README) | OCC, Decision Registry |
  | Recurring ticket pattern with reusable write-up | TicketTracker `solutions/` (+ index) | OCC |
  | Operator-private why-we-chose scar for a stop | Decision Registry | OCC, AGENTS.md dump |
  | Ticket evidence / session outcome | TicketTracker `note` / `post` / `recommend` | OCC |

  OCC refuse list expands beyond portfolio-wide product rules: also **refuse** OCC promote for project-local playbooks, module runbooks, single-project triage order, and TicketTracker solution write-ups. Name the correct home and ask whether to write there instead. When proposing a durable write in chat, say the home explicitly (e.g. "Colleague AGENTS.md, not OCC").
- Why: A stuck-Colleague playbook was almost proposed as an OCC soft guideline. OCC is always-on and capped; stuffing per-module runbooks there blurs homes and bloats the learned overlay. The Portfolio Operations Principles map already named the homes; agents still needed an explicit classify-before-propose rule.
- See: `.cursor/rules/metra-persona.mdc` (Operator Communication Contract), `AGENTS.md`, [Customizing-Metra.md](Customizing-Metra.md), Portfolio Operations Principles in this file

## 2026-09-05 - HQ machineRole short-circuits Desk Mode

- Decision: When durable desk preferences set `machineRole` to `Hq`, `Get-MetraDeskMode` returns `Standalone` (local Ops allowed) without requiring MagicDNS/Tailscale self-match on `opsBaseUrl`. Satellite vs HQ Client remains URL-driven for non-Hq roles. HQ may keep a self MagicDNS `opsBaseUrl` for Serve reach; that URL must not classify the jumpbox as a satellite client when Tailscale CLI/path detection blips.
- Why: Jumpbox prefs (`%LOCALAPPDATA%\Metra\ops\preferences.json`) had an empty `machineRole` after ledger migration; `opsBaseUrl` still pointed at this machine's MagicDNS. Desk Mode then depended only on Tailscale identity equality, so a failed DNS helper made HQ look like Mode B and refused local Ops. Operator restored `machineRole=Hq`; code now honors that role as the durable host authority.
- See: `Get-MetraDeskMode` in `scripts/private/Profile.ps1`; `Set-MetraDeskPreferences`; `Test-MetraOpsBaseUrlIsLocal`; `Get-MetraOpsTailscaleDnsName`

## 2026-09-23 - MetraHost.exe is the preferred tray process

- Decision: The interactive Ops Host tray prefers a dedicated WinForms process `MetraHost.exe` (`host/MetraHost`) over a long-lived hidden `powershell.exe` / `pwsh.exe` message loop. Ownership stays **Host -> Ops -> Ask**; Ops start/stop/open still go through the Metra module via `Invoke-MetraOpsHostBridge.ps1`. `Metra-Ops.cmd` and `Start-MetraOpsHost` launch the exe when published (`host/MetraHost/publish`), otherwise fall back to the PowerShell tray. Crash of the tray still must not kill a busy desk (Exit/Stop menu paths stop Ops explicitly). `MetraOpsDesk` Scheduled Task remains the unattended reach layer.
- Why: A hidden PowerShell Host shares process identity with every other script shell, ties poorly to agent/console parents, and is easier to accidental-kill. A named exe keeps Start Menu / Task Manager / supervision identity clear without turning Host into a Windows Service.
- See: `host/MetraHost/`, `Metra-Ops.cmd`, `scripts/bootstrap/Invoke-MetraOpsHostBridge.ps1`, `scripts/private/OpsHost.ps1`, Decision 2026-08-01

## 2026-09-21 - Ops Ask reach layer may run unattended via Scheduled Task

- Decision: Host **UX** remains a user-session desktop tray (`.\metra.ps1 host`). The **reach layer** (Ops desk + Ask sidecar) may additionally run under Scheduled Task `MetraOpsDesk` (At startup, run whether the user is logged on or not) so Tailscale Serve / phone Ask stay up without an interactive logon. Ownership chain stays **Host -> Ops -> Ask** when the tray is present (tray adopts a running desk; never starts Ask directly). A true Windows Service (SCM) for Host remains deferred. Task install uses Windows Task Scheduler credential storage (LSA) via `Register-ScheduledTask` password at install time - do **not** write the HQ account password into Metra config, `%LOCALAPPDATA%\Metra`, or User environment alongside `CURSOR_API_KEY`. `CURSOR_API_KEY` stays User (or Process/Machine) environment as today. Prerequisite: Tailscale installed in machine-service mode so Serve works without a desktop session.
- Why: Remote Metra inquiries over Tailscale need Ops+Ask after reboot without someone at the desk; converting the NotifyIcon Host into a service would force account/secret questions and break tray UX. Separating reach (Task) from Host UX preserves both.
- See: `scripts/private/OpsDeskTask.ps1`, `.\metra.ps1 host task`, `ops_ask_sidecar_stability` plan, Decision 2026-08-01 (desktop Host UX - reach-layer amendment)

## 2026-08-01 - Ops host is a desktop app before a service

- Decision: Metra behaves like a **desktop application** before it behaves like a **Windows Service**. The normal front door is a **user-session tray supervisor** (`.\metra.ps1 host` / Start Menu Metra Ops) that keeps the HTML Ops desk alive without a console window. Ownership chain is mandatory: **Host -> Ops -> Ask** - the tray starts and stops only the Ops child; Ops alone starts and stops the Ask engine. Second Start Menu click opens the browser when the desk is already up (no second instance, no bind conflict). Optional "Start with Windows" lives in the tray menu only - no installer checkbox or SCM registration in this bite. Console `.\metra.ps1 ops` remains the operator/debug escape hatch. A true Windows Service for Host, and installer-bundled Node, stay deferred until packaging is ready. **Reach-layer amendment (2026-09-21):** Ops+Ask may run under Scheduled Task `MetraOpsDesk` for unattended Tailscale reach - see Decision 2026-09-21; Host UX remains desktop. Host debug state lives in `%LOCALAPPDATA%\Metra\ops-host-state.json`.
- Why: Closing the browser (or the PowerShell console) previously killed Metra and made it feel like a script. User-session hosting keeps user secrets, user state, and tray identity aligned; jumping to SCM early forces account and secret questions before Ask packaging is ready.
- See: `scripts/private/OpsHost.ps1`, `scripts/bootstrap/Start-MetraOpsHost.ps1`, `Metra-Ops.cmd`, `.\metra.ps1 host`, [Future-Development.local.md](Future-Development.local.md)

## 2026-08-01 - Ask engine (Metra gets a voice)

- Decision: Architectural center of gravity for the regular-user arc moves from routing polish to **user experience**. HTML Ops established the desk ("where do I click?"); Ask establishes the **voice** ("what do I do?"). Target flow: Open Metra -> Ask Metra -> route correctly -> answer -> optional open Cursor to build. **Cursor is one engine under Engine**, not the product - users say "I asked Metra," not "I opened Cursor." Ask is AI-by-default when a selected engine is available, behind a replaceable contract (`GET /health`, `POST /v1/complete` on loopback). **Route-first is mandatory** (Ask never bypasses routing; differentiator is start-from-the-right-place then answer). **HTML Ops is answer-only**; Cursor IDE is for builds - no half-editing from the browser. Capability discovery distinguishes not-runnable / available / selected via `ask.enabled` + `ask.engine` in config. Degraded Ask is brutally honest (no greeting regex theater, no routing preview dressed as chat). v1 Cursor engine is a Node sidecar (`engines/cursor`, `@cursor/sdk` local) auto-started with `.\metra.ps1 ops` when selected and Node + API key exist - **operator-tier temporary**. Shipping Node + sidecar in the installer for non-technical users is explicit follow-on debt, not forgotten. Ollama/local model is a later engine behind the same contract. Classify stays routing-only. Inside-Cursor Plan-mode build handoff is deferred.
- Why: Ask shell without a model made the chat UI imply a conversation partner it could not be. Replaceable engines, route-first, and answer-only boundaries age better than wrapping Metra around Cursor.
- See: `engines/cursor/`, `scripts/private/AskEngine.ps1`, `scripts/private/Snapshot.ps1`, `scripts/private/OpsServer.ps1`, `metra.config.example.json`, `.\metra.ps1 ops`, [Future-Development.local.md](Future-Development.local.md)

## 2026-08-01 - Ops desk stops on Ctrl+C, not on the host

- Decision: The Ops accept loop must never register a scriptblock `ConsoleCancelEventHandler`. Interrupt handling relies on PowerShell's own Ctrl+C: poll `BeginGetContext` with timed waits so a pipeline stop lands between statements, then release the listener in `finally`. A desk records its process id under `%LOCALAPPDATA%\Metra\ops-<port>.pid`; `.\metra.ps1 ops -Stop [-Port n]` frees a port, falling back to the HTTP.sys request-queue owner when the pid file is gone. Launching `ops` against a port that already answers opens the running desk instead of throwing.
- Why: `[System.ConsoleCancelEventHandler] { ... }` is invoked on the console control thread, where the scriptblock cannot run while the runspace sits in the accept loop; the resulting failure killed the whole terminal and left an orphaned process holding port 7380, which then blocked every restart with a bind conflict. Related: `Import-PowerShellDataFile` does not reliably resolve from module scope under Windows PowerShell, so `/api/meta` reads the module version instead; the bootstrap must splat a hashtable, since array splatting binds positionally and silently dropped `-Port` and every switch.
- See: `scripts/private/OpsServer.ps1`, `scripts/bootstrap/Start-MetraOps.ps1`, `.\metra.ps1 ops -Stop`

## 2026-08-01 - Metra is home destination

- Decision: Treat **Metra** (this orchestration checkout) as a real **destination project** and the **default / home route** until another project wins confidently. Shared registry entry `Metra` with `routing.homeDestination` / `defaultEntry` = `Metra`. Sibling folder scans still skip `_meta` / `_metra` / `Metra` folder names, but `Get-MetraProjects` injects Name=`Metra` mapped to `Get-MetraRoot()`. Routing / desk Ask / Classify stay on Metra when no match or only weak incidental scores (`score < 2`). Ticket/helpdesk work still starts in TicketTracker when ticket triggers score. Metra-Bing-Review remains a local review checkout and must not steal bare "metra" asks.
- Why: HTML Ops "Hello Metra" was routing to Metra-Bing-Review because Metra itself was not a destination. Users need a place to stand on the product until work clearly belongs elsewhere.
- See: `projects.json`, `scripts/private/Projects.ps1`, `scripts/private/Routing.ps1`, `scripts/private/Snapshot.ps1`, `.\metra.ps1 ops`, `.\metra.ps1 routing -Query`

## 2026-08-01 - HTML Ops primary desk (home screen)

- Decision: For non-technical users, the primary Metra surface is the **installer + HTML Ops desk**. **Cursor (including the Ops canvas) is an advanced IDE interface**, not the default. HTML Ops defaults to **Route-first General** (Ask, one next-attention item, Classify/Handoff). Additional tabs (Projects, Recent, Health) are **opt-in via Settings (Advanced desk)**. Stack: **Vite + React face** under `ops/` with a **PowerShell localhost API** brain; ship prebuilt `ops/dist` so end users need **no Node** for the desk face. **One brain, many faces** - a shared desk/snapshot payload feeds the HTML desk and the Cursor canvas (do not invent separate Canvas/Desk/Installer payload builders). Health on the desk is **visibility only**: missing AGENTS, git not checked / unavailable, snapshot stale - no scores, grades, or percent. Ask is the voice path: when an Ask engine is selected and available it answers after routing; when not, Ask degrades honestly (see Ask engine decision). Durable portfolio state stays CLI/chat - the desk is a retrieval surface.
- Why: Deven-class use showed the pain is needing a place to stand after install, not more Foundation routing/coverage polish. People tolerate weak features; they do not tolerate not knowing where to click. Operator-shaped multi-tab homes push non-technical users away. Layers for prioritization:

```text
Foundation   Done enough   (routing, ctx, decisions, coverage, topology)
Product      Shipped       (installer, website, home folder, setup, upgrades)
Experience   Primary focus (HTML desk, Ask, project activation, local AI)
```

- See: `ops/`, `scripts/private/OpsServer.ps1`, `.\metra.ps1 ops`, `scripts/private/Snapshot.ps1`, [Brand.md](Brand.md), `docs/Future-Development.local.md`

## 2026-08-01 - Plain-language landing (GitHub Pages)

- Decision: Ship a **separate** plain-language landing under `site/` on GitHub Pages (`https://jaxnoth.github.io/Metra/`), not by rewriting the operator README. Content: problem/value, Windows installer CTA, Documents home folder, one short PowerShell glossary - no CLI/registry dump. README gets a short **Who this page is for** pointer plus Get Metra link. Treat the Pages URL as a portable stop; a fuller marketing host may replace it later without changing product architecture.
- Why: Non-coder review found the GitHub README overwhelming; installer alone does not explain what Metra is. A thin linked site keeps audiences split while staying in-repo for now.
- See: `site/index.html`, `site/styles.css`, `README.md`, [Brand.md](Brand.md)

## 2026-08-01 - Product installer with full upgrades (architecture)

- Decision: Treat the Windows installer as **product distribution architecture**, not optional polish. Three channels stay separate: developers use `git clone`; technical consumers may use ZIP + `Metra-Setup.cmd` / `unblock`; non-technical consumers use `MetraSetup.exe`. **Installer owns product files** (stable AppId `B7C8D9E0-1A2B-4C5D-8E9F-0A1B2C3D4E5F`, `UsePreviousAppDir`, version from `scripts/Metra.psd1` ModuleVersion). **User owns state** (config, `projects.local.json`, Decision Registry, OCC, `*.local.mdc`, generated packs - never staged in the payload). **`setup` reconciles capabilities** - wizard task "Run Metra setup now" is checked by default on first install and upgrade and launches `Metra-Setup.cmd` (Start Menu the same). Optional Persona Add-ons remain `import-profile` / `setup -Profile` - no Inno feature checkboxes. Process-scoped Bypass only; never mutate machine ExecutionPolicy. No v1 auto-adopt of an existing git/ZIP tree. Unsigned SmartScreen: document More info -> Run anyway; signing deferred.
- Why: Non-technical users must not learn Git, ZIP, mark-of-the-web, or execution policy. Upgrades must replace product bits, preserve user state, and activate new features via setup so "I installed the new version" matches expectation. Keeping packs out of Inno prevents a second configuration system.
- See: `packaging/Build-MetraInstaller.ps1`, `packaging/inno/Metra.iss`, `packaging/README.md`, `Metra-Setup.cmd`, `README.md` (Windows installer)

## 2026-08-01 - ZIP mark-of-the-web unblock path (interim)

- Decision: Ship a lean no-Git ZIP recovery path: root `Metra-Setup.cmd` launches `scripts/bootstrap/Start-MetraSetup.ps1` under **process-scoped** `-ExecutionPolicy Bypass` (never mutates machine policy), clears Zone.Identifier via `Unblock-MetraCheckout`, then runs `setup`. CLI `.\metra.ps1 unblock` is the recovery/diagnostics anchor; return shape is `BlockedDetected` / `FilesUnblocked` / `AlreadyClean` / `Failed`. `verify` WARNs (does not FAIL) when checkout scripts still carry mark-of-the-web. Prefer unblocking the `.zip` before extract when possible. Script signing stays out of scope. An actual installer remains the durable non-technical distribution channel; ZIP is a correct fallback, not the primary non-coder story.
- Why: Extracted GitHub ZIPs preserve mark-of-the-web, so `RemoteSigned` blocks unsigned `metra.ps1` before setup can run. Detection inside `metra.ps1` cannot be the primary rescue; a `.cmd` bootstrap can. Unblock tooling also helps OneDrive / email / copied archives after day one.
- See: `Metra-Setup.cmd`, `scripts/bootstrap/Start-MetraSetup.ps1`, `scripts/private/Install.ps1`, `.\metra.ps1 unblock`, `.\metra.ps1 verify`, `README.md` (No Git? Download the ZIP)

## 2026-08-01 - Decisions review (knowledge decay visibility)

- Decision: Ship **`.\metra.ps1 decisions review`** as ledger-hygiene **visibility only**. Canonical helper `Get-MetraDecisionRegistryReview` reports three work classes: stale candidates (same cutoff as `decisions gc` via shared `Split-MetraDecisionRegistryCandidatesByStale`), superseded confirmed inventory, and MissingWhy (blank why on candidates or confirmed; unique by id). Gap lists alphabetical/stable, capped at 12; counts full. CLI writer derives command hints from facts; snapshot/Stewardship "Ledger hygiene" strip carries facts only (no SuggestedCommands, no score, no age averages). Review never mutates; operator still runs `gc` / `promote` / `forget`.
- Why: Stewardship already showed recent decisions and candidates without a preview of what `gc` would remove, or of missing-why debt and superseded inventory. Operators need the same cutoff as gc so review and mutate cannot disagree.
- See: `scripts/private/DecisionRegistry.ps1`, `.\metra.ps1 decisions review`, `integrations/cursor/metra-ops-board.canvas.tsx.template`, `docs/Context-Routing.md`

## 2026-08-01 - Knowledge coverage visibility (not a score)

- Decision: Ship knowledge coverage as **visibility only** via canonical helper `Get-MetraKnowledgeCoverage`. One present registry-on-disk population feeds every with/missing/uncovered dimension. Dimensions: AGENTS on disk, non-empty `serves`, and at least one **active confirmed** Decision Registry row (not candidates, not superseded). `Uncovered` means missing all three. Surfaces: `.\metra.ps1 coverage`, Ops Stewardship Gaps strip, and snapshot `coverage` (keep existing aggregate counts; add capped gap lists). Gap name lists are alphabetical, deduped, capped at 12; counts stay full. No percent, grade, or health score. Out of scope: decisions review/decay, cap-100, auto-filling serves/AGENTS.
- Why: Stewardship already showed aggregate coverage counts without listing AGENTS gaps or uncovered projects, and there was no CLI without the canvas. Operators need the gap names to tend knowledge without inventing a second scoring system.
- See: `scripts/private/Snapshot.ps1` (`Get-MetraKnowledgeCoverage`, `Write-MetraKnowledgeCoverage`), `.\metra.ps1 coverage`, `integrations/cursor/metra-ops-board.canvas.tsx.template`, `docs/Context-Routing.md`

## 2026-08-01 - Project story + related in ctx

- Decision: Surface registry **`related`** (reuse the existing field; do not add `relatedProjects`) and a bounded **project story** in `.\metra.ps1 ctx`. Story is a composition of existing metadata (`purpose`, `triggers`, `serves`, `related`, optional `whenPresent`) - no new registry story field and no generated prose. Canonical helper `Get-MetraRelatedProjects` preserves registry order, dedupes, drops unknowns, keeps same-root only, caps at 6, returns `{ Name, Present }`. Context pack and `routing -Name` / `-Query` primary consume that helper only. Related remains **topology, not permission** to multi-repo search.
- Why: Agents need portfolio topology at the stop pick without inventing memory soup or auto-opening neighbors. Registry stays authoritative; story regenerates deterministically.
- See: `scripts/private/Routing.ps1` (`Get-MetraRelatedProjects`), `scripts/private/Context.ps1`, `docs/Context-Routing.md`, `.\metra.ps1 ctx -Query "..."`

## 2026-08-01 - Public GitHub vs non-coder audience (deferred)

- Decision: Treat the **GitHub README / repo page as an operator and coder onboarding surface**, not the primary explainer for non-coders. Do not dilute the PowerShell-first README into plain-language marketing that fails both audiences. A **separate website** (or equivalent plain-language landing) is the planned home for non-coder understanding; that work is deferred, not in the current public-repo ship.
- Why: Non-coder review of the live GitHub page - a teacher with some technical skills found the language not meaningful across the whole page and overwhelming. Feedback concluded a separate website is probably essential for that audience. Concrete vocabulary gaps that needed live explanation: what **PowerShell** is, and what it means to **create a base folder** (checkout / `_metra` / project root). Those terms must not be assumed on the non-coder surface. When creating a home folder, the natural choice was **Documents** (not a developer `C:\Projects`-style root) - treat that as a valid personal-root default in non-coder guidance. **Git was not installed** - `git clone` is a hard stop for that audience; the non-coder path must offer get-Metra without installing Git. The ZIP workaround then hit a second wall: files extracted from a downloaded ZIP carry the Windows mark-of-the-web, so `RemoteSigned` refuses to run unsigned `metra.ps1` even after the documented `Set-ExecutionPolicy` step. Any no-Git path must cover unblocking (ZIP Properties -> Unblock before extract, or `Unblock-File`); the README `Set-ExecutionPolicy` line alone is only sufficient for a real `git clone`.
- See: `README.md`, [Brand.md](Brand.md) (public mark / GitHub), plan `github_public_audience_revision` (Cursor plans), operator index `docs/Future-Development.local.md` (Bucket A)
- Future / not in this release:
  1. ~~Separate plain-language website (or landing) for non-coders~~ **done** (`site/` + GitHub Pages; may move host later)
  2. Keep GitHub README operator/coder-dense; ~~Who-this-is-for pointer~~ **done**; ZIP unblock and installer README **done**
  3. Re-test the non-coder surface with a similar reviewer profile before calling it done
  - Out of scope for that revision: rewriting Metra itself into a non-technical product; family/classroom ticketing (TicketTracker); persona add-ons as a substitute for plain docs; requiring Git for first-run non-coder setup; treating manual ZIP + Unblock as the final non-coder deploy story

## 2026-07-31 - Metra Ops as one interchange (retrieval surface)

- Decision: Keep **one** Metra Ops canvas with three tabs organized around operator questions: **Route** (default - classify request and hand off Where/What/Why/For whom/Next), **Portfolio** (what needs attention), **Stewardship** (what knowledge needs tending, including a compact Portfolio Operating Model card). The board **retrieves from existing homes rather than becoming a new home** - routing registry, Decision Registry, OCC, audit/verify stay canonical; the canvas is read-only for durable portfolio state. Route scoring in the board is a labeled preview of PowerShell routing; authoritative Why Here remains `routing -Query` / `ctx -Query`. Quick snapshots must mark git/verify as not checked rather than healthy zeroes.
- Why: The first Ops board reported on Metra as a health dashboard. The operating model now needs a UI that *is* Metra - route before execute, illuminate homes, tend knowledge - without inventing a competing editor or second scoring system.
- See: `integrations/cursor/metra-ops-board.canvas.tsx.template`, `scripts/private/Snapshot.ps1`, `docs/Context-Routing.md`, `docs/Brand.md`

## 2026-07-31 - Route-mark identity (paths and hubs)

- Decision: Keep the public Metra mark as a teal three-node route with an open labeled center interchange ([`docs/assets/metra-mark.svg`](assets/metra-mark.svg)). Terminal nodes stay the same Signal Teal family as the line - no blue/amber/multicolor endpoints. Brand story stays short: Metra connects endpoints; the open center is classification before work moves on. Future operator-facing chrome prefers paths, nodes, routes, connections, hubs - not brains, robots, assistants, or mascots. Documented in [Brand.md](Brand.md) Motif.
- Why: The geometry already matches portfolio operations (route → classify → continue). Extra endpoint colors and AI cliches dilute a mark that is unusually aligned with the product without needing a post-hoc story.
- See: `docs/assets/metra-mark.svg`, `docs/Brand.md`, README header image

## 2026-07-31 - For whom? (project serves)

- Decision: Ship **For whom?** as optional project-registry `serves` (`string[]`), same shape as `triggers` / `capabilities`. Audience of the work (roles, teams, consumer systems), never people memory - portfolio memory, not CRM. Surfaces: `routing -Name` / `routing -Query` print a **For whom?** question block when non-empty (before Why Here); `ctx` includes `serves` in JSON and markdown (`- serves:` per project; `## For whom?` for query primary). Full `routing` table stays quiet. Seed shared stubs TicketTracker and Solarwinds. Why Here stays Decision Registry; serves stays project registry (do not stuff audiences into the Decision Registry). v1 is plain strings only - no `{ name, kind }` objects.
- Guardrail: Metra may describe audiences served by work. Metra does not maintain memory of individuals, requesters, owners, approvers, performance history, or interpersonal relationships. Ticket requester facts stay in TicketTracker evidence when needed.
- Why: Completes the homes map without inventing people-profiling Who. Stable role/team audiences teach the portfolio at route time.
- See: `projects.json` (`serves`), `Write-MetraForWhom`, `.\metra.ps1 routing -Name Solarwinds`, `docs/Context-Routing.md`
- Future: structured `{ name, kind }` only if string[] proves too weak; Decision Registry `for` remains out of scope until needed

## 2026-07-31 - Portfolio Operations Principles

- Decision: Adopt an explicit **portfolio operations** operating model for Metra. Lead rule: **every portfolio fact should have a home.** Homes map (operator cheat sheet; does not replace the marketed product triangle of routing + context + communication):

  | Question | Home |
  |---|---|
  | Where? | Routing registry / `.\metra.ps1 routing` |
  | What? | Context / `ctx`, project `AGENTS.md` |
  | Why? (operational scars) | Decision Registry + Why Here |
  | Why? (product policy) | `docs/Decisions.md` |
  | How? (collaboration rhythm) | OCC / `profile` + communication model / professional sink |
  | What happened? (Ask evidence) | Session Journal (`docs/ops-ask-log.local.json`; recent window) |
  | What should change? (intake) | Capture Inbox (`docs/ops-capture.local.json`) then promote into a home above |
  | Health? | Ops board / `audit` / `verify` / status |
  | For whom? | Project registry `serves` / `routing` / `ctx` (not people profiling) |
  | How mature? (workflow design) | [Agentic-Maturity.md](Agentic-Maturity.md) - Current/Target scorecards; not an Ops vanity score |

  Operating principles: (1) every portfolio fact has a home; (2) route before execute; (3) context is retrieved, not dumped; (4) decisions are preserved with rationale (ledger why + confidence + evidence; never invent operational why); (5) communication follows the same operating model as the tooling. Health is first-class for ops but is not a fourth marketing triangle leg. Metra overlaps portfolio management, knowledge management, and configuration-management ideas; it is an operating model for developers and agents, not a single Wikipedia discipline. Boundaries: product policy -> Decisions.md; operational scars -> Decision Registry; collaboration rhythm -> OCC; project-local guidance -> that project's `AGENTS.md`; Ask evidence -> Journal; portfolio intake candidates -> Capture (never always-on routing fuel); workflow maturity targets -> Agentic-Maturity.md + per-workflow scorecards.
- Why: Portfolio chaos is usually information with no obvious home. Naming the model keeps future features (relationships, Ops board wisdom) from inventing parallel homes or dumping wiki-scale knowledge into prompts.
- See: `README.md` (Portfolio operations homes), Why Here / For whom / Decision Registry / OCC / product-triangle entries in this file, [Agentic-Maturity.md](Agentic-Maturity.md) (2026-08-06)
- Future: see Why Here entry (relatedProjects, Ops board wisdom, and related items) - do not duplicate that list here
- Note: **How mature?** row added 2026-08-06; see Agentic maturity model entry

## 2026-07-31 - Why Here? routing explanations

- Decision: Ship **Why Here?** as ledger-backed routing explanations attached when a primary stop is named or query-picked. Private helpers `Get-MetraWhyHere` / `Write-MetraWhyHere` / `Write-MetraWhyNot`; `Search-MetraDecisionRegistry -Project` scopes hits. Surfaces: `.\metra.ps1 routing -Name` (Why Here per present named project), `.\metra.ps1 routing -Query` (primary + Why Here; close runner-up + Why not), `ctx -Query` (markdown `## Why here?` / optional `## Why not?`; JSON `whyHereFor`, `relatedDecisions`, optional `whyNotFor` / `runnerUpDecisions`). Full `routing` table without Name/Query stays an index with no Why Here dump. Confidence shown only when not `high`. Ambiguity when score gap ≤ 1 or runner-up ≥ 50% of primary (primary ≥ 2). Persona may cite ledger Why Here / Why not; never invent operational why. No always-on decisions rule.
- Why: Portfolio knowledge should appear as Why? at the moment of the stop pick, not as a separate hunt or model-generated lore.
- See: `.\metra.ps1 routing -Name TicketTracker`, `.\metra.ps1 routing -Query 'gateway msal'`, `scripts/private/DecisionRegistry.ps1`, `scripts/private/Routing.ps1`
- Future / not in this release:
  1. ~~Why Here?~~ **Done** (this entry)
  2. ~~Ops board Recent Decisions / Portfolio Wisdom~~ **Done** - Stewardship tab on Metra Ops interchange (bounded strip; board remains a retrieval surface)
  3. ~~Knowledge coverage visibility (not a score)~~ **Done** - see Knowledge coverage visibility entry
  4. ~~Project story + relatedProjects in ctx~~ **Done** - see Project story + related in ctx entry
  5. ~~decisions review (knowledge decay)~~ **Done** - see Decisions review entry
  6. Cap headroom toward 100 if retrieval stays useful
  7. ~~**For whom?**~~ **Done** - see For whom? (project serves) entry
  - Deprioritized: more persona add-ons; more Ops board health metrics
  - Operator parking-lot index (gitignored): `docs/Future-Development.local.md`; Cursor plan `metra_future_development_buckets`

## 2026-07-31 - Decision Registry (Operational Why Memory)

- Decision: Ship an operator-private **Decision Registry** for operational why-we-chose memory, separate from `docs/Decisions.md` (product policy) and the Operator Communication Contract (collaboration rhythm). Ledger is gitignored `docs/decision-registry.json` (`candidates` + `confirmed`). Flow: note/harvest -> promote; never auto-promote. Required on promote: non-empty `why`, `confidence` (`high`|`medium`|`low`), and at least one `evidence` item. Also store `source` and `origin` (`operator`|`backfill`|`harvest`). Cap 50 active confirmed. Retrieved only via `.\metra.ps1 decisions search|get` and bounded `ctx -Query` top 3 `relatedDecisions` - no always-on `.mdc`. CLI also includes `harvest` (candidates only from project `AGENTS.md`) and `seed` (curated local backfill). Travels with `export-profile` / `import-profile`. Boundary test: would every Metra clone benefit? If yes, use Decisions.md instead.
- Why: Institutional operational scars had no home that was neither routing, personality, nor product docs. Explicit promote plus retrieval-only load keeps trust and avoids memory soup in every prompt.
- See: `.\metra.ps1 decisions`, `docs/examples/decision-registry.example.json`, `scripts/private/DecisionRegistry.ps1`
- Future: see Why Here entry (item 1 done); remaining relationship-surfacing items listed there.

## 2026-07-31 - One generated workspace file

- Decision: `workspace.outputs` ships a single entry: `Metra.code-workspace` inside the Metra checkout (`metraFolderPath: "."`, `projectPathPrefix: "../"`). Do not generate a second copy beside the projects root. The generated file is gitignored; the tracked starter is `Metra.code-workspace.example`. Fresh clones run `.\metra.ps1 setup`, which writes the real workspace locally.
- Why: Two generated copies split Cursor chat history, because Cursor tracks agent transcripts per workspace identity. The second copy also collided with a tracked starter of the same name, so a routine `git` restore silently reverted a generated workspace back to the Metra-only sample and dropped the operator's sibling folders. One generated, gitignored output keeps chat context stable and keeps real project names out of the repo.
- See: `metra.config.example.json`, `profiles/sample/metra.config.json`, `.gitignore`, `Update-MetraWorkspace`

## 2026-07-31 - Operator Communication Contract

- Decision: Ship an **Operator Communication Contract** for the shared operating rhythm between Metra and the operator (how we collaborate - soft working guidelines), not a user profile or hidden memory. Ledger is gitignored `docs/operator-contract.json` (`candidates` + `confirmedGuidelines`). Always-on load is gitignored `.cursor/rules/metra-learned.local.mdc` rendered as a confirmed soft-guideline list plus a fixed Interpretation footer - no auto-generated prose brief. Flow: candidate -> propose -> confirm -> promote; never auto-promote. Hard cap 20 confirmed guidelines. Portfolio-wide corrections (routing, professional sink, root isolation, evidence hierarchy, public product framing, base persona policy) must refuse personal promote and point at Decisions / README / base persona instead. CLI: `.\metra.ps1 profile` (private helpers; no new public module export). Travels with `export-profile` / `import-profile`. Base policy always wins on conflict.
- Why: Communication discipline that never evolves feels fake across sessions and model swaps. Explicit promotion and a deterministic guideline list keep trust inspectable without hidden memory or interpretation drift from synthesized briefs.
- See: `.\metra.ps1 profile`, `docs/examples/operator-contract.example.json`, `.cursor/rules/metra-learned.local.example.mdc`, `docs/Customizing-Metra.md`

## 2026-07-31 - Product triangle: routing + context + communication

- Decision: Market and document Metra as **routing + context + communication discipline** - one operating model, not "CLI plus a persona feature." Prefer the terms **communication model** / **communication discipline** over repeating "communications surface/layer/voice/adapter." Surface the **professional sink** early (chat may have voice; tickets, commits, ADRs, and handoffs do not). Include a clear "Why not just use a coding agent?" differentiation. Refine earlier peer-surface wording: ops still means PowerShell routing/context tooling; the persona is the communication half of the same workflow, framed as capability rather than character.
- Why: External README review - the differentiator is treating communication as part of the operating model. Risk is visitors reading Metra as "just another PowerShell toolkit," not "too much persona."
- See: `README.md`, earlier Decision "Ops and communications are peer product surfaces"

## 2026-07-30 - Operator-private cloud continuity

- Decision: Cross-device Cursor Cloud Agent continuity is **operator-private**, not a shared Metra product surface. Do not teach it in README, Demo, or Integrations. Optional code may stay in-tree but must stay inert without a personal API key; how-to belongs in gitignored `docs/*.local.md`. Shared product still owns the brainstorm-vs-implement persona rule and local `chats`.
- Why: Personal Cursor account wiring and API keys do not travel cleanly with coworker or public clones.
- See: `.gitignore` (`docs/*.local.md`)

## 2026-07-30 - Ops and communications are peer product surfaces

- Decision: Treat Metra as two peer product surfaces: **ops** (`metra.ps1`, module, registries, `ctx`) and **communications** (Metra chat persona, Teaching Mode, professional artifact sink). Do not describe the persona as optional garnish, "not the product," or merely riding on the CLI. Routing and root isolation still win over personality for folder choice. Cursor remains the nicest auto-load adapter; CLI-only operators still get full ops value without persona chrome.
- Why: The persona is how Metra communicates during agent sessions - route-first voice, Teaching Mode delivery, and a clear split between chat tone and durable professional writes. Demoting it undercuts that half of the product while over-correcting against "AI project with scripts bolted on."
- See: `README.md`, `.cursor/rules/metra-persona.mdc`, `docs/Customizing-Metra.md`

## 2026-07-30 - Product framing: PowerShell first

- Decision: Position Metra as a PowerShell product with an AI integration layer, not an AI project with PowerShell tooling. Primary ops surfaces are `metra.ps1`, the importable module (`scripts/Metra.psd1`), registries, and `ctx` packs. Cursor persona auto-load, Teaching Mode, and transcript search are first-class product surfaces for communications (refined in "Ops and communications are peer product surfaces") - not Cursor-only theater.
- Why: A curated CLI and module surface serves CLI operators, PowerShell users, portfolio operators, and AI users. Framing Metra as Cursor-only shrinks the audience and undercuts the module / setup / help work.
- See: `README.md`, `scripts/Metra.psd1`, `docs/Integrations.md`

## 2026-07-30 - Curated exports and Get-Help docs sink

- Decision: Treat the 17 supported `*-Metra*` commands in `scripts/Metra.psm1` (`$script:MetraPublicFunctions`) as the public API. Prefer extending an existing public command or a private helper over adding an 18th export. Comment-based help on those commands is the source of truth for parameters, examples, and outputs (`Get-Help <command> -Full`). README and workflow docs stay example-oriented; do not hand-maintain a parallel API markdown reference. Compatibility exports and `*-Meta*` aliases remain one-release only and are not taught as the product surface.
- Why: Each new export is a stability commitment. Curated surfaces stay discoverable; duplicated docs drift. External review confirmed this boundary after the public/private split.
- See: `scripts/Metra.psm1`, `scripts/Metra.psd1`, `scripts/public/`, `README.md` (PowerShell-native commands)

## 2026-07-30 - Public/private PowerShell module split

- Decision: Keep one Metra module but split implementation by domain under `scripts/private/` and supported commands under `scripts/public/`. `Metra.psm1` is a thin loader with an explicit 17-command public list. Full comment-based help lives on supported public commands. Existing implementation exports and former `*-Meta*` aliases remain one-release compatibility surfaces only.
- Why: The single module reached 3,300 lines and mixed supported commands with implementation helpers. Domain files improve maintenance, while an explicit manifest and `Get-Help` boundary make the CLI usable without creating multiple submodules or duplicated reference docs.
- See: `scripts/Metra.psm1`, `scripts/Metra.psd1`, `scripts/public/`, `scripts/private/`

## 2026-07-30 - PowerShell-native command surface

- Decision: Keep `metra.ps1` as the shell-friendly dispatcher and also ship an importable `scripts/Metra.psd1` module with approved verb-noun commands such as `Get-MetraProject`, `Get-MetraRouting`, and `Export-MetraContext`. Complete dynamic `-Name` and `-Root` values from the configured portfolio.
- Why: Command-line-oriented operators expect PowerShell command discovery, parameter binding, help, and Tab completion. Thin wrappers preserve one implementation underneath both interfaces.
- See: `scripts/Metra.psd1`, `scripts/Metra.psm1`, `README.md` (PowerShell-native commands)

## 2026-07-30 - setup command and work-only example config

- Decision: Ship `.\metra.ps1 setup` as one-shot onboarding (seed `metra.config.json` from example when missing, optional `-Profile`, roots gloss, workspace regenerate, routing, ctx). Example and sample configs use a work root only; personal/cloud roots are documented snippets (iCloud, OneDrive, generic) in Customizing-Metra - never vendor-detect. Existing local config is never overwritten by the example; `-Force` applies only to profile import.
- Why: Fresh clones hit execution policy, missing config, unexplained routing/ctx, and roots-vs-workspace confusion as separate steps. An iCloud personal root in the example was noisy on machines without iCloud.
- See: `Invoke-MetraSetup`, `README.md` Quick start, `docs/Customizing-Metra.md`

## 2026-07-30 - CLI / module / config rename to Metra

- Decision: Canonical names are `metra.ps1`, `scripts/Metra.psm1`, `*-Metra*` functions, `metra.config.json`, `metra-profile.json`, and workspace keys `metraFolderName` / `metraFolderPath`. Docs and rules teach only those names. Silent one-release compatibility: `meta.ps1` shim, config/profile filename fallbacks, `metaFolder*` dual-read, and exported `*-Meta*` aliases. Live checkout folder may stay `_meta` (Cursor state). Remove shims in a later pass after muscle memory settles.
- Why: Product, persona, canvas, and recommended folder already said Metra; keeping `meta.*` trained two brands.
- See: `metra.ps1`, `meta.ps1`, `scripts/Metra.psm1`, `docs/Brand.md`

## 2026-07-30 - Recommended checkout folder `_metra`

- Decision: Recommended local checkout name is **`_metra`**. Still accepted: `_meta`, `Metra`, `metra` (and legacy `meta`). `Test-MetraSelfFolderName` recognizes all of them. Do not require renaming an existing `_meta` live checkout.
- Why: Leading underscore keeps orchestration at the top of the sibling list; `_metra` matches the product name better than `_meta` without losing that sort behavior.
- See: `README.md` (Naming), `Test-MetraSelfFolderName`, `docs/Brand.md`

## 2026-07-30 - Ship teaching-gentle Persona Add-on

- Decision: Ship `profiles/addons/teaching-gentle/` as the second Persona Add-on. Installs `metra-teaching-gentle.local.mdc`. Activates gentler pacing only when the operator explicitly requests kid/family/beginner/educational or teaching-gentle mode - never infer audience. While active, suppress humor-desk sarcasm. `Get-MetraProfileFileMap` includes the new local rule path.
- Why: Family / educational Cursor sessions need a shareable tone dial without baking audience assumptions into base Metra.
- See: `profiles/addons/teaching-gentle/`, `profiles/addons/README.md`

## 2026-07-30 - Persona Add-ons: tone only (Bing guardrail)

- Decision: Public name is **Persona Add-ons** (`profiles/addons/`). They may alter chat tone only. They may not alter routing, project selection, root isolation, evidence hierarchy, professional artifact rules, or incident handling defaults. Changes that need those behaviors belong in a base-rule discussion. Rename deferred dial `children-friendly` to `teaching-gentle` (style, not audience); apply only when the operator explicitly requests kid/family/beginner/educational mode - never infer. Humor-desk: humor is additive, not substitutive. Defer `list-addons` / `disable-addon` CLI; import = install, delete local rule = remove. Keep README ops-first; document add-ons under customization, not as the product hero.
- Why: Clean split (base = policy, overlay = identity, add-ons = optional preferences) matches the routing-registry pattern and prevents persona soup and ops-first dilution.
- See: `profiles/addons/README.md`, `docs/Customizing-Metra.md`, earlier Decision "Optional persona add-on packs (humor-desk first)"

## 2026-07-30 - Optional persona add-on packs (humor-desk first)

- Decision: Ship optional persona dials as `profiles/addons/<id>/` packs that import into gitignored `.cursor/rules/*.local.mdc` files. Public base `metra-persona.mdc` stays lean. First pack: `humor-desk` (desk-partner humor palette). `Get-MetraProfileFileMap` includes `.cursor/rules/metra-humor.local.mdc` so import/export can carry it. Further packs only when someone would actually import them.
- Why: Operators want louder chat tone without forcing it on every clone or bloating always-on base. Same install path as sample profile; easy to remove by deleting the local rule.
- See: `profiles/addons/README.md`, `profiles/addons/humor-desk/`, `docs/Customizing-Metra.md`

## 2026-07-30 - Keep Metra.psm1 single-file for public v1

- **Superseded** by [Public/private PowerShell module split](#2026-07-30---publicprivate-powershell-module-split). Kept for history.
- Decision: Keep `scripts/Metra.psm1` as one module for public v1. Split internally by operational concern (Core, Projects, Registry, then Context/Audit/Profile/Workspace) only when feature velocity or contributor readability requires it. Public function names stay stable; do not split by line count alone.
- Why: The file is large but coherent as one CLI surface. Premature multi-file layout turns maintenance into a scavenger hunt - the problem Metra exists to avoid.
- See: `scripts/Metra.psm1`, `Export-ModuleMember`, `SECURITY.md` (`run` trust boundary)

## 2026-07-30 - Public README: 90-second + Why Metra

- Decision: Keep a short "90-second understanding" and a brief "Why Metra?" near the top of `README.md`. Full Origin stays in `docs/Customizing-Metra.md`. Do not grow Teaching Mode into prompt coaching, skill levels, quizzes, or reflection loops.
- Why: First-time GitHub visitors need the portfolio/routing story before dense CLI tables. Teaching Mode must stay delivery changes for getting work done - not a second educational product.
- See: `README.md`, `docs/Customizing-Metra.md` (Origin), `.cursor/rules/metra-persona.mdc`

## 2026-07-30 - Quiet verify smoke

- Decision: `.\metra.ps1 verify` uses quiet `ctx` (`-Path -`) and quiet `import-profile -Preview` so fixture smoke does not rewrite the default machine-local context-pack or spam host output. Focused Pester under `tests/` covers routing rows, import refuse/Preview, quiet ctx, and verify Ok.
- Why: Smoke should be pass/fail without mutating generated packs or drowning the result table.
- See: `Invoke-MetraVerify`, `tests/Invoke-MetraTests.ps1`, `docs/Routing-Scenarios.md`

## 2026-07-30 - Routing fixture smoke via verify

- Decision: Prefer `.\metra.ps1 verify` for Routing-Scenarios fixture checks. Keep the raw PowerShell list in that doc as the human-readable source of truth for what verify covers. Exit `0` with WARN-only; exit `1` on any FAIL.
- Why: Agents need structured PASS/WARN/FAIL instead of eyeball-only smoke.
- See: `docs/Routing-Scenarios.md`, `Invoke-MetraVerify`, `.\metra.ps1 verify`

## 2026-07-30 - Origin note off the always-on hot path

- Decision: Keep a short Metra origin / operating-philosophy note in `docs/Customizing-Metra.md` (Origin). Do not paste the full essay into `.cursor/rules/metra-persona.mdc`.
- Why: Always-on already encodes routing, evidence, incident tone, humor, and Teaching Mode as compact behaviors. The origin text explains those habits for onboarding and continuity without paying token cost every turn or inviting lore growth.
- See: `docs/Customizing-Metra.md` (Origin), `.cursor/rules/metra-persona.mdc`

## 2026-07-29 - sessionStart Ops refresh without workspace rewrite

- Decision: On agent chat `sessionStart`, refresh the Ops board with `snapshot -Quick` only when the snapshot is stale (age > 4h or registry/config newer). Never auto-run `workspace` from that hook.
- Why: Full snapshot is slow; rewriting `Metra.code-workspace` can reload Cursor mid-session. Stale-gated Quick keeps board truth without desk churn.
- See: `.cursor/hooks/session-snapshot.ps1`, `docs/Integrations.md`, `.\metra.ps1 snapshot -Quick`

## 2026-07-29 - Dual-mode brand without a Cursor skin

- Decision: Metra Ops follows host theme tokens (`useHostTheme()`). Brand kit (Signal Teal / Mist / Amber) is intent documentation; optional local `colorCustomizations` may push teal into host accent. No full Cursor theme extension.
- Why: Thin product boundary; coworkers keep their own IDE theme; light and dark both first-class.
- See: `docs/Brand.md`

## 2026-07-29 - Plain English over slash commands

- Decision: Prefer natural-language asks. Do not ship slash commands (`/triage`, `/route`, `/snapshot`) as the primary workflow for this operator.
- Why: Shortcuts help humans who remember them; always-on rules and `AGENTS.md` already encode the procedures for the agent.
- See: `docs/Integrations.md`

## 2026-07-29 - Chat first person; professional sink for artifacts

- Decision: Chat body uses I/we (banner still names Metra). Tickets, commits, ADRs, and redistribution drafts stay ordinary professional prose with no Metra voice.
- Why: Coworker tone in chat without polluting iSupport or git history.
- See: `.cursor/rules/metra-persona.mdc`, `AGENTS.md`

## 2026-07-29 - Product naming

- Decision: Product name is **Metra**. Recommended checkout folder was `_meta` at the time (later updated to `_metra`; see 2026-07-30 Decision). Also accepted: `Metra`, `metra`. CLI was still `meta.ps1` at the time (renamed later; see 2026-07-30 CLI rename Decision). Do not rename the live folder for branding.
- Why: Branding without breaking paths, remotes, or Cursor state slugs.
- See: `docs/Brand.md`, `README.md`

## 2026-07-31 - Ops home answers next and resolve

- Decision: Make the Route home answer two operator questions first: what needs attention next, and where to resolve the current issue. Show a capped, prioritized queue with one next command per item beside the request classifier. Keep project inventory and operating-model evidence in Portfolio and Stewardship. Do not treat workspace pinned folders as routing favorites.
- Why: The board is an operator work surface and Metra faceplate, not a telemetry wall. Wayfinding is the product identity: surface real work, classify the issue, and hand off to the existing home without inventing a second durable store.
- See: `integrations/cursor/metra-ops-board.canvas.tsx.template`, `docs/Brand.md`, `docs/Integrations.md`

## 2026-07-31 - Ask Metra preferred over terminal paste

- Decision: On Resolve this, lead with issue-specific summary/detail/done-when. Prefer Ask Metra (`newComposerChat`) so the agent continues the work in chat. Offer Copy for terminal as the optional self-serve path. Do not put command/copy controls on Needs attention rows - Resolve opens the briefing instead.
- Why: Operators were unsure whether the board expected paste-into-terminal or agent handoff. Metra's face is wayfinding into chat or CLI homes, not a command wallpaper.
- See: `integrations/cursor/metra-ops-board.canvas.tsx.template`, `docs/Brand.md`

## 2026-07-31 - Route home stays useful when the queue is clear

- Decision: When Needs attention is empty and no query is typed, the Route home shows Standing routes (default entry plus pinned present projects) that open the normal handoff, and the empty queue explains why it is empty with a full-snapshot re-scan action.
- Why: A clean portfolio left the home blank, which read as a broken board. Standing routes restore direct access to working homes without reviving pinned hubs as a routing signal.
- See: `integrations/cursor/metra-ops-board.canvas.tsx.template`, `docs/Brand.md`

## 2026-07-31 - Demo is face-first (Ops board before chat prompts)

- Decision: Coworker demo leads with Metra Ops Route (Needs attention / Resolve this / Standing routes), then the routing CLI table, then Trivia chat + professional-sink draft. Rename `Demo-5min.md` to `Demo.md` (recommended ~8 min; keep a strict 5-minute cut). Do not demo Canva/MCP, Decision Registry, OCC, personal roots, or live ticket posts in the default talk.
- Why: The Ops board is the product face for wayfinding; a chat-first script under-taught the desk and over-taught an AI primer.
- See: `docs/Overview.md` (formerly Demo.md), `docs/Brand.md`, `docs/Integrations.md`
- Superseded: 2026-08-03 pitch-first rewrite (middle path story before live clicks).

## 2026-08-03 - Coworker talk is pitch-first (middle path), not a feature demo

- Decision: `docs/Demo.md` is a sales pitch for coworkers. Lead with the balancing act - neither carte blanche AI nor chatbot-only - then optional Ops Ask / routing proof. Live clicks are support, not the spine. Keep non-tech language; drop CLI-heavy face tours as the default path.
- Why: Feature-timed demos were hard to deliver and under-sold what is unique: Metra steers AI to one project, keeps chat useful, and keeps durable writes professional and on request.
- See: `docs/Overview.md` (formerly Demo.md), `docs/Brand.md`

## 2026-07-31 - MCP tool bindings are documented pointers, never tracked credentials

- Decision: External agent tool connections (first case: the Canva remote MCP server) are per-machine harness bindings. Metra tracks a URL-only `integrations/cursor/mcp.example.json` plus a table in Integrations; live `.cursor/mcp.json` is gitignored, and entries carrying `headers` / tokens / API keys stay local. Bindings are optional - when a server is absent, say so rather than inventing a workflow. Profile-pack syncing of `mcp.json` is deferred until a secrets guard exists.
- Why: The connection that matters is a pointer plus per-user OAuth, so sharing it costs nothing and grants nothing. Shipping live config would either leak keys or hand forks an authorization prompt for a subscription they do not have.
- See: `docs/Integrations.md`, `integrations/cursor/mcp.example.json`, `SECURITY.md`

## 2026-07-31 - workspace.exclude keeps folders routable but unmounted

- Decision: `metra.config.json` `workspace.exclude` drops named projects from the generated `Metra.code-workspace` while leaving them in the routing registry. Document the key in Customizing-Metra; ship an empty array in `metra.config.example.json`.
- Why: Frozen review checkouts (for example Metra-Bing-Review) need to stay discoverable without loading a stale `AGENTS.md` as an always-applied Cursor rule in the live workspace.
- See: `scripts/public/Workspace.ps1`, `docs/Customizing-Metra.md`, `metra.config.example.json`

## 2026-08-01 - Ops host supervises by process liveness, not HTTP probe

- Decision: The tray host treats the Ops desk as alive whenever its recorded child process is running. An HTTP probe only confirms a desk when no child process exists, and the host never stops a live child on a failed probe. One restart per failure episode still applies once the child has exited.
- Why: The Ops accept loop is single-threaded, so a long Ask cannot answer `/api/meta`. Probe-only supervision read a busy desk as a dead one and killed the request in flight, which surfaced as "Failed to fetch" in the browser.
- See: `scripts/private/OpsHost.ps1`, `tests/Metra.Tests.ps1`

## 2026-08-01 - Routing scores whole words; Ask stays terse without handoff chrome

- Decision: Query token scoring matches whole words in name/triggers/purpose (not substrings) and drops English stop words. Ask answers omit the Classify handoff card; the Ask engine prompt requires verdict-first brevity and forbids reprinting Where/What/Why/Next.
- Why: Substring hits on "to"/"in"/"the"/"or" inside Trivia purpose text beat real IWUDATA triggers, so Ask opened the wrong cwd and the desk showed a Trivia routing card under a warehouse answer.
- See: `scripts/private/Routing.ps1`, `engines/cursor/server.mjs`, `ops/src/App.tsx`

## 2026-08-04 - Datamart is reference-only; IWUDATA-SQL owns warehouse SQL

- Decision: `Datamart` is a legacy reference tree only - do not edit or deploy from it. Drive warehouse SQL changes in `IWUDATA-SQL`. If an object is missing there, retrieve the live definition from SQL Server and check it into IWUDATA-SQL before changing.
- Why: Operators were editing and deploying from the old Datamart checkout while IWUDATA-SQL is the intended working copy, which split source of truth and risked shipping stale scripts.
- See: `Datamart/AGENTS.md`, `IWUDATA-SQL/AGENTS.md`, `projects.local.json`

## 2026-08-05 - One workspace output; skip outputs whose Metra folder is missing

- Decision: `Update-MetraWorkspace` warns when `workspace.outputs` has more than one entry, skips any output whose `metraFolderPath` does not resolve to a folder on disk, and throws only when every output is skipped. Example rules under `.cursor/rules/*.example.mdc` ship with `alwaysApply: false`.
- Why: A dual-output local config kept writing a second `Metra.code-workspace` with `metraFolderPath: "_meta"` after the checkout renamed to `_metra`. Opening that copy left Cursor with no bound Metra folder, so agent chat would not start, and the extra file also split chat history across two workspaces. Example overlays with `alwaysApply: true` loaded sample personas into every session alongside the live overlay.
- See: `scripts/public/Workspace.ps1`, `tests/Metra.Tests.ps1`, `.cursor/rules/metra-persona.local.example.mdc`

## 2026-08-29 - Compound intent beats bare product keywords in Ask routing

- Decision: Ask routing must prefer **compound intent** (product + ops verb/outcome) over bare product-name keyword ownership. Example: `IWUDATA` + `run` / `job` / `status` / failure language -> **IWUDATA-Automation**, not **IWUDATA-SQL**. SQL keeps source/deploy ownership (`iwudata sql`, warehouse procedure). No project may monopolize a shared product token (e.g. bare `iwudata`) when sibling stops own the operational meaning. Longer term: grow beyond keyword haystack scoring (intent/compound cues first; embeddings only as soft assist after deterministic route - never replace the map).
- Why: Phone Ask (2026-08-29) answered "How did IWUDATA run today?" from IWUDATA-SQL and correctly said it had no run status - wrong stop, honest empty. Operator: the combination should have been the indicator; Metra needs to get smarter than keywords alone.
- See: Decision Registry `d9b91b622c7`; `projects.local.json` (remove bare `iwudata` from SQL; Automation phrases `iwudata run` / `iwudata job` / `iwudata status`); `Get-MetraRoutingGraph` / `Update-MetraScoredRoutingWithCompoundCues` / `Get-MetraScoredRoutingProjects` (Phase 2 foundation); [routing-graph-evolution.plan.md](../plans/routing-graph-evolution.plan.md); [routing-graph-phase2-foundation.plan.md](../plans/routing-graph-phase2-foundation.plan.md).

## 2026-08-29 - Routing Observe telemetry is machine-local JSONL (no learning)

- Decision: Phase 3 routing telemetry appends Observe-only events to `%LOCALAPPDATA%\Metra\routing\events.jsonl` after `Get-MetraRoutingAmbiguity` builds its result. Query text is newline-normalized and capped at 512 characters. Telemetry never re-scores, never learns, and never creates durable edges. Path getters and `routing events` are read-only (they do not create the sink). `%LOCALAPPDATA%` data stays untracked; any future export or aggregation needs a separate explicit design decision.
- Why: Need evidence of confident vs ambiguous vs home routes before Persistence/Review, without turning Observe into Apply or shipping query payloads off-box.
- See: [routing-graph-phase3-telemetry.plan.md](../plans/routing-graph-phase3-telemetry.plan.md); `Add-MetraRoutingTelemetryEvent` / `Show-MetraRoutingEventsCli`.
