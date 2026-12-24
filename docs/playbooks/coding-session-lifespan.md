---
metraMemory: procedural
defaultContext: false
loadWhen:
  - coding session
  - plan through ship
  - security review lifespan
  - bug review lifespan
  - deploy gate
ceiling:
  - External review never affirms the gate
  - Protected landing only through bite ship / Loom ship-cycle
  - Public push requires security-audit clean
---

# Coding session lifespan (plan through deploy)

End-to-end map of a Metra coding session with emphasis on **security** and **bug** review gates. Detail for each phase lives in linked playbooks; this file is the lifespan spine.

Always-on loop rule: [`.cursor/rules/metra-inspect-loop.mdc`](../../.cursor/rules/metra-inspect-loop.mdc).

Internal prep and readiness names are provider-agnostic (`prepare-review`, `readyForReview`). External tools are lane choices after the pack is ready - not the names of Metra commands.

## Authority at a glance

| Concern | Owner |
|---------|-------|
| Plan enrollment / Approve | Surveyor + Yarn (operator) |
| Implementation | Cursor Agent (desk bite or Project lane) |
| First-pass bug assess + auto-fix | Metra Inspect (`prepare-review`) |
| Plan review | Metra `inspect plan` (Ask assess); external tools are overrides |
| Code / diff review | Metra `prepare-review` + pack; external tools are overrides |
| Affirm / ship | Operator or Loom ship-cycle machine gates |
| Public disclosure | `security-audit` + security-review (identifying info) |
| Deploy / release packaging | Project-specific (station zip, installer, Host) after ship |

External reviewers recommend. They never write the review gate or merge protected branches.

### Defaults vs overrides

| Artifact | Default (Metra) | Override (external) |
|----------|-----------------|---------------------|
| Formal plan | `inspect plan` (Ask assess); `inspect pack-only plan` when packing for a human/external read | `inspect copilot plan` or other external plan reviewer when the operator opts in |
| Code / diff | `inspect prepare-review` / `bite pack`, then `inspect review import` after review | Boodlebox or Copilot when the operator opts in (contested ship, multi-model, or explicit ask) |
| Gate / ship | Operator or ship-cycle | External tools never affirm |

## Lifespan diagram

```text
Idea / backlog
  -> Plan (synthesize / Cursor .plan.md)
  -> Plan review (inspect plan; external override optional)
  -> Approve Plan (content-bound marks)
  -> Implement on work branch (bite/* or loom/*)
  -> Inspect loop (assess -> auto-fix -> re-assess)
  -> Diff pack (readyForReview)
  -> Code review (Metra pack; external override optional)
  -> Import review + ship gates
  -> bite ship / Invoke-LoomShip (merge --no-ff)
  -> Public push security (audit + review)
  -> Deploy / release (project-specific)
```

## Phase table (security / bug focus)

| Phase | What happens | Bug review | Security review | CLI / gate |
|-------|--------------|------------|-----------------|------------|
| 1. Intake | Backlog, Capture, Yarn synthesize | Architecture / scope judgment in chat | Do not put secrets or InternalTopology in plan bodies destined for public trees | `yarn synthesize`, Surveyor Pack Plan |
| 2. Plan review | Metra Ask assess on the plan; pack when a human/external read needs it | Design defects, missing acceptance, unsafe defaults | Auth, data flow, public-surface intent called out early | `inspect plan`; `inspect pack-only plan` when packing; optional `yarn review affirm` |
| 3. Approve | Operator Approve Plan | Eligibility for Loom / desk implement | Content hash binds approval; body edits invalidate marks | Surveyor **Approve Plan** |
| 4. Implement | Code on `bite/*` or `loom/*` (or Metra Project when Loom idle) | Agent implements; optional `inspect plan` before coding | AISIGNS + no secrets in tracked files at write time | `bite start` / `bite commit`; Project handoff later |
| 5. Inspect loop | Assess reduced diff; agent auto-fixes Critical/High/actionable Medium | Metra Inspect = first-pass bug lane; goal Critical=0, High=0, Medium<=2 | Inspect may flag auth/secret smells; not a substitute for security-audit | `inspect prepare-review` (pack auto-built) |
| 6. Diff pack | `pack-diff.md` + handoff / manifest / review-state; Share mirror when available | Evidence for external bug review; Agent must not load pack bodies while fixing | Pack scrubbing / scope reducer skips secrets/binaries | `bite pack` or prepare-review when `readyForReview=true` |
| 7. Code review | Metra pack is the evidence; external override optional | Independent bug / regression / logic review | Contested or sensitive ships: external override + security-review Task | Import: `inspect review import` |
| 8. Affirm / ship | Machine `verdict: approve` + hash/SHA tuple; operator affirm on legacy | Ship refuses stale packs and mismatched contentHash | Ship lock authorizes protected tip only for that reviewed tuple | `bite ship` / `Invoke-LoomShip`; legacy `inspect gate affirm` |
| 9. Public push | Pre-push hook runs structural audit | N/A (already shipped locally / remote policy) | `security-audit -Force` clean; meaningful ships also security-review (identifying info) | [public-push-security.md](public-push-security.md) |
| 10. Deploy | Installer, station zip, Host, consumer update | Smoke / verify after package | Tokens stay process/AppData; never in package sources | Project release playbooks (station, MetraHost, etc.) |

## Review lanes by artifact

| Artifact | Default | Override | Affirms gate? |
|----------|---------|----------|---------------|
| Formal plan | `inspect plan` | Copilot / other external plan reviewer (opt-in) | No - Approve Plan is operator |
| Code / diff | `prepare-review` + pack + import | Boodlebox / Copilot (opt-in) | No - ship-cycle / operator affirm |
| Public tree before push | `security-audit` (+ security-review Task) | N/A | Blocks push when hooks installed |

Metra commands are the default path. External tools are overrides. Phase order and affirm authority do not change with the tool.

## Desk bite happy path (commands)

```powershell
# Plan revision (Metra default)
.\metra.ps1 inspect plan -Latest -Name <Project>
.\metra.ps1 inspect pack-only plan -Latest -Name <Project>   # when a pack is needed
# Override when opted in: .\metra.ps1 inspect copilot plan -Latest -Name <Project>

# Work branch
.\metra.ps1 bite start -Name <Project> -m 'short subject'
# ... implement, small commits ...
.\metra.ps1 bite commit -Name <Project> -m 'why this change'

# Inspect + pack (Base-bound on work branch)
.\metra.ps1 bite pack -Name <Project>
# or: .\metra.ps1 inspect prepare-review -Name <Project> -Base <merge-base>

# After review (Metra import; Boodlebox/Copilot are opt-in overrides upstream)
.\metra.ps1 inspect review import -Name <Project> -Clipboard   # or -Path / Share review.md

# Protected landing
.\metra.ps1 bite ship -Name <Project>

# Public / Metra product remote
.\metra.ps1 security-audit -Force
# + security-review Task for meaningful ships (identifying info)
git push
```

Work-branch pre-commit is fast safety only (no external review gate). Protected branches refuse commit/push without a valid ship lock from `Invoke-LoomShip`. `METRA_LOOM_SHIP=1` alone is not authorization.

## Inspect loop (bug lane detail)

1. `prepare-review` assesses (starts or continues `-RunAll` session).
2. While `readyForReview=false`: agent fixes from `%LOCALAPPDATA%\Metra\inspect\<Project>\fix-queue.json`, then prepare-review again (no `-Reset` unless restarting).
3. Stop when goal met, convergence (same severity counts twice), MaxLoops=5, or operator "good enough".
4. Verify may **revert** a fix batch on regression (Critical up globally; High/Medium rules on touch-set - see [inspect-loop.md](inspect-loop.md)).
5. Prefer Inspect engine family different from Cursor Agent; same family = first-pass only.

Agent must not read `pack-diff.md`, `pack-plan.md`, `handoff.md`, `review-manifest.md`, or `review-state.md` while implementing.

## Security across the lifespan

| When | Bar |
|------|-----|
| Authoring | No secrets, PATs, or InternalTopology in tracked public docs/scripts; use placeholders and gitignored locals ([SECURITY.md](../../SECURITY.md)) |
| Inspect | Treat auth/secret findings as High/Critical; do not ship with unresolved Critical |
| External code review | Ask reviewers for authz, injection, path traversal, unsafe defaults, and data exposure - not only style |
| Before public push | `security-audit -Force`; meaningful ships also security-review including names, UDIDs, hostnames, Tailscale addresses, absolute paths with usernames, device tokens in UI |
| Allowlist exceptions | `rationale`, `approvedBy`, `sourceFile`, `expiresOn` required; expired entries do not suppress FAIL |
| Emergency skips | `METRA_SKIP_BING_GATE=1` (legacy env name) / `METRA_SKIP_SECURITY_PUSH=1` are operator-owned, not routine |

## Authority chain (three states)

1. **External verdict** - reviewer recommendation (`approve` | `changes-requested` | `blocked`)
2. **Hash-bound import** - `inspect review import` persists full local body; refreshes review-state; never auto-`verified-fixed`
3. **Operator / ship-cycle affirm** - only this lands protected code

An imported `verdict: approve` never writes the review gate by itself.

## Path variants

| Path | When | Notes |
|------|------|-------|
| Desk bite | Everyday implement; bypasses Yarn scheduler | Same ship-cycle helpers as Loom |
| Yarn -> Loom queue | Unattended / scheduled after Approve | Pulse may prepare-review; never affirms or ships |
| Metra Project lane | Loom has no active claim on the stem | Porter handoff freeze -> Pulse prep -> human review -> ship -> handoff clear ([project-lane.md](project-lane.md)) |
| Legacy (no `protectedBranches`) | Older projects | `prepare-review` / `gate affirm` then commit; legacy pre-commit review gate still applies |

## Skip conditions

Skip the full inspect/external loop for: ticket-ops only (`post` / `recommend` / `resolve`), brainstorm with no implement, trivial typo with no behavioral change. Ask engine unavailable -> fail closed (do not invent findings). Security-audit still applies before public push even when inspect was skipped.

## Deploy after ship

Ship lands code on the protected branch. Deploy is separate and project-owned:

| Product | Typical next step |
|---------|-------------------|
| Metra product | Installer / MetraHost build; Ops cadence unchanged |
| Station consumers (TT/Codex) | Pack release zip per station project docs; private Azure DevOps - not Metra public-push topology |
| Sibling apps | That project's release / verify playbook |

Do not treat `bite ship` success as "deployed to users" unless the project release steps also completed.

## Reintegrate a dirty tree onto main

When a long-lived work branch (or stashed WIP) needs to land as one or more desk bites after `main` has moved:

1. **Park WIP:** `git stash push -u -m 'reintegrate'` (include untracked when they matter; ignored files such as config backups are not stashed and stay in place).
2. **Verify the park:** `git stash list` shows the new entry and `git status --porcelain` is clean (clean-tree checkpoint). Do not continue until both hold - a hard reset discards anything the stash missed.
3. **Reset to tip:** `git fetch origin` then hard-reset the checkout to `origin/main` (do not merge the old tip into main first).
4. **Restore:** `git stash pop`. Resolve conflicts against **current** `main` vocabulary and APIs (for example prefer live CLI names such as `prepare-code` over stale aliases still sitting in the stash).
5. **Slice bites:** For each bite, `git reset HEAD` then stage **only** that bite's file set. Do not commit the whole dirty tree in one scoop.
6. **Branch upstream:** If the new `bite/*` branch was created while still tracking `origin/main`, unset upstream (`git branch --unset-upstream`) before the first push / `bite start` push path so Metra does not try to push `main`.
7. **Ship:** Normal `bite pack` -> external review -> `bite ship` per bite. Keep non-product locals (config bak files, research notes, key maps) untracked.

Scar: over-commit after stash pop, conflict storms from popping onto stale tip, and `bite start` push failures when the branch still tracked `origin/main`.

## Related

- [inspect-loop.md](inspect-loop.md) - assess, pack, external lanes, regression revert
- [yarn.md](yarn.md) - intake, Approve Plan, content-bound marks
- [loom.md](loom.md) - queue, ship-cycle, multi-repo bite
- [project-lane.md](project-lane.md) - Porter handoff, Pulse prep
- [public-push-security.md](public-push-security.md) - audit + identifying-info review
- [SECURITY.md](../../SECURITY.md) - public surface classes and allowlist
- Decisions: 2026-12-16 provider-agnostic prep names; 2026-12-15 external lanes; 2026-11-18 ship-cycle; 2026-11-19 multi-repo pack/ship
