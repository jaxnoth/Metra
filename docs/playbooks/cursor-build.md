---
metraMemory: procedural
defaultContext: false
loadWhen:
  - cursor-build
  - headless cursor agent
  - build brief worktree
ceiling:
  - Never commit from the build worktree
  - Keys stay in key-map.local.conf (gitignored); never print them
---

# Cursor build runner

Headless Cursor agent builds in a detached worktree. Driver: `tools/cursor-build/` (README there is normative).

## CLI

```powershell
.\metra.ps1 cursor-build <Project> <id> -WhatIf
.\metra.ps1 cursor-build Wayside 048
.\metra.ps1 cursor-build Wayside probe-1 --probe -WhatIf
.\metra.ps1 cursor-build -Name Wayside 048 --key personal
```

`-WhatIf` / `-Check` map to `--dry-run`. `-Force` maps to `--force`. Extra Rest tokens after project/id pass through to `cursor_build.py`.

## Keys

Copy `tools/cursor-build/key-map.example.conf` to `key-map.local.conf` (gitignored). Map each folder under `C:\Projects` to `personal` and/or `work`. Unmapped projects refuse to run.

## After a run

Review the worktree diff, copy reviewed files into the real checkout, commit only when asked. See `tools/cursor-build/README.md`.
