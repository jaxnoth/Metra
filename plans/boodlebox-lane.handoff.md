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
  - `679dc55` bite 3: research lane + code-pack primary gate.
  - `691c52f` bite 4: media image lane (allowlisted fetch, staging, sidecar).
- **Not pushed.** A push needs `.\metra.ps1 security-audit -Force` clean and the owner's OK.
- **Worktree setup:** the worktree holds copies of three gitignored local files: `metra.config.json`, `projects.local.json` and `projects.personal.json`. It also has a junction `engines\cursor\node_modules` that points to the main checkout. Do not commit any of them.

## Done

### Review lane

The review lane is live. Live acceptance passed on 2026-12-15, and `%LOCALAPPDATA%\Metra\boodlebox\readiness.json` has `readyUtc` set.

- **Plan review:** attempt `20261215T201505Z-d52c0b`, `@chatgpt-6.1`, verdict approve.
- **Diff review:** attempt `20261215T203626Z-ea1e55`, verdict approve.
- **Code-pack primary (2026-12-15):** attempt `20261215T215318Z-e4cc80`, `@chatgpt-6-luna`, gate **affirmed** at `contentHash 2525e1ee…`.
- **Quota:** prefer unlimited bots for routine retries (`@chatgpt-6-luna`, `@claude55-haiku`, `@tavily-web`, `@stable-diffusion-3-5`, …). Spend premium (~5/day) when quality needs it - e.g. `@perplexity` for research (not unlimited; config default `researchBot`).

### Research lane (bite 3)

- **Commands:** `.\metra.ps1 research "<question>" [-Bot] [-Project] [-File] [-CrossCheck] [-CheckOnly]`
- **Live acceptance:** passed 2026-12-15; `readiness.json` has `research.readyUtc` (attempt `20261215T215744Z-b2c934` with `-CrossCheck @tavily-web`).

### Media lane (bite 4, code complete)

- **Commands:** `.\metra.ps1 media image "<prompt>" -Project <name> [-Bot] [-Ref] [-Count 1-4] [-AllowScreenshot] [-CheckOnly]`
- **Config `boodlebox.mediaOrigins` (defaults):**
  - `box.boodle.ai`
  - `boodleai-public-image-prod.s3.us-east-2.amazonaws.com`
  - `boodleai-dev-storage.s3.amazonaws.com` (live SD 3.5 image host, 2026-12-15)
- **Writes:** `<projectRoot>/assets/generated/YYYY-MM-DD-<slug>-<n>.<ext>` plus sidecar `.json` (prompt, bot, refs, chat, attempt, date, sha256). Staging under runtime then atomic move; name clash suffix.
- **Registry (optional):** `mediaBot`, `mediaStyleRef` on project row; falls back to `imageBot` (`@nano-banana-pro`) and `-Ref` only.
- **Live acceptance (2026-12-15/16):** **passed** with `@stable-diffusion-3-5` (attempt `20261216T022014Z-8505cf`); `readiness.json` has `media.readyUtc`. `@sdxl` currently errors in-product ("Something went wrong"); prefer SD 3.5 for acceptance/retries.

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

### Docs (bite 5)

- Playbook: [docs/playbooks/boodlebox.md](../docs/playbooks/boodlebox.md) (wired from `AGENTS.md`, cli-reference, inspect-loop).

## Next

1. **Fix or keep fenced:** Copilot diff delete-after-import High findings.
2. **External review of the whole branch before merge.**

## Lessons from the live run

- **Bot picker:** prefer the dialog search box; the AI Models category button is not always present/clickable (2026-12-16).
- **Overlays** (welcome/team dialogs) intercept composer clicks - dismiss before select/modes.
- **`@sdxl`** may return an in-product error with no image; `@stable-diffusion-3-5` worked for live acceptance.
- **mediaOrigins** must include live CDN hosts as they appear (`boodleai-dev-storage.s3.amazonaws.com` observed 2026-12-16).
- **Shared `start_session`** accepts optional `url=` / `ready_note=` so BoodleBox opens `box.boodle.ai`, not Copilot home.