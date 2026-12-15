# BoodleBox lane: handoff (2026-12-15)

The approved plan is `plans/boodlebox-lane.plan.md`, revision 3, approved by the owner. This file records the state at handoff from Claude Code to Metra. It is written for whoever continues the work.

## Where it is

- **Worktree:** `C:\Projects\_meta-boodlebox`, branch `bite/metra/boodlebox-lane`.
- **Loom bite target:** `bite/metra/metra-desk-program-charter` (base `7f1e8a7`). The base is not `main`; that branch is 24 commits ahead of it.
- **Commits:**
  - `d49c24b` bite 1: driver core, the plan, and the Copilot Send fix.
  - `20d1f98` bite 2: review lane.
  - `406b8e2` inspect fixes.
  - `54cbde0` tests build fake personal data at run time.
  - `5d9e4ce` driver reads every reply block.
- **Not pushed.** A push needs `.\metra.ps1 security-audit -Force` clean and the owner's OK.
- **Inspect on `5d9e4ce`:** 0 Critical, 0 High, 0 Medium, 6 Low; goal met.
- **Worktree setup:** the worktree holds copies of three gitignored local files: `metra.config.json`, `projects.local.json` and `projects.personal.json`. It also has a junction `engines\cursor\node_modules` that points to the main checkout. Do not commit any of them.

## Done

### Review lane

The review lane is live. Live acceptance passed on 2026-12-15, and `%LOCALAPPDATA%\Metra\boodlebox\readiness.json` has `readyUtc` set.

- **Plan review:** attempt `20261215T201505Z-d52c0b`, `@chatgpt-6.1`, verdict approve. It is saved to `plan-review.md` and is not approved until the owner approves it.
- **Diff review:** attempt `20261215T203626Z-ea1e55`, verdict approve. It was imported as a fallback review with `contentHash 4af13790…`.
- **The gate is NOT affirmed.** Only the owner affirms it.

### Commands and checks

- **Commands:**
  - `inspect boodle diff|plan|login|status|session|snapshot|step|abandon`
  - `-Bot`, `-Attempt`, `-NoImport`, `-CheckOnly`, `-MaxSourceFiles`
- **autoFallback:** Copilot falls back to BoodleBox only on these statuses: COPILOT_REFUSED, AUTH_NEEDED, REPLY_TIMEOUT, DRIVER_ERROR, PROJECT_MISSING.
- **Outbound checks on every send:**
  - never-send list;
  - secrets scrub;
  - personal-data check.

### Never-send exemption

The registry entry `boodleNeverSendExempt` is owner decision 2026-12-15. Metra's value is `["scripts/private/**"]`. It lifts folder rules only, never `.env`, key, certificate or local config rules.

## Tests

Run only these files. Never run the whole `tests/` folder: it wiped `%LOCALAPPDATA%\Metra` on 2026-12-11.

| File | Count |
|------|-------|
| `tests/Metra.InspectBoodle.Tests.ps1` | 20 |
| `tests/Metra.InspectCopilot.Tests.ps1` | 19 |
| `tools/boodlebox/test_boodlebox_driver.py` | 34 |
| `tools/copilot-review/test_copilot_review.py` | 29 |

## Next

1. **Bite 3:** research lane (`@perplexity`, accuracy-first research). See plan §5–§7.
2. **Bite 4:** media lane (default image and video creation and storage, `@nano-banana-pro`).
3. **Bite 5:** documentation.
   - `inspect-loop.md`, `cli-reference.md`, and a new BoodleBox playbook.
   - Record the `boodleNeverSendExempt` decision in `docs/Decisions.md`.
   - Add a note to the plan.
4. **Copilot review of the whole branch before merge.** Copilot reviews once per branch.

## Open inspect notes (Low/Medium, deliberately not changed)

- **The plan fallback has no `-NoImport`.** The Copilot plan lane has no such option either. A fallback plan review stays unapproved until the owner approves it.
- **Outbound checks on Copilot sends.** Inspect suggested applying them there too. That is a separate owner decision, because the plan keeps Copilot unchanged.
- **Snapshot and session status under `-WhatIf`**, and distinct statuses for a corrupt state file. Both are minor.

## Lessons from the live run

- **BoodleBox replies are several blocks.** A reply holds text blocks, a collapsible `<details>` agent-activity section, and more text and code. Reading only the first block missed the review. Fixed in `5d9e4ce`.
- **Test files must not hold literal SSN, card or phone values.** Metra's own diff pack carries them, and the personal-data check refuses the pack.
- **One driver run at a time.** No automatic retries. Check `status`/BUSY first. The BoodleBox session window may still be open; `inspect boodle session stop` closes it.

## Unrelated, in the main checkout

`C:\Projects\_meta` is on `bite/metra/workspace-followup` and holds uncommitted work from another agent. That work includes the Copilot normal-chat and delete-after-import change. A review of it found three High findings, all sent back to that change's author:

- the `step read-reply` path auto-deletes whatever chat is open;
- the Recent-row "More" search can delete a different chat;
- a chat missing from Recent is recorded as `DELETED` even when the list never loaded.

Do not commit that work from this branch.
