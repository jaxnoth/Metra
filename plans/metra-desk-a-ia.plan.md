---updateall dw
name: Metra Desk Epic A - IA and Brand
product: Metra
overview: "Stub. Fill before build. Bite 0 Playwright presence smoke (375px, heavy Attention, mocked APIs); bite 1 App.tsx split. Plan-before-build required."
status: draft
planBeforeBuild: required
program: metra-desk-program
epic: a-ia
todos:
  - id: fill-plan
    content: Fill Outcome, Acceptance, Bites, Design per metra-desk-epic-template.md
    status: pending
  - id: playwright-smoke
    content: "Bite 0 - Playwright Ops smoke; 375px presence-first with heavy-Attention fixture; mark+observation+composer visible without scroll; mock /api/* (no Host)"
    status: pending
  - id: app-split
    content: "Bite 1 - App.tsx module split with zero behavior change; must pass bite 0 smoke"
    status: pending
  - id: ia-brand
    content: "IA layouts + Brand; extend advanced switch; Launch in Motion; add 10-Launch-items 375px smoke when Launch region lands"
    status: pending
  - id: dual-affirm
    content: Stephen + Launch-Pad-style coworker IA affirm
    status: pending
---

# Metra Desk Epic A - IA and Brand

**BUILD BLOCKED** until this plan is filled and affirmed. Template: [metra-desk-epic-template.md](metra-desk-epic-template.md). Parent: [metra-desk-program.plan.md](metra-desk-program.plan.md).

## Plan-before-build

`planBeforeBuild: required`. Empty Acceptance = no implementation.

## Outcome

_(fill)_ Ops IA supports multipurpose team use without burying Ask; Brand matches code tabs; UI smoke harness exists; App.tsx is split safely.

## Acceptance

_(fill)_ Must include:

- **Bite 0:** Playwright smoke against fixture; **375px**; **heavy-Attention** fixture; **mark**, **observation**, and **composer** visible **without scrolling**; `/api/*` mocked via Playwright route interception (**no Host**)
- **Bite 1:** App.tsx zero-behavior split; bite 0 smoke still green; `tsc`/build green
- **IA bite (when Launch region lands):** add **10 Launch items at 375px** smoke variant; Epic B Acceptance keeps it green
- Dual work-style IA affirm; `advanced` switch replaced or extended (not duplicated)
- Brand Route/Projects/Recent/Health corrected; Launch presented as **Motion**

## Bites

_(fill)_ Required order:

1. **Bite 0** - Playwright Ops UI smoke harness (vite+tsc only today - harness in scope). Presence-first 375px + heavy Attention. Mock APIs.
2. **Bite 1** - App.tsx zero-behavior split; must pass bite 0.
3. Later - IA/Brand; introduce Launch region smoke (10 items / 375px) when that chrome lands.

## Design

```mermaid
flowchart LR
  Smoke[Bite0_presence_smoke] --> Split[Bite1_App_tsx_split]
  Split --> IA[IA_layouts]
  IA --> LaunchSmoke[Launch_region_375_smoke]
  LaunchSmoke --> Gate[Gate_dual_affirm]
```

## Depends on

- Desk Program Decisions 2026-12-01  
- Presence-first / three-layer Decisions  

## Non-goals

- Launch store/API (Epic B)  
- Lifecycle chips (Epic C)  
- Requiring Host for bite 0 smoke  
- 10-Launch-item smoke before Launch region exists  
