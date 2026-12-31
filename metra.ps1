<#
.SYNOPSIS
    Metra CLI for managing sibling projects under configured roots.

.EXAMPLE
    .\metra.ps1 list
    .\metra.ps1 status
    .\metra.ps1 pull
    .\metra.ps1 new MyApp -Description "Demo app"
    .\metra.ps1 run "git status -sb"
    .\metra.ps1 run -Filter "Ticket*" "git pull --ff-only"
    .\metra.ps1 apply .\shared\.editorconfig -RelativePath .editorconfig
    .\metra.ps1 workspace
    .\metra.ps1 workspace -Months 6
    .\metra.ps1 audit
    .\metra.ps1 audit -Name Solarwinds,TicketTracker
    .\metra.ps1 audit -DriftOnly
    .\metra.ps1 audit -MetadataOnly
    .\metra.ps1 snapshot
    .\metra.ps1 snapshot -Quick
    .\metra.ps1 chats -Name Solarwinds -Query "disk alert"
    .\metra.ps1 chats -Name TicketTracker,Solarwinds -Ticket 12345
    .\metra.ps1 roots
    .\metra.ps1 routing
    .\metra.ps1 list -Root personal
    .\metra.ps1 import-profile -Path .\profiles\sample -Preview
    .\metra.ps1 export-profile -Path $env:TEMP\my-metra-profile.zip
    .\metra.ps1 ctx
    .\metra.ps1 ctx -Query "ticket disk"
    .\metra.ps1 setup
    .\metra.ps1 setup -Profile .\profiles\sample -Force
    .\metra.ps1 verify
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)]
    [ValidateSet(
        'list', 'status', 'pull', 'fetch', 'run', 'new', 'apply', 'workspace',
        'audit', 'snapshot', 'selfdoc', 'ops', 'host', 'chats', 'roots', 'paths', 'export', 'routing',
        'export-profile', 'import-profile', 'ctx', 'setup', 'verify', 'security-audit', 'unblock', 'tailscale', 'satellite', 'desk', 'profile', 'decisions', 'coverage', 'ask', 'capture', 'memory', 'brief', 'narrative', 'watch', 'inspect', 'azdo', 'station', 'notify', 'root', 'keys', 'atlas', 'loom', 'bite', 'yarn', 'plan-board', 'porter', 'autoprogram', 'future', 'research', 'media', 'cursor-build', 'help'
    )]
    [string]$Command = 'help',

    [Parameter(Position = 1, ValueFromRemainingArguments)]
    [string[]]$Rest,

    [string]$Filter = '*',
    [string[]]$Name,
    [string]$Project,
    [string[]]$Root,
    [string]$Description = '',
    [string]$Template,
    [string]$RelativePath,
    [string]$Path,
    [string]$Base,
    [string]$Profile,
    [int]$Months = -1,
    [int]$ScanDepth = -1,
    [string]$Query,
    [string]$Ticket,
    [int]$Days = 90,
    [int]$Limit = 10,
    [ValidateSet('markdown', 'json')]
    [string]$Format = 'markdown',
    [switch]$GitOnly,
    [switch]$Force,
    [switch]$NoGit,
    [switch]$ContinueOnError,
    [switch]$Preview,
    [switch]$DriftOnly,
    [switch]$MetadataOnly,
    [Alias('IncludeMeta')]
    [switch]$IncludeMetra,
    [switch]$Cloud,
    [switch]$SharedOnly,
    [switch]$Share,
    [switch]$MissingOnly,
    [switch]$Quick,
    [switch]$RefreshSelfDocumentation,
    [switch]$NoBrowser,
    [switch]$NoRefresh,
    [switch]$Full,
    [switch]$Stop,
    [switch]$Foreground,
    [switch]$ForceLocal,
    [switch]$Local,
    [switch]$Draft,
    [switch]$SkipSync,
    [Alias('PassThru')]
    [switch]$AsString,
    [switch]$Confirm,
    [int]$Port = 0,
    [string]$OpsBaseUrl,
    [string]$SyncToken,
    [ValidateSet('Hq', 'Satellite', 'Standalone')]
    [string]$Role,
    [switch]$Advanced,
    [switch]$PreferFriendly,
    [switch]$NoPreferFriendly,
    [switch]$BindTailscale,
    [switch]$AcceptAsk,
    [switch]$Quiet,
    [switch]$WhatIf,
    [switch]$Check,
    [int]$Last = 0,
    [int]$MinCount = 0,
    [string]$Status,
    [string]$Stem,
    [string]$CueClass,
    [string]$Target,
    [string]$Note,
    [string]$PrUrl,
    [string]$Id,
    [string]$Via
)

$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'scripts\Metra.psd1') -Force

function Add-MetraLoomConfirmForward {
    param(
        [Parameter(Mandatory)][string]$Sub,
        [string[]]$SubArgs = @(),
        [switch]$ConfirmPresent
    )
    $forward = @($SubArgs)
    if (-not $ConfirmPresent) { return $forward }
    $subLower = $Sub.ToLowerInvariant()
    if ($subLower -in @('run', 'review', 'loop')) {
        if ($forward -notcontains '-Confirm') { $forward += '-Confirm' }
    }
    elseif ($subLower -eq 'migrate' -and (@($forward | Where-Object { $_ -ieq '-Apply' }).Count -gt 0)) {
        if ($forward -notcontains '-Confirm') { $forward += '-Confirm' }
    }
    elseif ($subLower -eq 'daily' -and (@($forward | Where-Object { $_ -ieq 'approve' }).Count -gt 0)) {
        if ($forward -notcontains '-Confirm') { $forward += '-Confirm' }
    }
    return $forward
}

function Add-MetraYarnConfirmForward {
    param(
        [Parameter(Mandatory)][string]$Sub,
        [string[]]$SubArgs = @(),
        [switch]$ConfirmPresent
    )
    $forward = @($SubArgs)
    if (-not $ConfirmPresent) { return $forward }
    $subLower = $Sub.ToLowerInvariant()
    if ($subLower -eq 'synthesize') {
        if ($forward -notcontains '-Confirm' -and $forward -notcontains '-DryRun') {
            $forward += '-Confirm'
        }
    }
    elseif ($subLower -eq 'plan' -and $forward.Count -gt 0 -and $forward[0].ToLowerInvariant() -eq 'approve') {
        if ($forward -notcontains '-Confirm' -and $forward -notcontains '-DryRun') {
            $forward += '-Confirm'
        }
    }
    elseif ($subLower -eq 'plan-board') {
        # plan-board inventory apply -Confirm (affirmation gate)
        $isInventoryApply = ($forward.Count -ge 2 -and
            $forward[0].ToLowerInvariant() -eq 'inventory' -and
            $forward[1].ToLowerInvariant() -eq 'apply')
        if ($isInventoryApply -and $forward -notcontains '-Confirm') {
            $forward += '-Confirm'
        }
    }
    elseif ($subLower -eq 'schedule') {
        # Top-level -Confirm is stripped from RemainingArguments; re-inject for gated schedule ops.
        $needsConfirm = $false
        if ($forward.Count -gt 0) {
            $a0 = $forward[0].ToLowerInvariant()
            if ($a0 -in @('install', 'uninstall')) { $needsConfirm = $true }
            elseif ($a0 -eq 'pulse' -and $forward.Count -gt 1 -and $forward[1].ToLowerInvariant() -in @('install', 'uninstall')) {
                $needsConfirm = $true
            }
            elseif ($a0 -eq 'host' -and $forward.Count -gt 1 -and $forward[1].ToLowerInvariant() -in @('enable', 'migrate')) {
                $needsConfirm = $true
            }
        }
        if ($needsConfirm -and $forward -notcontains '-Confirm') {
            $forward += '-Confirm'
        }
    }
    return $forward
}

function Show-Help {
    @"
Metra CLI - operate on sibling folders under configured project roots.

Usage:
  .\metra.ps1 list [-Filter '*'] [-Root work,personal] [-GitOnly]
  .\metra.ps1 status [-Filter '*'] [-Name ProjA,ProjB] [-Root personal]
  .\metra.ps1 pull [-Filter '*'] [-Root work]
  .\metra.ps1 fetch [-Filter '*'] [-Root work]
  .\metra.ps1 run <command...> [-Filter '*'] [-Name ...] [-Root ...] [-GitOnly] [-ContinueOnError]
      Runs operator-provided shell text in each matching project (trusted input only - see SECURITY.md).
  .\metra.ps1 new <ProjectName> [-Description '...'] [-Template basic] [-Root personal] [-NoGit] [-Force]
  .\metra.ps1 apply <SourceFile> [-RelativePath path\in\project] [-Filter '*'] [-Root ...] [-Force]
  .\metra.ps1 workspace [-Months 6] [-ScanDepth 2] [-Preview]
  .\metra.ps1 workspace task status|install [HH:mm] [Auto|S4U|Interactive]|uninstall [-Confirm|-Preview]
      MetraWorkspaceRefresh: daily rewrite of Metra.code-workspace (recent commits first).
  .\metra.ps1 audit [-Filter '*'] [-Name ProjA,ProjB] [-Root ...] [-DriftOnly] [-MetadataOnly] [-ScanDepth 4]
      -MetadataOnly: route registry metadata advisories only (skips recursive tree scan; never fails as drift).
  .\metra.ps1 snapshot [-ScanDepth 2] [-Quick] [-RefreshSelfDocumentation]
  .\metra.ps1 selfdoc
  .\metra.ps1 ops [-Quick] [-Full] [-Port 7380] [-NoBrowser] [-NoRefresh] [-Stop] [-Foreground] [-ForceLocal]
      Starts Ops + Ask as one background desk (terminal can close safely). -Stop stops both together.
      -Foreground blocks in this console (debug). Mode B refuses local Ops unless -ForceLocal.
  .\metra.ps1 host [-Port 7380] [-NoBrowser] [-NoRefresh] [-Quick] [-Stop] [-ForceLocal]
      User-session tray host so Metra stays alive without a console. Host starts Ops only (Ops owns Ask).
      Second launch opens the browser when the desk is already up. Mode B refuses unless -ForceLocal.
  .\metra.ps1 host task status|install|uninstall [-Confirm]
      MetraOpsDesk Scheduled Task for unattended Ops+Ask reach. install stores the HQ password in
      Task Scheduler/LSA only (never Metra files or the User environment).
  .\metra.ps1 chats [-Name ProjA,ProjB] [-Query 'terms'] [-Ticket 12345] [-Days 90] [-Limit 10] [-IncludeMetra]
  .\metra.ps1 roots
  .\metra.ps1 root audit
  .\metra.ps1 keys status|set -Root work|personal|claude|remove -Root <r> -Force
      set asks with a hidden prompt, checks the paste and asks again; Cursor calls use only the project's root key.
  .\metra.ps1 routing [-Name ProjA] [-Query 'terms'] [-SharedOnly] [-MissingOnly]
      With -Query: primary stop + Why here? (and Why not? when scores are close).
      With -Name: registry row(s) + Why here? for present named projects.
      With neither: full registry table (no Why Here dump).
  .\metra.ps1 routing events [-Last 20]
      Read-only tail of machine-local routing Observe events (never creates the sink).
  .\metra.ps1 routing edges
      List operator-accepted durable routing edges (machine-local graph.json).
  .\metra.ps1 routing edges candidates [-Last 200]
      Aggregate ambiguous telemetry into stem/cue/primary/runner-up counts (Observe-only).
  .\metra.ps1 routing edges propose [-Last 200] [-MinCount 2]
      Propose durable edges from ambiguous misroutes (writes proposals.json only).
  .\metra.ps1 routing edges review [-Status pending|affirmed|rejected|all]
      List routing edge proposals awaiting or past operator review.
  .\metra.ps1 routing edges accept -Stem IWUDATA -CueClass ops -Target IWUDATA-Automation [-Note '…']
  .\metra.ps1 routing edges affirm -Id p_IWUDATA_ops_iwudata_automation [-Note '…']
  .\metra.ps1 routing edges reject -Id p_IWUDATA_ops_iwudata_automation [-Note '…']
  .\metra.ps1 routing edges remove -Id e_IWUDATA_ops_iwudata_automation
  .\metra.ps1 export-profile -Path <dir-or-zip> [-Force]
  .\metra.ps1 import-profile -Path <dir-or-zip> [-Preview] [-Force]
  .\metra.ps1 ctx [-Query 'terms'] [-Path <file|->] [-Format markdown|json] [-Limit 25]
  .\metra.ps1 setup [-Profile <dir-or-zip>] [-Force] [-Preview] [-Quiet] [-Role Hq|Satellite|Standalone] [-OpsBaseUrl https://...] [-SyncToken ...] [-PreferFriendly|-NoPreferFriendly] [-BindTailscale] [-AcceptAsk] [-Advanced] [-Months 6] [-ScanDepth 2]
      First-run / refresh. Role picks HQ, Satellite, or Standalone; -Quiet skips prompts (installer path).
      Installer passes PreferFriendly / BindTailscale / AcceptAsk / SyncToken. -Advanced keeps interactive local Ops knobs.
  .\metra.ps1 unblock [-Preview]
      Clear mark-of-the-web from checkout script files (ZIP / OneDrive / email). Supports -Preview.
  .\metra.ps1 tailscale campus-hosts [-Preview] [-Force]
      Campus DNS-filter: pin Tailscale login/controlplane hosts past DNSFilter MITM (elevation required).
      Use -Force in elevated Windows PowerShell (Start menu), not VS Code integrated terminal.
  .\metra.ps1 satellite connect -OpsBaseUrl https://<hq>.ts.net [-SyncToken ...] [-Force] [-Preview]
  .\metra.ps1 satellite repair-roots [-Preview]
      Satellite onboarding: HTTPS HQ check, Satellite role, profile sync (merge Mac roots), repair template.
  .\metra.ps1 desk status|send|push|pull|sync|inbox|open
      Jumpbox <-> satellite message drop (SSH/SCP). audience=operator|agent; -Agent for Cursor handoffs.
  .\metra.ps1 profile show|note|promote|forget|render|gc
  .\metra.ps1 profile sync [-WhatIf] [-Force] [-OpsBaseUrl https://...] [-SyncToken ...]
  .\metra.ps1 profile status [-OpsBaseUrl https://...] [-SyncToken ...]
      Satellite freshness vs HQ: Current / Behind / Unknown (no import).
  .\metra.ps1 profile pair [-OpsBaseUrl https://...] [-Force]
      Tailscale identity pair with HQ (mints device token). Primary Satellite happy path.
  .\metra.ps1 profile devices
  .\metra.ps1 profile revoke-device <deviceId>
      HQ: list / revoke paired devices (local Ops host).
  .\metra.ps1 profile issue-sync-token [-Force]
      Break-glass Profile Sync bearer (optional). Prefer profile pair / Tailscale identity.
  .\metra.ps1 decisions show|note|promote|forget|search|get|supersede|gc|review|harvest|seed
      Decision Registry / Operational Why Memory (candidates -> promote; review = hygiene visibility).
  .\metra.ps1 future validate
      Check docs/future.local.yaml. Fails on duplicate ids, bad status, a fourth now, a missing program child, or an unresolved plan ref.
  .\metra.ps1 future reconcile
      After validate succeeds, print warnings and exit 0. Writes nothing.
  .\metra.ps1 future render [-Check]
      Write Parked, the index, and the canvas data region from docs/future.local.yaml.
      -Check compares those files to a fresh render and writes nothing. A bad model or marker pair writes nothing.
  .\metra.ps1 ask log|sessions|get|recall [-Local] [-OpsBaseUrl https://...]
      Session Journal. Mode B (remote OpsBaseUrl) queries HQ; -Local reads the local journal file.
      Session Journal (recent Ask conversations - continuity window, not permanent memory).
      get <sessionId> resumes/reads one session; recall "<query>" searches prompts/answers.
  .\metra.ps1 ask engine show|set|restart|recommend|menu
      restart [-SidecarOnly] recycles Ask only when -SidecarOnly; default may recycle Ops desk when up.
  .\metra.ps1 ask key status|set work|personal|clear
      Legacy: set opens the keys set prompt; clear removes the unused User CURSOR_API_KEY.
  .\metra.ps1 ask recommend|accept [-RuntimeOnly] [-SkipInstall] [-WhatIf]
      Ask engine: Ollama recommended path; Cursor premium; enterprise when configured.
  .\metra.ps1 capture list|get|note|dismiss|promote|from-ask
      Capture Inbox (thin portfolio intake; promote on affirm - never auto).
  .\metra.ps1 memory worker|queue|nudge|summary
      Detached memory worker drains ops\memory-queue.jsonl (Ask summaries + project briefs).
  .\metra.ps1 brief show|note|correct|pin|rebuild|refresh|close|catch-up
      MDR structured project brief (items.json authoritative; brief.md render-only).
      summary <sessionId> reads ops\ask-summary cache. Kill switch: ask.continuity.modelSummary.enabled.
  .\metra.ps1 narrative packs|start|status|moves|move|narrate|end|list|expire|forget|lifecycle|compile
      Narrative Engine (Ink packs; state-first; Ask narrates only).
  .\metra.ps1 coverage
      Knowledge coverage visibility (AGENTS / serves / decisions / uncovered) - counts and gap lists, not a score.
  .\metra.ps1 inspect [-Name Metra] [-Base <rev>] [-WhatIf]
  .\metra.ps1 inspect loop [-Name Metra] [-Base <rev>] [-Reset] [-RunAll] [-MaxLoops <n>] [-WhatIf]
  .\metra.ps1 inspect prepare-code [-Name Metra] [-Reset] [-Base <rev>]
      Alias: inspect prepare-bing (deprecated).
  .\metra.ps1 bite start -Name Metra -Bite <id> [-Repos ...]
  .\metra.ps1 bite commit -Name Metra -Message "wip message"
  .\metra.ps1 bite pack -Name Metra
  .\metra.ps1 bite ship -Name Metra
  .\metra.ps1 bite status -Name Metra
  .\metra.ps1 inspect pre-commit [-Name Metra]
  .\metra.ps1 inspect gate affirm|status [-Name Metra]
  .\metra.ps1 inspect review import|status [-Name Metra] [-Clipboard] [-Text <markdown>] [-Path <review.md>]
  .\metra.ps1 inspect copilot [diff] -Name <Project> [-Hold] [-NoImport] [-CheckOnly] [-CopilotProject <name>] [-MaxSourceFiles <n>]
  .\metra.ps1 inspect copilot plan [-Latest] [-Path <file>] [<fragment>] -Name <Project> [-Hold] [-CheckOnly] [-NewChat]
  .\metra.ps1 inspect copilot login|status [-Name <Project>]
      inspect copilot: plan-reviewer adapter - send the current pack (or a plan) to the configured plan
      backend in a headed browser and import the hash-bound reply. Round 2 attaches only source files the
      reviewer asks for. Never affirms the gate. Alias: inspect submit. -Hold keeps the window open until
      you close it. When the plan adapter fails (refused, sign-in, timeout, driver error, project missing)
      and boodlebox.autoFallback is on, the same review runs once on the code-reviewer adapter
      (boodlebox.reviewBot).
  .\metra.ps1 inspect boodle [diff] -Name <Project> [-Bot @handle] [-NoImport] [-CheckOnly] [-MaxSourceFiles <n>]
  .\metra.ps1 inspect boodle plan [-Latest] [-Path <file>] [<fragment>] -Name <Project> [-Bot @handle] [-CheckOnly]
  .\metra.ps1 inspect boodle login|status|snapshot|session start|stop|status [-Name <Project>]
  .\metra.ps1 inspect boodle step read-reply -Attempt <id> | abandon -Attempt <id>
  .\metra.ps1 inspect cursor -Name <Project> [-Base <ref>] [-Head <ref>] [-IncludeWorkingTree] [-Model <model>] [-BuilderModel <model>] [-ExplicitChoice -ChoiceReason <text>] [-Plan <file>] [-Cases <file>] [-TimeoutSec <n>] [-KeepExport]
  .\metra.ps1 inspect status
      inspect cursor: default code-reviewer adapter - read-only Cursor CLI review on a clean export.
      inspect status: every project, its resolved code reviewer, exception reason, and blockers.
      inspect boodle: named code-reviewer adapter (also plan-adapter fallback). Same pack,
      form, and import; recorded with the bot handle. Outbound checks: never-send list, secrets scrub,
      personal-data check. After a verified diff import, best-effort deletes that disposable chat (opt out:
      METRA_BOODLE_DELETE_AFTER_IMPORT=0). Plan / research / media chats are retained.
  .\metra.ps1 research "<question>" [-Bot @perplexity] [-Project <name>] [-File <context>] [-CrossCheck @tavily-web] [-Check|-CheckOnly]
      BoodleBox research lane: web-grounded answer with citation-to-URL mapping. Writes docs/research/ (or
      runtime/research/). Zero sources still saves the file (NO_SOURCES). -CrossCheck with sources (and no
      DISAGREEMENT) marks the lane ready. -Project is optional for research (-Name also accepted).
  .\metra.ps1 media image "<prompt>" -Project <name> [-Bot @nano-banana-pro] [-Ref <image>] [-Count 1-4] [-AllowScreenshot] [-Check|-CheckOnly]
      BoodleBox media lane: generate images into <project>/assets/generated/ with sidecar JSON. -Project is required.
      Downloads are allowlisted (boodlebox.mediaOrigins), validated, and staged before write.
  .\metra.ps1 cursor-build <Project> <id> [-WhatIf|-Check] [-Force] [-Path <brief>] [--probe] [--key personal|work] [--model M]
      Headless Cursor agent build in a detached worktree (tools/cursor-build). Key from
      tools/cursor-build/key-map.local.conf (personal vs work). -WhatIf/-Check = --dry-run.
      Pass --probe as a Rest token (not a top-level -Probe switch). See tools/cursor-build/README.md.
  .\metra.ps1 inspect hooks install
  .\metra.ps1 inspect plan [-Latest] [-Path <file>] [<filename-fragment>] -Name <Project> [-WhatIf]
  .\metra.ps1 inspect pack [plan] [-WhatIf]
  .\metra.ps1 inspect pack-only [-Name <Project>] [-Base <rev>] [-ForceInclude path ...] [-AllowStale] [-WhatIf]
      Refuses when the last diff assess no longer matches the tree; -AllowStale writes a STALE pack with no contentHash.
  .\metra.ps1 inspect pack-only agents -Name <Project> [-Base <rev>] [-WhatIf]
  .\metra.ps1 inspect pack-only plan [-Latest] [-Path <file>] [<fragment>] -Name <Project> [-WhatIf]
      pack-only: external review lane without Ask engine (scrubbed diff/plan + preamble).
      -ForceInclude: pin path(s) ahead of the MaxFiles contest (comma-separated or repeated).
      inspect pack: requires a prior inspect run; includes assessed findings.
      inspect loop: goal-based review session (Critical/High/Medium/Low counts; stops at goal, convergence, or MaxLoops=5).
      inspect prepare-code: agent loop (-RunAll) + auto pack when session completes; re-run after fixes.
      inspect pre-commit: git hook - refresh prepare-code/pack; blocks only on missing inspect gate affirm.
      Local AI-assisted inspection of git diffs or Cursor plans (Ask/Ollama). Recommend-only.
  .\metra.ps1 azdo status|repos|get|gaps|tree|search|ideas
      Read-only Azure DevOps remote evidence (PAT: METRA_AZDO_PAT or %LOCALAPPDATA%/Metra/azdo.local.json). gaps maps AzDO vs registry/disk.
  .\metra.ps1 station check|status|install|update [id] [-WorkRoot <path>]
      Station Updates discovery and install/update (TicketTracker / Codex Azure Artifacts feed).
  .\metra.ps1 atlas <Atlas.ps1 args...>
      Passthrough to sibling Atlas knowledge bus (plans/docs sync). Example: .\metra.ps1 atlas search biblequiz
  .\metra.ps1 loom status|triage|enqueue|run|review|loop|daily|migrate
      Governed plan execution queue (code daily / accept).
  .\metra.ps1 yarn status|scan|backlog|daily|synthesize|pack|reconcile|pending|plan-board
      L1.5 intake: ranked backlog, template synth, pack freshness (approval in A3).
  .\metra.ps1 porter refresh|publish|prep|handoff ...
      Porter pack: refresh mirrors, stage tracked pack files, handoff state, Pulse Inspect prep.
  .\metra.ps1 plan-board sync|sync -DryRun|status|inventory|inventory apply -Confirm
      Notion Plan Board projection catch-up + inventory pack (Yarn/Loom remain authoritative; fail-open).
  .\metra.ps1 verify
  .\metra.ps1 security-audit [-Path <repo>] [-Force]

Roots:
  Projects can live in more than one folder (see roots in metra.config.json).
  A name found in two roots resolves to the earlier root; the later copy is ignored.

Registries:
  projects.json              shared with coworkers (git)
  projects.local.json        machine-private, never committed
  <root>/projects.*.json     travels with that root (registryFile in metra.config.json)

Operator profile:
  profiles/sample/           anonymized pack to import on a new machine
  export-profile             pack local config / registry / overlays / learned contract
  import-profile             restore a pack (refuse overwrite unless -Force)
  profile                    OCC (note/promote/show) + working-notes (profile notes show|add|observe|moment|reset); familiarity retired
  decisions                  Decision Registry (operational why-we-chose; gitignored ledger)

Examples:
  .\metra.ps1 list -GitOnly
  .\metra.ps1 list -Root personal
  .\metra.ps1 status -Filter 'Colleague*'
  .\metra.ps1 run 'git remote -v' -GitOnly
  .\metra.ps1 new ReportingOps -Description 'Ops scripts for reporting'
  .\metra.ps1 new SermonNotes -Root personal
  .\metra.ps1 apply .\shared\.gitignore -RelativePath .gitignore -Filter 'Ticket*'
  .\metra.ps1 workspace
  .\metra.ps1 workspace -Months 3 -Preview
  .\metra.ps1 audit -Name Solarwinds,TicketTracker
  .\metra.ps1 audit -DriftOnly
  .\metra.ps1 audit -MetadataOnly
  .\metra.ps1 routing -MissingOnly
  .\metra.ps1 routing -SharedOnly
  .\metra.ps1 snapshot
  .\metra.ps1 chats -Name Solarwinds -Query 'disk alert'
  .\metra.ps1 chats -Name TicketTracker,Solarwinds -Ticket 12345 -IncludeMetra
  .\metra.ps1 import-profile -Path .\profiles\sample -Preview
  .\metra.ps1 import-profile -Path .\profiles\sample -Force
  .\metra.ps1 export-profile -Path `$env:TEMP\my-metra-profile.zip
  .\metra.ps1 profile note 'Prefer terse verdicts before detail.'
  .\metra.ps1 profile promote 'Prefer terse verdicts before detail.'
  .\metra.ps1 profile show
  .\metra.ps1 profile notes show
  .\metra.ps1 profile notes add stated 'Prefer terse verdicts before detail.'
  .\metra.ps1 profile notes observe 'parks threads' -Evidence 'resumed after a gap'
  .\metra.ps1 profile notes moment 'Called the dial a costume'
  .\metra.ps1 decisions search 'automation-host'
  .\metra.ps1 decisions harvest -Preview
  .\metra.ps1 ctx
  .\metra.ps1 ctx -Query 'ticket disk'
  .\metra.ps1 ctx -Format json -Path `$env:TEMP\metra-ctx.json
  .\metra.ps1 setup
  .\metra.ps1 watch tickets [-Draft] [-SkipSync]
      Ticket-first watch intake: sync/list open+watched -> Attention observations.
      Default: Attention only (no iSupport writes). -Draft forces TT analyze (local draft). Opt-in autoAnalyze in %LOCALAPPDATA%/Metra/ticket-watch.local.json analyzes Added/Refreshed only. Opt-in evidenceRouter appends Next evidence (or Ready for recommendation) after analyze - never iSupport recommend.
  .\metra.ps1 watch recommend <id> [-Preview] [-Confirm] [-Force]
      M3: Preview writes local recommend-draft. Confirm writes Affirm A store-as-review via TT recommend (supersedes Metra AI Recommendation). Gates on E1 recommendable unless -Force. Never resolve/close. autoStoreRecommend stays false.
  .\metra.ps1 setup -Profile .\profiles\sample -Force
  .\metra.ps1 setup -Preview
  .\metra.ps1 unblock
  .\metra.ps1 unblock -Preview
  .\metra.ps1 tailscale campus-hosts -Preview
  .\metra.ps1 tailscale campus-hosts
  pwsh -NoProfile -File .\metra.ps1 satellite connect -OpsBaseUrl https://jumpbox.hq.example.ts.net
  .\metra.ps1 verify
"@ | Write-Host
}

if (-not [string]::IsNullOrWhiteSpace($Project) -and $Command -notin @('research', 'media', 'cursor-build')) {
    throw "-Project is only valid with research, media, or cursor-build (other commands use -Name). Got Command=$Command."
}

switch ($Command) {
    'help' { Show-Help }

    'list' {
        $projects = Get-MetraProject -Filter $Filter -Root $Root -GitOnly:$GitOnly
        $projects |
            Select-Object Name, Root, IsGit, Path |
            Format-Table -AutoSize
        Write-Host ("{0} project(s) across {1} root(s)" -f $projects.Count, @($projects.Root | Sort-Object -Unique).Count)
    }

    'roots' {
        $roots = @(Get-MetraProjectRoot -IncludeMissing)
        $roots |
            Select-Object Name, Primary, Exists, Optional, Audit, ScanDepth, RegistryFile, Path |
            Format-Table -AutoSize
        $missing = @($roots | Where-Object { -not $_.Exists })
        if ($missing.Count -gt 0) {
            Write-Host ("Not present on this machine: {0}" -f (($missing.Name) -join ', ')) -ForegroundColor Yellow
        }
    }

    'paths' {
        $sub = 'show'
        if ($Rest -and $Rest.Count -gt 0) { $sub = [string]$Rest[0] }
        switch ($sub.ToLowerInvariant()) {
            'show' {
                $cfg = Get-MetraPathsLocal
                $resolved = $null
                $resolveError = $null
                try { $resolved = Get-MetraShareRoot } catch { $resolveError = $_.Exception.Message }
                [PSCustomObject]@{
                    pathsLocalPath    = $cfg.path
                    pathsLocalExists  = [bool]$cfg.exists
                    shareRootTemplate = [string]$cfg.shareRootTemplate
                    shareRootOverride = [string]$cfg.shareRoot
                    shareRoot         = $resolved
                    resolveError      = $resolveError
                    oneDriveEnv       = [Environment]::GetEnvironmentVariable('OneDrive')
                    userProfileEnv    = [Environment]::GetEnvironmentVariable('USERPROFILE')
                } | Format-List
            }
            'init' {
                $template = $null
                $absolute = $null
                if (-not [string]::IsNullOrWhiteSpace($Path)) {
                    # -Path as absolute share root override, or keep template via example default
                    if ($Path -match '%') { $template = $Path }
                    else { $absolute = $Path }
                }
                $initArgs = @{ Force = $Force }
                if ($template) { $initArgs.ShareRootTemplate = $template }
                if ($absolute) { $initArgs.ShareRoot = $absolute }
                $result = Initialize-MetraShareLayout @initArgs
                if (-not $Quiet) {
                    $result | Format-List
                    Write-Host ("Share root: {0}" -f $result.shareRoot) -ForegroundColor Green
                }
                else {
                    Write-Output $result.shareRoot
                }
            }
            'project' {
                if (-not $Rest -or $Rest.Count -lt 2 -or [string]::IsNullOrWhiteSpace([string]$Rest[1])) {
                    throw "paths project requires a project name. Example: .\metra.ps1 paths project TicketTracker"
                }
                $proj = [string]$Rest[1]
                $dir = Get-MetraShareProjectPath -Project $proj
                if ($Quiet) {
                    Write-Output $dir
                }
                else {
                    Write-Host $dir
                }
            }
            'open' {
                $root = Get-MetraShareRoot
                if (-not (Test-Path -LiteralPath $root)) {
                    throw "Share root missing. Run: .\metra.ps1 paths init"
                }
                Start-Process explorer.exe -ArgumentList $root | Out-Null
                Write-Host $root
            }
            default {
                throw "Unknown paths subcommand '$sub'. Use: show | init | project <Name> | open"
            }
        }
    }

    'export' {
        $kind = 'docx'
        if ($Rest -and $Rest.Count -gt 0) { $kind = [string]$Rest[0] }
        switch ($kind.ToLowerInvariant()) {
            'docx' {
                $mdPath = $Path
                if ([string]::IsNullOrWhiteSpace($mdPath) -and $Rest -and $Rest.Count -gt 1) {
                    $mdPath = [string]$Rest[1]
                }
                if ([string]::IsNullOrWhiteSpace($mdPath)) {
                    throw "export docx requires a markdown path. Example: .\metra.ps1 export docx ..\TicketTracker\docs\Ticket-Lifecycle-Metra.md -Share -Name TicketTracker"
                }
                $tool = Join-Path $PSScriptRoot 'tools\Export-MarkdownDocx.ps1'
                if (-not (Test-Path -LiteralPath $tool)) {
                    throw "Export tool missing: $tool"
                }
                $exportArgs = @{ Path = $mdPath }
                if ($Share) { $exportArgs.Share = $true }
                if (-not [string]::IsNullOrWhiteSpace($Name) -and @($Name).Count -ge 1 -and $Name[0]) {
                    $exportArgs.Project = [string]$Name[0]
                }
                elseif (-not [string]::IsNullOrWhiteSpace($RelativePath)) {
                    # allow -RelativePath as alternate project label if someone prefers
                    $exportArgs.Project = $RelativePath
                }
                & $tool @exportArgs
            }
            default {
                throw "Unknown export kind '$kind'. Use: export docx <path.md> [-Share] [-Name <Project>]"
            }
        }
    }

    'routing' {
        # Why Here helpers stay private; Show-MetraRoutingCli is a thin compatibility export for the CLI.
        if ($Rest -and $Rest.Count -gt 0 -and [string]$Rest[0] -eq 'events') {
            $n = if ($Last -ge 1) { $Last } else { 20 }
            Show-MetraRoutingEventsCli -Last $n
        }
        elseif ($Rest -and $Rest.Count -gt 0 -and [string]$Rest[0] -eq 'edges') {
            $edgeRest = if ($Rest.Count -gt 1) { @($Rest[1..($Rest.Count - 1)]) } else { @() }
            $n = if ($Last -ge 1) { $Last } else { 200 }
            $min = if ($MinCount -ge 1) { $MinCount } else { 2 }
            $reviewStatus = if ([string]::IsNullOrWhiteSpace($Status)) { 'pending' } else { $Status.Trim().ToLowerInvariant() }
            Show-MetraRoutingEdgesCli -SubCommand $edgeRest -Last $n -MinCount $min -Status $reviewStatus -Stem $Stem -CueClass $CueClass -Target $Target -Via $Via -Note $Note -Id $Id
        }
        else {
            Show-MetraRoutingCli -Query $Query -Name $Name -SharedOnly:$SharedOnly -MissingOnly:$MissingOnly
        }
    }

    'status' {
        Get-MetraProjectStatus -Filter $Filter -Name $Name -Root $Root | Out-Null
    }

    'pull' {
        Update-MetraProject -Filter $Filter -Name $Name -Root $Root | Out-Null
    }

    'fetch' {
        Update-MetraProject -Filter $Filter -Name $Name -Root $Root -FetchOnly | Out-Null
    }

    'run' {
        if (-not $Rest -or $Rest.Count -eq 0) {
            throw "run requires a command. Example: .\metra.ps1 run 'git status -sb'"
        }
        $cmdText = ($Rest -join ' ').Trim()
        # Allow callers to pass -- then the command
        if ($cmdText.StartsWith('-- ')) { $cmdText = $cmdText.Substring(3) }
        Invoke-MetraProjectCommand -Command $cmdText -Filter $Filter -Name $Name -Root $Root -GitOnly:$GitOnly -ContinueOnError:$ContinueOnError |
            Out-Null
    }

    'new' {
        $projectName = $null
        if ($Rest -and $Rest.Count -gt 0) { $projectName = $Rest[0] }
        if (-not $projectName) {
            throw "new requires a project name. Example: .\metra.ps1 new MyProject"
        }
        $newParams = @{
            Name        = $projectName
            Description = $Description
            Template    = $Template
        }
        if ($Root -and $Root.Count -gt 0) { $newParams.Root = $Root[0] }
        if ($NoGit) { $newParams.NoGit = $true }
        if ($Force) { $newParams.Force = $true }
        New-MetraProject @newParams | Format-List
    }

    'apply' {
        if (-not $Rest -or $Rest.Count -eq 0) {
            throw "apply requires a source file. Example: .\metra.ps1 apply .\shared\.editorconfig"
        }
        $source = $Rest[0]
        $applyParams = @{
            Source = $source
            Filter = $Filter
        }
        if ($RelativePath) { $applyParams.RelativePath = $RelativePath }
        if ($Name) { $applyParams.Name = $Name }
        if ($Root) { $applyParams.Root = $Root }
        if ($Force) { $applyParams.Force = $true }
        Copy-MetraProjectFile @applyParams
    }

    'workspace' {
        if ($Rest -and $Rest.Count -gt 0 -and [string]$Rest[0] -eq 'task') {
            $taskSub = if ($Rest.Count -gt 1) { [string]$Rest[1] } else { 'status' }
            switch ($taskSub.ToLowerInvariant()) {
                'status' {
                    Get-MetraWorkspaceTaskStatus | Format-List
                    return
                }
                'install' {
                    # -Preview is Metra's usual dry-run switch; -WhatIf means the same here.
                    $taskPreview = [bool]$WhatIf -or [bool]$Preview
                    if (-not $Confirm -and -not $taskPreview) {
                        throw 'workspace task install requires -Confirm (registers daily MetraWorkspaceRefresh for this user; no password stored). Add -Preview to see what it would do.'
                    }
                    $taskParams = @{ Force = $true; Confirm = $false }
                    if ($taskPreview) { $taskParams.WhatIf = $true }
                    # Optional time and logon type, in either order; duplicates and unknown values are errors.
                    $taskArgs = ConvertFrom-MetraWorkspaceTaskInstallArgs -Arguments @($Rest | Select-Object -Skip 2 | ForEach-Object { [string]$_ })
                    foreach ($key in $taskArgs.Keys) { $taskParams[$key] = $taskArgs[$key] }
                    Install-MetraWorkspaceTask @taskParams | Format-List
                    return
                }
                'uninstall' {
                    $taskPreview = [bool]$WhatIf -or [bool]$Preview
                    if (-not $Confirm -and -not $taskPreview) {
                        throw 'workspace task uninstall requires -Confirm. Add -Preview to see what it would do.'
                    }
                    $taskParams = @{ Confirm = $false }
                    if ($taskPreview) { $taskParams.WhatIf = $true }
                    Uninstall-MetraWorkspaceTask @taskParams | Format-List
                    return
                }
                default {
                    throw "workspace task: unknown subcommand '$taskSub'. Use status|install [HH:mm] [Auto|S4U|Interactive]|uninstall."
                }
            }
        }
        $params = @{}
        if ($Preview) { $params.WhatIfPreview = $true }
        if ($WhatIf) { $params.WhatIf = $true }
        if ($Months -ge 1) { $params.Months = $Months }
        if ($ScanDepth -ge 1) { $params.ScanDepth = $ScanDepth }
        Update-MetraWorkspace @params | Format-List
    }

    'audit' {
        if ($DriftOnly -and $MetadataOnly) {
            throw 'audit: -DriftOnly and -MetadataOnly are mutually exclusive.'
        }
        $params = @{
            Filter = $Filter
        }
        # Only splat mode switches when true - false switch keys break exclusive parameter sets.
        if ($DriftOnly) { $params.DriftOnly = $true }
        if ($MetadataOnly) { $params.MetadataOnly = $true }
        if ($Name) { $params.Name = $Name }
        if ($Root) { $params.Root = $Root }
        if ($ScanDepth -ge 0) { $params.ScanDepth = $ScanDepth }
        $result = Test-MetraProjectContext @params | Select-Object -Last 1
        Write-Host ""
        if ($MetadataOnly) {
            Write-Host ("Route metadata advisories: {0} (not drift)" -f $result.MetadataCount)
        }
        else {
            $driftProjects = if ($null -ne $result.DriftProjects) { [int]$result.DriftProjects } else { [int]$result.DriftCount }
            $driftFindings = if ($null -ne $result.DriftFindings) { [int]$result.DriftFindings } else { [int]$result.DriftCount }
            Write-Host ("Audited {0} project(s); drift projects: {1}; drift findings: {2}; route metadata advisories: {3}" -f $result.ProjectCount, $driftProjects, $driftFindings, $result.MetadataCount)
        }
    }

    'snapshot' {
        $params = @{}
        if ($Quick) { $params.Quick = $true }
        if ($RefreshSelfDocumentation) { $params.RefreshSelfDocumentation = $true }
        if ($WhatIf) { $params.WhatIf = $true }
        if ($ScanDepth -ge 1) { $params.ScanDepth = $ScanDepth }
        Export-MetraSnapshot @params | Format-List
    }

    'selfdoc' {
        Update-MetraSelfDocumentation | Format-List
    }

    'ops' {
        if ($Full -and $Quick) {
            throw 'ops: -Full and -Quick cannot both be specified.'
        }
        if ($Port -le 0) {
            $Port = [int](Resolve-MetraOpsDeskBinding).Port
        }
        if ($Stop) {
            Stop-MetraOpsDesk -Port $Port
            return
        }
        $params = @{
            Port = $Port
        }
        if ($Quick) { $params.Quick = $true }
        if ($Full) { $params.Full = $true }
        if ($NoBrowser) { $params.NoBrowser = $true }
        if ($NoRefresh) { $params.NoRefresh = $true }
        if ($ForceLocal) { $params.ForceLocal = $true }
        if ($OpsBaseUrl) { $params.OpsBaseUrl = $OpsBaseUrl }
        if ($Foreground) {
            Start-MetraOpsServer @params
            return
        }
        Start-MetraOpsDesk @params
    }

    'host' {
        if ($Rest -and $Rest.Count -gt 0 -and [string]$Rest[0] -eq 'task') {
            $taskSub = if ($Rest.Count -gt 1) { [string]$Rest[1] } else { 'status' }
            switch ($taskSub.ToLowerInvariant()) {
                'status' {
                    Get-MetraOpsDeskTaskStatus
                    return
                }
                'install' {
                    if (-not $Confirm) {
                        throw 'host task install requires -Confirm (registers MetraOpsDesk; password goes to Task Scheduler/LSA only).'
                    }
                    Install-MetraOpsDeskTask -Confirm:$true
                    return
                }
                'uninstall' {
                    if (-not $Confirm) {
                        throw 'host task uninstall requires -Confirm.'
                    }
                    Uninstall-MetraOpsDeskTask -Confirm:$true
                    return
                }
                default {
                    throw "host task: unknown subcommand '$taskSub'. Use status|install|uninstall."
                }
            }
        }
        if ($Stop -and ($Quick -or $NoBrowser -or $NoRefresh -or $ForceLocal)) {
            throw 'host: -Stop cannot be combined with startup options.'
        }
        if ($Port -le 0) {
            $Port = [int](Resolve-MetraOpsDeskBinding).Port
        }
        if ($Port -lt 1 -or $Port -gt 65535) {
            throw ("host: resolved Ops port is invalid: {0}" -f $Port)
        }
        if ($Stop) {
            Stop-MetraOpsHost -Port $Port
            return
        }
        $params = @{ Port = $Port }
        if ($NoBrowser) { $params.NoBrowser = $true }
        if ($NoRefresh) { $params.NoRefresh = $true }
        if ($Quick) { $params.Quick = $true }
        if ($ForceLocal) { $params.ForceLocal = $true }
        if ($OpsBaseUrl) { $params.OpsBaseUrl = $OpsBaseUrl }
        Start-MetraOpsHost @params
    }

    'chats' {
        # Allow: .\metra.ps1 chats "disk alert" -Name Solarwinds
        $queryText = $Query
        if (-not $queryText -and $Rest -and $Rest.Count -gt 0 -and -not $Ticket) {
            $queryText = ($Rest -join ' ').Trim()
        }
        if ($queryText -and $Ticket) {
            throw 'chats: -Query and -Ticket are mutually exclusive.'
        }
        if (-not $Name -and -not $queryText -and -not $Ticket -and -not $IncludeMetra) {
            throw 'chats: specify -Name, -Query, -Ticket, or -IncludeMetra.'
        }
        $params = @{
            Days  = $Days
            Limit = $Limit
        }
        # Only splat switches when true - false switch keys can confuse exclusive parameter sets.
        if ($IncludeMetra) { $params.IncludeMetra = $true }
        if ($Cloud) { $params.Cloud = $true }
        if ($Name) { $params.Name = $Name }
        if ($queryText) { $params.Query = $queryText }
        if ($Ticket) { $params.Ticket = $Ticket }
        $rows = @(Get-MetraChat @params)
        if ($rows.Count -eq 0) {
            Write-Host 'No matching chats (try broader -Query, more -Days, or other -Name projects).' -ForegroundColor Yellow
        }
        else {
            $rows |
                Select-Object Project, Source, ChatId, Modified, MatchedTerms, Title, Snippet1, Cite |
                Format-List
            Write-Host ("{0} chat(s). Cite with [title](ChatId or URL); promote useful findings via TicketTracker note -Tags chat." -f $rows.Count)
        }
    }

    'export-profile' {
        $exportPath = $Path
        if (-not $exportPath -and $Rest -and $Rest.Count -gt 0) { $exportPath = $Rest[0] }
        if (-not $exportPath) {
            throw "export-profile requires -Path <dir-or-zip>. Example: .\metra.ps1 export-profile -Path `$env:TEMP\my-metra-profile.zip"
        }
        Export-MetraProfile -Path $exportPath -Force:$Force | Format-List
    }

    'import-profile' {
        $importPath = $Path
        if (-not $importPath -and $Rest -and $Rest.Count -gt 0) { $importPath = $Rest[0] }
        if (-not $importPath) {
            throw "import-profile requires -Path <dir-or-zip>. Example: .\metra.ps1 import-profile -Path .\profiles\sample -Preview"
        }
        Import-MetraProfile -Path $importPath -Preview:$Preview -Force:$Force | Format-List
    }

    'ctx' {
        $queryText = $Query
        if (-not $queryText -and $Rest -and $Rest.Count -gt 0) {
            $queryText = ($Rest -join ' ').Trim()
        }
        if ($AsString -and $Path -and $Path -ne '-') {
            throw "ctx: -AsString cannot be combined with a file -Path. Use -AsString alone, or -Path '-'."
        }
        $params = @{
            Format = $Format
        }
        if ($queryText) { $params.Query = $queryText }
        if ($AsString) {
            $params.AsString = $true
        }
        elseif ($Path) {
            $params.Path = $Path
        }
        # Default Limit for ctx is 25; metra.ps1 default Limit is 10 for chats.
        if (-not $PSBoundParameters.ContainsKey('Limit')) {
            $params.Limit = 25
        }
        else {
            $params.Limit = $Limit
        }
        if (Get-Command Request-MetraMemoryWorkerNudge -ErrorAction SilentlyContinue) {
            try { Request-MetraMemoryWorkerNudge | Out-Null } catch { }
        }
        Export-MetraContext @params | Format-List
    }

    'setup' {
        $profilePath = $Profile
        if (-not $profilePath -and $Path) { $profilePath = $Path }
        # Never treat leading-dash $Rest tokens as a profile path (PS 5.1 array-splat footgun).
        if (-not $profilePath -and $Rest -and $Rest.Count -gt 0 -and $Rest[0] -notlike '-*') {
            $profilePath = $Rest[0]
        }
        if ($PreferFriendly -and $NoPreferFriendly) {
            throw 'setup: -PreferFriendly and -NoPreferFriendly cannot both be specified.'
        }
        $params = @{}
        if ($Preview) { $params.Preview = $true }
        if ($Force) { $params.Force = $true }
        if ($Advanced) { $params.Advanced = $true }
        if ($Quiet) { $params.Quiet = $true }
        if ($PreferFriendly) { $params.PreferFriendly = $true }
        if ($NoPreferFriendly) { $params.NoPreferFriendly = $true }
        if ($BindTailscale) { $params.BindTailscale = $true }
        if ($AcceptAsk) { $params.AcceptAsk = $true }
        if ($WhatIf) { $params.WhatIf = $true }
        if ($profilePath) { $params.Profile = $profilePath }
        if ($Role) { $params.Role = $Role }
        if ($OpsBaseUrl) { $params.OpsBaseUrl = $OpsBaseUrl }
        if ($SyncToken) { $params.SyncToken = $SyncToken }
        if ($Months -ge 1) { $params.Months = $Months }
        if ($ScanDepth -ge 1) { $params.ScanDepth = $ScanDepth }
        $setupResult = Initialize-Metra @params
        if (-not $Quiet) {
            $setupResult | Format-List Preview, SeededConfig, MachineRole, SetupLogPath, Success
        }
    }

    'verify' {
        $report = Test-MetraInstallation -Detailed
        $report.Results |
            Select-Object Status, Category, Name, Detail |
            Format-Table -AutoSize
        $ver = if ($null -ne $report.VerifyVersion) { [int]$report.VerifyVersion } else { 0 }
        Write-Host ("VerifyVersion={0} PASS={1} WARN={2} FAIL={3}" -f $ver, $report.PassCount, $report.WarnCount, $report.FailCount)
        if (-not $report.Ok) {
            exit 1
        }
    }

    'security-audit' {
        $auditParams = @{
            FailOnFindings = [bool]$Force
            Quiet          = [bool]$Quiet
            Json           = ($Format -eq 'json')
        }
        if ($Path) { $auditParams.Path = $Path }
        if ($Rest -contains '-IncludeUntracked' -or $Rest -contains 'IncludeUntracked') {
            $auditParams.IncludeUntracked = $true
        }
        $audit = Show-MetraSecurityAuditCli @auditParams
        if ($Force) {
            $auditOk = $false
            if ($audit -is [string]) {
                try {
                    $auditOk = [bool](($audit | ConvertFrom-Json).Ok)
                } catch {
                    $auditOk = $false
                }
            } elseif ($null -ne $audit) {
                $auditOk = [bool]$audit.Ok
            }
            if (-not $auditOk) {
                exit 1
            }
        }
    }

    'unblock' {
        # Helper stays private; Show-MetraUnblockCli is a thin compatibility export for the CLI.
        Show-MetraUnblockCli -Preview:$Preview | Format-List Path, Preview, ScannedCount, BlockedDetected, FilesUnblocked, AlreadyClean, Failed
    }

    'tailscale' {
        $sub = 'help'
        if ($Rest -and $Rest.Count -gt 0) {
            $sub = [string]$Rest[0]
        }
        Show-MetraTailscaleCli -Subcommand $sub -Preview:$Preview -Force:$Force -Quiet:$Quiet |
            Format-List Ok, Preview, Changed, NeedsWrite, HostsPath, Error, DesiredLines, StaleLines
    }

    'satellite' {
        $sub = 'help'
        if ($Rest -and $Rest.Count -gt 0) {
            $sub = [string]$Rest[0]
        }
        $satParams = @{
            Subcommand = $sub
            Force      = [bool]$Force
            Preview    = [bool]$Preview
            Quiet      = [bool]$Quiet
        }
        if ($OpsBaseUrl) { $satParams.OpsBaseUrl = $OpsBaseUrl }
        if ($SyncToken) { $satParams.SyncToken = $SyncToken }
        if ($WhatIf) { $satParams.WhatIf = $true }
        Show-MetraSatelliteCli @satParams |
            Format-List Ok, Preview, OpsBaseUrl, Reachable, Sync, RootsRepair, PostSync, CampusPreview, Changed, Reason
    }

    'desk' {
        $sub = 'help'
        $subArgs = @()
        if ($Rest -and $Rest.Count -gt 0) {
            $sub = [string]$Rest[0]
            if ($Rest.Count -gt 1) {
                $subArgs = @($Rest[1..($Rest.Count - 1)])
            }
        }
        Invoke-MetraDeskBridgeCommand -Subcommand $sub -ArgsRest $subArgs | Format-List
    }

    'profile' {
        if (-not $Rest -or $Rest.Count -eq 0) {
            throw "profile requires a subcommand. Example: .\metra.ps1 profile show | profile status | profile sync | profile pair | profile devices | profile issue-sync-token"
        }
        $sub = $Rest[0]
        $subArgs = @()
        if ($Rest.Count -gt 1) {
            $subArgs = @($Rest[1..($Rest.Count - 1)])
        }
        switch ($sub.ToLowerInvariant()) {
            'status' {
                $statusParams = @{}
                if ($OpsBaseUrl) { $statusParams.OpsBaseUrl = $OpsBaseUrl }
                if ($SyncToken) { $statusParams.SyncToken = $SyncToken }
                if (-not $OpsBaseUrl -and $subArgs.Count -gt 0 -and $subArgs[0] -notlike '-*') {
                    $statusParams.OpsBaseUrl = $subArgs[0]
                }
                Get-MetraProfileSyncClientStatus @statusParams | Format-List
            }
            'sync' {
                $syncParams = @{}
                # Only splat true switches - false WhatIf keys confuse SupportsShouldProcess binding.
                if ($WhatIf) { $syncParams.WhatIf = $true }
                if ($Force) { $syncParams.Force = $true }
                if ($OpsBaseUrl) { $syncParams.OpsBaseUrl = $OpsBaseUrl }
                if ($SyncToken) { $syncParams.SyncToken = $SyncToken }
                # Allow trailing positional OpsBaseUrl for convenience.
                if (-not $OpsBaseUrl -and $subArgs.Count -gt 0 -and $subArgs[0] -notlike '-*') {
                    $syncParams.OpsBaseUrl = $subArgs[0]
                }
                Sync-MetraProfile @syncParams | Format-List
            }
            'pair' {
                $base = $OpsBaseUrl
                if (-not $base -and $subArgs.Count -gt 0 -and $subArgs[0] -notlike '-*') {
                    $base = $subArgs[0]
                }
                if ([string]::IsNullOrWhiteSpace($base)) {
                    $base = Get-MetraProfileOpsBaseUrlOrNull
                }
                if ([string]::IsNullOrWhiteSpace($base)) {
                    throw 'profile pair requires -OpsBaseUrl or opsBaseUrl in %LOCALAPPDATA%/Metra/profile-sync.local.json / metra.config.json.'
                }
                Invoke-MetraProfileClientPair -OpsBaseUrl $base | Format-List
            }
            'devices' {
                Get-MetraClientDeviceList -IncludeRevoked:$Force | Format-Table -AutoSize deviceId, label, login, node, lastSeenUtc, lastIp, active
            }
            'revoke-device' {
                $deviceId = ''
                if ($subArgs.Count -gt 0 -and $subArgs[0] -notlike '-*') {
                    $deviceId = [string]$subArgs[0]
                }
                if ([string]::IsNullOrWhiteSpace($deviceId)) {
                    throw 'profile revoke-device requires a deviceId. Example: .\metra.ps1 profile revoke-device <id>'
                }
                Revoke-MetraClientDeviceToken -DeviceId $deviceId | Format-List
            }
            'issue-sync-token' {
                $issued = Initialize-MetraProfileSyncToken -Rotate:$Force
                if ($issued.Token) {
                    Write-Host 'Break-glass profile sync token (prefer Tailscale pair; copy only if needed):' -ForegroundColor Yellow
                    Write-Host $issued.Token
                    Write-Host ''
                    Write-Host $issued.Message
                }
                else {
                    Write-Host $issued.Message
                    Write-Host 'Re-run with -Force to rotate and show a new plaintext token.'
                }
                $issued | Select-Object Created, HasToken, Header, Path, Message | Format-List
            }
            'familiarity' {
                # Retired 2026-11-12 - Cold/Warming/Familiar dial replaced by working-notes.
                $famSub = if ($subArgs.Count -gt 0) { [string]$subArgs[0] } else { 'show' }
                $famRest = @()
                if ($subArgs.Count -gt 1) {
                    $famRest = @($subArgs[1..($subArgs.Count - 1)])
                }
                Invoke-MetraDeskFamiliarityCommand -Subcommand $famSub -ArgsRest $famRest
            }
            'notes' {
                if ($subArgs.Count -eq 0) {
                    throw "profile notes requires show|add|observe|moment|reset. Example: .\metra.ps1 profile notes show"
                }
                $notesSub = [string]$subArgs[0]
                $notesRest = @()
                if ($subArgs.Count -gt 1) {
                    $notesRest = @($subArgs[1..($subArgs.Count - 1)])
                }
                # Root-bound -Force/-WhatIf/-Confirm/-Note are not in ArgsRest; forward for writers.
                if ($notesSub -ieq 'reset') {
                    if ($Force -and ($notesRest -notcontains '-Force')) { $notesRest += '-Force' }
                }
                if ($notesSub -match '^(?i)(reset|add|observe|moment)$') {
                    if ($WhatIf -and ($notesRest -notcontains '-WhatIf')) { $notesRest += '-WhatIf' }
                    if ($Confirm -and ($notesRest -notcontains '-Confirm')) { $notesRest += '-Confirm' }
                }
                if ($notesSub -ieq 'observe' -and -not [string]::IsNullOrWhiteSpace($Note)) {
                    $hasEvidence = $false
                    foreach ($a in $notesRest) {
                        if ($a -ieq '-Evidence' -or $a -ieq '-Note') { $hasEvidence = $true; break }
                    }
                    if (-not $hasEvidence) {
                        $notesRest += @('-Evidence', [string]$Note)
                    }
                }
                $notesResult = Invoke-MetraOperatorWorkingNotesCommand -Subcommand $notesSub -ArgsRest $notesRest
                switch ($notesSub.ToLowerInvariant()) {
                    'show' {
                        Write-Host ("Ledger:     {0}" -f $notesResult.LedgerPath)
                        Write-Host ("Exists:     {0}" -f $notesResult.LedgerExists)
                        if ($notesResult.LedgerCorrupt) {
                            Write-Host 'Corrupt:    True (run: profile notes reset -Force)'
                        }
                        if (($notesResult.PSObject.Properties.Name -contains 'DroppedRowCount') -and ([int]$notesResult.DroppedRowCount -gt 0)) {
                            Write-Host ("Dropped:    {0} blank/unusable row(s) - writes refused until fixed or reset" -f $notesResult.DroppedRowCount)
                        }
                        Write-Host ("Stated:     {0}" -f $notesResult.StatedCount)
                        Write-Host ("Observed:   {0} active / {1} total (decay {2}d)" -f $notesResult.ObservedActive, $notesResult.ObservedTotal, $notesResult.DecayDays)
                        Write-Host ("Moments:    {0}" -f $notesResult.MomentsCount)
                        Write-Host ("Prompt cap: {0} bytes" -f $notesResult.ContextCapBytes)
                        if ($notesResult.PSObject.Properties.Name -contains 'MaxRowsPerList') {
                            Write-Host ("Row cap:    {0} per list" -f $notesResult.MaxRowsPerList)
                        }
                        if ($notesResult.StatedCount -gt 0) {
                            Write-Host ''
                            Write-Host 'Stated:'
                            foreach ($row in @($notesResult.Stated)) {
                                $shown = Get-MetraOperatorWorkingNotesScrubbedText -Raw ([string]$row.text)
                                Write-Host ("  - {0}" -f $shown)
                            }
                        }
                        if ($notesResult.ObservedActive -gt 0) {
                            Write-Host ''
                            Write-Host 'Observed (active):'
                            foreach ($row in @($notesResult.ObservedActiveRows)) {
                                $pat = Get-MetraOperatorWorkingNotesScrubbedText -Raw ([string]$row.pattern)
                                Write-Host ("  - {0} (n={1})" -f $pat, $row.instanceCount)
                            }
                        }
                        if ($notesResult.MomentsCount -gt 0) {
                            Write-Host ''
                            Write-Host 'Moments:'
                            foreach ($row in @($notesResult.Moments)) {
                                $shown = Get-MetraOperatorWorkingNotesScrubbedText -Raw ([string]$row.text)
                                Write-Host ("  - {0}" -f $shown)
                            }
                        }
                    }
                    default {
                        $notesResult | Format-List
                    }
                }
            }
            default {
                $result = Invoke-MetraOperatorContractCommand -Subcommand $sub -ArgsRest $subArgs
                switch ($sub.ToLowerInvariant()) {
                    'show' {
                        Write-Host ("Ledger:  {0} (exists={1})" -f $result.LedgerPath, $result.LedgerExists)
                        Write-Host ("Learned: {0} (exists={1})" -f $result.LearnedPath, $result.LearnedExists)
                        Write-Host ("Confirmed {0}/{1}" -f $result.ConfirmedCount, $result.MaxConfirmed)
                        if ($result.ConfirmedCount -gt 0) {
                            Write-Host ''
                            Write-Host 'Confirmed guidelines:'
                            foreach ($g in @($result.ConfirmedGuidelines)) {
                                Write-Host ("  [{0}] {1}" -f $g.id, $g.text)
                            }
                        }
                        Write-Host ''
                        Write-Host ("Candidates: {0}" -f $result.CandidateCount)
                        foreach ($c in @($result.Candidates)) {
                            Write-Host ("  [{0}] (count={1}) {2}" -f $c.id, $c.count, $c.text)
                        }
                    }
                    default {
                        $result | Format-List
                    }
                }
            }
        }
    }

    'coverage' {
        # Helper stays private; Show-MetraKnowledgeCoverageCli is a thin compatibility export for the CLI.
        Show-MetraKnowledgeCoverageCli
    }

    'inspect' {
        # Helper stays private; Show-MetraInspectCli is a thin compatibility export for the CLI.
        try {
            $inspectParams = @{
                Rest = @($Rest)
            }
            if ($Name) { $inspectParams.Name = $Name }
            if ($Path) { $inspectParams.Path = $Path }
            if ($Base) { $inspectParams.Base = $Base }
            if ($WhatIf) { $inspectParams.WhatIf = $true }
            $null = Show-MetraInspectCli @inspectParams
        }
        catch {
            Write-Error $_
            exit 1
        }
    }

    'research' {
        try {
            $researchParams = @{
                Rest = @($Rest)
            }
            if ($Name) { $researchParams.Name = $Name }
            if (-not [string]::IsNullOrWhiteSpace($Project)) { $researchParams.Project = $Project }
            if ($Check) { $researchParams.CheckOnly = $true }
            if ($WhatIf) { $researchParams.WhatIf = $true }
            $result = Invoke-MetraBoodleResearchCli @researchParams
            if ($result) { $result | Format-List }
            if ($result -and [string]$result.status -eq 'NO_SOURCES') { exit 4 }
            if ($result -and [string]$result.status -notin @('RESEARCH_READY', 'CHECK_OK', 'WHATIF')) { exit 1 }
        }
        catch {
            Write-Error $_
            exit 1
        }
    }

    'media' {
        try {
            $mediaParams = @{
                Rest = @($Rest)
            }
            if ($Name) { $mediaParams.Name = $Name }
            if (-not [string]::IsNullOrWhiteSpace($Project)) { $mediaParams.Project = $Project }
            if ($Check) { $mediaParams.CheckOnly = $true }
            if ($WhatIf) { $mediaParams.WhatIf = $true }
            $result = Invoke-MetraBoodleMediaCli @mediaParams
            if ($result) { $result | Format-List }
            if ($result -and [string]$result.status -notin @('MEDIA_READY', 'CHECK_OK', 'WHATIF')) { exit 1 }
        }
        catch {
            Write-Error $_
            exit 1
        }
    }

    'cursor-build' {
        try {
            $buildParams = @{
                Rest = @($Rest)
            }
            if ($Name) { $buildParams.Name = ($Name | Select-Object -First 1) }
            if (-not [string]::IsNullOrWhiteSpace($Project)) { $buildParams.Project = $Project }
            if (-not [string]::IsNullOrWhiteSpace($Path)) { $buildParams.Path = $Path }
            if ($Force) { $buildParams.Force = $true }
            if ($Check) { $buildParams.CheckOnly = $true }
            if ($WhatIf) { $buildParams.WhatIf = $true }
            # -Probe is not a top-level switch; pass as Rest token or detect from Rest.
            if ($Rest -contains '-Probe' -or $Rest -contains '--probe') {
                $buildParams.Probe = $true
                $buildParams.Rest = @($Rest | Where-Object { $_ -notin @('-Probe', '--probe') })
            }
            $result = Invoke-MetraCursorBuildCli @buildParams
            if ($result) { $result | Format-List }
            if ($result -and -not [bool]$result.ok) { exit ([int]$result.exitCode) }
        }
        catch {
            Write-Error $_
            exit 1
        }
    }

    'decisions' {
        if (-not $Rest -or $Rest.Count -eq 0) {
            throw "decisions requires a subcommand. Example: .\metra.ps1 decisions show"
        }
        $sub = $Rest[0]
        $subArgs = @()
        if ($Rest.Count -gt 1) {
            $subArgs = @($Rest[1..($Rest.Count - 1)])
        }
        $result = Invoke-MetraDecisionRegistryCommand -Subcommand $sub -ArgsRest $subArgs -Name $Name -Preview:$Preview
        switch ($sub.ToLowerInvariant()) {
            'show' {
                Write-Host ("Ledger: {0} (exists={1})" -f $result.LedgerPath, $result.LedgerExists)
                Write-Host ("Confirmed {0}/{1} (superseded={2})" -f $result.ConfirmedCount, $result.MaxConfirmed, $result.SupersededCount)
                Write-Host ("Candidates: {0}" -f $result.CandidateCount)
                if ($result.ConfirmedCount -gt 0) {
                    Write-Host ''
                    Write-Host 'Active decisions:'
                    foreach ($d in @($result.Confirmed | Where-Object { $_.status -eq 'active' })) {
                        Write-Host ("  [{0}] {1} ({2}) conf={3}" -f $d.id, $d.title, $d.project, $d.confidence)
                    }
                }
                if ($result.CandidateCount -gt 0) {
                    Write-Host ''
                    Write-Host 'Candidates:'
                    foreach ($c in @($result.Candidates)) {
                        Write-Host ("  [{0}] {1} ({2})" -f $c.id, $c.title, $c.project)
                    }
                }
            }
            'review' {
                # Host output already written inside Invoke-MetraDecisionRegistryCommand.
            }
            'search' {
                $result |
                    Select-Object Score, Id, Project, Confidence, Title, Why |
                    Format-Table -AutoSize
            }
            'harvest' {
                Write-Host ("{0}: scanned={1} results={2}" -f $result.Action, $result.Scanned, $result.Count)
                @($result.Results) |
                    Select-Object Action, Project, Id, Title, Source |
                    Format-Table -AutoSize
            }
            default {
                $result | Format-List
            }
        }
    }

    'ask' {
        if (-not $Rest -or $Rest.Count -eq 0) {
            throw "ask requires a subcommand. Example: .\metra.ps1 ask sessions"
        }
        $sub = $Rest[0]
        $subArgs = @()
        if ($Rest.Count -gt 1) {
            $subArgs = @($Rest[1..($Rest.Count - 1)])
        }
        if ($sub -match '^(?i)(engine|key|recommend|accept|menu)$') {
            $askEngineParams = @{
                Subcommand = $sub
                ArgsRest   = $subArgs
            }
            if ($WhatIf) { $askEngineParams.WhatIf = $true }
            $result = Invoke-MetraAskEngineCommand @askEngineParams
            if ($sub -match '^(?i)(recommend|accept|menu)$' -or ($sub -match '^(?i)engine$' -and $subArgs.Count -gt 0 -and $subArgs[0] -match '^(?i)(recommend|menu)$')) {
                $result | Format-List
            }
            else {
                $result | Format-List
            }
        }
        else {
            $askParams = @{
                Subcommand = $sub
                ArgsRest   = $subArgs
                Local      = [bool]$Local
            }
            if ($OpsBaseUrl) { $askParams.OpsBaseUrl = $OpsBaseUrl }
            $result = Invoke-MetraAskLogCommand @askParams
            if ($sub -match '^(?i)(get|resume)$') {
                $result | Format-List
            }
            else {
                $result | Format-Table -AutoSize
            }
        }
    }

    'memory' {
        if (-not $Rest -or $Rest.Count -eq 0) {
            throw "memory requires a subcommand. Example: .\metra.ps1 memory worker"
        }
        $sub = $Rest[0]
        $subArgs = @()
        if ($Rest.Count -gt 1) {
            $subArgs = @($Rest[1..($Rest.Count - 1)])
        }
        $result = Invoke-MetraMemoryCommand -Subcommand $sub -ArgsRest $subArgs
        if ($sub -match '^(?i)(worker|nudge|summary)$') {
            $result | Format-List
        }
        else {
            $result | Format-Table -AutoSize
        }
    }

    'brief' {
        if (-not $Rest -or $Rest.Count -eq 0) {
            throw "brief requires a subcommand. Example: .\metra.ps1 brief show Metra"
        }
        $sub = $Rest[0]
        $subArgs = @()
        if ($Rest.Count -gt 1) {
            $subArgs = @($Rest[1..($Rest.Count - 1)])
        }
        $result = Invoke-MetraBriefCommand -Subcommand $sub -ArgsRest $subArgs
        if ($sub -match '^(?i)(show)$') {
            $result | Format-List project, root, updatedAt, staleness, openCount, itemCount, charCount, text, itemsPath
        }
        else {
            $result | Format-List
        }
    }

    'capture' {
        if (-not $Rest -or $Rest.Count -eq 0) {
            throw "capture requires a subcommand. Example: .\metra.ps1 capture list"
        }
        $sub = $Rest[0]
        $subArgs = @()
        if ($Rest.Count -gt 1) {
            $subArgs = @($Rest[1..($Rest.Count - 1)])
        }
        $result = Invoke-MetraCaptureCommand -Subcommand $sub -ArgsRest $subArgs
        $result | Format-List
    }

    'future' {
        if (-not $Rest -or $Rest.Count -eq 0) {
            throw "future requires validate, reconcile, or render. Example: .\metra.ps1 future validate"
        }
        $futurePath = $null
        if (-not [string]::IsNullOrWhiteSpace($Path)) {
            $futurePath = [string]$Path
        }
        else {
            for ($i = 1; $i -lt $Rest.Count; $i++) {
                if ($Rest[$i] -eq '-Path' -and ($i + 1) -lt $Rest.Count) {
                    $futurePath = [string]$Rest[$i + 1]
                }
            }
        }
        Invoke-MetraFutureCommand -Subcommand ([string]$Rest[0]) -Path $futurePath -Check:$Check -WhatIf:$WhatIf
    }

    'narrative' {
        if (-not $Rest -or $Rest.Count -eq 0) {
            throw "narrative requires a subcommand. Example: .\metra.ps1 narrative packs"
        }
        $sub = $Rest[0]
        $subArgs = @()
        if ($Rest.Count -gt 1) {
            $subArgs = @($Rest[1..($Rest.Count - 1)])
        }
        if ($WhatIf -and $sub -eq 'expire' -and ($subArgs -notcontains '-WhatIf')) {
            $subArgs = @($subArgs + '-WhatIf')
        }
        $result = Invoke-MetraNarrativeCommand -Subcommand $sub -ArgsRest $subArgs
        if ($sub -in @('packs', 'list', 'moves')) {
            $result | Format-Table -AutoSize
        }
        else {
            $result | Format-List
        }
    }

    'watch' {
        $target = 'tickets'
        if ($Rest -and $Rest.Count -gt 0) { $target = [string]$Rest[0] }
        switch ($target.ToLowerInvariant()) {
            'tickets' {
                Invoke-MetraTicketWatchScan -Draft:$Draft -SkipSync:$SkipSync | Out-Null
            }
            'recommend' {
                if (-not $Rest -or $Rest.Count -lt 2 -or -not $Rest[1]) {
                    throw "watch recommend requires a ticket id. Example: .\metra.ps1 watch recommend 1035020 -Preview"
                }
                $recId = [string]$Rest[1]
                if (-not $Preview -and -not $Confirm) { $Preview = $true }
                $store = Invoke-MetraTicketWatchStoreRecommend -Id $recId -Preview:$Preview -Confirm:$Confirm -Force:$Force
                if (-not $store.ok -and $store.warning) {
                    Write-Warning $store.warning
                }
                $store | Format-List ok, id, preview, confirm, force, mineEligible, recommendable, noteId, recommendationWritten, iSupportWrite, warning
            }
            default {
                throw "watch supports 'tickets' or 'recommend'. Examples: .\metra.ps1 watch tickets | .\metra.ps1 watch recommend <id> -Preview"
            }
        }
    }

    'azdo' {
        if (-not $Rest -or $Rest.Count -eq 0) {
            throw "azdo requires a subcommand. Example: .\metra.ps1 azdo status"
        }
        $sub = $Rest[0]
        $subArgs = @()
        if ($Rest.Count -gt 1) {
            $subArgs = @($Rest[1..($Rest.Count - 1)])
        }
        $result = Invoke-MetraAzdoCommand -Subcommand $sub -ArgsRest $subArgs
        if ($sub -eq 'ideas' -and $result.draft) {
            Write-Host $result.draft
            if ($result.outFile) {
                Write-Host ("Draft also written: {0}" -f $result.outFile) -ForegroundColor DarkGray
            }
        }
        elseif ($subArgs -contains '-Json' -or $subArgs -contains '-json') {
            $result | ConvertTo-Json -Depth 10
        }
        else {
            if ($result -is [System.Array]) {
                $result | Format-Table -AutoSize
            }
            else {
                $result | Format-List
            }
        }
    }

    'station' {
        $null = Show-MetraStationCli -Rest @($Rest)
    }

    'notify' {
        $sub = if ($Rest -and $Rest.Count -gt 0) { [string]$Rest[0] } else { 'status' }
        $subArgs = if ($Rest -and $Rest.Count -gt 1) { @($Rest[1..($Rest.Count - 1)]) } else { @() }
        if ($Force -and ($subArgs -notcontains '-Force')) { $subArgs = @($subArgs) + @('-Force') }
        if ($Name -and $Name.Count -gt 0 -and ($subArgs -notcontains '-Project')) {
            $subArgs = @($subArgs) + @('-Project', [string]$Name[0])
        }
        Invoke-MetraNtfyCommand -Subcommand $sub -ArgsRest $subArgs
    }

    'root' {
        $sub = if ($Rest -and $Rest.Count -gt 0) { [string]$Rest[0] } else { 'audit' }
        $rows = @(Invoke-MetraRootCommand -Subcommand $sub)
        $rows | Select-Object Name, FolderRoot, Marker, Status, RootMismatch, Problem | Format-Table -AutoSize -Wrap
        $attention = @($rows | Where-Object { $_.Status -ne 'ok' })
        $mismatched = @($rows | Where-Object { $_.RootMismatch })
        Write-Host ("{0} folder(s) checked; {1} need a marker fixed." -f $rows.Count, $attention.Count)
        if ($mismatched.Count -gt 0) {
            Write-Host ("{0} folder(s) sit under a root their marker does not name (RootMismatch = True). The marker decides their root." -f $mismatched.Count)
        }
    }

    'keys' {
        $sub = if ($Rest -and $Rest.Count -gt 0) { [string]$Rest[0] } else { 'status' }
        $keyRoot = if ($Root -and $Root.Count -gt 0) { [string]$Root[0] } else { $null }
        Invoke-MetraKeysCommand -Subcommand $sub -Root $keyRoot -Force:$Force | Format-Table -AutoSize
    }

    'atlas' {
        Invoke-MetraAtlasCommand -ArgsRest $Rest
    }

    'loom' {
        if (-not $Rest -or $Rest.Count -eq 0) {
            throw "loom requires a subcommand. Example: .\metra.ps1 loom status"
        }
        $sub = $Rest[0]
        $subArgs = @()
        if ($Rest.Count -gt 1) {
            $subArgs = @($Rest[1..($Rest.Count - 1)])
        }
        # Top-level -Id / -Path bind on metra.ps1 and are stripped from RemainingArguments.
        if (-not [string]::IsNullOrWhiteSpace($Id) -and ($subArgs -notcontains '-Id')) {
            $subArgs = @('-Id', [string]$Id) + @($subArgs)
        }
        # Append -Path only for subcommands that consume it (do not prepend - that steals plans show|list).
        if (-not [string]::IsNullOrWhiteSpace($Path) -and ($subArgs -notcontains '-Path')) {
            $needsPath =
                ($sub -ieq 'enqueue') -or
                ($sub -ieq 'plans' -and $subArgs.Count -gt 0 -and [string]$subArgs[0] -ieq 'show')
            if ($needsPath) {
                $subArgs = @($subArgs) + @('-Path', [string]$Path)
            }
        }
        $subArgs = Add-MetraLoomConfirmForward -Sub $sub -SubArgs $subArgs -ConfirmPresent:$Confirm.IsPresent
        $result = Invoke-MetraLoomCommand -Subcommand $sub -ArgsRest $subArgs
        if ($null -eq $result) { return }
        if ($result -is [System.Array]) {
            if (@($result).Count -eq 0) {
                Write-Host '(none)'
            }
            elseif ($sub -ieq 'plans' -and $subArgs.Count -gt 0 -and $subArgs[0] -ieq 'list') {
                $result | Select-Object name, approved, planStatus, path | Format-Table -AutoSize
            }
            elseif ($sub -ieq 'plans' -and $subArgs.Count -gt 0 -and $subArgs[0] -ieq 'pending') {
                $result | Select-Object name, planStatus, path | Format-Table -AutoSize
            }
            elseif ($sub -ieq 'triage') {
                $result | Format-List
            }
            else {
                $result | Format-Table -AutoSize
            }
        }
        else {
            $result | Format-List
        }
    }

    'bite' {
        if (-not $Rest -or $Rest.Count -eq 0) {
            throw "bite requires a subcommand. Example: .\metra.ps1 bite status -Name Metra"
        }
        $sub = $Rest[0]
        $subArgs = @()
        if ($Rest.Count -gt 1) {
            $subArgs = @($Rest[1..($Rest.Count - 1)])
        }
        # Top-level -WhatIf / -Confirm bind on metra.ps1 and are stripped from RemainingArguments.
        if ($WhatIf.IsPresent -and ($subArgs -notcontains '-WhatIf')) {
            $subArgs = @($subArgs) + @('-WhatIf')
        }
        if ($Confirm.IsPresent -and ($subArgs -notcontains '-Confirm')) {
            $subArgs = @($subArgs) + @('-Confirm')
        }
        $result = Invoke-MetraBiteCommand -Subcommand $sub -ArgsRest $subArgs -Name $Name
        if ($null -eq $result) { return }
        $result | Format-List
        if ($result -is [System.Management.Automation.PSObject] -and
            ($result.PSObject.Properties.Name -contains 'ok') -and
            -not [bool]$result.ok) {
            $isWhatIf = ($result.PSObject.Properties.Name -contains 'whatIf') -and [bool]$result.whatIf
            $isSkipped = ($result.PSObject.Properties.Name -contains 'skipped') -and [bool]$result.skipped
            if (-not $isWhatIf -and -not $isSkipped) {
                exit 1
            }
        }
    }

    'yarn' {
        if (-not $Rest -or $Rest.Count -eq 0) {
            throw "yarn requires a subcommand. Example: .\metra.ps1 yarn status"
        }
        $sub = $Rest[0]
        $subArgs = @()
        if ($Rest.Count -gt 1) {
            $subArgs = @($Rest[1..($Rest.Count - 1)])
        }
        # Top-level -Path binds on metra.ps1 and is stripped from RemainingArguments.
        if (-not [string]::IsNullOrWhiteSpace($Path) -and ($subArgs -notcontains '-Path')) {
            $needsPath =
                ($sub -ieq 'pack') -or
                ($sub -ieq 'plan' -and $subArgs.Count -gt 0 -and [string]$subArgs[0] -ieq 'approve') -or
                ($sub -ieq 'review' -and $subArgs.Count -gt 0 -and [string]$subArgs[0] -ieq 'affirm')
            if ($needsPath) {
                $subArgs = @($subArgs) + @('-Path', [string]$Path)
            }
        }
        $subArgs = Add-MetraYarnConfirmForward -Sub $sub -SubArgs $subArgs -ConfirmPresent:$Confirm.IsPresent
        $result = Invoke-MetraYarnCommand -Subcommand $sub -ArgsRest $subArgs
        if ($null -eq $result) { return }
        if ($result -is [System.Array]) {
            if (@($result).Count -eq 0) {
                Write-Host '(none)'
            }
            else {
                $result | Format-Table -AutoSize
            }
        }
        else {
            $result | Format-List
        }
    }

    'porter' {
        $porterCli = Join-Path $PSScriptRoot 'scripts\Invoke-MetraPorterCli.ps1'
        if (-not (Test-Path -LiteralPath $porterCli)) {
            throw "Porter CLI missing: $porterCli"
        }
        $action = if ($Rest -and $Rest.Count -gt 0) { [string]$Rest[0] } else { 'help' }
        $handoffVerb = ''
        if ($action -ieq 'handoff' -and $Rest.Count -gt 1) {
            $handoffVerb = [string]$Rest[1]
        }
        $porterParams = @{
            Action    = $action
            MetraRoot = $PSScriptRoot
        }
        if ($handoffVerb) { $porterParams.HandoffVerb = $handoffVerb }
        if (-not [string]::IsNullOrWhiteSpace($Stem)) { $porterParams.Stem = $Stem }
        if (-not [string]::IsNullOrWhiteSpace($Path)) { $porterParams.CursorLeaf = $Path }
        if (-not [string]::IsNullOrWhiteSpace($Note)) { $porterParams.Notes = $Note }
        if (-not [string]::IsNullOrWhiteSpace($PrUrl)) { $porterParams.PrUrl = $PrUrl }
        if (-not [string]::IsNullOrWhiteSpace($Id)) { $porterParams.Sha = $Id }
        if ($WhatIf) { $porterParams.WhatIf = $true }
        if ($Confirm) { $porterParams.Confirm = $true }
        $result = & $porterCli @porterParams
        if ($null -eq $result) { return }
        if ($result -is [System.Array]) {
            $result | Format-Table -AutoSize
        }
        else {
            $result | Format-List
        }
    }

    'plan-board' {
        if (-not $Rest -or $Rest.Count -eq 0) {
            throw "plan-board requires sync|status|inventory. Example: .\metra.ps1 plan-board status"
        }
        $pbArgs = Add-MetraYarnConfirmForward -Sub 'plan-board' -SubArgs $Rest -ConfirmPresent:$Confirm.IsPresent
        $result = Invoke-MetraYarnCommand -Subcommand 'plan-board' -ArgsRest $pbArgs
        if ($null -eq $result) { return }
        if ($result -is [System.Array]) {
            if (@($result).Count -eq 0) {
                Write-Host '(none)'
            }
            else {
                $result | Format-Table -AutoSize
            }
        }
        else {
            $result | Format-List
        }
    }

    'autoprogram' {
        Write-Warning 'autoprogram is deprecated. Use: .\metra.ps1 loom <subcommand> (example: .\metra.ps1 loom status)'
        if (-not $Rest -or $Rest.Count -eq 0) {
            throw 'autoprogram is deprecated. Use: .\metra.ps1 loom <subcommand>. Example: .\metra.ps1 loom status'
        }
        $sub = $Rest[0]
        $subArgs = @()
        if ($Rest.Count -gt 1) {
            $subArgs = @($Rest[1..($Rest.Count - 1)])
        }
        $subArgs = Add-MetraLoomConfirmForward -Sub $sub -SubArgs $subArgs -ConfirmPresent:$Confirm.IsPresent
        $result = Invoke-MetraLoomCommand -Subcommand $sub -ArgsRest $subArgs
        if ($null -eq $result) { return }
        if ($result -is [System.Array]) {
            if (@($result).Count -eq 0) {
                Write-Host '(none)'
            }
            elseif ($sub -ieq 'plans' -and $subArgs.Count -gt 0 -and $subArgs[0] -ieq 'list') {
                $result | Select-Object name, approved, planStatus, path | Format-Table -AutoSize
            }
            elseif ($sub -ieq 'plans' -and $subArgs.Count -gt 0 -and $subArgs[0] -ieq 'pending') {
                $result | Select-Object name, planStatus, path | Format-Table -AutoSize
            }
            elseif ($sub -ieq 'triage') {
                $result | Format-List
            }
            else {
                $result | Format-Table -AutoSize
            }
        }
        else {
            $result | Format-List
        }
    }
}

