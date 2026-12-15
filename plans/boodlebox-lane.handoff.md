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
  - `679dc55` bite 3: research lane (in tree; live acceptance passed 2026-12-15).
- **Bite 4 (media):** implemented in working tree; **not committed**; live acceptance **did not** mark the lane ready (see below).
- **Not pushed.** A push needs `.\metra.ps1 security-audit -Force` clean and the owner's OK.
- **Worktree setup:** the worktree holds copies of three gitignored local files: `metra.config.json`, `projects.local.json` and `projects.personal.json`. It also has a junction `engines\cursor\node_modules` that points to the main checkout. Do not commit any of them.

## Done

### Review lane

The review lane is live. Live acceptance passed on 2026-12-15, and `%LOCALAPPDATA%\Metra\boodlebox\readiness.json` has `readyUtc` set.

- **Plan review:** attempt `20261215T201505Z-d52c0b`, `@chatgpt-6.1`, verdict approve.
- **Diff review:** attempt `20261215T203626Z-ea1e55`, verdict approve.
- **Code-pack primary (2026-12-15):** attempt `20261215T215318Z-e4cc80`, `@chatgpt-6-luna`, gate **affirmed** at `contentHash 2525e1ee…`.
- **Quota:** prefer unlimited bots for routine retries (`@chatgpt-6-luna`, `@claude55-haiku`, `@tavily-web`, `@sdxl`, …).

### Research lane (bite 3)

- **Commands:** `.\metra.ps1 research "<question>" [-Bot] [-Project] [-File] [-CrossCheck] [-CheckOnly]`
- **Live acceptance:** passed 2026-12-15; `readiness.json` has `research.readyUtc` (attempt `20261215T215744Z-b2c934` with `-CrossCheck @tavily-web`).

### Media lane (bite 4, code complete)

- **Commands:** `.\metra.ps1 media image "<prompt>" -Project <name> [-Bot] [-Ref] [-Count 1-4] [-AllowScreenshot] [-CheckOnly]`
- **Config `boodlebox.mediaOrigins` (defaults):**
  - `box.boodle.ai`
  - `boodleai-public-image-prod.s3.us-east-2.amazonaws.com`
- **Writes:** `<projectRoot>/assets/generated/YYYY-MM-DD-<slug>-<n>.<ext>` plus sidecar `.json` (prompt, bot, refs, chat, attempt, date, sha256). Staging under runtime then atomic move; name clash suffix.
- **Registry (optional):** `mediaBot`, `mediaStyleRef` on project row; falls back to `imageBot` (`@nano-banana-pro`) and `-Ref` only.
- **Live acceptance (2026-12-15):** **failed** to mark `media` ready.
  - Run: `media image` with `-Bot @sdxl` -Project Metra, attempt `20261215T222037Z-f9ae5a`, chat `https://box.boodle.ai/c/113c87ac-4eea-458f-b421-2bf21d141932`.
  - Driver ended `POST_SEND_UNRESOLVED` (`REPLY_TIMEOUT`); `EVIDENCE_REFUSED` (evidence folder ACL readable by `IWUNET\stephen.swan`).
  - `step read-reply` on that attempt returned `REPLY_READY` but **zero** `images` in reply meta, so nothing to download.
  - **Next:** fix evidence ACL on `%LOCALAPPDATA%\Metra\boodlebox` (or set `boodlebox.evidenceReaders` per policy), retry `@sdxl` when idle; confirm reply meta lists loaded image `src` URLs before calling `Set-MetraBoodleLaneReady -Lane media`.

### External review lanes

- **Code packs:** BoodleBox required (`inspect boodle`).
- **Plan packs:** Copilot only; no plan auto-fallback.

## Tests

Run only these files. Never run the whole `tests/` folder.

| File | Count (2026-12-15) |
|------|---------------------|
| `tests/Metra.InspectBoodle.Tests.ps1` | 31 |
| `tests/Metra.InspectBoodleMedia.Tests.ps1` | 8 |
| `tests/Metra.InspectCopilot.Tests.ps1` | 24 |
| `tools/boodlebox/test_boodlebox_driver.py` | 37 |
| `tools/copilot-review/test_copilot_review.py` | 37 |

## Next

1. **Media live acceptance** (retry after ACL / timeout investigation).
2. **Bite 5:** documentation (BoodleBox playbook).
3. **Fix or keep fenced:** Copilot diff delete-after-import High findings.
4. **External review of the whole branch before merge.**

## Lessons from the live run

- **SDXL + images terminal** can exceed stable-read window; unresolved attempts need `step read-reply`, but media still needs non-empty `images` in meta to save files.
- **EVIDENCE_REFUSED** on post-send failure is environment-specific; fix ACL before treating timeouts as product bugs.