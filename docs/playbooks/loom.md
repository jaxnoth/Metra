# Loom operator playbook

Governed execution harness (queue, journal, triage, branch runner). Metra hosts the CLI; Loom owns runtime state.

## Terminology

| Term | Meaning |
|------|---------|
| **Loom** | Governed execution product/module |
| **Metra** | Host and operator surface |
| **Atlas** | Portfolio memory (plans context via cache) |
| **Forge** | Generation/build (unrelated to Loom queue) |
| **AP-\*** | Work-item identity namespace - not a product-name abbreviation |
| **CAND-\*** | Triage candidate identity namespace |

## Commands

```powershell
.\metra.ps1 loom status
.\metra.ps1 loom triage
.\metra.ps1 loom plans list
.\metra.ps1 loom enqueue -FromPlan -Path <plan.md>
.\metra.ps1 loom retry -Id <AP-...>                 # failed|blocked -> queued (operator requeue)
.\metra.ps1 loom run -Id <AP-...> -DryRun
.\metra.ps1 loom run -Id <AP-...> -Confirm          # implement + auto-chain review (Slice 4)
.\metra.ps1 loom run -Id <AP-...> -Confirm -NoChainReview   # implement only; stop at reviewing
.\metra.ps1 loom review -Id <AP-...>               # dry-run assess (no engines)
.\metra.ps1 loom review -Id <AP-...> -Confirm      # live inspect + verify + commit + completed; best-effort code packPath on result (no gate wait)
.\metra.ps1 loom daily                             # intake (sections 1-3) + prior-day pack-diff
.\metra.ps1 loom daily pack-diff                   # pack-diff manifest only
.\metra.ps1 loom daily approve -PlanPath .\daily\2026-09-01-plan.md   # preview (no writes)
.\metra.ps1 loom daily approve -PlanPath ... -Confirm                 # apply batch
.\metra.ps1 loom daily approve -PlanPath ... -Confirm -Merge          # accept + local merge (no push)
.\metra.ps1 loom loop -UntilDailyGate -DryRun                       # preview one eligible dequeue (Slice 6)
.\metra.ps1 loom loop -UntilDailyGate -Confirm                      # one item overnight to completed (not accepted)
.\metra.ps1 loom pattern score                                      # Slice 8 promote candidates
.\metra.ps1 loom pattern promote -Path <one-pattern.md> -Preview
.\metra.ps1 loom pattern promote -Path <one-pattern.md> -Confirm    # Atlas put (add -Publish to push)
```

## A4 per-project lane and acceptance

| Rule | Detail |
|------|--------|
| Canonical identity | Queue items persist top-level `projectKey`. Legacy resolves once from `yarnHandoff.projectKey` then `project.registryName` under the claim/migration lock. |
| Lane-holding | At most one active item per `projectKey`: `claimed`, `implementing`, `reviewing`, `completed`, `accepted-pending-commit`, or `blocked` with `blockedFrom` from an active state. Explicit `laneHeld: false` on `blocked` releases the lane (run-failure path) so the loop can claim the next queued item in the same session. |
| Atomic claim | `run` and `loop` share claim helpers under the `loom_queue` namespace lock: reload → busy lanes → select → `queued`→`claimed` → persist and journal → unlock |
| Selection | Among free lanes: `scores.total` desc → `effectiveImpact` desc → `createdAt` asc → `id` asc |
| Acceptance | `completed` → `accepted-pending-commit` (human ACCEPT; lane busy) → `accepted` after observe-only local commit verification. No commit/push/merge in verify. Verified `accepted` fail-open notifies Yarn Plan Board (Shipped); `accepted-pending-commit` does not. |
| Ritual split | Triage no longer promotes Capture→candidate. Daily §3 points plan review at Yarn. Manual `loom enqueue -FromPlan` remains break-glass for Approved plans only. Allowed roots include `%USERPROFILE%\.cursor\plans`, `<project>\plans` (index + `authority: repo` scars), and legacy `<project>\docs`. Prefer `Resolve-MetraPlanPath` / WorkingPath over raw dual-home picks when a stem is known. Ingest/enqueue `allowedPaths` starts at `scripts`/`tests`/`docs` and adds curated roots/files the plan names (`AGENTS.md`, `modules`, `engines`, …). Optional registry `loomAllowedPaths` are added for that project only. |

## Personal project policy

Optional fields on a registry entry (`projects.local.json` or a root `registryFile`). Shared `projects.json` stays a routing list. Plan prose cannot add paths or verify commands.

Registry Loom policy is trusted local operator configuration. `loomVerifyCommands` runs in the routed project checkout. Loom does not sandbox that string. Do not take these fields from shared, generated, or remotely synchronized project metadata.

| Field | Effect |
|-------|--------|
| `loomAllowedPaths` | Relative prefixes always allowed for that project, unioned with the curated list. `..`, absolute paths, and UNC are dropped. |
| `loomVerifyCommands` | Fallback when the plan has no recognized verify line (`.\metra.ps1 verify` or `Invoke-Pester ...`). A recognized plan line still wins. |
| `loomCursorModel` | Cursor model slug for this project's implementer run. Empty keeps the Ask `cursorModel` pin. |

Verify resolution:

- Field absent: ordinary default (`.\metra.ps1 verify` when a default is allowed).
- Field present with at least one usable command: use the usable commands. Unusable entries are dropped.
- Field present but none usable: enqueue, ingest, and triage throw `policy-validation`. Loom does not substitute `.\metra.ps1 verify`.

```json
"loomAllowedPaths": ["internal", "cmd"],
"loomVerifyCommands": ["go test ./..."],
"loomCursorModel": "claude-sonnet-5-5-high"
```

## Slice 6 loop (unattended to daily gate)

| Rule | Detail |
|------|--------|
| Scope | Prefer one successful item per invocation; on run failure after claim, move to `blocked` with `laneHeld=false` and **continue** to the next eligible queued item in the same session |
| Selection | Atomic claim among free `projectKey` lanes (see A4) |
| Policy | Fail closed: missing `classification` rejects; code-only; routing >= 0.85; verify commands present; **non-empty `project.root` required** at ingest/eligibility. Clean git baseline required except (1) **`kind: Scout`** (dirty tree is a recorded finding; branch isolation/hard-reset skipped so operator WIP is preserved; path scope uses a content fingerprint **run delta** vs the pre-run dirty snapshot, not the whole dirty tree) and (2) affiliation-only dirt limited to `plans/index.yaml` (Yarn/Surveyor upserts must not block a build lane). Non-Scout dirty blocks record material dirty paths on `evidence` + `lastError` |
| Pulse vs Daily | `MetraYarnLoomPulse` runs `loom loop -UntilDailyGate -ScoutOnly` (Scout canary only). Daily omits `-ScoutOnly` and may claim any eligible item |
| Pause | Tier 1 engine faults set `loopPaused`, `pausedAtUtc`, `pauseReason` in `state.json` |
| Pause enforcement | Subsequent `loom loop` emits reason + age; **no dequeue** while paused |
| Supervised path | `loom run -Id <AP-...> -Confirm` (same claim authority) |
| Forbidden | No push, merge, `daily approve`, auto-enqueue |

Clear pause: sticky `inspect-*` pauses self-clear on the next `loom loop` once Ask/Inspect capability is healthy again (Metra host module auto-import). Manual: edit `%LOCALAPPDATA%\Metra\loom\state.json` (`loopPaused: false`). Slice 6b may add `loom loop resume`.

Morning handoff unchanged: `loom daily` → pack-diff review → `daily approve -Confirm`.

## Slice 3 implementer host

| Rule | Detail |
|------|--------|
| Host | Metra exports `Invoke-MetraLoomImplementer` (not Ask `/v1/complete`) |
| Process | One-shot `engines/cursor/implementer-run.mjs --request <absolute request.json>` |
| I/O | stdout = one contract JSON object (`ok` / `completed` / `failed`); stderr = diagnostics only. Node emits `ok` or `completed` when the SDK reports `ok`, `completed`, or `finished` (`finished` maps to the `completed` envelope). As a compatibility fallback, a non-empty `changedFiles` / `changedPaths` signal also counts as success (still without requiring status). Non-empty freeform text alone is never success. Host accepts both `ok` and `completed` (Runner same). Path policy stays with the Runner. |
| cwd | Absolute canonical `ProjectRoot` (not `RunDir`) |
| Prompt vs policy | Agent prompt may cite allowed/forbidden/doneWhen as guidance; **Runner** `Test-LoomChangedPathsAllowed` remains fail-closed enforcement |
| Adapter | Loom-only sessions import Metra via `Import-LoomMetraHostModule` once before `adapter-unavailable` |
| Secrets | API key only on child process env; never in argv, request.json, or returned result. Key is the project root's key only (`keys set -Root work` or `-Root personal`, via `Resolve-MetraCursorKey`), passed to the child as `METRA_CURSOR_KEY`; no other-root or `CURSOR_API_KEY` fallback |
| Scout | `kind: Scout` still uses this host (real Agent path); dirty-git Scout policy is separate (above) |
| Agent def | `.cursor/agents/loom-implementer.md` |

## Slice 8 Pattern promote (Atlas publication)

| Rule | Detail |
|------|--------|
| Commands | `loom pattern score`; `loom pattern promote -Path <md> -Preview\|-Confirm` optional `-Publish` |
| Gate | Item must be **accepted**; path under `docs/patterns/`; path in accepted commit range; hash matches accepted revision; not already promoted at same hash |
| Authority | Tracked Pattern file stays authoritative; Atlas holds discoverability copy only |
| Ledger | `{loomRoot}/patterns/promotions.json` + journal `pattern-promote` |
| Pattern | [guild-knowledge-promotion](../patterns/guild/knowledge-promotion.md) |

## Slice 4 review (completed vs accepted)

| Rule | Detail |
|------|--------|
| Transition owner | `Invoke-MetraLoomReview` only - adapters return evidence |
| Live execution | `-Confirm` required on `run` and `review` |
| Commit order | When `completionCommitPolicy` is `required` (default), commit before `completed` |
| Exits from `reviewing` | `completed`, `implementing`, `blocked` only |
| Recovery | `loom review -Confirm` resumes idempotently from `review.json` in run dir |

Verify commands in contracts use structured entries (`executable`, `arguments`, `workingDirectory`, `timeoutSeconds`), not bare shell strings.

## Slice 5 daily gate (operator acceptance)

| Rule | Detail |
|------|--------|
| Transition owner | `Invoke-MetraLoomDailyApprove` / accept+verify helpers only may exit `completed` |
| Preview | Without `-Confirm`: validate + preview; no queue, journal, acceptance-record, or git writes |
| Batch atomicity | Any invalid directive or gate failure blocks the entire batch (zero mutations) |
| Per-project gate | No new `run` or `enqueue` for project `P` while any lane-holding item for `P` exists (through `accepted-pending-commit`) |
| Evidence binding | ACCEPT requires pack-diff manifest entry matching `completedCommit` and `completionCycleId` |
| Manual test | `MANUAL-TEST-DONE` directive required when `manualTestClass` is not `none`; override via `-OverrideManualTest -OverrideReason` |
| Merge | Optional `-Merge` after **verified** `accepted` only (local `git merge`, no push). Verify failures stay `accepted-pending-commit`. |

Directive grammar (full line, checked checkbox):

```text
- [x] ACCEPT AP-YYYYMMDD-NNNN
- [x] MANUAL-TEST-DONE AP-YYYYMMDD-NNNN
- [x] RETRY AP-YYYYMMDD-NNNN
- [x] BLOCK AP-YYYYMMDD-NNNN
```

Pack-diff output: `{loomRoot}/daily/{ReviewDate}-pack-diff/` (manifest + per-project summaries). Full inspect packs copied to `{loomRoot}/daily/{ReviewDate}-bing/{projectKey}/`.

## Storage migration

When upgrading from AutoProgram storage layout:

```powershell
.\metra.ps1 loom migrate              # dry-run (no writes)
.\metra.ps1 loom migrate -WhatIf
.\metra.ps1 loom migrate -Apply -Confirm
```

- Copy-first; source `Metra\autoprogram\` preserved
- Does **not** rewrite `execution.branch` in queue JSON
- Refuses when mutation mutex is held

## Branch prefixes

| When | Prefix |
|------|--------|
| New enqueue | `loom/{project}/{date}/{id}` |
| Desk bite (scheduler bypass) | `bite/{project}/{bite-id}` via `.\metra.ps1 bite *` |
| Existing in-flight items | `autoprogram/...` preserved in JSON |
| Runner checkout | Accepts `bite/`, `loom/`, and `autoprogram/` |

## Ship cycle (shared with desk bite)

Loom owns `modules/Loom/Private/ShipCycle.ps1`. Desk `metra bite` and queue `daily approve -Merge` call the same helpers. Protected landing requires `Invoke-LoomShip` after a Base-bound pack and machine `verdict: approve`. See [inspect-loop.md](inspect-loop.md) and Decisions 2026-11-18 / 2026-11-19.

Stalemate (Decisions 2026-12-23): after at least two review rounds are recorded against the pack hash and evidence has been presented both ways, `.\metra.ps1 bite ship -Name <P> -Stalemate -StalemateReason '<why reviewers and implementer still disagree>' -StalemateEvidence '<presented evidence>'` stops the review loop and ships without an approve verdict. The declaration binds to the pack hash in ship state; the merge commit says "external stalemate". Importing a fresh verdict clears the declaration. A ship attempt that fails after the declaration is recorded keeps it, so `-Resume` can reuse it (previews and refused ships record nothing).

### Multi-repo bites (optional)

- Registry: keep `biteRepos` as string keys (`root`, `chef`, ...). Optional `biteRepoTargets` maps each key to its landing branch. `root` is required; legacy tuple fields always mirror root.
- `protectedBranches` is the hook deny-list only (union of names across repos). It does not choose targets.
- Work branches: multi-repo bites use `bite/<slug>/<biteId>/<repoKey>` per repo (including root) so shared remotes (CDM root + chef on one Azure DevOps URL) do not collide. Root-only bites keep `bite/<slug>/<biteId>`. Ship state stores per-repo `workBranch`.
- Nested hooks: `inspect hooks install -Name <Project>` sets `metra.project` on every biteRepos worktree. pre-push/pre-commit prefer that config over folder leaf (scar: chef leaf → Unknown project `chef`).
- `bite pack` writes per-repo Base-to-HEAD sections, publishes them into the review contract pack (`pack-diff.md` + handoff) bound to the composite `contentHash` (Inspect root prepare is quality appendix only). Hash/review/merge/push share declared repo order.
- Ship order: nested repos first (cookbook, chef, then others), root last. After Phase 2 `merge --no-ff`, the ship lock's `authorizedHeadShas` are updated to those merge commit SHAs before Phase 3 push (hooks refuse unrelated HEADs; work-branch SHA alone is not enough). After the first successful remote push, a later push failure sets `shipPhase=partialShip`, keeps branches and evidence, and requires `bite ship -Resume` (guarded: already-pushed remotes must still match expected merge SHAs). Never auto-rollback protected branches.
- Daily `-Merge` may call ShipCycle only when persisted `workBranch` and `targetBranch` match the Daily request; mismatch fails closed (`ship-target-mismatch`).
- Status surfaces pushed vs pending repos and the resume command.

## Deprecated CLI

`.\metra.ps1 autoprogram` remains as a temporary alias (deprecation warning). Use `loom`.

## Related

- [loom-product-boundary.plan.md](../loom-product-boundary.plan.md)
- [inspect-loop.md](inspect-loop.md) (Metra inspect gate for commits)
- [yarn.md](yarn.md) (intake + Plan Board v2 projection: `plan-board sync` and `plan-board inventory`)
- [project-lane.md](project-lane.md) (Metra Cursor Project implement when Loom has no active claim; Porter transport; dual-path)
