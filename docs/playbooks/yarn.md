# Yarn intake playbook (A0–A4 + Phase B Atlas)

## Route here when

`yarn`, intake backlog, Capture→plan, Future-Dev scan, Atlas memory intake, pack freshness, plan approve / Loom handoff.

## Formal plan path homes

| Stage | Location |
|-------|----------|
| Yarn `synthesize` / external-review draft | `%USERPROFILE%\.cursor\plans\` (Cursor working body) |
| Yarn `plan approve` (successful) | Upserts `<project>\plans\index.yaml` (affiliation). Does **not** copy the plan body. `formalPlanPath` stays the Cursor absolute path. |
| Existing scars | `<project>\plans\*.plan.md` with `authority: repo` in the index |
| Human docs | `<project>\docs\` only - not a Yarn synthesize writer |

Helpers: `Resolve-MetraPlanPath` (canonical body by authority), `Resolve-MetraPlanWorkingPath` / `Resolve-YarnFormalPlanReadPath` (Cursor working body only; never returns a repo scar). Surveyor reads indexes; it never rewrites them. Legacy `docs\*.plan.md` remain readable for inventory/allowlists.

**Design graphs:** Every formal plan should include a `## Design` mermaid that Surveyor Graph can click through (headings, todos, or linked file stems). Authoring contract: [Surveyor design-graph playbook](../../../Surveyor/docs/playbooks/design-graph.md) (sibling checkout).

## Commands

```powershell
.\metra.ps1 yarn status
.\metra.ps1 yarn scan
.\metra.ps1 yarn backlog
.\metra.ps1 yarn daily
.\metra.ps1 yarn daily -Reconcile
.\metra.ps1 yarn synthesize -BacklogId <id> -Confirm
.\metra.ps1 yarn synthesize -FromMemory <stableId> -Confirm
.\metra.ps1 yarn pack -BacklogId <id>
.\metra.ps1 yarn reconcile [-DryRun]
.\metra.ps1 yarn pending
.\metra.ps1 yarn review affirm -Path <formal.plan.md> -Confirm
.\metra.ps1 yarn plan approve -BacklogId <id> -Confirm
.\metra.ps1 yarn plan approve -Path <formal.plan.md> -Confirm
.\metra.ps1 yarn schedule status
.\metra.ps1 yarn schedule install [-At "02:00"] -Confirm
.\metra.ps1 yarn schedule uninstall -Confirm
.\metra.ps1 yarn schedule run
.\metra.ps1 yarn schedule pulse install [-EveryMinutes 15] -Confirm
.\metra.ps1 yarn schedule pulse uninstall -Confirm
.\metra.ps1 yarn schedule pulse run
.\metra.ps1 plan-board status
.\metra.ps1 plan-board sync -DryRun
.\metra.ps1 plan-board sync
.\metra.ps1 plan-board inventory
.\metra.ps1 plan-board inventory apply -Confirm
```

## Desk order (content-bound marks)

Surveyor owns Pack Plan (thin pack) and **Approve Plan**. Approve Plan is operator authority for Loom eligibility: it writes **both** content-bound pairs (`approveForLoom*` and `externalReviewed*`) bound to the current content hash. Optional `yarn review affirm` remains for recording independent review before Approve; it is not required after Approve.

1. Surveyor **Pack Plan** - thin pack under `%LOCALAPPDATA%\Surveyor\review\` (no Metra shell)
2. Independent external review (operator judgment; optional pack)
3. Optional: `yarn review affirm -Path <plan> -Confirm` - records `externalReviewed` + hash early
4. Surveyor **Approve Plan** - sets `approveForLoom*` **and** `externalReviewed*` to the current hash (overrides / completes the review gate)
5. `yarn scan` / `yarn reconcile` / schedule - both mark/hash pairs must match current content, then Loom ingest, then `status: Approved` + `loomHandoffId` / `loomAcceptedAt`
6. Optional `loom loop -UntilDailyGate -Confirm`

### Canonical content hash (frozen)

Shared helper `Get-YarnPlanContentHash` (Surveyor port: `getPlanContentHash`):

| Step | Rule |
|------|------|
| Encoding | UTF-8 |
| Newlines | Normalize to LF; trimEnd each line |
| Frontmatter | Exclude workflow keys **from the YAML frontmatter block only** (opening `---` through closing `---`). Keys: `externalReviewed*`, `approveForLoom*`, `status`, `loomHandoffId`, `loomAcceptedAt`, pack/approval bookkeeping, legacy `bingReviewed`. Body lines that look like `status: pending` remain in the hash. |
| Digest | SHA256 lowercase hex |

Mark writes must not change the hash. Plan body edits invalidate both gates until Approve (or affirm+Approve) runs again.

Legacy `bingReviewed: true` or vendor-reviewer language in the plan body is not enough alone. Plans that already have a current `approveForLoom` hash get `externalReviewed` backfilled on scan (one-time lift for Approves made before Approve-overrides-review).

### Schedule

**Preferred owner: MetraHost cadence** (always-on tray). Legacy Interactive Scheduled Tasks remain for migration only.

| Owner | Cadence | How |
|-------|---------|-----|
| **MetraHost** (preferred) | Pulse (~15m) + Daily (default `02:00` local) | Host timer → HostBridge `cadence-tick` → `Invoke-MetraYarnLoomSchedule` (CreateNoWindow). State: `%LOCALAPPDATA%\Metra\host-cadence.json` |
| Legacy `MetraYarnLoomDaily` | Once daily (default `02:00`) | Task → `pwsh -File` runner (focus-steal risk) |
| Legacy `MetraYarnLoomPulse` | Every N minutes (default 15; range 5-120) | Task → `pwsh -File` runner |

Stages inside the Yarn runner (unchanged by Host ownership):

| Mode | Stages |
|------|--------|
| Daily | scan → daily -Reconcile → loom loop (all eligible) |
| Pulse | scan -> loom loop **-ScoutOnly** -> **Porter** -> **Inspect prep** when handoff `awaiting-prepare-code` (soft-fail; never gate-affirm/ship; skips reconcile). When Loom ship-cycle state exists, Porter prep prefers `bite pack` / Base-bound pack. Desk agents bypass Pulse and call `metra bite` directly. |

Exit codes (cadence **health**, not Host process exit): 0 ok/daily-gate, 1 failure, 2 validation blocked, 3 unexpected loom pause, 4 lock held. Logs: `%LOCALAPPDATA%\Metra\yarn\schedule-logs\`.

#### Host cadence control

**Ops Settings → Desk → Yarn cadence** is the operator control surface (enable toggle, Pulse minutes, Daily local time). Changes write `%LOCALAPPDATA%\Metra\host-cadence.json` and take effect on the next Host tick (~30s) without redeploying MetraHost. APIs: `GET`/`PUT` `/api/host/cadence`.

Control-surface authority (Ops Settings / `PUT /api/host/cadence` vs Host execution):

| Action | Ops Settings / API | Host / CLI |
|--------|--------------------|------------|
| Enable / disable cadence | Yes | Yes (`host enable` / `disable`) |
| Change Pulse interval | Yes | Yes (`-EveryMinutes`) |
| Change Daily local time | Yes | Yes (`-At`) |
| View status / mismatch | Yes | Yes (`host status`) |
| Force Pulse run now | No | CLI `yarn schedule pulse run` (or wait for Host tick) |
| Force Daily run now | No | CLI `yarn schedule run` (or wait for Host tick) |
| Clear active lease | No | Host lease repair / tick only |
| Complete interrupted run | No | Host / schedule runner only |
| Unregister legacy Tasks | No | CLI `host migrate -Confirm` |

Ops Settings is configuration and status only - not a second scheduler and not an execution console.

CLI twin (same state file):

```powershell
.\metra.ps1 yarn schedule host status
.\metra.ps1 yarn schedule host enable -Confirm          # optional -EveryMinutes 15 -At 02:00
.\metra.ps1 yarn schedule host migrate -Confirm         # unregister Pulse then Daily Tasks (Host must be enabled)
.\metra.ps1 yarn schedule host disable
.\metra.ps1 yarn schedule status                        # includes hostCadence block
```

When `enabled=true`, `yarn schedule install` / `pulse install` refuse (Host owns cadence). Host down means no automatic Pulse/Daily.

Failed Daily (exit 1-3) counts as completed for that local date - no same-day automatic retry. Exit 4 (lock held) is not a retry storm.

Legacy Task install still uses `pwsh -WindowStyle Hidden`. Prefer Host enable + `host migrate` over leaving Interactive Pulse installed.

**Approve does not start Yarn/Loom immediately.** Surveyor only writes content-bound marks. The next Pulse (or Daily, or `yarn schedule run` / `pulse run`) enrolls and builds. Prefer Pulse for **Scout** desk-speed after Approve; keep Daily for overnight reconcile + full non-Scout builds.

Still human: Surveyor Approve Plan (and morning Loom ACCEPT). Affirm is optional when Approve is used.

**Approve = build order:** Surveyor Approve marks the Cursor plan. `yarn scan` (including Pulse/Daily) enrolls that plan into the Yarn backlog if missing, then fails closed into Loom ingest when content-bound gates are current. Approve alone does not write the Loom queue - scan/schedule consumes the mark.

## Plan Board projection

Notion Plan Board is an **ops projection** only. Yarn backlog status and Loom verified `accepted` remain systems of record.

Copy `modules/Yarn/config/plan-board.example.json` to the Yarn root settings file (placeholders only in the example):

`%LOCALAPPDATA%\Metra\yarn\plan-board.settings.json`

That path is `Join-Path (Get-MetraYarnRoot) 'plan-board.settings.json'` (override with `METRA_YARN_ROOT` if set). Token: `METRA_NOTION_API_KEY`, else Atlas Notion `apiKey`. Missing Plan Board never blocks intake or approve.

`yarn scan` skips per-item Plan Board notifies for bulk Capture/Atlas intake upserts. Approve enroll, status persist, successful Loom handoff, and already-approved reconcile each notify fail-open. Full catch-up remains `plan-board sync` (stem-matched CursorPlan twins, Loom module auto-import for queue signals).

| Event | Board update? |
|-------|---------------|
| Yarn status persisted: `idea` \| `ready` \| `pending-bing` \| `stale-pack` \| `approved` \| `parked` \| `rejected` | Yes (fail-open, once after persist; not during bulk Capture/Atlas `scan` upserts) |
| Surveyor-Approve enroll / heal into backlog | Yes |
| Successful Loom handoff (and already-approved reconcile) | Yes |
| Verified Loom `accepted` (after local commit verify) | Yes (Shipped) |
| `accepted-pending-commit` / other Loom hops | No |
| Failed Yarn mutation or failed handoff | No |

Resolver uses **explicit precedence** (not highest Stage). Manual Notion Board/Stage edits are non-authoritative and may be overwritten.

### Stages and views (v2)

| Stage | Board | On By Stage? | Meaning |
|------:|-------|:------------:|---------|
| 1 | Inbox | no | Unresolved existing card |
| 2 | Backlog | no | Idea/process without formal plan |
| 3 | Idea | yes | Formal plan path; not yet Active |
| 4 | Active | yes | `pending-bing` / `stale-pack` |
| 5 | Loom | yes | Handoff / active queue / `approved` |
| 6 | Shipped | yes | Verified Loom `accepted` only |
| 7 | Parked | yes | Yarn `parked` or affirmed inventory Park |
| 8 | Drop | no | Yarn `rejected` or affirmed inventory Drop |

One Notion database. Operator views (Metra does not create them via API): **By Stage** is the default/main tab (lean: Idea, Active, Loom, Shipped, Parked). Side tabs: Inbox, Backlog, Drop. Optional Kanban uses the same lean filter. Group/board columns by **Stage** (1–8), not Board (Board A–Z puts Active before Backlog). Remove any tab named **Default view**. Notion one-time: add Board option `Backlog`; Stage up to 8.

Upsert writes **Project** (select: Metra / TicketTracker / Atlas / Other) from Yarn `projectKey`, else title/CursorPlan hints, else Metra for formal plans. **Subproject** (Ask, LoomYarn, Inspect, Installer, OpsDesk, Routing, iOS/Face, Persona, Ticket, AtlasMemory, Personal, Other) mirrors inventory `clusterHint` and is filled especially for Metra cards. **Description** is a short blurb from the plan YAML `overview` (trimmed, ~280 chars). **PlanPath** is the full resolved path to the `.plan.md` (formal path, else `%USERPROFILE%\.cursor\plans\`, else `_meta\plans\`, else `_meta\docs\`). Truncated Pass 1 CursorPlan stems (missing `_xxxxxxxx.plan.md`) resolve by unique stem / newest hash-twin under those folders. **CursorPlan** identity also matches equal inventory normalize stems (hash suffix stripped; date tokens kept) so a truncated stub and a full leaf are treated as one plan (preferred keeper: Active/Loom > Parked/Shipped > Idea; full leaf wins ties). Exact duplicate CursorPlan leaves on two Notion pages remain an identity conflict. **Pending** / **Done** are Cursor plan YAML todo counts (`pending` / `completed`; cancelled ignored). Sync heals Stage from Board and backfills Project/Subproject/Description/PlanPath/Pending/Done when blank or drifted. Operator: show Description and PlanPath on the By Stage view.

Existing Inbox/Backlog/Drop cards with no current Yarn/Loom signal keep that Board; sync only normalizes Stage. Identity match: CursorPlan first, else YarnId (Yarn-only card may gain CursorPlan). Split or duplicate identity is a conflict: skip both sides; never auto Drop.

### Inventory (code pack)

`plan-board inventory` scans Yarn backlog, `%USERPROFILE%\.cursor\plans\*.plan.md`, `_meta/plans\*.plan.md`, `_meta/docs\*.plan.md` (legacy), Loom queue paths, and existing cards. It writes `%LOCALAPPDATA%\Metra\yarn\plan-board-inventory.md` and `.json` (`schemaVersion` 2). Heuristics set `proposedDecision`; `decision` stays `review` until operator affirms. Zero Notion writes.

Pipeline: scan → per-row heuristic (status/language, then noise) → post-pass (hash twins, echo collapse, `clusterHint`) → pack. Heuristic stays local; cross-row work stays in post-pass.

**Noise (propose drop):** fixtures (`calibrate_a13_`), test cards (`Fail Test`, `Sync Test`, `PB Test`, smoke capture), Future-Dev index headings (Ladder, Sequencing rules, Open Cursor plans, …), module-scrap titles that mention a `*.ps1` file without a formal plan (including `Ask recommend (\`AskRecommend.ps1\`)`). **Shipped leftover / `shipped` plan docs propose Park** (archive). Plan headings/blurbs that say DONE, shipped, or closeout, and Cursor plan YAML (`status: Shipped|Complete`, `shippedAt`, or every todo `completed`) propose Park as `completed-unmarked`. Those stay documentation in the pack; `-Affirm drop,park` still will not create drop cards without a page. `-Affirm keep,park` creates Parked and Idea/Backlog cards from proposals. Park a finished cluster with `-AffirmCluster LoomYarn -As park`.

**Echo collapse:** same `echoKey` (normalized stem with trailing date tokens stripped) so `sprint_coworker_…_20260910` matches `sprint-coworker-…-2026-09`. Preference `loom` / `cursor-plan` / `meta-plan` > yarn-with-formal > yarn > meta-doc > notion. **Noise rows never win** an echo group. Losers append `echo-duplicate` (reason history preserved) and set `echoOf`. Hash-twin cursor plans (same stem, different `_xxxxxxxx` leaves): newest `LastWriteTime` wins; losers append `hash-twin-superseded` and set `supersededBy`.

**`clusterHint`:** Ask, iOS/Face, Routing, Inspect, Installer, OpsDesk, Ticket, LoomYarn, AtlasMemory, Persona, Personal, Other. Metadata only — inventory does not create parent Yarn items or Notion epics. Additive pack fields: `clusterHint`, `echoOf`, `supersededBy` (schemaVersion stays 2).

**Surface:** `plan-board inventory` writes `%LOCALAPPDATA%\Metra\yarn\plan-board-inventory.md` grouped by `clusterHint` (already on board / review to keep / drop / park) with a one-line blurb from the plan file when present. **Read that markdown.** Do not rate 197 JSON `decision` cells.

Batch apply (still requires `-Confirm`; `decision` in JSON may stay `review`):

```powershell
.\metra.ps1 plan-board inventory apply -Confirm -Affirm drop,park
.\metra.ps1 plan-board inventory apply -Confirm -Affirm keep,park
# Quote if the host splits commas: -Affirm 'keep,park'
.\metra.ps1 plan-board inventory apply -Confirm -AffirmCluster Ask
.\metra.ps1 plan-board inventory apply -Confirm -AffirmCluster "iOS/Face" -As park
.\metra.ps1 plan-board inventory apply -Confirm -AffirmNoise
```

`-Affirm drop,park` applies proposed drop (existing page only) and does not create. `-Affirm keep,park` creates/updates Idea/Backlog and Parked cards from proposals (skips echo-board-keep and echo-duplicate). `-AffirmCluster` applies that cluster (default uses `proposedDecision`; `-As keep|drop|park` overrides).

`apply -Confirm` with no `-Affirm*` still requires JSON `decision` keep/drop/park. Unknown `schemaVersion` or missing `-Confirm` attempts nothing. Drop of an existing card requires `notionPageId`. Inventory cannot approve Yarn or enqueue Loom.

Sync and apply summaries use a **stable public contract**: `scanned`, `proposed`, `applied`, `unchanged`, `skippedReview`, `skippedStale`, `identityConflicts`, `failed`, `notionUnavailable`. Rename only with a versioned migration.

## Authority

- `scan` upserts/ranks only (Capture + Future-Dev + Atlas Plan/Roadmap/Parked)
- `daily` is read-only unless `-Reconcile`
- `reconcile` may template-synthesize Capture items, pack ready-enough plans, and retry Loom handoff (pending|failed). Atlas has no Capture-style auto-synth exception.
- `yarn synthesize -FromMemory <stableId> -Confirm` is the explicit Atlas draft path (`atlas sync pull` never synthesizes)
- `yarn plan approve -Confirm` is the sole human approval path (requires pending-bing + fresh pack)
- Yarn never writes Loom queue/journal files; Loom `Invoke-MetraLoomIngestApprovedPlan` owns ingest
- Plan review / Pending External Review live here - not in Loom daily section 3
- Atlas providers return data only (local mirror); Yarn never promotes OCC/Decisions from Atlas
- Plan Board never Approves or enqueues; sync never writes Yarn/Loom status from Notion

## Phase B (Atlas)

- Post-sync cache = Atlas local mirror (`data/sync/objects` + stub), not a Yarn content cache
- Backlog fields: `atlasStableId`, `memoryLane=atlas`, `atlasKind` (Plan|Roadmap|Parked)
- Offline: empty Atlas set; Capture/Future-Dev continue; status/daily show `memoryLane=paused`

## Scout (synthetic path inspection)

Permanent Metra fixture: Surveyor dispatches a **Scout** through Yarn and Loom to find desk-path defects, then retires. Industry gloss: synthetic path inspection. Frontmatter `kind: Scout` marks the Cursor plan for reporting.

Desk vocabulary: Surveyor dispatches → Yarn routes → Loom works → Scout probes/retires.

| Piece | Role |
|-------|------|
| Cursor plan | `%USERPROFILE%\.cursor\plans\Scout.plan.md` (Approve = build order; twin `Scout.md` is display-only) |
| Tooling | `scripts/Test-MetraScout.ps1` (-Probe / -Reset -Confirm) - permanent; not rebuilt each run |
| Cadence | Operator Approve → `MetraYarnLoomPulse` (Scout-only loop) or `yarn schedule pulse run`; non-Scout builds wait for Daily (or manual `loom loop` / `loom run`) |
| Dirty git | Scout may run on a dirty Metra tree (`dirty-git-scout-allowed` finding); non-Scout items still block (block evidence lists dirty paths) |

```powershell
pwsh -File .\scripts\Test-MetraScout.ps1 -Probe
pwsh -File .\scripts\Test-MetraScout.ps1 -Reset -Confirm
```

Retire clears Approve marks on the Scout leaf only, drops its Yarn backlog/plan-link, and **supersedes** matching Loom `AP-*` with reason `scout-retire` (`laneHeld: false`). Scout success never uses Loom `failed`. Plan frontmatter `status` returns to `pending` so Surveyor shows it ready for the next Approve. Loom handoff ingest skips terminal queue rows so the next Approve enqueues a fresh `AP-*`. See [loom.md](loom.md) lane/`laneHeld` notes.

## Related

Loom owns queue execution after handoff (A4: one active lane per `projectKey`, atomic claim, `accepted-pending-commit` + local commit verify). Verified accept also notifies Plan Board (Shipped). See [loom.md](loom.md). Slice 7 Phase C AutoProgram leftovers are closed (naming/docs only; alias/migrate stay in the Loom playbook).

Metra Cursor **Project** continuity (Porter pack, Context sync, dual-path when Loom idle): [project-lane.md](project-lane.md). Enrollment remains Surveyor Approve on a Cursor leaf - Context docs and Project chat are not Approve.
