---
metraMemory: procedural
defaultContext: false
loadWhen:
  - inspect
  - inspect loop
  - inspect pack
  - external review
  - ship calibration
ceiling:
  - Fail closed when Ask engine unavailable
  - Prefer Loom ship-cycle / bite for protected landing; agent auto-fixes during prepare-code
---

> Moved from `AGENTS.md` during A2 desk split. Preserve A1 done-when / On hard stop content unless intentionally revised.

# Inspect coding loop

Inspect is the default **coding loop** for meaningful implementation work: observe with CLI, recommend in chat, operator affirms fixes, re-inspect until ship-ready. It is advisory only - never modifies source, plans, Decisions, or registry data.

Always-on rule: [`.cursor/rules/metra-inspect-loop.mdc`](../../.cursor/rules/metra-inspect-loop.mdc).

## Coding loop (default for agents)

| Phase | Command | Gate |
|-------|---------|------|
| After every plan revision | `.\metra.ps1 inspect pack-only plan <fragment-or-Path> -Name <Project>` | Agent runs automatically; report pack path + clipboard. Skip only on explicit operator opt-out |
| Before implement (plan-driven work) | `.\metra.ps1 inspect plan -Latest -Name <Project>` (or fragment / `-Path`) | Optional Ask assess; summarize findings in chat; operator picks fix / defer / reject before coding |
| After each coherent code batch on a **bite/loom work branch** | `.\metra.ps1 bite commit -Name <P> -m '...'` then later `bite pack` | Small commits + push backup; work-branch hook is fast safety only (no inspect gate). Pack uses `prepare-code -Base <merge-base>` (committed range). |
| Before protected landing | external review of pack; machine `verdict: approve`; `.\metra.ps1 bite ship -Name <P>` | **`Invoke-LoomShip`** validates persisted reviewed tuple then merge `--no-ff`. Auto-affirm only on machine gates. Bare `METRA_LOOM_SHIP` is not authorization. If reviewer and implementer still disagree after evidence both ways and at least 2 review rounds are recorded on the pack hash, `bite ship -Stalemate -StalemateReason ... -StalemateEvidence ...` stops the loop and ships (Decisions 2026-12-23; merge commit says "external stalemate"). |
| Legacy projects without `protectedBranches` | `inspect prepare-code` / `gate affirm` then commit | Prior inspect pre-commit gate still applies. |
| After affirmed fixes | `inspect loop` again (same session) | Stop when goal met (Critical=0, High=0, Medium<=2), convergence detected, or MaxLoops=5 fence |
| Metra executable ship (calibration) | `prepare-code` auto-builds pack; external review lane | Re-run prepare-code after fixes; pack is never manual |
| A2 desk split external review | `.\metra.ps1 inspect pack-only agents -Name <Project>` | External-only stub + playbooks scope; no unrelated working-tree noise |
| Durable docs in the same batch | Apply AISIGNS at write time ([AGENTS-Authoring](../AGENTS-Authoring.md)) | Not deferred to external review; ASCII punctuation in docs, playbooks, Decisions |

Skip the loop for ticket-ops-only turns, brainstorm/plan-without-implement, or when the Ask engine is unavailable (fail closed; do not invent findings). Low/Info are optional unless the operator wants them addressed.

**Goal-based review loop** (`inspect loop`): success is severity reduction to done-when (Critical=0, High=0, Medium<=2), not a fixed turn count. MaxLoops=5 is runaway protection only. Grade (A-D) is informational. Session state: `%LOCALAPPDATA%\Metra\inspect\<Project>\review-loop.json`; completed metrics append to `review-loop-history.jsonl`.

Verify regression is fingerprint- and touch-set-based: revert when Critical rises globally, High rises among files touched by the affirmed package (or changed since baseline), Medium population rises in the touch set after ignoring brand-new Medium findings (LLM churn), or an affirmed High/Critical issue remains. Whole-tree High/Medium count increases alone do not revert. Manifest-only restore is unchanged. Incompatible legacy baselines (missing/unsupported fingerprint version) invalidate the cycle without restore - re-assess to continue.

Stop conditions: goal achieved; convergence (unchanged counts two rounds); MaxLoops reached (not success); operator ship / good enough. The CLI assesses; the **agent auto-fixes** during `prepare-code`; **`inspect pack`** runs when the loop session completes.

## Engine independence

Inspect findings are strongest when implementation and review use different model families or providers (`.\metra.ps1 ask engine show` for Metra Inspect vs the Cursor Agent model).

| Setup | Use |
|-------|-----|
| **Preferred** | Cursor Agent on a Cursor-hosted model; Metra Inspect on Ollama (`ask.engine`) |
| **Quota constraints** | Cursor Agent on Ollama model A; Metra Inspect on Ollama model B |
| **Same engine family** | Inspect is first-pass only; ship needs chat affirmation, tests/verify, pack, external review, or other external evidence |

Independence of review matters more than the specific model. The safety net is inspect + verify + operator judgment, not any single LLM.

## Ask timeout recovery (assess)

Band budgets: GREEN **300s**, WARN/PRUNE **900s** (`Max(prompt chars, EstimatedPayloadChars)`; sidecar wait is client-15, so GREEN surfaces as **~285s**). Console prints `Inspect assess budget: band=... timeoutSec=...`.

On hang: soft-retry once after successful `Run.cancel()`; if the retry still times out (or cancel did not clear), one **SidecarOnly** recycle + one more assess; then structured fail (`errorCode`, `retryClass`, `cancelSucceeded`, `timeoutSec`, `attempts`). Inspect never recycles Ops desk; auth/usage/model are not restartable. Detail: [ops-ask-reach.md](ops-ask-reach.md); Decision 2026-11-20.

## Commands

```powershell
.\metra.ps1 inspect
.\metra.ps1 inspect -Name Metra
.\metra.ps1 inspect prepare-code -Name Metra
.\metra.ps1 inspect prepare-code -Name Metra -Reset
.\metra.ps1 inspect gate affirm -Name Metra
.\metra.ps1 inspect -Name Metra -WhatIf
.\metra.ps1 inspect -Name Metra -Base HEAD~1
.\metra.ps1 inspect plan
.\metra.ps1 inspect plan -Latest -Name Metra
.\metra.ps1 inspect plan <filename-fragment> -Name Metra
.\metra.ps1 inspect pack
.\metra.ps1 inspect pack plan
.\metra.ps1 inspect pack-only -Name Metra
.\metra.ps1 inspect pack-only agents -Name <Project>
.\metra.ps1 inspect pack-only plan -Latest -Name Metra
.\metra.ps1 inspect copilot -Name Metra
.\metra.ps1 inspect copilot plan -Latest -Name Metra
.\metra.ps1 inspect copilot session start
.\metra.ps1 inspect copilot snapshot
.\metra.ps1 inspect copilot step read-reply -Name Metra
.\metra.ps1 inspect copilot session stop
```

- Default diff (no `-Base`) includes unstaged + staged + untracked text files (scope-reducer still skips secrets/binaries/lockfiles).
- Untracked files are emitted as unified add hunks (`--- /dev/null` / `+++ b/...` with `+` lines) so code packs match staged new-file diffs.
- `-Base <rev>` is three-dot `Base...HEAD` only; local working-tree edits are not included (yellow warning when dirty).
- `-WhatIf` skips the Ask engine after scope reduce.
- Pack rebuilds scrubbed appendix bodies from current disk; findings stay from the assessed report (stale warning when inputHash differs).
- During calibration, external review remains the required comparison lane for **Metra executable** changes.
- A2 `pack-only agents` packs `AGENTS.md` + `docs/playbooks/*.md` only for external desk-split review.

## Token economy (Agent vs external review)

| Artifact | Consumer | Path |
|----------|----------|------|
| Fix queue + latest report | Cursor Agent (implement/verify) | `%LOCALAPPDATA%\Metra\inspect\<Project>\fix-queue.json`, `latest.json` |
| Diff pack | External reviewer / operator only | `%LOCALAPPDATA%\Metra\inspect\<Project>\pack-diff.md` (Track I; legacy root `pack-diff.md` until migrated) |
| Reviewer contract | External reviewer / operator only | Local slot siblings: `handoff.md`, `review-manifest.md`, `review-state.md` (Agent must not load these bodies while implementing) |
| Diagnostic pack | Operator only | `pack-diff.diagnostic.md` from `pack-only -AllowStale` on a stale assess: no contentHash, not importable; the contract files above are removed |
| External review record | Operator / Metra | Local `external-review.json` + full `external-review.body.md` |
| Plan pack | External reviewer / operator only | `%LOCALAPPDATA%\Metra\inspect\<Project>\pack-plan.md` (Track I; legacy root `pack-plan.md` until migrated) |

Parallel products: each `-Name <Project>` owns its slot - serial or concurrent work does not overwrite another product's pack.

**Review artifacts + return:** Diff pack stages `pack-diff.md` until handoff/manifest/review-state are written (`contentHash` = assess `inputHash`, or the bound ship hash). There is no OneDrive Share copy (retired 2026-12-26; old `Share\<Project>\` folders under the share root are no longer written and can be deleted by hand): the review lanes (`inspect copilot`, `inspect boodle`) attach the four artifacts straight from the local slot, and a manual reviewer gets the same files. Before review the reviewer confirms all four are readable and declare the expected `contentHash`; otherwise retrieval-blocked with `artifact-missing` | `generation-mismatch` | `content-reader-unavailable`. Handoff embeds a checklist (artifact names from `Get-MetraInspectReviewArtifactNames`). Open order for review: handoff -> manifest -> review-state -> selective pulls from pack-diff (selective readability; do not treat the manifest as evidence). Preferred reviewer return is a chat `## <Project> External Review` block with machine `verdict` (`approve` | `changes-requested` | `blocked`), optional display aliases PASS/CONDITIONAL/BLOCK, `reviewDepth` (L1|L2|L3), and `evidenceInspected` (paths whose substantive contents were examined - not merely listed). When the operator says review complete / review completed, import from clipboard: `.\metra.ps1 inspect review import -Name <Project> -Clipboard` (or `-Text` / `-Path <review.md>`). Import lands the local body, refreshes `review-state.md` (`claimed-fixed` max from reviewer prose; never auto-`verified-fixed`), and persists `reviewDepth` exactly. Contractual `approve` (has reviewDepth / evidenceInspected / Verified) requires non-empty `evidenceInspected` and a substantive Verified item - `None.` fails closed; legacy minimal reviews without those markers still soft-warn. Then `.\metra.ps1 inspect gate affirm -Name <Project>`. Three authority states: reviewer verdict (recommendation) -> Metra hash-bound import (full local body) -> operator gate affirm / Surveyor Approve. An imported `verdict: approve` never writes the inspect gate. L1 approve must not be read later as an L2/L3 package audit.

**External review lanes (2026-12-15; adapters swappable):** **Plans** -> plan-reviewer adapter (`inspect copilot plan` or manual pack open). Plan chats are **retained** after filing so the adapter keeps cumulative build context; they are never auto-deleted and are not cleanup candidates. Sticky state is **per plan file path** (`%LOCALAPPDATA%\Metra\copilot\plan-sticky.json`): Metra validates before send (file/secrets/heading, `PLAN_PASS_LIMIT` at MaxPasses=5, `PLAN_UNCHANGED` when `planHash` matches the last sticky review), then reuses the prior conversation URL when present. Only a successful `REVIEW_READY` filing increments `passCount`. A saved chat that is missing its identity or belongs to another project (`CHAT_MISMATCH`), or that no longer opens (`CHAT_GONE` / `NO_VERIFIED_CHAT`), stops the run with the entry kept; Metra never opens a replacement by itself. `-NewChat` is the only way to a new chat: the saved entry is replaced, and passes restart, once the new chat exists. A chat is saved as soon as it opens, so a failed upload is retried in the same chat with no pass counted. `planHash` ignores line endings and front-matter todo status values, so ticking a todo is not a plan change; malformed front matter is refused (`PLAN_MALFORMED`). The readable copy is filed first; if that fails nothing is counted (`REVIEW_NOT_FILED`) and `step read-reply -PlanReview` files the same reply later. Each completed review is written to the plan record (`plan-manager\<plan>.json` in the slot) before its pass is counted in `plan-sticky.json`; if the count fails (`RECORD_MISMATCH`), the next command finishes it without contacting Copilot. A result is saved as stale when the plan, a todo status, or the head commit changed during the reply. One command per plan at a time (`BUSY`), and a damaged or newer store or record is refused and left untouched (`RECORD_UNREADABLE`). **Code / diff** -> code-reviewer adapter (`inspect boodle` default; multi-model when the gate warrants it). After a verified **diff** import (ACCEPTED), Metra best-effort deletes that disposable code-reviewer chat (on by default; `METRA_BOODLE_DELETE_AFTER_IMPORT=0` keeps it). Plan / research / media chats stay. Plan-reviewer **code** review (`inspect copilot` diff) is a scarce opt-in override (contested ship or explicit ask), not every-bite default. Affirm / ship stay operator or ship-cycle authority. Adapter how-to for code review / research / media: [boodlebox.md](boodlebox.md).

**Plan-reviewer adapter (`inspect copilot`):** Default plan lane backend. Prefer `inspect copilot plan` for plans. `.\metra.ps1 inspect copilot -Name <Project>` (diff) is the optional code override: checks that the local handoff `contentHash` matches the current hash (stale packs are refused), opens a headed Playwright Chromium on the Metra Copilot profile (`%LOCALAPPDATA%\Metra\copilot\profile`), starts a **normal Copilot chat** (home / New chat) by default, sends a short opener carrying the hash, and attaches the four contract artifacts as one plain document whose last line the reviewer quotes back. Needle verification (hash/token in the chat body) is authoritative - landing on `/conversation/` alone is not enough. `-UseProject` keeps the legacy Copilot-project path (registry `copilotProject`, else project name; `-CopilotProject` overrides; Metra maps to `Metra Review`). After a verified **diff** import (hash + conversation URL match; not `-Hold` / `-NoImport` / round2-needs-attention), Metra best-effort deletes that disposable chat and records `DELETED` / `DELETE_FAILED` in the ledger. **Plan** imports file the review and keep the chat. Live probe (2026-12-15) for optional diff delete: expand sidebar if needed, open the Recent-row **More** menu for that conversation id (reply **More options** is not chat delete), choose **Delete**, confirm the **Delete chat?** dialog, then treat absence from Recent as success (the old `/conversation/{id}` URL may still open an empty shell). `.\metra.ps1 inspect copilot cleanup [-Name <Project>] [-OlderThanHours <n>]` reduces the ledger by conversation identity (import required; skips `mode=plan`; `DELETED` skipped; `DELETE_FAILED` retried; age from latest import/delete event; default 1h; `0` bypasses age only) and skips when the driver lock is held. Prompts are short, conversational requests with a fill-in form (field names match the importer); they avoid model-directed rules such as "only", "do not", or "echo exactly", which content filters can read as prompt injection (2026-12-09: a Copilot project whose history held such prompts refused every message, even "hello", while other projects answered). Round 1 asks for the `## <Project> External Review` form inside a code fence plus a final `NEEDS_SOURCE:` line. When Copilot names changed source files it could not judge, round 2 attaches only those raw files, limited to files in the pack's `Files:` list that exist under the project root, capped by `-MaxSourceFiles` (default 5). Raw `.ps1` attachments read reliably where the same code inside a Markdown pack lost function bodies (2026-12-08 probe). A round 2 that does not land, does not finish, says the attached files could not be retrieved or read, or still asks for files it was just sent stops the run as `ROUND2_NEEDS_ATTENTION` with the chat left open; round 1 is saved as `<Project>-diff-round1-review.md` and is never promoted to the final review automatically (2026-12-10: a Colleague round 2 that could not read its five files replaced a round 1 holding three findings). Fix it in the open chat with `snapshot` / `step`, or import round 1 on purpose with `inspect review import -Path`. Copilot's upload control accepts a fixed list of types (`.txt`, `.md`, `.py`, `.cs`, `.json`, ... but not `.ps1` or `.psd1`) and drops anything else without an error, so the driver sends unaccepted files as `<name>.txt` copies and confirms every file is in the composer's "Attached files" group before it sends; a missing file stops the send with the attached chips left in place (2026-12-10: the Colleague round 2 `.ps1` files had never attached). A reply counts as a finished review only when it has been unchanged for 15 seconds and passes structure checks: heading, exact hash echo, exactly one accepted verdict, the required `###` sections, the quoted last line of the attachment (round 1 and plan), no unfilled form placeholders, and the closing line (`NEEDS_SOURCE:` for diffs, `END_OF_REVIEW` for plans). Anything less is `REPLY_INCOMPLETE` or `REPLY_TIMEOUT`, saved only as `<Project>-<mode>-partial.md`, and never imported. If Copilot answers with a content-filter refusal the run stops as `COPILOT_REFUSED` without opening another chat (no automatic retries); a refusal alone does not show an account restriction. Page changes the driver cannot handle end as `DRIVER_ERROR` with a readable note in the state file. Replies are read from the page text, not the Copy button or clipboard (the Copy control was not reliably in the DOM, 2026-12-08). A finished review is imported with `inspect review import -Path`, which repeats its own hash, verdict, and evidence checks and still refuses stale packs. The gate is never affirmed. `-NoImport` saves only; `-Hold` keeps the window open for operator chat and finishes when the window is closed; `-CheckOnly` validates without sending. `inspect copilot plan [-Latest|-Path|<fragment>] -Name <Project> [-NewChat]` runs the Metra pre-send gate, reuses the sticky chat for that plan path when under MaxPasses=5, sends the scrubbed plan pack, and files `plan-review.md` + `plan-review.json` (bound to the plan file's sha256 `planHash`, `approved: false`) in the slot; plan approval stays with the operator. First use or expired auth: `.\metra.ps1 inspect copilot login` (the stored token usually reapplies without typing). Runtime state, the per-chat ledger (`copilot-chats.jsonl`), and saved replies live in `%LOCALAPPDATA%\Metra\copilot` (`METRA_COPILOT_RUNTIME` overrides); the driver is `tools/copilot-review/copilot_review.py` and needs Python with Playwright (`METRA_COPILOT_PYTHON`, else the BrowseKit venv). Each upload copies pack content into the M365 tenant, same as a manual upload.

**Plan-adapter attach mode (step-by-step recovery):** A one-shot run closes its window when it ends, so a failure used to leave only the log to infer from. `.\metra.ps1 inspect copilot session start` instead opens Copilot once in a browser that stays open (the Playwright Chromium on the same profile, with a debugging port bound to 127.0.0.1 and recorded in `<runtime>\session.json`). `inspect copilot` and `inspect copilot plan` always run in a session: they attach to the running one, or start one themselves and close it again only after a clean finish (a session you started stays open, and so does any session after a run that needs attention), so the window stays on the page where something went wrong. The driver's `--one-shot` flag keeps the old launch-and-close run. Then work in that same tab one command at a time: `inspect copilot snapshot` (read-only: URL, open tabs, screenshot, last reply text, visible buttons, whether Send is enabled; clicks nothing), `inspect copilot step goto -Url <https Copilot URL>`, `step open-project` (opens the mapped Copilot project and selects Chat), `step click-code` (switches a Markdown reply card to its raw Code view), `step send -TextFile <message> [-File <attachment> ...]` (exactly one message), and `step read-reply -Name <Project> [-Round2] [-PlanReview]` (waits for the reply to settle, then checks it against the current pack hash, or the last plan request, with the same completion checks as the lane; saves and imports or files it only when every check passes; the gate is never affirmed). `inspect copilot session status` lists the session tabs; `session stop` closes the browser. Any local program could drive the signed-in window through the debugging port while the session runs, so start it for a review and stop it after. One driver run at a time per runtime folder (`<runtime>\driver.lock`): a second run reports `BUSY` and names the run holding the lock, rather than colliding over the profile (2026-12-10: a held Colleague window made a Metra run fail at launch). Failure statuses, in either mode, save a screenshot and the page HTML under `<runtime>\evidence` (newest 40 kept) and list them in the state file. The chat lookup checks the current tab for the new chat before opening scratch tabs. The no-retry rule is unchanged: every send is one explicit command, and a refusal stops the work until the operator decides.

**Evidence fidelity (code packs):** Diff packs include an Evidence fidelity section (grades A/B/C, file truncated vs pack cutoff, coverage chars). Reviewer preamble requires Observed / Missing visibility / Recommendation; Missing visibility must not also be a defect. Do not treat Grade B/C as proof that protections are absent. Proven-behavior / runtime verification is a separate follow-up plan (`inspect_runtime_verification_a1b2c3d4`), not part of fidelity grades. Policy: [Decisions.md](../Decisions.md) (Inspect pack evidence fidelity).

## Plan progress ledger

Formal plans (`.cursor/plans/*.plan.md` working bodies; `plans/*.plan.md` scars via `plans/index.yaml` authority) are editable artifacts with two edit classes. Prefer `Resolve-MetraPlanWorkingPath` for Cursor edits and `Resolve-MetraPlanPath` when authority selects the repo scar.

| Edit | When | Gate |
|------|------|------|
| **Todo status** | Mark `todos[].status` when a listed subtask lands (or is cancelled) | None; keep checklist aligned with code/tests |
| **Plan spec** | Change overview, architecture, acceptance criteria, or todo **content** (not just status) | `inspect pack-only plan` before implement continues on the new spec |

Rules:

1. **Implement-from-plan:** update frontmatter todo status as you finish each item. The Plans UI checklist is what the operator watches.
2. **Cursor Build "Do NOT edit the plan file":** means do not rewrite the **spec** (overview, architecture, acceptance, todo **content**). It does **not** forbid `todos[].status` bookkeeping. Session TodoWrite is optional; it is not a substitute for plan frontmatter progress.
3. **Twin leaves:** when a short stub and a full body share the same work (same name/todo ids), keep `todos[].status` aligned on both, or mark the non-authority leaf completed when the Build-attached leaf finishes. Prefer one authority leaf going forward.
4. **Do not rewrite spec during implement** unless the operator explicitly asks for a plan revision. Todo bookkeeping is not a spec rewrite.
5. **After plan spec revision:** run `.\metra.ps1 inspect pack-only plan -Path <plan> -Name <Project>` and report `pack-plan.md` path.
6. **Agent context:** still do not load full plan bodies into the coding loop unless the task is plan/policy work (`metra-inspect-loop.mdc`).

- `.\metra.ps1 inspect budget -Name <Project>` — no engine call; estimates prompt payload chars and band before inspect.
- Round 1 assess: full collapsed reduced diff. Verify rounds: touch-set bodies only; outside paths are names-only indicators.
- Rename collapse (`git-rename`, `suffix-pair`) runs before the file cap; ambiguous pairs stay uncollapsed.
- Pack file-cap order: **ForceInclude pins first** (optional `-ForceInclude` on `pack-only`) → **code** (includes `.swift`) → **config** (manifests/indexes) → **docs** → **generated** bulk tiles (`gems-site/v1/`, `**/generated/**`). Generated corpora may sample leftover slots; they must not crowd out implementation or tests (Decisions 2026-11-01, 2026-11-06). Use ForceInclude when high-volume low-signal migrations would otherwise displace control-plane evidence.

## Project lane desk hop (Metra only)

When Metra product work lands via the Cursor **Project** (not Loom claim):

1. Code-complete -> `.\metra.ps1 porter handoff set -Stem <stem>` (implement freeze).
2. Automation (`MetraYarnLoomPulse` -> `porter prep`) invokes `inspect prepare-code -Name Metra` (soft-fail). Operator is not the prepare-code glue.
3. On `readyForReview=true`, handoff advances to `ready-for-review`.
4. **Human gate only:** external review + `inspect gate affirm` (or reject / emergency skip). Never auto-affirm.
5. After ship: `porter handoff clear -Stem <stem>`.

Porter stores handoff state; it does not run Inspect engines. See [project-lane.md](project-lane.md).

## Related

- [coding-session-lifespan.md](coding-session-lifespan.md) - plan through deploy spine (security / bug review focus)
- [public-push-security.md](public-push-security.md) - public remote gate
- [yarn.md](yarn.md) / [loom.md](loom.md) - Approve and ship-cycle owners

