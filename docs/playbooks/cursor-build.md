---
metraMemory: procedural
defaultContext: false
loadWhen:
  - cursor-build
  - headless cursor agent
  - build brief worktree
ceiling:
  - Never commit from the build worktree
  - key-map.local.conf (gitignored) maps project to key class; key values live in the Metra per-root DPAPI store; never print them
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

Key values come from the same per-root store as Ask, Inspect, and Loom: `.\metra.ps1 keys set -Root work` and `-Root personal` (`.\metra.ps1 keys status` to check). No run reads the `CURSOR_API_KEY` environment variable (Decisions 2026-12-25); personal runs fall back to `%USERPROFILE%\.keys\cursor-loop-key.txt`. The resolved key is handed to `cursor-agent` as its child-process `CURSOR_API_KEY`. Use the class that matches the project's root (`.\metra.ps1 root audit`).

## After a run

Review the worktree diff, copy reviewed files into the real checkout, commit only when asked. See `tools/cursor-build/README.md`.
