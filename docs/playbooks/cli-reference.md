---
metraMemory: procedural
defaultContext: false
loadWhen:
  - metra.ps1
  - cli commands
  - setup
  - workspace
  - profile
  - azdo
ceiling:
  - Prefer routing/ctx over ad-hoc portfolio search
---

> Moved from `AGENTS.md` during A2 desk split. Preserve A1 done-when / On hard stop content unless intentionally revised.

# Metra CLI reference

Entry: `.\metra.ps1`. Inspect detail: [inspect-loop.md](inspect-loop.md). BoodleBox lanes: [boodlebox.md](boodlebox.md).

```powershell
.\metra.ps1 setup
.\metra.ps1 setup -Profile .\profiles\sample -Force
.\metra.ps1 list
.\metra.ps1 list -Root personal
.\metra.ps1 roots
.\metra.ps1 root audit
.\metra.ps1 keys status
.\metra.ps1 keys set -Root work
.\metra.ps1 keys remove -Root personal -Force
# Per-root AI keys (DPAPI, %LOCALAPPDATA%\Metra\keys\<root>.dpapi). Cursor calls pick the key from the project's
# .metra-root marker or containing root; see "AI keys by root" in docs/Decisions.md.
.\metra.ps1 routing
.\metra.ps1 routing -MissingOnly
.\metra.ps1 ctx
.\metra.ps1 ctx -Query "ticket disk"
.\metra.ps1 audit
.\metra.ps1 audit -Name Solarwinds,TicketTracker,Trivia
.\metra.ps1 audit -DriftOnly
.\metra.ps1 selfdoc
.\metra.ps1 workspace
.\metra.ps1 workspace task status
.\metra.ps1 workspace task install 03:00 -Preview
.\metra.ps1 workspace task install 03:00 -Confirm
.\metra.ps1 workspace task install 03:00 S4U -Confirm
.\metra.ps1 workspace task uninstall -Confirm
.\metra.ps1 chats -Name Solarwinds -Query "disk alert"
.\metra.ps1 import-profile -Path .\profiles\sample -Preview
.\metra.ps1 import-profile -Path .\profiles\addons\humor-desk -Preview
.\metra.ps1 import-profile -Path .\profiles\addons\teaching-gentle -Preview
.\metra.ps1 export-profile -Path $env:TEMP\my-metra-profile.zip
.\metra.ps1 profile show
.\metra.ps1 profile note "Prefer terse verdicts before detail."
.\metra.ps1 profile promote "Prefer terse verdicts before detail."
.\metra.ps1 decisions search "automation-host"
.\metra.ps1 decisions harvest -Preview
.\metra.ps1 decisions review
.\metra.ps1 ask sessions
.\metra.ps1 ask get <sessionId>
.\metra.ps1 ask recall "gateway msal"
.\metra.ps1 capture list
.\metra.ps1 narrative packs
.\metra.ps1 narrative compile
.\metra.ps1 narrative start derelict_station -Seed 42
.\metra.ps1 narrative status
.\metra.ps1 narrative move enter_corridor
.\metra.ps1 narrative narrate -FallbackOnly
.\metra.ps1 narrative end
.\metra.ps1 narrative expire -WhatIf
# Ask face (capability car): same sessionId across Ops Ask turns boards/stays in Narrative via bind inertia.
# Cross-car cues (e.g. "check SQL replication") require confirm; engines/ Ask is locomotive for narrate prose only.
.\metra.ps1 coverage
.\metra.ps1 inspect
.\metra.ps1 inspect -Name Metra
.\metra.ps1 inspect budget -Name Metra
.\metra.ps1 inspect prepare-code -Name Metra
.\metra.ps1 inspect prepare-code -Name Metra -Reset
# Alias: inspect prepare-bing (deprecated). Ready when readyForReview=true; then external review + gate affirm.
.\metra.ps1 inspect gate affirm|status -Name Metra
.\metra.ps1 inspect plan
.\metra.ps1 inspect plan -Latest -Name Metra
.\metra.ps1 inspect plan <filename-fragment> -Name Metra
.\metra.ps1 inspect pack
.\metra.ps1 inspect pack plan
.\metra.ps1 inspect pack-only -Name Metra
.\metra.ps1 inspect pack-only agents -Name <Project>
.\metra.ps1 inspect pack-only plan -Latest -Name Metra
.\metra.ps1 inspect copilot plan -Latest -Name Metra
.\metra.ps1 inspect copilot plan -Latest -Name Metra -NewChat
.\metra.ps1 inspect copilot -Name Metra
.\metra.ps1 inspect copilot cleanup [-Name Metra] [-OlderThanHours 1]
# Lanes: plan -> plan-reviewer adapter (inspect copilot; sticky chat per plan path, Metra pre-send gate, max 5 passes; a new chat only with -NewChat); code/diff -> code-reviewer adapter (inspect boodle default); inspect copilot (diff) is scarce override; cleanup skips plan chats.
.\metra.ps1 inspect boodle diff -Name Metra [-Bot @chatgpt-6-luna]
.\metra.ps1 inspect boodle plan -Latest -Name Metra
.\metra.ps1 inspect boodle status|login|snapshot -Name Metra
.\metra.ps1 inspect boodle session start|stop|status -Name Metra
.\metra.ps1 inspect boodle step read-reply -Attempt <id> -Name Metra
.\metra.ps1 inspect boodle abandon -Attempt <id> -Name Metra
# Diff ACCEPTED import best-effort deletes the BoodleBox chat (METRA_BOODLE_DELETE_AFTER_IMPORT=0 to keep).
.\metra.ps1 research "<question>" [-Bot @tavily-web] [-Project <name>] [-File <context>] [-CrossCheck @chatgpt-6-luna] [-CheckOnly]
.\metra.ps1 media image "<prompt>" -Project <name> [-Bot @stable-diffusion-3-5] [-Ref <image>] [-Count 1-4] [-AllowScreenshot] [-CheckOnly]
.\metra.ps1 cursor-build <Project> <id> [-WhatIf|-Check] [-Force] [-Path <brief>] [--probe] [--key personal|work] [--model M]
.\metra.ps1 cursor-build Wayside probe-1 --probe -WhatIf
# Headless Cursor agent in a detached worktree; see docs/playbooks/cursor-build.md and tools/cursor-build/README.md
.\metra.ps1 inspect copilot login
.\metra.ps1 inspect copilot status -Name Metra
.\metra.ps1 inspect copilot session start|stop|status
.\metra.ps1 inspect copilot snapshot
.\metra.ps1 inspect copilot step goto|open-project|click-code|send|read-reply [-Url|-TextFile|-File|-Round2|-PlanReview] -Name Metra
.\metra.ps1 azdo status|repos|get|gaps|tree|search|ideas
.\metra.ps1 station check|status|install|update [id] [-WorkRoot <path>]
.\metra.ps1 atlas health|search|put|sync|publish|notion|write
.\metra.ps1 ops
.\metra.ps1 host
.\metra.ps1 host task status
.\metra.ps1 host task install -Confirm
.\metra.ps1 host task uninstall -Confirm
.\metra.ps1 unblock
.\metra.ps1 tailscale campus-hosts -Preview
.\metra.ps1 tailscale campus-hosts -Force
# Requires enabled local config: docs/examples/tailscale-campus.local.example.json
.\packaging\Build-MetraInstaller.ps1
.\metra.ps1 routing -Name TicketTracker
.\metra.ps1 routing -Query "gateway msal"
.\metra.ps1 verify
```

Focused module tests (PowerShell 7 + Pester 5+): `pwsh -NoProfile -File .\tests\Invoke-MetraTests.ps1`

HTML Ops desk contributors:

```powershell
cd ops
npm install
npm run build
```
