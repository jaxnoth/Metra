# cursor-build: run a build brief through the Cursor agent, in a worktree

A shared runner for any repo under `C:\Projects`. Claude writes a brief. The Cursor agent CLI (headless) carries
it out in a detached git worktree and writes a summary. Claude reviews the worktree's diff and copies the reviewed
files into the real checkout. Nothing is committed from the worktree.

Started as Wayside's (Odd Stop's) `tools/devloop/run-cursor-build.sh` (build 047, 2026-12-14). That script now
calls this one.

## Run it

Preferred entry (Metra CLI):

```powershell
.\metra.ps1 cursor-build <Project> <id> -WhatIf
.\metra.ps1 cursor-build <Project> <id>
```

Direct Python (same runner):

```bash
# 1. Write the brief in the project's checkout (or straight into the worktree):
#      <project>/handoff/build/<id>-build.md
# 2. Check what would happen. Nothing is sent and nothing is written:
python C:/Projects/_meta/tools/cursor-build/cursor_build.py <Project> <id> --dry-run
# 3. Run it (in the background; a build takes minutes):
python C:/Projects/_meta/tools/cursor-build/cursor_build.py <Project> <id>
```

`<Project>` is the folder name under `C:\Projects` (or a path). Options:

| Option | Meaning |
| --- | --- |
| `--worktree DIR` | Worktree path. Default `C:\Projects\<Project>-build`. |
| `--brief FILE` | Copy this brief in as `<id>-build.md`. Default: use the worktree's copy, else the checkout's. |
| `--dry-run` | Print the key choice (personal or work, and whether it's present), the worktree, the paths and the exact `cli.json`. Sends nothing. |
| `--key personal\|work` | For a project mapped to both keys: use the other one. Refused for a single-key project. |
| `--force` | Pass `--force` to the agent (see [Shell commands](#shell-commands)). |
| `--probe` | Use the built-in shell-permission probe as the brief (id e.g. `probe-1`). |
| `--model M` | Cursor model (default `auto`, or `BUILD_MODEL`). |

The console gets one status line. The agent's output goes to `<worktree>/handoff/build/<id>-agent.log`, and
its summary goes to `<id>-summary.md` beside it. Exit codes: 0 summary written, 2 usage, 3 setup problem,
4 no summary, 5 no key for the project. A run refuses to reuse an id whose summary already exists.

## Which key

`key-map.local.conf` beside this file (gitignored; `key-map.example.conf` is the tracked template) says which
key each project uses, one `Project = personal` or `Project = work` per line:

- **personal**: the Metra personal key (`.\metra.ps1 keys set -Root personal`, stored at
  `%LOCALAPPDATA%\Metra\keys\personal.dpapi`), else `%USERPROFILE%\.keys\cursor-loop-key.txt`. The owner's own plan
  (Odd Stop/Wayside and other personal projects).
- **work**: the Metra work key (`.\metra.ps1 keys set -Root work`, stored at
  `%LOCALAPPDATA%\Metra\keys\work.dpapi`), the team/work plan key. There is no fallback: the `CURSOR_API_KEY` user
  environment variable holds the personal key, so a work run without a stored work key stops with exit 5.

The keys are the same per-root store Ask, Inspect, and Loom use (Decisions 2026-12-22). The DPAPI files open only
for the Windows user who stored them on that machine.

A project used for both, such as `_meta = work, personal`, runs on the first key unless the run passes
`--key personal`. A project that isn't listed doesn't run. The owner decides and adds the line. The key goes only into the agent
process's environment. It is never printed, logged, or passed on the command line. (The agent's own shell
commands inherit that environment, so a brief must never ask the agent to print its environment.)

## Permissions

The project's checkout keeps its own `.cursor/cli.json`. For Wayside that's Metra's, which forbids writing app
code. The runner writes a **builder** `.cursor/cli.json` into the worktree only, and marks it
`skip-worktree` there when the file is tracked, so it stays out of the review diff.

The builder gets:

- **allow**: `Read(**)`, `Write(**)`, and the shell commands `cd ls cat head tail grep echo mkdir python pwsh node`.
- **deny**: `git ssh scp curl wget wrangler npx`, writing `.cursor/**` or `.env*`, and reading `.env*`,
  `.keys/**`, `*.p8`, `*.pem` and `*.pfx`.

A project narrows or widens this with `.cursor/builder.json` in **its own checkout**. The runner reads it from the
checkout, so the file needn't be committed for the worktree to get it:

```json
{
  "buildDir": "handoff/build",
  "allow": ["Write(src/**)", "Write(tests/**)", "Shell(dotnet)"],
  "deny": ["Write(src/Generated/**)"]
}
```

If `allow` has any `Write(...)` entries, they replace `Write(**)`. Other entries are added to the base, and
`deny` entries are added to the base deny list. Use `--dry-run` to see the merged result.

### Shell commands

Shell rules match the command's name. They stop a direct `git push`, but not `pwsh -c "git push"`, because
`pwsh` and `python` are allowed. Treat the deny list as a guardrail, not a sandbox. The real protections are
that the worktree is separate, the agent has no git credentials to use, and Claude reviews every change before it
reaches the checkout.

What the probes found (Wayside, personal key, 2026-12-14; probe-1 to probe-4 in `Wayside-build/handoff/build`):

| Command | Without `--force` | With `--force` |
| --- | --- | --- |
| `echo`, `python --version`, `pwsh -Command "1+1"` | ran | ran |
| `pwsh -NoProfile -File tools/try-route.ps1 -SelfTest` | ran | ran |
| `git status` | refused (deny rule) | refused (deny rule) |
| `where python` (not on the allow list) | refused (bare "Rejected:") | ran |
| `cd tools && python --version`, before `cd` was allowed | refused (bare "Rejected:") | ran |
| the same, with `Shell(cd)` allowed | ran | not tried |
| `cd tools && git status` | refused (deny rule) | not tried |
| `pwsh -Command "git --version"` | ran (the wrapper hides git) | ran |

So build 047's "Auto-review rejected every command" was the allow list. Its commands were off the list (`echo`
then) or chained behind `cd`. The CLI checks each part of a chained command, so allowing `cd` lets
`cd x && python …` run and still stops `cd x && git …`. The default (no `--force`) is enough for running tests
with `pwsh` or `python`. If a project needs another tool, add it as `Shell(<name>)` in its `.cursor/builder.json`
rather than using `--force`. With `--force`, every command that isn't denied runs, and the deny list becomes the
only check.

To re-check after a Cursor CLI update, run the probe. It sends a small prompt to Cursor on the project's key and
writes a table of what ran and what was refused to `<id>-summary.md`:

```bash
python C:/Projects/_meta/tools/cursor-build/cursor_build.py Wayside probe-5 --probe
```

## How Claude reviews and brings the work in

The worktree is a detached checkout at the project's `HEAD`. It does **not** have the checkout's uncommitted
changes. If the brief builds on uncommitted work, copy those files into the worktree first, or commit them.

1. Read `<id>-summary.md` and the tail of `<id>-agent.log`.
2. See what changed: `git -C <worktree> status --short` and `git -C <worktree> diff`. Untracked new files show
   as `??`. Read them in full.
3. Review the diff the way you'd review any change: against the brief, the project's rules and its tests. Run the
   tests in the real checkout after copying, not in the worktree.
4. Copy each reviewed file from the worktree to the same path in the checkout. Copy only files you reviewed,
   never `.cursor/cli.json` or the `handoff/build` log.
5. Commit in the checkout only when the owner asks. Never commit or push from the worktree.
6. Before the next build, reset the worktree to the checkout's `HEAD` with
   `git -C <worktree> checkout --detach <checkout HEAD>` after discarding its reviewed edits, or remove it with
   `git -C <checkout> worktree remove <worktree>`. Both throw away what's in the worktree, so do them only after
   step 4.

## Tests

```bash
cd C:/Projects/_meta/tools/cursor-build && python -m pytest test_cursor_build.py -q
```

These tests are offline. They cover the key map, the permission merge and the dry run, and never call the agent.
