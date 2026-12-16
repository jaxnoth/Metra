---
name: Metra Desk Program
product: Metra
overview: "Architecture index for the Metra Desk Program multipurpose Ops desk (AI + programmer + ticket styles). Not a Loom implementer plan. Each epic requires its own filled plan before build."
status: pending
program: metra-desk-program
bingReviewed: false
todos:
  - id: decisions-scars
    content: Decision scars for Launch, vocabulary, projection, packs, program charter
    status: completed
  - id: epic-stems
    content: Epic stub stems A-E with plan-before-build template
    status: completed
  - id: link-overlap
    content: Link overlapping ops-desk-ask-sequencing and ops-ask-conflict-parent
    status: completed
  - id: charter-corrections
    content: "2026-12-01 corrections - Playwright Epic A, team packs Host Apply, deep-link file authority, Launch in Motion"
    status: completed
  - id: epic-a-plan
    content: Fill and affirm metra-desk-a-ia before UI smoke / split bites
    status: pending
  - id: epic-a-ia-gate
    content: Pass Epic A IA gate before B/C UI
    status: pending
---

# Metra Desk Program

**Status: charter amended** (2026-12-01 Claude corrections). Prior Surveyor hash `bbd78ad6e7ae` is **not** approval authority - re-pack after this edit. Architecture index only - **not** a Loom/desk implementer plan.

Per-epic build blocked until that epic's plan is filled per [metra-desk-epic-template.md](metra-desk-epic-template.md).

## Design (program dependency - not Ops UI flow)

```mermaid
flowchart TB
  subgraph program [metra_desk_program]
    A[EpicA_IA_Brand]
    B[EpicB_Launch]
    C[EpicC_Lifecycle_Verify]
    D[EpicD_Context_Bay]
    E[EpicE_Handoff_Team]
  end
  A -->|IA_gate| B
  A -->|IA_gate| C
  B --> E
  C --> D
  D --> E
```

## Ops layer layout (three-layer - not a flow chain)

```mermaid
flowchart TB
  subgraph awareness [Awareness]
    Presence[Presence_and_truth]
    Life[Lifecycle_readonly_chips]
    Verify[Verify_status]
  end
  subgraph work [Work]
    Ask[Ask]
    Attn[Attention]
  end
  subgraph motion [Motion]
    Launch[Launch_open_destination]
    Capture[Capture_Put]
    Handoff[Handoff_recommend]
  end
```

Awareness states countable truth and projections. **Launch is Motion** (opens a destination). Do not draw Presence→Launch→Ask as a process flow.

## Destination

One Metra Ops desk regardless of work style:

| Style | Desk provides |
|-------|----------------|
| AI-heavy | Ask, Route, lifecycle **projection**, Verify, handoffs |
| Programmer / Launch-Pad | Launch **destinations**, Quick Launch, `/api/open` |
| Ticket / status | Attention; link-out; ticket-ops stay TicketTracker |

## Invariants

- Launch = open destination only; kinds: http(s); registry **project name** → local `/api/open`; deep-link **intents** as `{ projectName, relativePath? }` built to `vscode://file` / `cursor://file` only after root-bounded resolve (no absolute deep-link URLs in team packs).
- Launch items ≠ Route pins ≠ engine pins.
- Launch lives in **Motion**, not Awareness.
- Lifecycle chrome = read-only projection; Plan Board precedence; Verify via bite façade + inspect.
- Presence-first Ask preserved. Epic A bite 0 Playwright smoke: **375px + heavy-Attention fixture** (mark + observation + composer); mocks `/api/*` (no Host). **10 Launch items at 375px** lands with the IA bite that adds Launch; Epic B keeps it green.
- **Own** Launch items across own machines: Profile Sync. **Team** packs: git JSON + Host Apply (re-validate kinds; registry names; reject out-of-root deep-link resolves). Never Profile Sync to coworkers.
- No Space Station / JARVIS clone; Brand vocabulary before new operator terms.
- Extend `advanced` desk switch - no second workStyle setting.
- Epic A: bite 0 = Playwright presence smoke; bite 1 = App.tsx zero-behavior split must pass smoke.

## Epics

| Epic | Stem / plan | Status | Build? |
|------|-------------|--------|--------|
| A IA + Brand | [metra-desk-a-ia.plan.md](metra-desk-a-ia.plan.md) | Stub - plan-before-build | Blocked until filled + affirmed |
| B Launch | [metra-desk-b-launch.plan.md](metra-desk-b-launch.plan.md) | Stub | Blocked until A IA gate + own plan |
| C Lifecycle + Verify | [metra-desk-c-lifecycle.plan.md](metra-desk-c-lifecycle.plan.md) | Stub | Blocked until A IA gate + own plan |
| D Context + bay | [metra-desk-d-context.plan.md](metra-desk-d-context.plan.md) | Stub | Blocked until own plan; Brand terms first |
| E Team handoffs | [metra-desk-e-team.plan.md](metra-desk-e-team.plan.md) | Stub | Blocked until own plan |

## Plan-before-build (program enforcement)

1. Do **not** `bite` / Loom-implement against this parent plan.
2. Do **not** implement from an epic stub with empty Acceptance.
3. Fill epic via template → review → affirm → then bites.
4. After Epic A IA gate, plan B and C separately.

## Related / overlapping stems

| Stem | Action |
|------|--------|
| `ops-desk-ask-sequencing` | **Retired from** `plans/index.yaml` (duplicate `cursorLeaf` with conflict-parent; multipurpose desk work is Desk Program) |
| `ops-ask-conflict-parent` | **Kept** - Ask-conflict Cursor stem only; not absorbed by Desk Program |

## Decision scars

- 2026-12-01 Launch destinations + Motion layer + deep-link `file` authority  
- 2026-12-01 Launch items vocabulary  
- 2026-12-01 Lifecycle read-only projection  
- 2026-12-01 Launch packs Profile Sync vs team Host Apply  
- 2026-12-01 Desk Program charter + Playwright Epic A order  

## Non-goals

- Tool/shell runner from Ops  
- Unified Attention+Ask+Place ledger  
- Team packs via Profile Sync / device token  
- Cloning Space Station / Project Oni  
- Absorbing Launch Pad / Tool Belt ports wholesale  
- One mega-PR desk rewrite  
