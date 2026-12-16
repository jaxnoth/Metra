# Metra Desk epic plan template (enforced)

Copy this structure into each `metra-desk-*.plan.md` working body when planning that epic. **Do not start implementation bites until the epic plan is filled and affirmed.**

## Plan-before-build (hard gate)

| Rule | Detail |
|------|--------|
| Parent program | [metra-desk-program.plan.md](metra-desk-program.plan.md) is index only - never an implementer package |
| This epic | Must have filled Outcome, Acceptance, Bites, Design mermaid, Non-goals |
| Affirm | External/external review when required; operator affirm before desk `bite` / Loom ingest |
| Stub status | `status: draft` or `pending` with empty/incomplete Acceptance = **build blocked** |
| Parallelism | No Epic B/C large UI until Epic A IA gate passes |

Frontmatter should include:

```yaml
planBeforeBuild: required
program: metra-desk-program
epic: <a-ia|b-launch|c-lifecycle|d-context|e-team>
status: draft
```

## Required sections

1. **Outcome** - what "done" means for this epic only
2. **Acceptance** - measurable checks (Epic A bite 0: 375px presence-first with heavy-Attention fixture, mocked `/api/*`; 10-Launch 375px when Launch region lands; later UI epics keep those smokes green)
3. **Bites** - ordered shippable slices; first bite may be scaffolding only
4. **Design** - mermaid for Surveyor Graph
5. **Depends on** - prior epics / Decisions
6. **Non-goals** - explicit

## Forbidden until gate passes

- Implementing Launch store/API from an empty Epic B stub
- Lifecycle UI from an empty Epic C stub
- Merging Attention/Ask/Place ledgers
- Shell/exec Launch kinds
