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
- **Code-pack primary (2026-12-15):** attempt `20261215T215318Z-e4cc80`, `@chatgpt-6-luna`, verdict approve, `contentHash 2525e1ee…`. Gate **affirmed** at that hash.
- **Quota:** premium BoodleBox models are ~5 chats/day; prefer unlimited bots for routine review/research retries (`@chatgpt-6-luna`, `@claude55-haiku`, `@tavily-web`, `@sdxl`, …). Keep `@chatgpt-6.1` (Sol) for scarce premium runs.

### External review lanes (2026-12-15, brought from workspace-followup working tree)

- **Code packs:** BoodleBox required (`inspect boodle`). Manual Accepted imports use `reviewKind: primary` and count toward the gate.
- **Plan packs:** Copilot only (`inspect copilot plan`); chats retained. No plan auto-fallback to BoodleBox.
- **Copilot diff:** scarce opt-in; auto-fallback to BoodleBox still on for Copilot-side failures. Post-import chat delete is **fenced off** (`METRA_COPILOT_DELETE_AFTER_IMPORT` unset) until the three High delete-driver findings are fixed.
- Policy text lives in `docs/Decisions.md` and `docs/playbooks/inspect-loop.md` (copied from `_meta` followup dirty tree; not a git merge).

### Commands and checks

- **Commands:**
  - `inspect boodle diff|plan|login|status|session|snapshot|step|abandon`
  - `-Bot`, `-Attempt`, `-NoImport`, `-CheckOnly`, `-MaxSourceFiles`
- **autoFallback:** Copilot **diff** falls back to BoodleBox only on these statuses: COPILOT_REFUSED, AUTH_NEEDED, REPLY_TIMEOUT, DRIVER_ERROR, PROJECT_MISSING. Plan failures do not fall back.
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
| `tests/Metra.InspectBoodle.Tests.ps1` | 31 |
| `tests/Metra.InspectCopilot.Tests.ps1` | 24 |
| `tools/boodlebox/test_boodlebox_driver.py` | 37 |
| `tools/copilot-review/test_copilot_review.py` | 37 |

## Next

1. **Bite 3 (implemented in tree, not live-accepted):** `.\metra.ps1 research "<q>" [-Bot] [-Project] [-File] [-CrossCheck]`. Citation mapping in the driver; staging write; readiness via `-CrossCheck` with sources. Live acceptance still needed (one research question with `-CrossCheck`).
2. **Bite 4:** media lane (default image and video creation and storage, `@nano-banana-pro`).
3. **Bite 5:** documentation (BoodleBox playbook; `boodleNeverSendExempt` already scarred if Decisions copy landed).
4. **Fix or keep fenced:** Copilot diff delete-after-import High findings (wrong chat / false DELETED / step read-reply).
5. **External review of the whole branch before merge** - code packs via BoodleBox; plans via Copilot.

## Open inspect notes (Low/Medium, deliberately not changed)

- **Outbound checks on Copilot sends.** Inspect suggested applying them there too. That is a separate owner decision.
- **Snapshot and session status under `-WhatIf`**, and distinct statuses for a corrupt state file. Both are minor.

## Lessons from the live run

- **BoodleBox replies are several blocks.** A reply holds text blocks, a collapsible `<details>` agent-activity section, and more text and code. Reading only the first block missed the review. Fixed in `5d9e4ce`.
- **Test files must not hold literal SSN, card or phone values.** Metra's own diff pack carries them, and the personal-data check refuses the pack.
- **One driver run at a time.** No automatic retries. Check `status`/BUSY first. The BoodleBox session window may still be open; `inspect boodle session stop` closes it.
- **Modes menu is a toggle.** Clicking Attach when the panel is already open closes it and yields `MODE_UNCONFIRMED`; the driver now opens Modes only when switches are missing.
- **Attachment canary:** BoodleBox review prompts pre-fill the Verified last-line bullet so bots do not skip or truncate `End of … document <hash8>`.

## Unrelated, in the main checkout

`C:\Projects\_meta` is on `bite/metra/workspace-followup` and holds uncommitted work from another agent. That work includes the Copilot normal-chat and delete-after-import change. A review of it found three High findings, all sent back to that change's author:

- the `step read-reply` path auto-deletes whatever chat is open;
- the Recent-row "More" search can delete a different chat;
- a chat missing from Recent is recorded as `DELETED` even when the list never loaded.

Do not commit that work from this branch.
