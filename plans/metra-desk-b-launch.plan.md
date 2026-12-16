---
name: Metra Desk Epic B - Launch destinations
product: Metra
overview: "Stub. Fill before build. Launch items, Quick Launch, kinds contract. Own items via Profile Sync; team packs are Epic E Host Apply. Blocked until Epic A IA gate + this plan affirmed."
status: draft
planBeforeBuild: required
program: metra-desk-program
epic: b-launch
todos:
  - id: fill-plan
    content: Fill Outcome, Acceptance, Bites, Design per metra-desk-epic-template.md
    status: pending
  - id: await-a-gate
    content: Wait for Epic A IA gate before substantial Launch UI
    status: pending
  - id: store-api
    content: "launchItems store + local-authority API; kinds http(s)|registry project name|/api/open; deep-link intents as projectName+relativePath built locally"
    status: pending
  - id: quick-launch
    content: Quick Launch keyboard over destinations + registry projects
    status: pending
  - id: own-profile-sync
    content: Operator's own Launch items across own machines via Profile Sync - not coworker packs
    status: pending
  - id: keep-375-launch-smoke
    content: Keep Epic A IA bite 10-Launch-items 375px smoke green
    status: pending
---

# Metra Desk Epic B - Launch destinations

**BUILD BLOCKED** until Epic A IA gate passes **and** this plan is filled and affirmed. Template: [metra-desk-epic-template.md](metra-desk-epic-template.md). Parent: [metra-desk-program.plan.md](metra-desk-program.plan.md).

## Plan-before-build

`planBeforeBuild: required`. Do not implement Launch from this stub.

## Outcome

_(fill)_ Programmer / Launch-Pad work style can open allowed destinations from Ops Motion without a tool runner.

## Acceptance

_(fill)_ Must include: kinds contract enforced; deep-link intents as `{ projectName, relativePath? }` (build `vscode://file` / `cursor://file` only after root-bounded resolve); `/api/open` extended not replaced; projects by registry name; Launch never affects Route/Attention ranking; local-authority mutate; no executables/shell; Launch UI in Motion; **10 Launch items at 375px** smoke from Epic A IA bite stays green.

## Bites

_(fill)_

## Design

```mermaid
flowchart LR
  Items[Launch_items] --> QL[Quick_Launch]
  QL --> Open[api_open_or_browser]
  Items --> OwnSync[Own_Profile_Sync]
```

## Depends on

- Epic A IA gate (incl. Playwright smoke)  
- Decisions 2026-12-01 Launch destinations + packs split  
- Existing OpsOpen  

## Non-goals

- Shell/exec Launch  
- Team packs via Profile Sync (see Epic E Host Apply)  
- Second workStyle Settings key  
- Tool Belt port absorption  
- Allowlisting whole `vscode://` / `cursor://` schemes  
- Absolute deep-link URLs in team packs (Epic E)  

