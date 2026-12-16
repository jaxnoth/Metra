---
name: Metra Desk Epic E - Team handoffs and packs
product: Metra
overview: "Stub. Fill before build. Handoffs, git team Launch packs via Host Apply (registry names; deep-link intents not absolute URLs), optional shipped/blocked."
status: draft
planBeforeBuild: required
program: metra-desk-program
epic: e-team
todos:
  - id: fill-plan
    content: Fill Outcome, Acceptance, Bites, Design per metra-desk-epic-template.md
    status: pending
  - id: handoffs
    content: Recommend next surface Ask vs editor vs ticket - operator switches host
    status: pending
  - id: team-packs
    content: "Git team Launch JSON; Host Apply re-validates kinds; registry names; deep-link intents projectName+relativePath; reject out-of-root resolves and absolute deep-link URLs"
    status: pending
  - id: shipped-blocked
    content: Optional thin shipped/blocked from Attention/inspect/ship signals
    status: pending
---

# Metra Desk Epic E - Team handoffs and packs

**BUILD BLOCKED** until this plan is filled and affirmed. Template: [metra-desk-epic-template.md](metra-desk-epic-template.md). Parent: [metra-desk-program.plan.md](metra-desk-program.plan.md).

## Plan-before-build

`planBeforeBuild: required`. No remote agent process control. **No Profile Sync for coworker packs.**

## Outcome

_(fill)_ Team can share Launch packs safely and see honest handoff / shipped-blocked cues.

## Acceptance

_(fill)_ Must include:

- Team packs = versioned JSON in git (shared repo or Metra seed path)
- Import = local-authority **Host Apply**; re-check every item against Launch kinds
- Project entries use registry **names**; paths resolve on the importing machine
- Deep-link entries are `{ projectName, relativePath? }` - Host Apply resolves under registry roots, **rejects** paths outside roots, then builds `vscode://file/...` or `cursor://file/...` locally
- **Reject** raw absolute deep-link URLs in pack JSON
- Peer pack JSON treated as untrusted input
- Profile Sync remains same-operator multi-machine only
- No agent puppetry; Serve ≠ mutate authority

## Bites

_(fill)_

## Design

```mermaid
flowchart LR
  Hand[Handoff_recommend] --> Surfaces[Ask_Editor_Ticket]
  Seed[Git_team_pack_json] --> Apply[Host_Apply_validate]
  Apply --> Local[launchItems_local]
  Signals[Attention_inspect_ship] --> Thin[Shipped_blocked_chip]
```

## Depends on

- Epic B Launch kinds + store  
- Prefer after A-C usable  
- Host Propose-Confirm-Apply  

## Non-goals

- Remote Claude/Copilot/Cursor process control  
- Coworker packs via Profile Sync / device token  
- Absolute paths or absolute deep-link URLs in team pack JSON  
- Second issue tracker  
