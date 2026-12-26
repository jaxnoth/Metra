---
metraMemory: procedural
defaultContext: false
loadWhen:
  - token rules
  - grep scope
  - cloud chats
  - CURSOR_API_KEY (no longer read; see Cursor keys below)
  - cursor key
  - large json
ceiling:
  - Never portfolio-wide grep without explicit authorization
  - Never put a Cursor key on the command line or in an environment variable; keys live per root (`keys set -Root`)
---

> Moved from `AGENTS.md` during A2 desk split. Preserve A1 done-when / On hard stop content unless intentionally revised.

# Token rules

- Project AGENTS authoring: [docs/AGENTS-Authoring.md](../AGENTS-Authoring.md) (stub budget, playbooks, default-context discipline).
- Prefer [docs/Decisions.md](../Decisions.md) for durable Metra portfolio choices before digging agent transcripts.
- Prefer `.\metra.ps1 decisions search` / `ctx -Query` related decisions for operational why-we-chose before transcript archaeology.
- Cursor keys (Decisions 2026-12-25): every Cursor call (Ask, Inspect, Loom, cursor-build, cloud `chats`) uses the key of the root the project is identified with (`.metra-root` marker, the main worktree's marker for a linked worktree, else the containing configured root). There is no fallback to the other root and Metra does not read `CURSOR_API_KEY`; a missing, malformed or wrong-profile key stops the run with the fix (`.\metra.ps1 keys set -Root work|personal`). Check with `.\metra.ps1 keys status` or `ask key status`; never ask the operator to paste a key into chat or a command line. Cloud chat search uses each root's own key for that root's account and skips roots without one.
- Do not open generated catalogs, inventory dumps, `node_modules`, or local ticket caches unless required.
- Prefer project CLI filters (`Get-OrionCatalog`, TicketTracker `brief` / `chats`, `.\metra.ps1 ctx`) over reading large JSON/YAML or full agent transcripts wholesale.
- After routing, Grep/Glob with an absolute `path` scoped to the primary project (or `C:\Projects\_metra` for Metra work; older clones may use `_meta`). Do not search the whole multi-root workspace - Cursor echoes the same hit under every mounted folder.
- Prefer `.\metra.ps1 routing` / `.\metra.ps1 ctx` over portfolio-wide file search when choosing a project.
- Keep Metra guidance short; project details stay local. Promote durable chat clues into TicketTracker `note` / `solutions/`.
- Playbook bodies under `docs/playbooks/*.md` are not default context - read on trigger only.

## Inspect / Agent token economy

- **Pack vs queue:** External reviewer reads `pack-diff.md` / `pack-plan.md`. Cursor Agent uses `fix-queue.json` + `latest.json` only during implement/verify - never pack bodies.
- **Budget:** `.\metra.ps1 inspect budget -Name <Project>` estimates prompt payload chars (not tokens). Bands: GREEN &lt; 30k, WARN 30k–60k, PRUNE &gt; 60k total estimated chars.
- **Plan vs implement:** Do not load plans, Decisions, or `.cursor/plans/` during coding unless the task is policy/plan work.
- **Workspace:** Multi-root workspaces mount ~50 `AGENTS.md` stubs every turn. For expensive coding, open Metra + one project — not the full portfolio.
