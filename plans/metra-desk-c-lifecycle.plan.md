---
name: Metra Desk Epic C - Lifecycle and Verify projection
product: Metra
overview: "Stub. Fill before build. Read-only lifecycle chips + Verify via bite façade. Blocked until Epic A IA gate + this plan affirmed."
status: draft
planBeforeBuild: required
program: metra-desk-program
epic: c-lifecycle
todos:
  - id: fill-plan
    content: Fill Outcome, Acceptance, Bites, Design per metra-desk-epic-template.md
    status: pending
  - id: await-a-gate
    content: Wait for Epic A IA gate before lifecycle UI
    status: pending
  - id: projection
    content: Read-only Capture..Remember chips from Plan Board precedence + existing homes
    status: pending
  - id: verify-facade
    content: Verify reads desk bite façade + inspect honesty - no new SoR
    status: pending
---

# Metra Desk Epic C - Lifecycle and Verify projection

**BUILD BLOCKED** until Epic A IA gate passes **and** this plan is filled and affirmed. Template: [metra-desk-epic-template.md](metra-desk-epic-template.md). Parent: [metra-desk-program.plan.md](metra-desk-program.plan.md).

## Plan-before-build

`planBeforeBuild: required`. Lifecycle must remain a **read-only projection** (Decision 2026-12-01).

## Outcome

_(fill)_ Operators see the engineering loop and Verify honesty without a unified ledger.

## Acceptance

_(fill)_ Must include: no new SoR; Plan Board precedence where applicable; Verify via bite façade; Attention/Ask/Place success conditions unchanged.

## Bites

_(fill)_

## Design

```mermaid
flowchart LR
  Homes[Existing_homes] --> Proj[Readonly_projection]
  Bite[Bite_facade] --> Verify[Verify_chip]
  Proj --> Chips[Lifecycle_chips]
```

## Depends on

- Epic A IA gate  
- Decisions 2026-08-06 three-layer; 2026-09-02 Plan Board; 2026-11-18 bite façade; 2026-12-01 projection  

## Non-goals

- Merging Attention/Ask/Place ledgers  
- New status system of record  
