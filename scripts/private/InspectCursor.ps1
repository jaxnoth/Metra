#Requires -Version 7.0
# Metra Cursor code-reviewer adapter, portfolio reviewer resolver, and finding disposition gate.

function Get-MetraCodeReviewerConfig {
    <#
    .SYNOPSIS
        Single source of truth for the default code reviewer and Cursor reviewer settings.
    #>
    [CmdletBinding()]
    param()

    $cfg = [ordered]@{
        default       = 'cursor'
        model         = 'gpt-6.2-sol-high'
        fallbackModel = 'gemini-4-argon-high'
        timeoutSec    = 1500
        requireRecordForGate = $false  # Flipped to true in the switch step (after the project table is approved).
        sandbox       = $false  # CLI sandbox is macOS/Linux only; on Windows the read boundary, read-only rules and integrity checks apply.
    }
    $block = $null
    try {
        $block = Get-MetraProp -Object (Get-MetraConfig) -Name 'codeReviewer' -Default $null
    }
    catch {
        Write-Verbose ("metra.config.json not read for codeReviewer: {0}" -f $_.Exception.Message)
    }
    if ($null -ne $block) {
        foreach ($key in @($cfg.Keys)) {
            $v = Get-MetraProp -Object $block -Name $key -Default $null
            if ($null -ne $v -and -not [string]::IsNullOrWhiteSpace([string]$v)) {
                if ($cfg[$key] -is [bool] -and $v -isnot [bool]) {
                    # [bool]"false" is $true in PowerShell, so parse the text and refuse anything unclear.
                    $parsed = $false
                    if (-not [bool]::TryParse([string]$v, [ref]$parsed)) {
                        throw "metra.config.json codeReviewer.$key must be true or false, not '$v'."
                    }
                    $v = $parsed
                }
                $cfg[$key] = $v
            }
        }
    }
    return [PSCustomObject]$cfg
}

function Get-MetraCursorReviewPaths {
    [CmdletBinding()]
    param()

    $rt = if (-not [string]::IsNullOrWhiteSpace($env:METRA_CURSOR_REVIEW_RUNTIME)) {
        $env:METRA_CURSOR_REVIEW_RUNTIME
    }
    else {
        Join-Path $env:LOCALAPPDATA 'Metra\cursor-review'
    }
    return [PSCustomObject]@{
        Runtime = $rt
        Replies = Join-Path $rt 'replies'
        Driver  = Join-Path (Get-MetraRoot) 'tools\cursor-review\cursor_review.py'
    }
}

function Get-MetraCodeReviewerModelFamily {
    <#
    .SYNOPSIS
        Normalized model maker: openai | anthropic | google | xai | cursor | mixed | unknown.
    #>
    [CmdletBinding()]
    param(
        [string]$Model
    )

    if ([string]::IsNullOrWhiteSpace($Model)) { return 'unknown' }
    $parts = @($Model -split '[,;+]' | ForEach-Object { $_.Trim().ToLowerInvariant() } | Where-Object { $_ })
    if ($parts.Count -eq 0) { return 'unknown' }

    $families = New-Object System.Collections.Generic.HashSet[string]
    foreach ($m in $parts) {
        if ($m -match '^(gpt|chatgpt|o1|o3|o4)\b|^gpt-|^chatgpt-') { [void]$families.Add('openai') }
        elseif ($m -match '^(claude|sonnet|opus|haiku)\b|^claude-') { [void]$families.Add('anthropic') }
        elseif ($m -match '^gemini\b|^gemini-') { [void]$families.Add('google') }
        elseif ($m -match '^grok\b|^grok-|^cursor-grok') { [void]$families.Add('xai') }
        elseif ($m -match '^composer\b|^composer-') { [void]$families.Add('cursor') }
        else { [void]$families.Add('unknown') }
    }
    if ($families.Count -gt 1) { return 'mixed' }
    return @($families)[0]
}

function Test-MetraCodeReviewerFamilySeparation {
    <#
    .SYNOPSIS
        Ensures the reviewer's maker differs from the builder's maker.
        Unknown or mixed builder provenance requires an explicit reviewer choice + rationale.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ReviewerModel,
        [string]$BuilderModel,
        [switch]$ExplicitChoice,
        [string]$ChoiceReason
    )

    $revFam = Get-MetraCodeReviewerModelFamily -Model $ReviewerModel
    $bldFam = Get-MetraCodeReviewerModelFamily -Model $BuilderModel

    if ($revFam -eq 'unknown' -or $revFam -eq 'mixed') {
        return [PSCustomObject]@{
            Ok             = $false
            Code           = 'UNKNOWN_REVIEWER_FAMILY'
            ReviewerFamily = $revFam
            BuilderFamily  = $bldFam
            Message        = "Reviewer model '$ReviewerModel' has unknown maker; choose a known model."
        }
    }
    if ($bldFam -in @('unknown', 'mixed')) {
        if ($ExplicitChoice -and -not [string]::IsNullOrWhiteSpace($ChoiceReason)) {
            return [PSCustomObject]@{
                Ok             = $true
                Code           = 'EXPLICIT_OVERRIDE'
                ReviewerFamily = $revFam
                BuilderFamily  = $bldFam
                Message        = "Builder provenance is $bldFam; explicit reviewer '$ReviewerModel' recorded: $ChoiceReason"
            }
        }
        return [PSCustomObject]@{
            Ok             = $false
            Code           = 'BUILDER_PROVENANCE_REQUIRED'
            ReviewerFamily = $revFam
            BuilderFamily  = $bldFam
            Message        = "Builder model provenance is $bldFam ('$BuilderModel'). Pass -BuilderModel <model> or confirm the reviewer explicitly with -ExplicitChoice -ChoiceReason '...'."
        }
    }
    if ($revFam -eq $bldFam) {
        $cfg = Get-MetraCodeReviewerConfig
        return [PSCustomObject]@{
            Ok             = $false
            Code           = 'SHARED_MODEL_FAMILY'
            ReviewerFamily = $revFam
            BuilderFamily  = $bldFam
            Message        = "Reviewer '$ReviewerModel' ($revFam) shares a maker with builder '$BuilderModel' ($bldFam). Use a different family (for example $($cfg.fallbackModel))."
        }
    }
    return [PSCustomObject]@{
        Ok             = $true
        Code           = 'INDEPENDENT'
        ReviewerFamily = $revFam
        BuilderFamily  = $bldFam
        Message        = "Independent families: builder=$bldFam, reviewer=$revFam."
    }
}

function Resolve-MetraProjectCodeReviewer {
    <#
    .SYNOPSIS
        Resolves the code reviewer for one project entry (or name), enforcing exception reasons
        and hosted-model prohibitions.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Project,
        $Entry = $null,
        [string]$DefaultReviewer = ''
    )

    $cfg = Get-MetraCodeReviewerConfig
    $def = if ([string]::IsNullOrWhiteSpace($DefaultReviewer)) { [string]$cfg.default } else { $DefaultReviewer.Trim().ToLowerInvariant() }
    if ($null -eq $Entry) {
        $Entry = Get-MetraBoodleProjectEntry -Project $Project
    }

    $noHosted = $false
    $override = ''
    $reason = ''
    if ($null -ne $Entry) {
        $noHosted = [bool](Get-MetraProp -Object $Entry -Name 'noHostedModels' -Default $false)
        $override = ([string](Get-MetraProp -Object $Entry -Name 'codeReviewer' -Default '')).Trim().ToLowerInvariant()
        $reason = ([string](Get-MetraProp -Object $Entry -Name 'codeReviewerReason' -Default '')).Trim()
    }

    if ($noHosted -and ([string]::IsNullOrWhiteSpace($override) -or $override -eq 'cursor')) {
        return [PSCustomObject]@{
            Project   = $Project
            Reviewer  = if ($override) { $override } else { $def }
            IsDefault = [string]::IsNullOrWhiteSpace($override)
            Valid     = $false
            Allowed   = $false
            Code      = 'HOSTED_MODELS_FORBIDDEN'
            Reason    = if ($reason) { $reason } else { 'Project rules forbid hosted models.' }
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($override)) {
        if ([string]::IsNullOrWhiteSpace($reason)) {
            return [PSCustomObject]@{
                Project   = $Project
                Reviewer  = $override
                IsDefault = ($override -eq $def)
                Valid     = $false
                Allowed   = $false
                Code      = 'EXCEPTION_MISSING_REASON'
                Reason    = "codeReviewer='$override' is set without codeReviewerReason."
            }
        }
        return [PSCustomObject]@{
            Project   = $Project
            Reviewer  = $override
            IsDefault = ($override -eq $def)
            Valid     = $true
            Allowed   = $true
            Code      = 'EXCEPTION'
            Reason    = $reason
        }
    }

    return [PSCustomObject]@{
        Project   = $Project
        Reviewer  = $def
        IsDefault = $true
        Valid     = $true
        Allowed   = $true
        Code      = 'DEFAULT'
        Reason    = ''
    }
}

function Get-MetraInspectPortfolioStatus {
    <#
    .SYNOPSIS
        Every project across projects.json, projects.local.json, projects.personal.json, plus unlisted
        git repos under the projects root, with its resolved reviewer, exception reason, and blockers.
    #>
    [CmdletBinding()]
    param(
        [string]$MetraRoot = (Get-MetraRoot),
        [string]$ProjectsRoot = ''
    )

    if ([string]::IsNullOrWhiteSpace($ProjectsRoot)) {
        $cfgRoot = Get-MetraProp -Object (Get-MetraConfig) -Name 'projectsRoot' -Default ''
        $ProjectsRoot = if (-not [string]::IsNullOrWhiteSpace([string]$cfgRoot)) { [string]$cfgRoot } else { 'C:\Projects' }
    }

    $rows = New-Object System.Collections.Generic.List[object]
    $seen = New-Object System.Collections.Generic.HashSet[string]([StringComparer]::OrdinalIgnoreCase)

    foreach ($file in @('projects.json', 'projects.local.json', 'projects.personal.json')) {
        $full = Join-Path $MetraRoot $file
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }
        $doc = Get-Content -LiteralPath $full -Raw | ConvertFrom-Json
        foreach ($p in @($doc.projects)) {
            $name = [string]$p.name
            if ([string]::IsNullOrWhiteSpace($name)) { continue }
            [void]$seen.Add($name)
            $res = Resolve-MetraProjectCodeReviewer -Project $name -Entry $p
            $dir = if ($name -eq 'Metra') { $MetraRoot } else { Join-Path $ProjectsRoot $name }
            $blockers = New-Object System.Collections.Generic.List[string]
            if (-not $res.Valid) { [void]$blockers.Add("$($res.Code): $($res.Reason)") }
            if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
                [void]$blockers.Add('folder-missing')
            }
            elseif (-not (Test-Path -LiteralPath (Join-Path $dir '.git'))) {
                [void]$blockers.Add('no-git-repo')
            }
            else {
                $null = & git -C $dir rev-parse -q --verify HEAD 2>$null
                if ($LASTEXITCODE -ne 0) { [void]$blockers.Add('no-commits') }
                $keyCheck = Resolve-MetraCursorKey -Path $dir
                if (-not $keyCheck.Ok) { [void]$blockers.Add("key:$($keyCheck.Code)") }
            }
            [void]$rows.Add([PSCustomObject]@{
                project   = $name
                source    = $file
                reviewer  = $res.Reviewer
                isDefault = $res.IsDefault
                valid     = $res.Valid
                reason    = $res.Reason
                blockers  = @($blockers)
                ready     = ($res.Valid -and $blockers.Count -eq 0)
            })
        }
    }

    if (Test-Path -LiteralPath $ProjectsRoot -PathType Container) {
        foreach ($d in @(Get-ChildItem -LiteralPath $ProjectsRoot -Directory -ErrorAction SilentlyContinue)) {
            if ($seen.Contains($d.Name)) { continue }
            $gitMarker = Join-Path $d.FullName '.git'
            if (-not (Test-Path -LiteralPath $gitMarker)) { continue }
            if (Test-Path -LiteralPath $gitMarker -PathType Leaf) { continue }  # Linked worktree, not a separate project.
            $res = Resolve-MetraProjectCodeReviewer -Project $d.Name
            [void]$rows.Add([PSCustomObject]@{
                project   = $d.Name
                source    = '(unlisted)'
                reviewer  = $res.Reviewer
                isDefault = $res.IsDefault
                valid     = $res.Valid
                reason    = $res.Reason
                blockers  = @('unlisted-repo')
                ready     = $false
            })
        }
    }

    return $rows.ToArray()
}

function Assert-MetraCursorProjectToken {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Project)

    if ([string]::IsNullOrWhiteSpace($Project) -or $Project -match '[\\/]' -or $Project.Contains('..')) {
        throw "'$Project' is not a valid project name for Cursor review records."
    }
}

function Get-MetraCursorReviewRecord {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Project
    )

    Assert-MetraCursorProjectToken -Project $Project
    $path = Join-Path (Get-MetraCursorReviewPaths).Runtime ("{0}.cursor-review.json" -f $Project)
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    try {
        return (Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop)
    }
    catch {
        Write-Warning ("Cursor review record unreadable: {0} ({1})" -f $path, $_.Exception.Message)
        return $null
    }
}

function Set-MetraCursorFindingDisposition {
    <#
    .SYNOPSIS
        Mark a finding in the project's current Cursor review record as confirmed, rejected, or deferred.
        Holds the project cursor-review lock during the read-modify-write so overlapping updates serialize.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$Project,
        [Parameter(Mandatory)][string]$FindingId,
        [Parameter(Mandatory)][ValidateSet('confirmed', 'rejected', 'deferred')][string]$Disposition,
        [Parameter(Mandatory)][string]$Reason,
        [Parameter(Mandatory)][string]$CodeRef,
        [string]$By = $env:USERNAME,
        [switch]$OwnerOk
    )

    Assert-MetraCursorProjectToken -Project $Project
    if (-not $PSCmdlet.ShouldProcess("$Project $FindingId", "Mark finding $Disposition")) { return }
    $runtime = (Get-MetraCursorReviewPaths).Runtime
    $lockPath = Join-Path $runtime ("{0}.cursor-review.lock" -f $Project)
    $lockStream = $null
    $locked = $false
    try {
        $openLock = { [System.IO.File]::Open($lockPath, [System.IO.FileMode]::CreateNew, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None) }
        try {
            $lockStream = & $openLock
            $locked = $true
        }
        catch {
            # Reclaim a stale lock whose owner process is gone (same rule as the Python driver's acquire_lock).
            $reclaimed = $false
            try {
                $existing = Get-Content -LiteralPath $lockPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
                if (-not (Get-Process -Id ([int]$existing.pid) -ErrorAction SilentlyContinue)) {
                    Remove-Item -LiteralPath $lockPath -Force -ErrorAction Stop
                    $lockStream = & $openLock
                    $locked = $true
                    $reclaimed = $true
                }
            }
            catch {}
            if (-not $reclaimed) {
                throw "Cursor review record for '$Project' is locked (a review run or another disposition is in progress); retry when it finishes."
            }
        }
        if ($locked) {
            $bytes = [System.Text.Encoding]::UTF8.GetBytes((ConvertTo-Json -InputObject @{ pid = $PID; startedUtc = [datetime]::UtcNow.ToString('o') }))
            $lockStream.Write($bytes, 0, $bytes.Length)
            $lockStream.Flush()
        }

        $path = Join-Path $runtime ("{0}.cursor-review.json" -f $Project)
        $rec = Get-MetraCursorReviewRecord -Project $Project
        if ($null -eq $rec) { throw "No Cursor review record for '$Project'." }

        $found = $null
        foreach ($f in @($rec.findings)) {
            if ([string]$f.id -ieq $FindingId) { $found = $f; break }
        }
        if ($null -eq $found) { throw "Finding '$FindingId' not found in Cursor review for '$Project'." }

        $sev = ([string]$found.severity).ToLowerInvariant()
        if ($Disposition -eq 'deferred' -and $sev -in @('critical', 'high', 'medium') -and -not $OwnerOk) {
            throw "Deferring a $sev finding ($FindingId) requires -OwnerOk."
        }

        $found.disposition = $Disposition
        $found.reason = $Reason.Trim()
        $found.codeRef = $CodeRef.Trim()
        $found.by = if ([string]::IsNullOrWhiteSpace($By)) { 'operator' } else { $By }
        $found.atUtc = [datetime]::UtcNow.ToString('o')
        $found.ownerOk = [bool]$OwnerOk

        Write-MetraAtomicUtf8Text -Path $path -Text (($rec | ConvertTo-Json -Depth 8) + "`n")
        return $found
    }
    finally {
        if ($null -ne $lockStream) { $lockStream.Dispose() }
        if ($locked) { Remove-Item -LiteralPath $lockPath -Force -ErrorAction SilentlyContinue }
    }
}

function Test-MetraCursorReviewGateReady {
    <#
    .SYNOPSIS
        Checks whether a project's current Cursor review record satisfies finding-disposition and check rules.
        Non-Cursor reviewer projects skip entirely. Cursor projects block on a stale or bad record now;
        confirmed medium and higher findings block unless the owner deferred them (owner, 2026-12-31).
        requiring a record for every Cursor project is behind codeReviewer.requireRecordForGate (switch step).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Project,
        [string]$ExpectedContentHash = '',
        $Entry = $null
    )

    Assert-MetraCursorProjectToken -Project $Project
    $policy = Resolve-MetraProjectCodeReviewer -Project $Project -Entry $Entry
    if ($policy.Reviewer -ne 'cursor') {
        return [PSCustomObject]@{ Ok = $true; HasRecord = $false; StaleRecord = $false; Reasons = @() }
    }
    $require = [bool](Get-MetraCodeReviewerConfig).requireRecordForGate

    $recPath = Join-Path (Get-MetraCursorReviewPaths).Runtime ("{0}.cursor-review.json" -f $Project)
    $rec = Get-MetraCursorReviewRecord -Project $Project
    if ($null -eq $rec) {
        if (Test-Path -LiteralPath $recPath -PathType Leaf) {
            return [PSCustomObject]@{ Ok = $false; HasRecord = $true; StaleRecord = $false; Reasons = @('cursor-review-record-unreadable') }
        }
        if ($require) {
            return [PSCustomObject]@{ Ok = $false; HasRecord = $true; StaleRecord = $false; Reasons = @('cursor-review-required') }
        }
        return [PSCustomObject]@{ Ok = $true; HasRecord = $false; StaleRecord = $false; Reasons = @() }
    }
    if (-not [string]::IsNullOrWhiteSpace($ExpectedContentHash) -and
        [string]$rec.contentHash -ne $ExpectedContentHash) {
        return [PSCustomObject]@{ Ok = $false; HasRecord = $true; StaleRecord = $true; Reasons = @('cursor-review-stale') }
    }

    $reasons = New-Object System.Collections.Generic.List[string]
    if ([string]$rec.state -ne 'completed') {
        [void]$reasons.Add("cursor-review-state:$($rec.state)")
    }
    if ($rec.countsForGate -ne $true) {
        $why = if ([string]$rec.notCountedReason) { [string]$rec.notCountedReason } else { [string]$rec.status }
        [void]$reasons.Add("cursor-review-not-counted:$why")
    }
    foreach ($f in @($rec.findings)) {
        $disp = ([string]$f.disposition).ToLowerInvariant()
        $sev = ([string]$f.severity).ToLowerInvariant()
        if ([string]::IsNullOrWhiteSpace($disp) -or $disp -eq 'unmarked') {
            [void]$reasons.Add("unmarked-finding:$($f.id)")
        }
        elseif ($disp -eq 'confirmed' -and $sev -in @('critical', 'high', 'medium')) {
            [void]$reasons.Add("confirmed-$sev-finding:$($f.id)")
        }
        elseif ($disp -eq 'deferred' -and $sev -in @('critical', 'high', 'medium') -and $f.ownerOk -ne $true) {
            [void]$reasons.Add("deferred-$sev-needs-owner-ok:$($f.id)")
        }
    }
    return [PSCustomObject]@{
        Ok          = ($reasons.Count -eq 0)
        HasRecord   = $true
        StaleRecord = $false
        Reasons     = @($reasons)
        Record      = $rec
    }
}

function Protect-MetraCursorReviewOutput {
    <#
    .SYNOPSIS
        Redact review diagnostics before they are returned to callers.
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][string]$Text,
        [string]$ApiKey = ''
    )

    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $out = [string]$Text
    if (Get-Command Protect-MetraLoomImplementerText -ErrorAction SilentlyContinue) {
        $out = Protect-MetraLoomImplementerText -Text $out
    }
    $literal = ([string]$ApiKey).Trim()
    if (-not [string]::IsNullOrWhiteSpace($literal) -and $out.Contains($literal)) {
        $out = $out.Replace($literal, '[REDACTED_API_KEY]')
    }
    return $out
}

function Invoke-MetraInspectCursorReview {
    <#
    .SYNOPSIS
        Run a read-only Cursor CLI code review for a project.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$Name,
        [string]$Base = 'HEAD~1',
        [string]$Head = 'HEAD',
        [switch]$IncludeWorkingTree,
        [string]$Model = '',
        [string]$BuilderModel = '',
        [switch]$ExplicitChoice,
        [string]$ChoiceReason = '',
        [string]$Plan = '',
        [string]$Cases = '',
        [string]$Cli = '',
        [int]$TimeoutSec = 0,
        [switch]$KeepExport
    )

    $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode diff
    if (-not $ctx.Ok) { throw $ctx.Error }
    $project = [string]$ctx.Project
    $repoRoot = [string]$ctx.Root

    foreach ($named in @(@('Plan', $Plan), @('Cases', $Cases))) {
        if (-not [string]::IsNullOrWhiteSpace([string]$named[1])) {
            $full = [System.IO.Path]::GetFullPath([string]$named[1])
            $inside = $false
            foreach ($base in @($repoRoot, (Get-MetraRoot), (Join-Path $HOME '.cursor\plans'))) {
                if (Test-MetraPathWithinRoot -Path $full -Root $base) { $inside = $true; break }
            }
            if (-not $inside) {
                throw ("-{0} '{1}' must be under the project repo, the Metra root, or ~/.cursor/plans." -f $named[0], $full)
            }
        }
    }

    $policy = Resolve-MetraProjectCodeReviewer -Project $project
    if (-not $policy.Allowed) {
        throw ("Cursor code review refused for '{0}': {1} ({2})" -f $project, $policy.Code, $policy.Reason)
    }

    $cfg = Get-MetraCodeReviewerConfig
    $useModel = if ([string]::IsNullOrWhiteSpace($Model)) { [string]$cfg.model } else { $Model.Trim() }
    $fam = Test-MetraCodeReviewerFamilySeparation -ReviewerModel $useModel -BuilderModel $BuilderModel `
        -ExplicitChoice:$ExplicitChoice -ChoiceReason $ChoiceReason
    if (-not $fam.Ok) {
        throw ("Cursor code review refused for '{0}': {1} - {2}" -f $project, $fam.Code, $fam.Message)
    }

    $keyInfo = Resolve-MetraCursorKey -Path $repoRoot
    if (-not $keyInfo.Ok) {
        throw ("Cursor code review refused for '{0}': {1}" -f $project, $keyInfo.Message)
    }

    $paths = Get-MetraCursorReviewPaths
    if ([string]::IsNullOrWhiteSpace([string]$paths.Driver) -or -not (Test-Path -LiteralPath $paths.Driver -PathType Leaf)) {
        throw "Cursor review driver not found at '$($paths.Driver)'."
    }
    $timeout = if ($TimeoutSec -gt 0) { $TimeoutSec } else { [int]$cfg.timeoutSec }

    if (-not $PSCmdlet.ShouldProcess("$project ($useModel)", 'Run read-only Cursor CLI code review')) {
        return [PSCustomObject]@{ ok = $false; status = 'WHATIF'; project = $project; model = $useModel }
    }

    New-Item -ItemType Directory -Path $paths.Runtime -Force | Out-Null
    $entry = Get-MetraBoodleProjectEntry -Project $project
    $nsList = if ($null -ne $entry) { @(Get-MetraProp -Object $entry -Name 'boodleNeverSend' -Default @()) } else { @() }
    $exList = if ($null -ne $entry) { @(Get-MetraProp -Object $entry -Name 'boodleNeverSendExempt' -Default @()) } else { @() }
    $adList = if ($null -ne $entry) { @(Get-MetraProp -Object $entry -Name 'codeReviewerAllowData' -Default @()) } else { @() }
    $nsPath = Join-Path $paths.Runtime ("{0}.never-send.json" -f $project)
    $exPath = Join-Path $paths.Runtime ("{0}.never-send-exempt.json" -f $project)
    $adPath = Join-Path $paths.Runtime ("{0}.allow-data.json" -f $project)
    Write-MetraAtomicUtf8Text -Path $nsPath -Text (ConvertTo-Json -InputObject @($nsList) -Depth 2)
    Write-MetraAtomicUtf8Text -Path $exPath -Text (ConvertTo-Json -InputObject @($exList) -Depth 2)
    Write-MetraAtomicUtf8Text -Path $adPath -Text (ConvertTo-Json -InputObject @($adList) -Depth 4)

    $driverArgs = @(
        $paths.Driver,
        '--project', $project,
        '--repo-root', $repoRoot,
        '--base', $Base,
        '--head', $Head,
        '--runtime', $paths.Runtime,
        '--model', $useModel,
        '--timeout', [string]$timeout,
        '--never-send-json', $nsPath,
        '--never-send-exempt-json', $exPath,
        '--allow-data-json', $adPath,
        '--builder-model', $BuilderModel,
        '--choice-reason', $ChoiceReason
    )
    if ($IncludeWorkingTree) { $driverArgs += '--include-working-tree' }
    if (-not [string]::IsNullOrWhiteSpace($Plan)) { $driverArgs += @('--plan', $Plan) }
    # (content-hash binding is appended below, after --cli)
    if (-not [string]::IsNullOrWhiteSpace($Cases)) { $driverArgs += @('--cases', $Cases) }
    if (-not [string]::IsNullOrWhiteSpace($Cli)) { $driverArgs += @('--cli', $Cli) }
    $assessHash = ''
    if (Get-Command Get-MetraInspectDiffContentHash -ErrorAction SilentlyContinue) {
        $assessHash = [string](Get-MetraInspectDiffContentHash -SlotKey $project)
    }
    if ([string]::IsNullOrWhiteSpace($assessHash)) {
        throw "No assess contentHash for '$project'. Run prepare-code first so the Cursor record binds to the gate identity."
    }
    $driverArgs += @('--content-hash', $assessHash, '--require-content-hash')
    if ($cfg.sandbox) { $driverArgs += '--sandbox' }
    if ($KeepExport) { $driverArgs += '--keep-export' }

    $outText = ''
    $oldKey = $env:CURSOR_API_KEY
    try {
        $env:CURSOR_API_KEY = $keyInfo.Key
        $out = & python @driverArgs 2>&1
        $exit = $LASTEXITCODE
    }
    finally {
        $env:CURSOR_API_KEY = $oldKey
    }

    # Redact first, then keep returned diagnostic output bounded.
    $outText = Protect-MetraCursorReviewOutput -Text (($out | Out-String).Trim()) -ApiKey ([string]$keyInfo.Key)
    if ($outText.Length -gt 1000) { $outText = $outText.Substring($outText.Length - 1000) }
    $rec = Get-MetraCursorReviewRecord -Project $project
    # Exit 0 alone does not mean gate-ready: the driver exits 0 for completed non-counting reviews too.
    $gateReady = ($exit -eq 0 -and $null -ne $rec -and [string]$rec.state -eq 'completed' -and $rec.countsForGate -eq $true)
    return [PSCustomObject]@{
        ok            = $gateReady
        exitCode      = $exit
        project       = $project
        model         = $useModel
        status        = if ($null -ne $rec) { [string]$rec.status } else { '' }
        countsForGate = if ($null -ne $rec) { [bool]$rec.countsForGate } else { $false }
        contentHash   = $assessHash
        record        = $rec
        output        = $outText
    }
}
