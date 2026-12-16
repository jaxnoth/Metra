---
name: Host Cursor Worker
overview: Add a MetraHost-supervised Cursor My Machines worker (agent worker) so Project/Cloud Agents can execute tools on the local Metra checkout, without coupling to Yarn cadence or turning Ops into a second scheduler. Bing amendments locked 2026-09-24 (identity check, lifecycle states, operator-initiated ABI repair) and 2026-10-15 (foreign identity fail-closed; Host/tray exit owns stop).
status: completed
todos:
  - id: bridge-config
    content: "Bite A: Bridge contract - example config, status/ensure/stop, lifecycle + identity validation, RepairRequired detection, Decision + README (no Host timer yet)"
    status: completed
  - id: host-wire
    content: "Bite B: MetraHost tray - throttled ensure; MetraHost/tray exit stops owned worker; Stop desk does not; tooltip lifecycle; CreateNoWindow"
    status: completed
  - id: abi-repair-smoke
    content: "Bite C: Operator-initiated repair-sqlite + persisted attempt ledger + refusal + smoke (outside ensure)"
    status: completed
  - id: inspect-ship
    content: "Bite D: Verification matrix + inspect prepare-bing Metra; operator Bing affirm before commit"
    status: completed
isProject: false
approveForLoom: true
approveForLoomHash: a9e124aa482a291954a7db7a92ba42f1690cf829a9de193247f3554518bc544c
externalReviewed: true
externalReviewHash: a9e124aa482a291954a7db7a92ba42f1690cf829a9de193247f3554518bc544c
---

# MetraHost Cursor self-hosted worker

## Goal

Always-on **MetraHost** ensures a personal Cursor **My Machines** worker is running against the Metra checkout (`C:\Projects\_meta` / `--root`), so Project Cloud Agents can run Host/Ops-local tool calls. Ops only **reports** status. Yarn Pulse/Daily cadence stays a separate Host feature (existing cadence plan).

```mermaid
flowchart LR
  subgraph host [MetraHost]
    Tray[Tray timer Ensure]
    Cadence[Yarn cadence later]
    WorkerEnsure[Cursor worker ensure]
  end
  subgraph cursor [Cursor Cloud]
    Project[Project / Cloud Agents]
  end
  Tray --> WorkerEnsure
  WorkerEnsure -->|"agent worker start"| AgentCLI[cursor-agent CLI]
  AgentCLI --> LocalTools[Local checkout tools]
  Project -->|"tool calls"| AgentCLI
  Cadence -.->|"separate lease"| YarnSched[Invoke-MetraYarnLoomSchedule]
```

Pattern (locked):

```text
Host        supervises
Worker      executes
Ops         reports
Yarn        schedules
Project     consumes
```

## Locked ownership

| Owner | Role |
|-------|------|
| **MetraHost** | Worker lifecycle ensure (start/restart only our matching worker), soft-fail, tray/status hooks; **tray application exit** stops the owned worker |
| **cursor-agent CLI** | Actual worker daemon (`worker.lock`, auth, tool execution) |
| **Ops UI** | Status only (lifecycle state / last error) - never starts a second timer; **Stop desk / Ops runtime does not stop the worker** |
| **Yarn cadence** | Separate Host bite; **no shared lease** with worker |
| **Operator** | Enables config; runs `repair-sqlite` when status is `RepairRequired` |

Do not start Ask sidecar from Host (existing Host → Ops → Ask rule unchanged). Worker is a **sibling** supervised concern, not under OpsBridge desk start. Worker restart logic must not live inside cadence logic; cadence health must not be derived from worker health.

### Shutdown ownership (locked 2026-10-15)

| Action | Worker |
|--------|--------|
| **Exit MetraHost / tray application** | Stop its owned Cursor worker |
| **Stop desk / Ops runtime** | Worker remains running |

Do not interpret ordinary Ops shutdown as owning worker shutdown. MetraHost owns the worker lifecycle end-to-end.

## Concrete design

### Config (machine-local)

`%LOCALAPPDATA%\Metra\host\cursor-worker.local.json` (gitignored; example tracked):

```json
{
  "schemaVersion": 1,
  "enabled": false,
  "name": "metra-host",
  "workerDirs": [],
  "idleReleaseTimeoutSeconds": 0
}
```

- Default **`enabled: false`** for first ship (HQ operator enables locally).
- Empty `workerDirs` means use Host `--root` only.
- `idleReleaseTimeoutSeconds: 0` disables idle exit so Host can keep the worker long-lived.

### Lifecycle states (explicit)

Bridge / tray / future Ops tile use one of (single contract):

| State | Meaning |
|-------|---------|
| `Disabled` | Config `enabled: false` |
| `MissingCli` | cursor-agent CLI not found |
| `Unauthenticated` | No usable `agent login` / API key |
| `Starting` | Ensure in progress |
| `Running` | Identity-validated healthy worker |
| `RepairRequired` | Known ABI/native mismatch detected; automatic repair **not** attempted |
| `Repairing` | Operator-invoked `repair-sqlite` in progress |
| `Error` | Other failure (`lastError` set), including foreign/ambiguous identity |

### Worker identity lock (fail-closed v1)

`worker.lock` alone is **not** healthy. Before `ensure` no-ops as success, all must hold:

1. A worker daemon is running for this data dir, **and**
2. Reported **name** matches config `name` (e.g. `metra-host`), **and**
3. Reported **workspace** matches expected Host root / configured `workerDirs` (normalized full paths)

**v1 supervision invariant (locked 2026-10-15):**

```text
missing ours        -> start
running ours        -> no-op
dead ours           -> restart
foreign/ambiguous   -> Error
                       no kill
                       no takeover
```

- Wrong name / wrong workspace / foreign lock / ambiguous ownership → state `Error` + `lastError`. **Never** automatically stop, kill, or take over that process in v1. Never declare `Running` for another worker's lock.
- Missing process for our known matching identity → `ensure` may start (ordinary supervision).
- Dead ours (our identity was known, process gone) → restart is allowed.

### Ensure path

1. Bridge: [`scripts/bootstrap/Invoke-MetraCursorWorkerBridge.ps1`](scripts/bootstrap/Invoke-MetraCursorWorkerBridge.ps1) actions `status` | `ensure` | `stop` | `repair-sqlite`.
2. Resolve CLI: `%LOCALAPPDATA%\cursor-agent\cursor-agent.ps1`.
3. `ensure` (when enabled):
   - Identity-valid `Running` → no-op.
   - Foreign/ambiguous identity → `Error`; do not kill or start a second worker.
   - `RepairRequired` → **do not** auto-repair; leave state for operator.
   - Missing / dead ours → start CreateNoWindow: `agent worker start --name <name> --worker-dir <root> [--idle-release-timeout 0]`.
4. Auth soft-fail → `Unauthenticated` (Host does not mint keys).
5. MetraHost tray timer (~5s tick in [`host/MetraHost/TrayApp.cs`](host/MetraHost/TrayApp.cs)): if enabled and due, call `ensure` (throttle 30–60s). **Exit MetraHost / tray application** → `stop` owned worker. **Stop desk / Ops runtime** does **not** stop the worker.

### ABI repair (operator-initiated v1)

Cursor’s packaged `better-sqlite3` can be ABI-mismatched vs bundled Node 24 (ABI 137).

**v1 locked:** Ensure detects. Operator repairs. Ensure never repairs.

Host/ensure **detects** the known ABI error → state `RepairRequired` + `lastError`. It does **not** download or rewrite package files automatically. Do not blur this for implementation convenience.

`repair-sqlite` is an **explicit operator command** (bridge / future `metra.ps1` surface), completely outside normal ensure:

1. Download WiseLibs `better-sqlite3` win32 `node-v137` prebuild matching installed package version.
2. Replace `...\versions\<ver>\node_modules\better-sqlite3\build\Release\better_sqlite3.node`.
3. Persist repair ledger (machine-local, e.g. `%LOCALAPPDATA%\Metra\host\cursor-worker-repair.json`):

```json
{
  "schemaVersion": 1,
  "lastRepairAttemptUtc": "...",
  "lastRepairVersion": "2026.09.23-86fc751",
  "lastRepairOutcome": "success|failed|skipped"
}
```

4. **Refuse repeated automatic repair loops:** if `lastRepairVersion` equals current CLI version and `lastRepairOutcome` is `failed`, `repair-sqlite` refuses until operator clears the ledger or the cursor-agent version changes. (Operator re-run after intentional clear is allowed; Host ensure never auto-invokes repair.)

Document in Host README; not a Yarn concern.

### Status surfaces

Bridge `status` JSON includes lifecycle `state` plus: `enabled`, `cliPresent`, `running`, `workerName`, `workspace`, `expectedWorkspace`, `identityOk`, `lastError`, `authOk`, repair ledger summary.

v1 UI: tray tooltip + bridge CLI. Ops tile deferred.

Separate health labels:

- Host process health
- Cursor worker health (lifecycle state)
- Yarn cadence health (when shipped)
- Legacy Task mismatch (cadence only)

### Docs / Decision

Append Decision: MetraHost supervises Cursor My Machines worker; Ops reports only; worker ≠ cadence lease; auth is operator Cursor CLI login; ABI repair is operator-initiated with persisted attempts; foreign identity fail-closed (no kill/takeover); Host/tray exit stops owned worker; Stop desk does not; soft-fail.

Update [`host/MetraHost/README.md`](host/MetraHost/README.md) Ownership section.

## Out of scope

- Team Pools / Enterprise service-account workers
- GitHub token minting / secret sync toggles
- Bundling Yarn cadence (separate plan)
- Making self-hosted worker mandatory for Project chat
- Computer-use / Linux display stack on Windows
- Auto-download ABI repair on Host ensure (deferred past v1)
- Automatic kill/takeover of foreign or ambiguous workers (v1)

## Verification

- Enable config → Host tick starts worker; identity-validated `Running`; debug shows name + Metra workspace.
- Foreign/wrong-name/ambiguous lock → `Error`; not `Running`; ensure does not kill or take over.
- Kill matching (ours) worker → Host re-ensures within throttle.
- Exit MetraHost / tray application → owned worker stopped.
- Stop desk / Ops runtime → worker still running.
- Disabled → `Disabled`; Host never starts worker.
- ABI mismatch → `RepairRequired`; ensure does not loop repair.
- Operator `repair-sqlite` success → ensure can reach `Running`; failed repair for same version refuses auto-retry without clear/version change.
- No visible console for ensure (CreateNoWindow).

## Implementation bites (sequential)

**Bite A - Bridge contract** (testable lifecycle controller; no Host timer yet)

- Example machine-local config
- `status` / `ensure` / `stop`
- Lifecycle resolution + identity validation
- `RepairRequired` detection (no repair action)
- Decision + README ownership documentation

**Bite B - Host supervision**

- Wire tray timer to proven bridge (throttle 30–60s on ~5s tick)
- MetraHost/tray exit → stop owned worker
- Stop desk does not stop worker
- Lifecycle tooltip
- CreateNoWindow

**Bite C - Explicit repair**

- `repair-sqlite`, persisted attempt ledger, refusal behavior, smoke
- Completely outside normal ensure

**Bite D - Prove + ship**

- Run verification matrix above
- `inspect prepare-bing`; operator Bing affirm
