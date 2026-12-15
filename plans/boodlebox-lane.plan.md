---
name: BoodleBox lane (Copilot fallback, research, media)
product: Metra
status: approved
---

# Plan: BoodleBox lane

**Status:** Approved by the owner 2026-12-12 (revision 3) (Copilot plan reviews 1 and 2: changes-requested, planHash 86b62991 and 8b2b5537; findings answered in §8)
**Date:** 2026-12-12
**Branch:** `bite/metra/boodlebox-lane`
**Product:** Metra CLI (`.\metra.ps1`) and a new browser driver under `tools/boodlebox/`

---

## 1. Problem

Copilot review is fully automated (`inspect copilot`), but it has a single point of failure. On 2026-12-09 a Copilot project started refusing every message, and the lane can also stop on sign-in expiry, a busy profile, a page change, or a reply timeout. When that happens, a finished branch waits on the owner.

The owner also has a BoodleBox workspace (box.boodle.ai, "BoodleBox for IWU N&G Team") that gives one sign-in to about 40 models. It is barely used today. Three needs fit it:

1. A **fallback reviewer** when the Copilot lane cannot finish.
2. **Research where accuracy matters most**, through the web-grounded bots (Perplexity, Tavily, Semantic Scholar) with sources kept.
3. **Default place to create images** for projects, saved into the project rather than left in chat history.

## 2. What BoodleBox offers (observed 2026-12-12)

- No public API found. Like Copilot, it has to be driven through a signed-in browser.
- Chat page: `/launch/chat`. A prompt box, a bot picker ("Choose a bot" dialog, categories Popular / AI Models / Boodle Bots / Custom Bots / Discover), an "Attach, modes and skills" menu, and a "Submit prompt" button. Bots can also be addressed with `@handle`; one chat can hold several bots.
- Bot handles seen: text models (`@chatgpt-6.1`, `@chatgpt-6`, `@claude55-opus`, `@claude55-sonnet`, `@gemini-4-argon`, `@gemini-38-flash`, `@mistral-large`, `@llama-4-maverick`, others); web research (`@perplexity`, `@tavily-web`, `@semanticscholar`); image (`@nano-banana-pro`, `@nano-banana-2`, `@gpt-image-2.5`, `@flux-2-pro`, `@ideogram-v4`, `@sdxl`, others).
- **No video model** is listed in this workspace today.
- Modes menu: **Coach Mode is on by default** and "appends tips & tricks to responses"; Memory Mode ("utilize previous chats") is off; Comment Mode posts with no AI response.
- It is the IWU team workspace, not a personal account.

## 3. Owner decisions (2026-12-12; amended 2026-12-15)

1. **Gate (amended 2026-12-15):** **Code / diff** packs use BoodleBox as the required external reviewer (`inspect boodle` / `inspect boodle diff`). An Accepted import with `reviewKind: primary` **counts toward the external-review merge gate**. Auto-fallback from a failed Copilot diff still counts and is labeled `reviewKind: fallback` with `fallbackTrigger`. Affirm / ship stay with the operator. See `docs/Decisions.md` (2026-12-15 External review lanes).
2. **Plans (2026-12-15):** Plan packs stay on Copilot (`inspect copilot plan`). Plan chats are **retained** (never auto-deleted). There is **no** BoodleBox auto-fallback for plans. Manual `inspect boodle plan` remains an emergency path only.
3. **Projects:** BoodleBox may be used **for every project**, on the condition that sensitive information stays out. Enforcement is content-level (§6): the secrets scrub **plus** a personal-data check **plus** a never-send list, applied to text and images alike. A project can still opt out with `boodleAllowed: false` in the registry.
4. **Automatic fallback (diff only):** `boodlebox.autoFallback: true` still covers Copilot **diff** failures bounded as in §5.1, with readiness. Installing the lane alone never makes an untested reviewer count. Copilot **code** review remains a scarce opt-in override, not the every-bite default.

## 4. Direction

One BoodleBox browser driver, three thin lanes on top. The Copilot driver is not moved or refactored in this branch; with BoodleBox disabled (`boodlebox.enabled: false`), `inspect copilot` behaves exactly as today.

| Piece | Where |
|-------|-------|
| Driver (Playwright, own profile, attach-mode session, lock, evidence) | `tools/boodlebox/boodlebox_driver.py` |
| Pure-helper tests | `tools/boodlebox/test_boodlebox_driver.py` (unittest) |
| PowerShell wrapper and lanes | `scripts/private/InspectBoodle.ps1` (review), `scripts/private/BoodleLanes.ps1` (research, media, shared guards) |
| CLI | `inspect boodle ...` (subcommand of the existing `inspect`), new top-level `research` and `media` (neither name is used by any existing command or alias; checked against `metra.ps1` dispatch on 2026-12-12) |
| Pester tests (this file only) | `tests/Metra.InspectBoodle.Tests.ps1` |
| Runtime | `%LOCALAPPDATA%\Metra\boodlebox` (`METRA_BOODLEBOX_RUNTIME` overrides); profile in `...\boodlebox\profile` |

### 4.1 Driver core and the send state machine

Shared safety model, same as the Copilot driver: one run at a time (`driver.lock`, `BUSY` exit 8), attach-mode session, `snapshot` and single `step` actions, a screenshot and page HTML on every failure status, last stdout line `RESULT <json>`, **no automatic retries**, stop on any refusal. Its own sign-in profile; `boodle login` opens the window once and waits for sign-in.

Every send walks a fixed sequence. Each step needs **positive confirmation** read back from the page; anything ambiguous stops the run with the named status and sends nothing:

| Step | Confirmed by | Stop status |
|------|--------------|-------------|
| 1. Open a new chat | URL is `/launch/chat` and the prompt box is empty | `NEW_CHAT_UNCONFIRMED` |
| 2. Select bot | Picker button reads "<bot> is currently selected" and the handle matches the request exactly | `BOT_MISSING` (handle not in picker; the visible handles are listed in the state file) / `BOT_UNCONFIRMED` |
| 3. Set modes | Coach Mode toggle off, Memory Mode off, Comment Mode off, read back from the Modes menu | `MODE_UNCONFIRMED` |
| 4. Attach files | A submission manifest lists each file's unique upload name (`<stem>-<hash8>.<ext>`, so two files never share a name), size, and sha256. Each upload name appears in the composer's attachment list with its upload-progress indicator finished, and no other attachment is present. Any upload still in progress or showing an error is treated as not attached | `ATTACH_MISMATCH` / `ATTACH_INCOMPLETE` |
| 5. Type and submit | One click on the enabled "Submit prompt" button | `SEND_BLOCKED` |
| 6. Bind the chat | The page moves to a `/c/<uuid>` URL, and the first message in it contains the request's reference token | `NO_VERIFIED_CHAT` |
| 7. Read the reply | §4.2 | `REPLY_TIMEOUT` / `REPLY_INCOMPLETE` / `BOODLE_REFUSED` |

A configured bot handle is a runtime capability, not a guarantee: if it is missing, the run fails with `BOT_MISSING` and never picks another model.

**Attempts.** Every run gets an attempt ID, written to the ledger with `phase: pre-send` before step 5 and updated to `phase: sent` (with the chat URL once bound) right after the click. A failure before step 5 is a clean failure. A failure after step 5 (binding, reply, or state write) is recorded as `POST_SEND_UNRESOLVED` with the attempt ID and any chat URL. An unresolved attempt is never resubmitted automatically, including by the automatic fallback; the operator reconciles it with `snapshot` / `step read-reply --attempt <id>` or closes it with `inspect boodle abandon <id>`.

### 4.2 Reply completion

A reply is complete only when **all** hold: the page's generating indicator is gone (stop button replaced by "Submit prompt" enabled again); the reply text has then been unchanged for 15 seconds; and the lane's terminal check passes (for reviews, the closing line, §5.2; for research, the sources section; for media, every image element has a loaded `src`). The overall wait is `boodlebox.replyTimeoutSec` (default 900). If the generating indicator cannot be found on the page, the run stops with `REPLY_INCOMPLETE` rather than falling back to text stability alone.

### 4.3 Local security

- The session's debugging port binds to 127.0.0.1 only, is recorded in `<runtime>/session.json`, and the session is stopped at the end of each lane run that started it.
- The runtime folder (profile, ledger, evidence) lives under the user's `%LOCALAPPDATA%`; the driver refuses to start if `METRA_BOODLEBOX_RUNTIME` points inside a git working tree.
- Evidence uses an allowlist, not redaction. The saved page file keeps only the structure the driver acts on: element tags, roles, accessible names, URLs of the current page and chat, and control states (checked, disabled, busy). Message text, attribute values outside that list, hidden inputs, scripts, and embedded app state are replaced by their length and a short hash. Screenshots are of the composer and controls area only. The evidence folder inherits the user-only ACL of `%LOCALAPPDATA%`; the driver checks that no other principal has read access and refuses to write evidence otherwise. No logs or state files record cookies, tokens, or headers.

### 4.4 Retention

- Evidence: newest 40 kept (same as Copilot).
- Chat ledger `<runtime>/boodle-chats.jsonl`: time, lane, project, bot, chat URL, status, content hash. No prompt text. Entries older than 90 days are pruned on each run.
- Research files and media live in the project, are ordinary project files, and follow the project's own git history. Prompts are stored with them because they are provenance; the outbound checks in §6 have already run on them.
- Interrupted writes: media and research are written to `<runtime>/staging/<attempt>/` first and moved into the project as a complete set (image plus sidecar, or the research file) only after validation. Staging folders older than 24 hours are removed on each run; a project never holds a lone image without its sidecar.

## 5. Lanes

### 5.1 Copilot fallback review

- `.\metra.ps1 inspect boodle [diff] -Name <Project> [-Bot @x]` and `inspect boodle plan [-Latest|-Path|<fragment>] -Name <Project> [-Bot @x]`.
- Same pack builder, same stale-hash refusal, same review form, same round 2 (raw source files on request, capped), same `inspect review import`.
- **Automatic fallback (on by default, once the review lane is ready):** fallback is considered only after Metra's own checks passed for this run: the project is in the registry, the pack exists, its hash is current, and the required evidence files are present. Then, when the Copilot driver ends with `COPILOT_REFUSED`, `AUTH_NEEDED`, `REPLY_TIMEOUT`, `DRIVER_ERROR`, or `PROJECT_MISSING` (which in the Copilot driver means only that the **Copilot-side** project could not be found in the Copilot sidebar), Metra runs the matching `inspect boodle` command **once**, immediately, with `boodlebox.reviewBot`. Never a fallback for: `BUSY` (another run is active), any local validation failure (unknown Metra project, stale or missing pack, missing evidence, bad config), `POST_SEND_UNRESOLVED` on either side, or a review lane that is not yet ready. It never falls back from BoodleBox to anything else, never loops, and prints both outcomes. `boodlebox.autoFallback: false` turns it off.
- **Readiness:** `<runtime>/readiness.json` records, per lane (`review`, `research`, `media`), the date and attempt IDs of its passed live acceptance run (§9). A lane with no readiness record runs only when called by hand, prints `LANE_NOT_READY`, and (for review) is not eligible for the gate or the automatic fallback. Lanes become ready independently.

### 5.2 Review acceptance (what "done" means)

Four separate states, recorded separately in the state file:

1. **Sent:** the state machine in §4.1 reached step 6.
2. **Complete:** §4.2 holds.
3. **Valid:** the same structure checks as Copilot: heading, exact pack hash echo, exactly one accepted verdict, required sections, the quoted last line of the attachment, no unfilled placeholders, closing line. Extra text outside the review (for example Coach tips) fails validity. The quoted last line is a structural check that the reply reached the end of the attachment; it is not treated as proof that every part was examined, and the existing evidence-fidelity and completeness checks stay in force.
4. **Accepted:** `inspect review import` repeats its own hash, verdict, and evidence checks and files the review.

**Review identity.** Before sending, the lane writes an immutable submission manifest (`<runtime>/submissions/<attempt>.json`, read-only after creation): project, pack contentHash (or planHash), gate target (branch name and HEAD commit for diffs; plan path for plans), attachment manifest (§4.1 step 4), bot handle, attempt ID. Import binds all of these: the reply must echo the manifest's hash, the manifest's hash must equal the **current** pack hash, and for diffs the branch HEAD must still be the manifest's commit. If the branch moved while the review ran, the review is rejected as stale and nothing is filed.

Only state 4 satisfies the gate. The gate record carries `reviewer: BoodleBox <handle>`, `reviewKind: fallback`, the Copilot failure status that triggered it, and both chat URLs. Plan approval stays with the owner. The gate is never affirmed by the driver.

### 5.3 Research

- `.\metra.ps1 research "<question>" [-Bot @perplexity] [-Project <name>] [-File <context>] [-CrossCheck @tavily-web]`.
- The prompt asks for numbered inline citations and a numbered sources list. The driver keeps the **citation-to-URL mapping** from the reply's link elements (each `[n]` to its href), not just a flat URL list. A citation counts as mapped only when its URL is a link actually present in the captured reply (the bot's own sources list or inline link), never a URL the driver inferred or looked up. Unresolved citations are kept in the file and listed in `unmappedCitations`.
- Output front matter records, separately: `sources` (count of distinct URLs), `citationsMapped` (inline markers that resolve to a URL), `unmappedCitations`, `crossCheck` (bot and whether it disagreed), and `humanVerified: false`. Retrieved links are references, not verified evidence; cross-check agreement between two models is recorded as agreement only, never as verification.
- Zero sources: file saved, exit `NO_SOURCES`.
- Output path: `<projectRoot>/docs/research/YYYY-MM-DD-<slug>.md` with `-Project`, else `<runtime>/research/`.

### 5.4 Media (images)

- `.\metra.ps1 media image "<prompt>" -Project <name> [-Bot @nano-banana-pro] [-Ref <image>] [-Count 1-4]`.
- Each image is fetched from the reply and validated before it is written. Source: `https` only, from an allowlist of BoodleBox origins recorded during bite 4 (`boodlebox.mediaOrigins`); every redirect hop is checked against the same allowlist; hosts resolving to loopback, link-local, or private ranges are refused. Transfer: 30-second timeout, streamed with a 25 MB cap. Content: HTTP 200; magic bytes are PNG, JPEG, WebP, or GIF and match the extension written; at least 1 KB. Anything else (HTML, SVG, executables, archives, an off-list origin) is rejected with `MEDIA_INVALID` and nothing is written for it.
- Written to `<projectRoot>/assets/generated/YYYY-MM-DD-<slug>-<n>.<ext>` with a sidecar `.json` (prompt, bot, reference files, chat URL, date, sha256). Name clashes get a suffix; nothing is overwritten.
- Per-project registry defaults: `mediaBot`, `mediaStyleRef` (a reference image attached to every request so generated art keeps one style).
- No `media video` command in this branch (no video model exists in the workspace). It is added when one appears.

## 6. Data boundary and path safety

**Outbound content (every lane, every send)** passes three checks, in order; any refusal stops the send and names the reason:

1. **Never-send list.** Files matching the global defaults (`.env*`, `*.pfx`, `*.pem`, `*.key`, `secrets/**`, `**/private/**`, `*.local.json`, `projects.local.json`, `projects.personal.json`, `docs/profile-sync.local.json`) or the project's registry field `boodleNeverSend` (globs) are refused as attachments, `-File`, `-Ref`, or round 2 sources (`NEVER_SEND`). Review packs that include a never-send file in their file list are refused as a whole; Copilot is unaffected.
2. **Secrets scrub.** `Invoke-MetraAskSecretsScrubText` (the scrub the inspect pack uses) on the typed prompt, `-File` context, packs, and round 2 files (`SECRETS_REFUSED`).
3. **Personal-data check.** A new `Test-MetraOutboundPersonalData` refuses text holding US SSNs, payment card numbers (Luhn-checked), dates of birth next to names, or more than three distinct email addresses or phone numbers, plus any project-specific patterns in `boodlePersonalPatterns` (for example a student ID format) (`PERSONAL_DATA`). The owner's own name and Metra's documented contact lines are allowed by a small exemption list.

**Images** (`-Ref`, `mediaStyleRef`): never-send list applies; EXIF, XMP, and other metadata are stripped into a staging copy and only that copy is uploaded; screenshots (detected by file name pattern or a `screenshot` flag in the sidecar) are refused unless `-AllowScreenshot` is passed by hand, since they are the image type most likely to show private content.

This is how "keep sensitive information out" is enforced for all projects. It is a rule-based boundary, not a guarantee: content that is sensitive but matches no rule can still pass, and the plan does not claim otherwise.

**Read roots for packs:** besides the project root, the lane may read exactly one runtime file per send: the pack file whose path, project, and hash are named in the submission manifest. The rest of the runtime folder is not readable by the lane.

**Project roots:** resolved only through the Metra registry (`Get-MetraProjectRoot`). Unknown project names are refused. Every read (`-File`, `-Ref`, round 2 sources) and every write (research, media, sidecars) is canonicalized (full path, symlinks and junctions resolved) and must stay inside the resolved project root (reads may also come from the runtime folder for packs). Anything else is refused with `PATH_OUTSIDE_PROJECT`. A project with `boodleAllowed: false` is refused with `PROJECT_OPTED_OUT`.

## 7. Config

`metra.config.json` gains a `boodlebox` block: `enabled` (default true), `reviewBot` (default `@chatgpt-6.1`), `researchBot` (default `@perplexity`), `imageBot` (default `@nano-banana-pro`), `autoFallback` (default true), `replyTimeoutSec` (default 900).

## 8. Answers to Copilot plan review 1

| Finding | Where answered |
|---------|----------------|
| HIGH outbound scan inconsistent | §6: one scrub on every send |
| HIGH project root resolution | §6: registry only, canonical containment for reads and writes |
| HIGH gate policy undecided | §3.1 owner decision, §5.2 acceptance states |
| HIGH transport vs acceptance | §5.2 four states; only Accepted counts |
| HIGH fail-closed state machine | §4.1 table |
| MED reply completion | §4.2 |
| MED citation integrity | §5.3 mapping and separate confidence fields |
| MED media validation | §5.4 |
| MED debugging port and profile | §4.3 |
| MED retention | §4.4 |
| MED command naming / Copilot unchanged when disabled | §4 table and `boodlebox.enabled` |
| MED isolated tests and acceptance | §9 |
| MED handles as runtime capabilities | §4.1 |
| LOW video stub | dropped, §5.4 |
| Q P0 gate | owner: counts, labeled fallback (§3.1) |
| Q P0 data | owner: all projects, content-level scan (§3.2, §6) |
| Q P1 autoFallback | owner: on from the start (§3.3), bounded (§5.1) |

**Review 2 (planHash 8b2b5537):**

| Finding | Where answered |
|---------|----------------|
| HIGH secrets scrub is not a data policy | §6 three checks; owner chose scan + never-send list + personal-data check |
| HIGH fallback active before acceptance | §3.3, §5.1 readiness (owner agreed) |
| HIGH `PROJECT_MISSING` too broad | §5.1: Copilot-side only, after local validation passed |
| HIGH attachment identity | §4.1 step 4 manifest, unique upload names, upload completion |
| HIGH pack changes during review | §5.2 review identity and immutable manifest |
| MED images not scanned | §6 images |
| MED runtime read root | §6 read roots |
| MED evidence redaction | §4.3 allowlist evidence |
| MED post-send failures | §4.1 attempts |
| MED last-line marker overstated | §5.2 state 3 |
| MED citation integrity | §5.3 |
| MED download origin | §5.4 |
| MED fallback test realism | §9 end-to-end test |
| LOW partial artifacts | §4.4 staging |
| Q P0 classification | owner: scan + never-send + personal-data check |
| Q P0 activation | owner: on, gated on first passing live run |
| Q P0 review identity | §5.2 |
| Q P0 `PROJECT_MISSING` | §5.1 |

## 9. Bites, tests, and acceptance

1. **Driver core:** login, session, snapshot, state machine, reply completion, lock, evidence redaction, ledger and pruning.
2. **Review fallback:** `inspect boodle diff|plan`, acceptance states, import with fallback labeling, `autoFallback` hook in `inspect copilot`.
3. **Research:** command, citation mapping, cross-check, output file.
4. **Media:** `media image`, validation, sidecar, registry defaults.
5. **Docs:** `docs/playbooks/inspect-loop.md` (fallback and gate labeling), `docs/playbooks/cli-reference.md`, a short BoodleBox playbook.

**Tests:** only `tools/boodlebox/test_boodlebox_driver.py`, `tools/copilot-review/test_copilot_review.py`, and `tests/Metra.InspectBoodle.Tests.ps1`, each run on its own with `METRA_BOODLEBOX_RUNTIME` and `METRA_COPILOT_RUNTIME` pointed at a temporary folder. The full `tests/` suite is not run (it wiped `%LOCALAPPDATA%\Metra` on 2026-12-11).

Unit cases required before a lane is called done: wrong bot shown after selection, Coach Mode stuck on, attachment missing, extra, duplicate-named, or still uploading, stale pack hash, branch HEAD moved during review, malformed and partial review, missing generating indicator, timeout, busy lock, post-send failure (no resubmission), path escape (`..`, absolute, junction), runtime read outside the manifest's pack, unknown and opted-out project, never-send file, secrets refusal, personal-data refusal, image metadata stripped, invalid media bytes, off-list or private-address media origin, unmapped citations, autoFallback trigger and every non-trigger status, lane not ready.

**End-to-end fallback test (isolated):** temporary runtimes and a temporary git repo registered as a test project; a stub Copilot driver that returns `DRIVER_ERROR` after local validation passes; the real fallback hook, a stub BoodleBox driver returning a valid review, and the real `inspect review import`. It checks one fallback submission, Accepted state, gate record labels (`fallback`, bot, triggering status), and, as a negative test, that the gate is not affirmed.

**Live acceptance (owner's signed-in driver window, one run at a time):** one plan review and one diff review on Metra through `inspect boodle`, each reaching Accepted (marks the review lane ready); one research question with `-CrossCheck` (research ready); one image saved into a project (media ready).

## 10. Not in this branch

- Multi-model panel review.
- A BoodleBox Custom Bot holding the review form as knowledge.
- Moving or refactoring the Copilot driver; renaming existing "Bing" wording outside files this branch touches.
- Video generation.
