---
name: Metra Desk Epic D - Context hierarchy and Session bay
product: Metra
overview: "Stub. Fill before build. Desk-model hierarchy + read-only Session bay. Brand vocabulary first. Plan-before-build required."
status: draft
planBeforeBuild: required
program: metra-desk-program
epic: d-context
todos:
  - id: fill-plan
    content: Fill Outcome, Acceptance, Bites, Design per metra-desk-epic-template.md
    status: pending
  - id: brand-vocab
    content: Add any new operator terms to Brand vocabulary before UI strings
    status: pending
  - id: desk-model
    content: Build on Desk model index/cabinet - not a parallel hierarchy
    status: pending
  - id: session-bay
    content: Read-only Session bay for Capture/journal/holds - never auto-load into Ask
    status: pending
---

# Metra Desk Epic D - Context hierarchy and Session bay

**BUILD BLOCKED** until this plan is filled and affirmed (Brand terms first). Template: [metra-desk-epic-template.md](metra-desk-epic-template.md). Parent: [metra-desk-program.plan.md](metra-desk-program.plan.md).

## Plan-before-build

`planBeforeBuild: required`. Prefer existing Root / related / project language; do not ship unapproved “Squad” (or similar) without Brand table entry.

## Outcome

_(fill)_ Operators can navigate Core → Root → Project → Session bay using Desk model concepts.

## Acceptance

_(fill)_ Must include: Desk model 2026-08-14; Capture bay read-only; no Space Station embeddings product.

## Bites

_(fill)_

## Design

```mermaid
flowchart TB
  Core[Core_persona_decisions] --> Root[Root_portfolio]
  Root --> Project[Registry_project]
  Project --> Bay[Session_bay_readonly]
```

## Depends on

- Desk model Decision 2026-08-14  
- Brand vocabulary pass  
- Prefer after Epic C projection exists  

## Non-goals

- Space Station Learning Loop / embeddings clone  
- Capture auto-load into Ask  
