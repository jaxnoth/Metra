#Requires -Version 7.0
# Plan-reviewer adapter (`inspect copilot`): sends the current inspect pack (or a plan pack) through the
# headed Playwright driver in tools/copilot-review, then imports the hash-bound reply.
# The verdict is a recommendation; nothing here affirms the inspect gate or approves a plan.

$script:MetraCopilotSourceExtensions = @(
    '.ps1', '.psm1', '.psd1', '.json', '.py', '.cs', '.ts', '.tsx', '.js', '.mjs', '.sql', '.yml', '.yaml', '.xml', '.sh', '.config', '.csproj'
)

# Hard fence for sticky plan chats (mirrors inspect MaxLoops default of 5).
$script:MetraCopilotPlanMaxPasses = 5

function Get-MetraCopilotReviewPaths {
    <#
    .SYNOPSIS
        Driver, runtime, and browser-profile paths for the Copilot review lane.
    .NOTES
        METRA_COPILOT_RUNTIME overrides the runtime folder (default %LOCALAPPDATA%\Metra\copilot).
        The signed-in Copilot browser profile lives in <runtime>\profile.
        Plan sticky map (per plan path) lives in <runtime>\plan-sticky.json.
    #>
    [CmdletBinding()]
    param()

    $runtime = $env:METRA_COPILOT_RUNTIME
    if ([string]::IsNullOrWhiteSpace($runtime)) {
        $runtime = Join-Path $env:LOCALAPPDATA 'Metra\copilot'
    }
    return [PSCustomObject]@{
        Runtime = $runtime
        Profile = Join-Path $runtime 'profile'
        Driver  = Join-Path (Get-MetraRoot) 'tools\copilot-review\copilot_review.py'
        Ledger  = Join-Path $runtime 'copilot-chats.jsonl'
        Sticky  = Join-Path $runtime 'plan-sticky.json'
    }
}

function Get-MetraCopilotPlanStickyKey {
    <#
    .SYNOPSIS
        Canonical sticky map key for a plan file path (full path, lowercased, normalized separators).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PlanPath
    )

    $full = [System.IO.Path]::GetFullPath($PlanPath.Trim())
    return $full.Replace('/', '\').ToLowerInvariant()
}

function Read-MetraCopilotPlanStickyMap {
    [CmdletBinding()]
    param()

    $path = (Get-MetraCopilotReviewPaths).Sticky
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return [ordered]@{}
    }
    try {
        $raw = Get-Content -LiteralPath $path -Raw -ErrorAction Stop
        if ([string]::IsNullOrWhiteSpace($raw)) { return [ordered]@{} }
        $obj = $raw | ConvertFrom-Json -ErrorAction Stop
        $map = [ordered]@{}
        if ($null -eq $obj) { return $map }
        foreach ($prop in @($obj.PSObject.Properties)) {
            $map[[string]$prop.Name] = $prop.Value
        }
        return $map
    }
    catch {
        Write-Verbose ("plan-sticky.json unreadable; treating as empty: {0}" -f $_.Exception.Message)
        return [ordered]@{}
    }
}

function Write-MetraCopilotPlanStickyMap {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Map
    )

    $paths = Get-MetraCopilotReviewPaths
    New-Item -ItemType Directory -Path $paths.Runtime -Force | Out-Null
    $payload = [ordered]@{}
    foreach ($key in @($Map.Keys)) {
        $payload[[string]$key] = $Map[$key]
    }
    Write-MetraAtomicUtf8Text -Path $paths.Sticky -Text (($payload | ConvertTo-Json -Depth 6) + "`n")
}

function Get-MetraCopilotPlanSticky {
    <#
    .SYNOPSIS
        Sticky Copilot chat state for one plan path, or $null when absent.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PlanPath
    )

    $key = Get-MetraCopilotPlanStickyKey -PlanPath $PlanPath
    $map = Read-MetraCopilotPlanStickyMap
    if (-not $map.Contains($key)) { return $null }
    return $map[$key]
}

function Set-MetraCopilotPlanSticky {
    <#
    .SYNOPSIS
        Upsert sticky Copilot chat state for one plan path.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PlanPath,
        [string]$ConversationUrl,
        [string]$ConversationId,
        [int]$PassCount = 0,
        [string]$LastPlanHash,
        [string]$Project
    )

    $key = Get-MetraCopilotPlanStickyKey -PlanPath $PlanPath
    $map = Read-MetraCopilotPlanStickyMap
    $cid = $ConversationId
    if ([string]::IsNullOrWhiteSpace($cid) -and -not [string]::IsNullOrWhiteSpace($ConversationUrl)) {
        if ($ConversationUrl -match '(?i)/conversation/([^/?#]+)') { $cid = $Matches[1] }
    }
    $entry = [ordered]@{
        conversationUrl = if ($ConversationUrl) { [string]$ConversationUrl } else { '' }
        conversationId  = if ($cid) { [string]$cid } else { '' }
        passCount       = [int]$PassCount
        lastPlanHash    = if ($LastPlanHash) { [string]$LastPlanHash } else { '' }
        project         = if ($Project) { [string]$Project } else { '' }
        updatedUtc      = [datetime]::UtcNow.ToString('o')
    }
    $map[$key] = [PSCustomObject]$entry
    Write-MetraCopilotPlanStickyMap -Map $map
    return [PSCustomObject]$entry
}

function Reset-MetraCopilotPlanSticky {
    <#
    .SYNOPSIS
        Clear sticky Copilot chat state for one plan path (forces a fresh chat next send).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PlanPath
    )

    $key = Get-MetraCopilotPlanStickyKey -PlanPath $PlanPath
    $map = Read-MetraCopilotPlanStickyMap
    if ($map.Contains($key)) {
        $map.Remove($key)
        Write-MetraCopilotPlanStickyMap -Map $map
    }
}

function Test-MetraCopilotPlanSendReady {
    <#
    .SYNOPSIS
        Metra pre-send gate for inspect copilot plan: file, secrets, heading, pass limit, unchanged hash.
    .NOTES
        Does not open a browser. -NewChat skips PLAN_PASS_LIMIT and PLAN_UNCHANGED (caller clears sticky after ShouldProcess).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PlanPath,
        [string]$PlanHash,
        [AllowNull()][string]$PlanText = $null,
        [switch]$NewChat
    )

    $planFull = [System.IO.Path]::GetFullPath($PlanPath.Trim())
    $result = [ordered]@{
        Ok       = $false
        Status   = 'PLAN_MISSING'
        Reason   = ''
        PlanPath = $planFull
        PlanHash = $null
        Sticky   = $null
    }
    if (-not (Test-Path -LiteralPath $planFull -PathType Leaf)) {
        $result.Reason = "Plan file not found: $planFull"
        return [PSCustomObject]$result
    }
    if ($PSBoundParameters.ContainsKey('PlanText')) {
        $text = $PlanText
    }
    else {
        try {
            $text = [System.IO.File]::ReadAllText($planFull, (Get-MetraUtf8NoBomEncoding))
        }
        catch {
            $result.Status = 'PLAN_MISSING'
            $result.Reason = "Plan file unreadable: $($_.Exception.Message)"
            return [PSCustomObject]$result
        }
    }
    if ([string]::IsNullOrWhiteSpace($text)) {
        $result.Status = 'PLAN_EMPTY'
        $result.Reason = 'Plan file is empty.'
        return [PSCustomObject]$result
    }
    $scrub = Invoke-MetraAskSecretsScrubText -Text $text
    if ($scrub.Refuse) {
        $result.Status = 'PLAN_SECRETS'
        $result.Reason = "Plan content refused by secrets scrub: $($scrub.Reason)"
        return [PSCustomObject]$result
    }
    $hasHeading = $false
    foreach ($line in @($text -split "`r?`n")) {
        if ($line -match '^\s*#{1,6}\s+\S') { $hasHeading = $true; break }
    }
    if (-not $hasHeading) {
        $result.Status = 'PLAN_NO_HEADING'
        $result.Reason = 'Plan needs at least one Markdown heading line (# / ##).'
        return [PSCustomObject]$result
    }
    $hash = $PlanHash
    if ([string]::IsNullOrWhiteSpace($hash)) {
        $hash = Get-MetraInspectSha256HexUtf8 -Text $text
    }
    $result.PlanHash = $hash
    $sticky = Get-MetraCopilotPlanSticky -PlanPath $planFull
    $result.Sticky = $sticky
    if ($null -ne $sticky) {
        $passCount = [int](Get-MetraProp -Object $sticky -Name 'passCount' -Default 0)
        if (-not $NewChat -and $passCount -ge $script:MetraCopilotPlanMaxPasses) {
            $result.Status = 'PLAN_PASS_LIMIT'
            $result.Reason = ("Sticky plan chat already used {0} passes (max {1}). Revise the plan and continue in a new thread with -NewChat, or stop." -f $passCount, $script:MetraCopilotPlanMaxPasses)
            return [PSCustomObject]$result
        }
        $lastHash = [string](Get-MetraProp -Object $sticky -Name 'lastPlanHash' -Default '')
        if (-not $NewChat -and -not [string]::IsNullOrWhiteSpace($lastHash) -and $lastHash -eq $hash) {
            $result.Status = 'PLAN_UNCHANGED'
            $result.Reason = 'Plan content is unchanged since the last sticky review (same planHash). Edit the plan or use -NewChat to force a fresh thread.'
            return [PSCustomObject]$result
        }
    }
    $result.Ok = $true
    $result.Status = 'OK'
    $result.Reason = ''
    return [PSCustomObject]$result
}

function Resolve-MetraCopilotProjectName {
    <#
    .SYNOPSIS
        Copilot project for a Metra project: -CopilotProject override, else the registry entry's
        copilotProject field, else the Metra project name.
    .NOTES
        A Copilot project can start refusing every message (2026-12-09: the "Metra" project refused
        even "hello" while other projects answered). Point the registry entry at a fresh project then.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Project,
        [string]$Override
    )

    if (-not [string]::IsNullOrWhiteSpace($Override)) { return $Override.Trim() }
    try {
        $entry = Get-MetraRegistryProject -Registry (Get-MetraProjectRegistry) -Name $Project
        $mapped = [string](Get-MetraProp -Object $entry -Name 'copilotProject' -Default '')
        if (-not [string]::IsNullOrWhiteSpace($mapped)) { return $mapped.Trim() }
    }
    catch {
        Write-Verbose ("Registry lookup for copilotProject failed: {0}" -f $_.Exception.Message)
    }
    return $Project
}

function Resolve-MetraCopilotPython {
    <#
    .SYNOPSIS
        Python with Playwright for the driver: METRA_COPILOT_PYTHON, else the BrowseKit venv.
    #>
    [CmdletBinding()]
    param()

    $candidates = @(
        $env:METRA_COPILOT_PYTHON
        (Join-Path $env:LOCALAPPDATA 'BrowseKit\venv\Scripts\python.exe')
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c -PathType Leaf) { return $c }
    }
    throw 'No Python with Playwright for the Copilot driver. Set METRA_COPILOT_PYTHON, or create the BrowseKit venv (%LOCALAPPDATA%\BrowseKit\venv) with playwright installed.'
}

function Invoke-MetraCopilotDriver {
    <#
    .SYNOPSIS
        Run the Copilot driver with the given arguments, streaming its output. Returns the exit code.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$Arguments
    )

    $python = Resolve-MetraCopilotPython
    $paths = Get-MetraCopilotReviewPaths
    if (-not (Test-Path -LiteralPath $paths.Driver -PathType Leaf)) {
        throw "Copilot driver missing: $($paths.Driver)"
    }
    & $python -I $paths.Driver @Arguments 2>&1 | ForEach-Object { Write-Host ([string]$_) }
    return [int]$LASTEXITCODE
}

function Read-MetraCopilotDriverState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Project,
        [Parameter(Mandatory)][ValidateSet('diff', 'plan', 'session', 'snapshot', 'step', 'delete-chat', 'cleanup')][string]$Mode
    )

    $statePath = Join-Path (Get-MetraCopilotReviewPaths).Runtime ("{0}.{1}.state.json" -f $Project, $Mode)
    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) { return $null }
    try {
        return (Get-Content -LiteralPath $statePath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop)
    }
    catch {
        return $null
    }
}

function Get-MetraCopilotSourceAllowList {
    <#
    .SYNOPSIS
        Changed source files from the pack's Files: line that exist under the project root. Round 2 may attach only these.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$PackText,
        [Parameter(Mandatory)][string]$Root
    )

    $rootFull = [System.IO.Path]::GetFullPath($Root)
    $out = [System.Collections.Generic.List[string]]::new()
    foreach ($rel in @(Get-MetraInspectPackFileListFromText -PackText $PackText)) {
        $clean = ([string]$rel).Trim().Replace('\', '/')
        if ([string]::IsNullOrWhiteSpace($clean)) { continue }
        $ext = [System.IO.Path]::GetExtension($clean).ToLowerInvariant()
        if ($script:MetraCopilotSourceExtensions -notcontains $ext) { continue }
        $full = [System.IO.Path]::GetFullPath((Join-Path $rootFull $clean))
        if (-not (Test-MetraPathWithinRoot -Path $full -Root $rootFull)) { continue }
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }
        if (-not $out.Contains($clean)) { [void]$out.Add($clean) }
    }
    return @($out.ToArray())
}

function Get-MetraCopilotPlanReviewPaths {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey
    )

    $slot = Resolve-MetraInspectReviewSlotRoot -SlotKey $SlotKey
    return [PSCustomObject]@{
        BodyPath = Join-Path $slot.SlotRoot 'plan-review.md'
        MetaPath = Join-Path $slot.SlotRoot 'plan-review.json'
    }
}

function Invoke-MetraInspectCopilotDiff {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string]$Name,
        [string]$CopilotProject,
        [int]$MaxSourceFiles = 5,
        [switch]$Hold,
        [switch]$NoImport,
        [switch]$CheckOnly,
        [switch]$UseProject
    )

    $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode diff
    if (-not $ctx.Ok) { throw $ctx.Error }
    $slotKey = [string]$ctx.Project
    $currentHash = Get-MetraInspectDiffContentHash -SlotKey $slotKey
    if ([string]::IsNullOrWhiteSpace($currentHash)) {
        throw "No current assess contentHash for '$slotKey'. Run .\metra.ps1 inspect prepare-code -Name $slotKey (or bite pack) first."
    }

    $contract = Get-MetraInspectReviewContractPaths -SlotKey $slotKey
    $packFiles = @($contract.HandoffPath, $contract.ManifestPath, $contract.ReviewStatePath, $contract.PackDiffPath)
    $missing = @($packFiles | Where-Object { -not (Test-Path -LiteralPath $_ -PathType Leaf) })
    if ($missing.Count -gt 0) {
        throw ("Pack is incomplete for '{0}' (missing: {1}). Run .\metra.ps1 inspect prepare-code -Name {0} or inspect pack-only." -f $slotKey, ($missing -join ', '))
    }
    $handoffText = [System.IO.File]::ReadAllText($contract.HandoffPath, (Get-MetraUtf8NoBomEncoding))
    $handoffHash = if ($handoffText -match '(?m)^contentHash:\s*([0-9a-f]{64})\s*$') { $Matches[1] } else { '' }
    if ($handoffHash -ne $currentHash) {
        throw ("Pack is stale for '{0}': handoff contentHash={1}, current={2}. Rebuild the pack before sending it to Copilot." -f $slotKey, $(if ($handoffHash) { $handoffHash } else { '(none)' }), $currentHash)
    }

    $packText = [System.IO.File]::ReadAllText($contract.PackDiffPath, (Get-MetraUtf8NoBomEncoding))
    $allowed = @(Get-MetraCopilotSourceAllowList -PackText $packText -Root ([string]$ctx.Root))
    $paths = Get-MetraCopilotReviewPaths
    $copilotName = Resolve-MetraCopilotProjectName -Project $slotKey -Override $CopilotProject

    $summary = [ordered]@{
        project          = $slotKey
        mode             = 'diff'
        copilotProject   = $copilotName
        contentHash      = $currentHash
        packFiles        = $packFiles
        sourceAllowCount = $allowed.Count
        status           = 'CHECK_OK'
        verdict          = $null
        chat             = $null
        reviewFile       = $null
        imported         = $false
        importError      = $null
        gateAffirmed     = $false
        fallback         = $null
    }
    if ($CheckOnly) {
        Write-Host ("Copilot check-only: pack for {0} matches contentHash {1}; {2} changed source file(s) eligible for round 2. Nothing sent." -f $slotKey, $currentHash.Substring(0, 12), $allowed.Count)
        return [PSCustomObject]$summary
    }
    $targetLabel = if ($UseProject) { "Copilot project '$copilotName'" } else { 'Copilot (normal chat)' }
    if (-not $PSCmdlet.ShouldProcess($targetLabel, "Upload the $slotKey pack and request a review")) {
        $summary.status = 'WHATIF'
        return [PSCustomObject]$summary
    }

    New-Item -ItemType Directory -Path $paths.Runtime -Force | Out-Null
    $allowPath = Join-Path $paths.Runtime ("{0}.allowed.json" -f $slotKey)
    Write-MetraAtomicUtf8Text -Path $allowPath -Text (ConvertTo-Json -InputObject @($allowed) -Depth 2)
    $statePath = Join-Path $paths.Runtime ("{0}.diff.state.json" -f $slotKey)
    Remove-Item -LiteralPath $statePath -ErrorAction SilentlyContinue

    $driverArgs = @('diff', '--project', $slotKey, '--hash', $currentHash,
        '--runtime', $paths.Runtime, '--profile', $paths.Profile,
        '--repo-root', ([string]$ctx.Root), '--allowed-json', $allowPath, '--max-files', [string]$MaxSourceFiles)
    if ($UseProject) {
        $driverArgs += @('--use-project', '--copilot-project', $copilotName)
    }
    foreach ($f in $packFiles) { $driverArgs += @('--pack-file', $f) }
    if ($Hold) { $driverArgs += '--hold' }

    Write-Host ("Sending the {0} pack ({1}) to Copilot{2}. A browser window opens (or the attach session is used); leave it alone until the review lands." -f $slotKey, $currentHash.Substring(0, 12), $(if ($UseProject) { " project '$copilotName'" } else { ' (normal chat)' }))
    $exit = Invoke-MetraCopilotDriver -Arguments $driverArgs
    $state = Read-MetraCopilotDriverState -Project $slotKey -Mode diff
    $summary.status = if ($exit -eq 8) { 'BUSY' } elseif ($state) { [string]$state.status } else { "DRIVER_EXIT_$exit" }
    $summary.chat = if ($state) { [string](Get-MetraProp -Object $state -Name 'chat' -Default '') } else { $null }

    if ($summary.status -ne 'REVIEW_READY') {
        $note = if ($exit -eq 8) { 'Another Copilot driver run is active; wait for it to finish.' }
        elseif ($state) { [string](Get-MetraProp -Object $state -Name 'note' -Default '') } else { '' }
        Write-Warning ("Copilot review did not complete: {0}. {1}" -f $summary.status, $note)
        if ($summary.status -eq 'AUTH_NEEDED') {
            Write-Host ("Sign in once with .\metra.ps1 inspect copilot login, or upload these files by hand: {0}" -f ($packFiles -join '; '))
        }
        Write-MetraCopilotEvidenceHint -State $state
        # Metra's own checks passed above; BoodleBox may take the code-pack gate once (diff only; plans stay Copilot).
        $summary.fallback = Invoke-MetraBoodleReviewFallback -Kind diff -Name $slotKey -CopilotStatus $summary.status `
            -CopilotChat ([string]$summary.chat) -NoImport:$NoImport
        return [PSCustomObject]$summary
    }
    return Complete-MetraCopilotDiffReview -SlotKey $slotKey -State $state -Summary $summary -NoImport:$NoImport -Hold:$Hold
}

function Write-MetraCopilotEvidenceHint {
    [CmdletBinding()]
    param($State)

    if ($null -eq $State) { return }
    $evidence = Get-MetraProp -Object $State -Name 'evidence' -Default $null
    if ($null -ne $evidence) {
        Write-Host ("  Evidence: {0} (page HTML beside it)" -f [string](Get-MetraProp -Object $evidence -Name 'screenshot' -Default ''))
    }
}

function Add-MetraCopilotLedgerRow {
    <#
    .SYNOPSIS
        Append one JSONL row to the Copilot chat ledger (conversation lifecycle).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Row
    )

    $paths = Get-MetraCopilotReviewPaths
    New-Item -ItemType Directory -Path $paths.Runtime -Force | Out-Null
    $payload = [ordered]@{}
    foreach ($k in @($Row.Keys)) { $payload[$k] = $Row[$k] }
    if (-not $payload.Contains('atUtc') -or [string]::IsNullOrWhiteSpace([string]$payload['atUtc'])) {
        $payload['atUtc'] = [datetime]::UtcNow.ToString('yyyy-MM-ddTHH:mm:ssZ')
    }
    $url = [string]($payload['conversationUrl'])
    if (-not [string]::IsNullOrWhiteSpace($url) -and -not $payload.Contains('conversationId')) {
        if ($url -match '/conversation/([^/?#]+)') { $payload['conversationId'] = $Matches[1] }
    }
    Add-Content -LiteralPath $paths.Ledger -Value (($payload | ConvertTo-Json -Compress -Depth 6)) -Encoding utf8
}

function Test-MetraCopilotDeleteAfterImportEnabled {
    <#
    .SYNOPSIS
        Opt-in gate for post-import Copilot chat delete. Off by default until the delete driver High findings are fixed.
    .NOTES
        Set METRA_COPILOT_DELETE_AFTER_IMPORT=1 (or true/yes) to enable. Plan chats never delete regardless.
    #>
    [CmdletBinding()]
    param()

    $v = [string]$env:METRA_COPILOT_DELETE_AFTER_IMPORT
    if ([string]::IsNullOrWhiteSpace($v)) { return $false }
    return ($v -match '^(?i)1|true|yes$')
}

function Test-MetraCopilotChatDeleteEligible {
    <#
    .SYNOPSIS
        True when a Copilot review chat may be deleted after verified import evidence.
    .NOTES
        Import result is authoritative. REVIEW_READY alone is never enough. Hold / round2 / hash mismatch block.
        Auto-delete is also off unless METRA_COPILOT_DELETE_AFTER_IMPORT is set (fence for known driver bugs).
    #>
    [CmdletBinding()]
    param(
        [bool]$Imported,
        [string]$ConversationUrl,
        [string]$ExpectHash,
        [string]$ActualHash,
        [string]$Status,
        [switch]$Hold,
        [switch]$UnresolvedRound2,
        [ValidateSet('diff', 'plan')][string]$Mode = 'diff'
    )

    # Plan chats stay in Copilot for cumulative context (2026-12-15 lane split).
    if ($Mode -eq 'plan') { return $false }
    if (-not (Test-MetraCopilotDeleteAfterImportEnabled)) { return $false }
    if ($Hold -or $UnresolvedRound2) { return $false }
    if (-not $Imported) { return $false }
    if ([string]::IsNullOrWhiteSpace($ConversationUrl) -or $ConversationUrl -notmatch '/conversation/') { return $false }
    $statusU = ([string]$Status).ToUpperInvariant()
    if (@('ROUND2_NEEDS_ATTENTION', 'COPILOT_REFUSED', 'REPLY_INCOMPLETE', 'REPLY_TIMEOUT',
            'SEND_BLOCKED', 'AUTH_NEEDED', 'NO_VERIFIED_CHAT') -contains $statusU) {
        return $false
    }
    $expect = ([string]$ExpectHash).Trim().ToLowerInvariant()
    $actual = ([string]$ActualHash).Trim().ToLowerInvariant()
    if ([string]::IsNullOrWhiteSpace($expect) -or [string]::IsNullOrWhiteSpace($actual) -or $expect -ne $actual) {
        return $false
    }
    return $true
}

function Invoke-MetraCopilotDeleteChat {
    <#
    .SYNOPSIS
        Best-effort verified delete of one Copilot conversation after import. Never undoes import.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Project,
        [Parameter(Mandatory)][string]$ConversationUrl,
        [Parameter(Mandatory)][string]$ExpectHash,
        [string]$Mode = 'diff'
    )

    $paths = Get-MetraCopilotReviewPaths
    $driverArgs = @(
        'delete-chat',
        '--project', $Project,
        '--runtime', $paths.Runtime,
        '--profile', $paths.Profile,
        '--conversation-url', $ConversationUrl,
        '--expect-hash', $ExpectHash.Trim().ToLowerInvariant()
    )
    $exit = Invoke-MetraCopilotDriver -Arguments $driverArgs
    $state = Read-MetraCopilotDriverState -Project $Project -Mode 'delete-chat'
    $status = if ($exit -eq 8) { 'BUSY' } elseif ($state) { [string]$state.status } else { "DRIVER_EXIT_$exit" }
    return [PSCustomObject]@{
        exitCode         = $exit
        status           = $status
        conversationUrl  = $ConversationUrl
        expectHash       = $ExpectHash
        mode             = $Mode
        note             = if ($state) { [string](Get-MetraProp -Object $state -Name 'note' -Default '') } else { '' }
    }
}

function Complete-MetraCopilotDiffReview {
    <#
    .SYNOPSIS
        Import a REVIEW_READY diff review (driver state) unless -NoImport. Never affirms the gate.
        After verified import, best-effort delete of the disposable Copilot chat (skipped on -Hold).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey,
        [Parameter(Mandatory)]$State,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Summary,
        [switch]$NoImport,
        [switch]$Hold
    )

    $summary = $Summary
    $slotKey = $SlotKey
    $state = $State
    $summary.verdict = [string](Get-MetraProp -Object $state -Name 'verdict' -Default '')
    $summary.reviewFile = [string](Get-MetraProp -Object $state -Name 'reviewFile' -Default '')
    $summary.deleted = $false
    $summary.deleteStatus = $null
    $echoed = [bool](Get-MetraProp -Object $state -Name 'contentHashEchoed' -Default $false)
    $chatUrl = [string](Get-MetraProp -Object $state -Name 'chat' -Default $(if ($summary.chat) { $summary.chat } else { '' }))
    if (-not [string]::IsNullOrWhiteSpace($chatUrl)) { $summary.chat = $chatUrl }
    $expectHash = [string](Get-MetraProp -Object $summary -Name 'contentHash' -Default '')
    if ([string]::IsNullOrWhiteSpace($expectHash)) {
        $expectHash = [string](Get-MetraProp -Object $state -Name 'contentHash' -Default '')
    }
    if (-not $echoed) {
        $summary.importError = 'Copilot did not echo the contentHash; review saved but not imported.'
        Write-Warning $summary.importError
    }
    elseif ($NoImport) {
        Write-Host ("Copilot review saved (not imported): {0}" -f $summary.reviewFile)
    }
    else {
        try {
            $imp = Import-MetraInspectExternalReview -Name $slotKey -Path $summary.reviewFile
            $summary.imported = [bool]$imp.ok
            $summary.verdict = [string]$imp.verdict
            $importHash = [string](Get-MetraProp -Object $imp -Name 'contentHash' -Default '')
            if ($summary.imported) {
                Add-MetraCopilotLedgerRow -Row @{
                    project          = $slotKey
                    mode             = 'diff'
                    status           = 'IMPORTED'
                    imported         = $true
                    conversationUrl  = $chatUrl
                    contentHash      = $importHash
                    verdict          = $summary.verdict
                    reviewFile       = $summary.reviewFile
                }
                if (Test-MetraCopilotChatDeleteEligible -Imported:$true -ConversationUrl $chatUrl `
                        -ExpectHash $expectHash -ActualHash $importHash -Status ([string]$summary.status) -Hold:$Hold) {
                    try {
                        $del = Invoke-MetraCopilotDeleteChat -Project $slotKey -ConversationUrl $chatUrl `
                            -ExpectHash $importHash -Mode diff
                        $summary.deleteStatus = $del.status
                        $summary.deleted = ($del.status -eq 'DELETED')
                        if (-not $summary.deleted) {
                            Write-Warning ("Copilot chat delete did not confirm: {0}. Import kept. {1}" -f $del.status, $del.note)
                        }
                        else {
                            Write-Host ("Copilot review chat deleted: {0}" -f $chatUrl)
                        }
                    }
                    catch {
                        Write-Warning ("Copilot chat delete failed (import kept): {0}" -f $_.Exception.Message)
                        $summary.deleteStatus = 'DELETE_FAILED'
                    }
                }
            }
        }
        catch {
            $summary.importError = $_.Exception.Message
            Write-Warning ("Copilot review saved but import failed: {0}. File: {1}" -f $summary.importError, $summary.reviewFile)
        }
    }
    Write-Host ("Copilot verdict for {0}: {1}. Gate not affirmed; affirm with .\metra.ps1 inspect gate affirm -Name {0} when you agree." -f $slotKey, $(if ($summary.verdict) { $summary.verdict } else { '(none)' }))
    return [PSCustomObject]$summary
}

function Invoke-MetraInspectCopilotPlan {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string]$Name,
        [switch]$Latest,
        [string]$Path,
        [string]$Fragment,
        [string]$CopilotProject,
        [switch]$Hold,
        [switch]$CheckOnly,
        [switch]$UseProject,
        [switch]$NewChat
    )

    if ([string]::IsNullOrWhiteSpace($Name)) {
        throw 'inspect copilot plan requires -Name <Project>.'
    }
    $resolved = Resolve-MetraInspectPlanPath -Latest:$Latest -Path $Path -Fragment $Fragment
    if ($resolved.ListOnly) {
        throw 'inspect copilot plan needs -Latest, -Path <plan>, or a plan filename fragment.'
    }
    if (-not $resolved.Ok) { throw $resolved.Error }
    $planFull = [System.IO.Path]::GetFullPath([string]$resolved.Path)
    $planText = [System.IO.File]::ReadAllText($planFull, (Get-MetraUtf8NoBomEncoding))
    $planHash = Get-MetraInspectSha256HexUtf8 -Text $planText

    $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode plan
    if (-not $ctx.Ok) { throw $ctx.Error }
    $slotKey = [string]$ctx.Project
    $copilotName = Resolve-MetraCopilotProjectName -Project $slotKey -Override $CopilotProject
    $gate = Test-MetraCopilotPlanSendReady -PlanPath $planFull -PlanHash $planHash -PlanText $planText -NewChat:$NewChat
    $summary = [ordered]@{
        project        = $slotKey
        mode           = 'plan'
        copilotProject = $copilotName
        planPath       = $planFull
        planHash       = $planHash
        status         = 'CHECK_OK'
        verdict        = $null
        chat           = $null
        reviewFile     = $null
        saved          = $false
        stickyReuse    = $false
        passCount      = $null
    }
    if (-not $gate.Ok) {
        $summary.status = [string]$gate.Status
        Write-Warning ("Copilot plan send refused: {0}. {1}" -f $gate.Status, $gate.Reason)
        return [PSCustomObject]$summary
    }
    if ($CheckOnly) {
        Write-Host ("Copilot check-only: plan {0} (planHash {1}) ready for {2}. Nothing sent." -f $planFull, $planHash.Substring(0, 12), $slotKey)
        return [PSCustomObject]$summary
    }
    $targetLabel = if ($UseProject) { "Copilot project '$copilotName'" } else { 'Copilot (normal chat)' }
    if (-not $PSCmdlet.ShouldProcess($targetLabel, "Upload plan $planFull and request a review")) {
        $summary.status = 'WHATIF'
        return [PSCustomObject]$summary
    }
    # Clear sticky only after ShouldProcess so -WhatIf / -CheckOnly never mutate plan-sticky.json.
    if ($NewChat) {
        Reset-MetraCopilotPlanSticky -PlanPath $planFull
    }

    # Scrubbed plan pack (same text the plan adapter gets from pack-only plan); clipboard left alone.
    $pack = Invoke-MetraInspectPackOnly -Mode plan -Name $slotKey -Path $planFull -NoClipboard
    $paths = Get-MetraCopilotReviewPaths
    New-Item -ItemType Directory -Path $paths.Runtime -Force | Out-Null
    $statePath = Join-Path $paths.Runtime ("{0}.plan.state.json" -f $slotKey)
    Remove-Item -LiteralPath $statePath -ErrorAction SilentlyContinue

    $sticky = Get-MetraCopilotPlanSticky -PlanPath $planFull
    $reuseUrl = ''
    if (-not $NewChat -and $null -ne $sticky) {
        $stickyProject = [string](Get-MetraProp -Object $sticky -Name 'project' -Default '')
        if (-not [string]::IsNullOrWhiteSpace($stickyProject) -and $stickyProject -ne $slotKey) {
            Write-Warning ("Sticky plan chat belongs to project '{0}', not '{1}'; clearing sticky and opening a fresh chat." -f $stickyProject, $slotKey)
            Reset-MetraCopilotPlanSticky -PlanPath $planFull
            $sticky = $null
        }
        else {
            $reuseUrl = [string](Get-MetraProp -Object $sticky -Name 'conversationUrl' -Default '')
        }
    }
    $summary.stickyReuse = -not [string]::IsNullOrWhiteSpace($reuseUrl)

    $driverArgs = [System.Collections.Generic.List[string]]::new()
    foreach ($a in @('plan', '--project', $slotKey, '--hash', $planHash,
            '--runtime', $paths.Runtime, '--profile', $paths.Profile, '--pack-file', ([string]$pack.Path))) {
        [void]$driverArgs.Add($a)
    }
    if ($UseProject) {
        $driverArgs.AddRange([string[]]@('--use-project', '--copilot-project', $copilotName))
    }
    if ($Hold) { [void]$driverArgs.Add('--hold') }
    if (-not [string]::IsNullOrWhiteSpace($reuseUrl)) {
        $driverArgs.AddRange([string[]]@('--conversation-url', $reuseUrl))
    }
    # Remember which plan this run reviews, so a reply recovered later with step read-reply can be filed.
    $requestPath = Join-Path $paths.Runtime ("{0}.plan.request.json" -f $slotKey)
    Write-MetraAtomicUtf8Text -Path $requestPath -Text ((@{ planPath = $planFull; planHash = $planHash } | ConvertTo-Json) + "`n")
    $reuseNote = if ($summary.stickyReuse) { ' Reusing sticky plan chat.' } else { '' }
    Write-Host ("Sending plan {0} to Copilot.{1} A browser window opens (or the attach session is used); leave it alone until the review lands." -f [System.IO.Path]::GetFileName($planFull), $reuseNote)
    $exit = Invoke-MetraCopilotDriver -Arguments @($driverArgs.ToArray())
    $state = Read-MetraCopilotDriverState -Project $slotKey -Mode plan
    $status = if ($exit -eq 8) { 'BUSY' } elseif ($state) { [string]$state.status } else { "DRIVER_EXIT_$exit" }

    # Dead sticky chat: drop conversation URL only, keep passCount/lastPlanHash, retry once with a fresh opener.
    # Failed reuse does not increment passCount; clearing the whole sticky entry would reset the five-pass fence.
    if ($summary.stickyReuse -and $status -in @('CHAT_GONE', 'NO_VERIFIED_CHAT')) {
        Write-Warning ("Sticky plan chat was gone ({0}); clearing conversation URL and retrying once with a fresh chat." -f $status)
        $priorSticky = Get-MetraCopilotPlanSticky -PlanPath $planFull
        $keptPass = if ($null -ne $priorSticky) { [int](Get-MetraProp -Object $priorSticky -Name 'passCount' -Default 0) } else { 0 }
        $keptHash = if ($null -ne $priorSticky) { [string](Get-MetraProp -Object $priorSticky -Name 'lastPlanHash' -Default '') } else { '' }
        $keptProject = if ($null -ne $priorSticky) { [string](Get-MetraProp -Object $priorSticky -Name 'project' -Default $slotKey) } else { $slotKey }
        [void](Set-MetraCopilotPlanSticky -PlanPath $planFull -ConversationUrl '' -ConversationId '' `
            -PassCount $keptPass -LastPlanHash $keptHash -Project $keptProject)
        $summary.stickyReuse = $false
        $freshArgs = [System.Collections.Generic.List[string]]::new()
        foreach ($a in @('plan', '--project', $slotKey, '--hash', $planHash,
                '--runtime', $paths.Runtime, '--profile', $paths.Profile, '--pack-file', ([string]$pack.Path))) {
            [void]$freshArgs.Add($a)
        }
        if ($UseProject) {
            $freshArgs.AddRange([string[]]@('--use-project', '--copilot-project', $copilotName))
        }
        if ($Hold) { [void]$freshArgs.Add('--hold') }
        Remove-Item -LiteralPath $statePath -ErrorAction SilentlyContinue
        $exit = Invoke-MetraCopilotDriver -Arguments @($freshArgs.ToArray())
        $state = Read-MetraCopilotDriverState -Project $slotKey -Mode plan
        $status = if ($exit -eq 8) { 'BUSY' } elseif ($state) { [string]$state.status } else { "DRIVER_EXIT_$exit" }
    }

    $summary.status = $status
    $summary.chat = if ($state) { [string](Get-MetraProp -Object $state -Name 'chat' -Default '') } else { $null }
    if ($summary.status -ne 'REVIEW_READY') {
        $note = if ($exit -eq 8) { 'Another Copilot driver run is active; wait for it to finish.' }
        elseif ($state) { [string](Get-MetraProp -Object $state -Name 'note' -Default '') } else { '' }
        Write-Warning ("Copilot plan review did not complete: {0}. {1}" -f $summary.status, $note)
        Write-MetraCopilotEvidenceHint -State $state
        return [PSCustomObject]$summary
    }
    return Save-MetraCopilotPlanReview -SlotKey $slotKey -PlanPath $planFull -PlanHash $planHash -State $state -Summary $summary -Hold:$Hold
}

function Save-MetraCopilotPlanReview {
    <#
    .SYNOPSIS
        File a REVIEW_READY plan review (driver state) beside the inspect slot. The plan stays unapproved.
        Plan adapter chats are retained (not deleted) so the reviewer keeps build context.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey,
        [Parameter(Mandatory)][string]$PlanPath,
        [Parameter(Mandatory)][string]$PlanHash,
        [Parameter(Mandatory)]$State,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Summary,
        [switch]$Hold
    )

    $slotKey = $SlotKey
    $planFull = $PlanPath
    $planHash = $PlanHash
    $state = $State
    $summary = $Summary
    $summary.deleted = $false
    $summary.deleteStatus = $null
    $reviewSource = [string](Get-MetraProp -Object $state -Name 'reviewFile' -Default '')
    $body = [System.IO.File]::ReadAllText($reviewSource, (Get-MetraUtf8NoBomEncoding))
    $summary.verdict = [string](Get-MetraProp -Object $state -Name 'verdict' -Default '')
    $chatUrl = [string](Get-MetraProp -Object $state -Name 'chat' -Default $(if ($summary.chat) { $summary.chat } else { '' }))
    if (-not [string]::IsNullOrWhiteSpace($chatUrl)) { $summary.chat = $chatUrl }
    if (-not $body.Contains($planHash)) {
        Write-Warning ("Copilot did not echo the planHash; review left at {0} and not filed." -f $reviewSource)
        $summary.reviewFile = $reviewSource
        return [PSCustomObject]$summary
    }
    $scrub = Invoke-MetraAskSecretsScrubText -Text $body
    if ($scrub.Refuse) { throw ("Plan review refused by secrets scrub: {0}" -f $scrub.Reason) }
    $out = Get-MetraCopilotPlanReviewPaths -SlotKey $slotKey
    $meta = [ordered]@{
        schemaVersion = 1
        project       = $slotKey
        planPath      = $planFull
        planHash      = $planHash
        verdict       = $summary.verdict
        reviewer      = 'Microsoft 365 Copilot'
        chat          = $summary.chat
        savedAtUtc    = [datetime]::UtcNow.ToString('o')
        approved      = $false
    }
    [void](Ensure-MetraInspectSlotDirectory -SlotKey $slotKey)
    Write-MetraAtomicUtf8Text -Path $out.BodyPath -Text ([string]$scrub.Text)
    Write-MetraAtomicUtf8Text -Path $out.MetaPath -Text (($meta | ConvertTo-Json -Depth 4) + "`n")
    $summary.reviewFile = $out.BodyPath
    $summary.saved = $true
    Add-MetraCopilotLedgerRow -Row @{
        project          = $slotKey
        mode             = 'plan'
        status           = 'IMPORTED'
        imported         = $true
        conversationUrl  = $chatUrl
        planHash         = $planHash
        contentHash      = $planHash
        verdict          = $summary.verdict
        reviewFile       = $summary.reviewFile
        retainChat       = $true
    }
    # Plan chats are never auto-deleted (lane split 2026-12-15). -Hold still means keep the browser open during the run.
    if ($Hold) { $summary.deleteStatus = 'RETAINED_HOLD' } else { $summary.deleteStatus = 'RETAINED' }

    # Sticky: only successful REVIEW_READY filings increment passCount (failed reuse does not).
    $prior = Get-MetraCopilotPlanSticky -PlanPath $planFull
    $nextPass = 1
    if ($null -ne $prior) {
        $nextPass = [int](Get-MetraProp -Object $prior -Name 'passCount' -Default 0) + 1
    }
    $stickyEntry = Set-MetraCopilotPlanSticky -PlanPath $planFull -ConversationUrl $chatUrl `
        -PassCount $nextPass -LastPlanHash $planHash -Project $slotKey
    $summary.passCount = [int]$stickyEntry.passCount
    Write-Host ("Copilot plan verdict for {0}: {1}. Saved to {2}. Chat retained (sticky pass {3}/{4}). The plan is not approved until you approve it." -f $slotKey, $(if ($summary.verdict) { $summary.verdict } else { '(none)' }), $out.BodyPath, $summary.passCount, $script:MetraCopilotPlanMaxPasses)
    return [PSCustomObject]$summary
}

function Invoke-MetraInspectCopilotCleanup {
    <#
    .SYNOPSIS
        Delete leftover imported Copilot review chats (conversation-level ledger reduce).
    .NOTES
        Age defaults to 1 hour from the latest import/delete event. -OlderThanHours 0 bypasses age only.
        Plan-mode chats are never cleanup candidates (retained for review context).
        BUSY (active driver lock) skips safely without competing for the browser.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string]$Name,
        [double]$OlderThanHours = 1.0
    )

    $paths = Get-MetraCopilotReviewPaths
    New-Item -ItemType Directory -Path $paths.Runtime -Force | Out-Null
    $filterProject = $null
    $cleanupAll = $true
    if (-not [string]::IsNullOrWhiteSpace($Name)) {
        $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode diff
        if (-not $ctx.Ok) { throw $ctx.Error }
        $filterProject = [string]$ctx.Project
        $cleanupAll = $false
    }
    $label = if ($filterProject) { "Copilot chats for $filterProject" } else { 'Copilot chats (all projects)' }
    if (-not $PSCmdlet.ShouldProcess($label, "Delete imported review conversations older than $OlderThanHours hour(s)")) {
        return [PSCustomObject]@{ mode = 'cleanup'; status = 'WHATIF'; project = $filterProject }
    }
    $driverArgs = [System.Collections.Generic.List[string]]::new()
    foreach ($a in @('cleanup', '--runtime', $paths.Runtime, '--profile', $paths.Profile,
            '--older-than-hours', ([string]$OlderThanHours))) { [void]$driverArgs.Add($a) }
    if ($cleanupAll) {
        [void]$driverArgs.Add('--cleanup-all')
        [void]$driverArgs.Add('--project')
        [void]$driverArgs.Add('Metra')
    }
    else {
        $driverArgs.AddRange([string[]]@('--project', $filterProject))
    }
    Write-Host ("Cleaning up Copilot review chats{0} (age floor {1}h)." -f $(if ($filterProject) { " for $filterProject" } else { '' }), $OlderThanHours)
    $exit = Invoke-MetraCopilotDriver -Arguments @($driverArgs.ToArray())
    $stateProject = if ($filterProject) { $filterProject } else { 'Metra' }
    $state = Read-MetraCopilotDriverState -Project $stateProject -Mode cleanup
    if ($exit -eq 8) {
        Write-Warning 'Cleanup skipped: another Copilot driver run holds the browser lock.'
        return [PSCustomObject]@{
            mode = 'cleanup'; status = 'BUSY'; project = $filterProject
            deleted = 0; failed = 0; skipped = 0; note = 'locked'
        }
    }
    $status = if ($state) { [string]$state.status } else { "DRIVER_EXIT_$exit" }
    $result = [PSCustomObject]@{
        mode           = 'cleanup'
        status         = $status
        project        = $filterProject
        exitCode       = $exit
        deleted        = if ($state) { [int](Get-MetraProp -Object $state -Name 'deleted' -Default 0) } else { 0 }
        failed         = if ($state) { [int](Get-MetraProp -Object $state -Name 'failed' -Default 0) } else { 0 }
        skipped        = if ($state) { [int](Get-MetraProp -Object $state -Name 'skipped' -Default 0) } else { 0 }
        candidateCount = if ($state) { [int](Get-MetraProp -Object $state -Name 'candidateCount' -Default 0) } else { 0 }
        note           = if ($state) { [string](Get-MetraProp -Object $state -Name 'note' -Default '') } else { '' }
    }
    Write-Host ("Copilot cleanup: status={0}; deleted={1}; failed={2}; skipped={3}; candidates={4}" -f `
            $result.status, $result.deleted, $result.failed, $result.skipped, $result.candidateCount)
    return $result
}

function Show-MetraInspectCopilotStatus {
    [CmdletBinding()]
    param(
        [string]$Name
    )

    $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode diff
    if (-not $ctx.Ok) { throw $ctx.Error }
    $slotKey = [string]$ctx.Project
    $paths = Get-MetraCopilotReviewPaths
    $rows = @()
    if (Test-Path -LiteralPath $paths.Ledger -PathType Leaf) {
        $rows = @(Get-Content -LiteralPath $paths.Ledger -Tail 200 | ForEach-Object {
                try { $_ | ConvertFrom-Json } catch { $null }
            } | Where-Object { $_ -and [string]$_.project -eq $slotKey } | Select-Object -Last 5)
    }
    $result = [PSCustomObject]@{
        project        = $slotKey
        diff           = Read-MetraCopilotDriverState -Project $slotKey -Mode diff
        plan           = Read-MetraCopilotDriverState -Project $slotKey -Mode plan
        recentChats    = $rows
        profileExists  = Test-Path -LiteralPath $paths.Profile
        runtime        = $paths.Runtime
    }
    # metra.ps1 discards the CLI return value, so status prints its own summary.
    Write-Host ("Copilot review lane for {0}" -f $slotKey)
    Write-Host ("  Copilot project: {0}" -f (Resolve-MetraCopilotProjectName -Project $slotKey))
    Write-Host ("  Browser profile: {0}" -f $(if ($result.profileExists) { "$($paths.Profile) (run inspect copilot login if Copilot asks to sign in)" } else { "missing; run .\metra.ps1 inspect copilot login first" }))
    $sessionPath = Join-Path $paths.Runtime 'session.json'
    Write-Host ("  Attach session: {0}" -f $(if (Test-Path -LiteralPath $sessionPath -PathType Leaf) { "recorded in $sessionPath (inspect copilot session status to check it)" } else { 'none (inspect copilot session start opens one)' }))
    foreach ($m in @('diff', 'plan')) {
        $s = $result.$m
        if ($s) {
            Write-Host ("  Last {0}: {1} at {2}; verdict={3}; chat={4}" -f $m, $s.status, $s.updatedUtc,
                $(if (Get-MetraProp -Object $s -Name 'verdict' -Default '') { $s.verdict } else { '(none)' }),
                $(if (Get-MetraProp -Object $s -Name 'chat' -Default '') { $s.chat } else { '(none)' }))
        }
        else {
            Write-Host ("  Last {0}: (no run yet)" -f $m)
        }
    }
    return $result
}

function Write-MetraCopilotStateSummary {
    <#
    .SYNOPSIS
        Print the useful fields of a session / snapshot / step driver state (metra.ps1 discards return values).
    #>
    [CmdletBinding()]
    param($State, [int]$ExitCode)

    if ($ExitCode -eq 8) {
        Write-Warning 'BUSY: another Copilot driver run is active. Wait for it, or check it with inspect copilot status.'
        return
    }
    if ($null -eq $State) {
        Write-Warning ("Copilot driver exited {0} without a state file." -f $ExitCode)
        return
    }
    Write-Host ("Copilot {0}: {1}" -f [string]$State.mode, [string]$State.status)
    foreach ($name in @('action', 'url', 'chat', 'port', 'verdict', 'reviewFile', 'screenshot', 'note')) {
        $v = Get-MetraProp -Object $State -Name $name -Default $null
        if ($null -ne $v -and -not [string]::IsNullOrWhiteSpace([string]$v)) { Write-Host ("  {0}: {1}" -f $name, $v) }
    }
    foreach ($name in @('problems', 'buttons')) {
        $v = @(Get-MetraProp -Object $State -Name $name -Default @())
        if ($v.Count -gt 0) { Write-Host ("  {0}: {1}" -f $name, ($v -join ' | ')) }
    }
    foreach ($t in @(Get-MetraProp -Object $State -Name 'tabs' -Default @())) {
        $u = if ($t -is [string]) { $t } else { [string](Get-MetraProp -Object $t -Name 'url' -Default '') }
        Write-Host ("  tab: {0}" -f $u)
    }
    $last = [string](Get-MetraProp -Object $State -Name 'lastArticle' -Default '')
    if (-not [string]::IsNullOrWhiteSpace($last)) {
        $lines = @($last -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 12)
        Write-Host '  last reply (tail):'
        $lines | ForEach-Object { Write-Host ("    {0}" -f $_) }
    }
    Write-MetraCopilotEvidenceHint -State $State
}

function Invoke-MetraInspectCopilotSession {
    <#
    .SYNOPSIS
        inspect copilot session start|stop|status: the attach browser that stays open between runs.
    .NOTES
        The debugging port listens on 127.0.0.1 only, but any local program could drive the signed-in window
        while it runs. Start it for a review session and stop it when done.
    #>
    [CmdletBinding()]
    param(
        [ValidateSet('start', 'stop', 'status')][string]$Action = 'status'
    )

    $paths = Get-MetraCopilotReviewPaths
    New-Item -ItemType Directory -Path $paths.Runtime -Force | Out-Null
    $exit = Invoke-MetraCopilotDriver -Arguments @('session', $Action, '--runtime', $paths.Runtime, '--profile', $paths.Profile)
    $state = Read-MetraCopilotDriverState -Project 'Metra' -Mode session
    Write-MetraCopilotStateSummary -State $state -ExitCode $exit
    return [PSCustomObject]@{ mode = 'session'; action = $Action; exitCode = $exit; state = $state }
}

function Invoke-MetraInspectCopilotSnapshot {
    <#
    .SYNOPSIS
        inspect copilot snapshot: read-only look at the attach session tab (URL, screenshot, last reply, buttons).
    #>
    [CmdletBinding()]
    param()

    $paths = Get-MetraCopilotReviewPaths
    $exit = Invoke-MetraCopilotDriver -Arguments @('snapshot', '--runtime', $paths.Runtime, '--profile', $paths.Profile)
    $state = Read-MetraCopilotDriverState -Project 'Metra' -Mode snapshot
    Write-MetraCopilotStateSummary -State $state -ExitCode $exit
    return [PSCustomObject]@{ mode = 'snapshot'; exitCode = $exit; state = $state }
}

function Invoke-MetraInspectCopilotStep {
    <#
    .SYNOPSIS
        inspect copilot step <goto|open-project|click-code|send|read-reply>: one action in the attach session tab.
    .NOTES
        send posts exactly one message (text from -TextFile, attachments from -File); nothing retries.
        read-reply checks the reply on screen against the current pack hash (diff) or the last plan request
        (-PlanReview), saves it only when every check passes, then imports (diff) or files (plan) it as the
        normal lane would. -Round2 skips the quoted-last-line check for a round 2 reply.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][ValidateSet('goto', 'open-project', 'click-code', 'send', 'read-reply')][string]$Action,
        [string]$Name,
        [string]$CopilotProject,
        [string]$Url,
        [string]$TextFile,
        [string[]]$File = @(),
        [switch]$PlanReview,
        [switch]$Round2,
        [switch]$NoImport
    )

    $paths = Get-MetraCopilotReviewPaths
    $driverArgs = [System.Collections.Generic.List[string]]::new()
    foreach ($a in @('step', $Action, '--runtime', $paths.Runtime, '--profile', $paths.Profile)) { [void]$driverArgs.Add($a) }
    $slotKey = $null
    $planRequest = $null
    $hash = $null

    switch ($Action) {
        'goto' {
            if ([string]::IsNullOrWhiteSpace($Url)) { throw 'inspect copilot step goto needs -Url <https Copilot URL>.' }
            $driverArgs.AddRange([string[]]@('--url', $Url))
        }
        'open-project' {
            $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode diff
            if (-not $ctx.Ok) { throw $ctx.Error }
            $slotKey = [string]$ctx.Project
            $copilotName = Resolve-MetraCopilotProjectName -Project $slotKey -Override $CopilotProject
            $driverArgs.AddRange([string[]]@('--project', $slotKey, '--copilot-project', $copilotName))
        }
        'send' {
            if ([string]::IsNullOrWhiteSpace($TextFile) -or -not (Test-Path -LiteralPath $TextFile -PathType Leaf)) {
                throw 'inspect copilot step send needs -TextFile <file holding the message>.'
            }
            $driverArgs.AddRange([string[]]@('--text-file', [System.IO.Path]::GetFullPath($TextFile)))
            foreach ($f in @($File)) {
                if (-not (Test-Path -LiteralPath $f -PathType Leaf)) { throw "Attachment not found: $f" }
                $driverArgs.AddRange([string[]]@('--file', [System.IO.Path]::GetFullPath($f)))
            }
            if (-not $PSCmdlet.ShouldProcess('Copilot attach session', 'Send one message')) {
                return [PSCustomObject]@{ mode = 'step'; action = $Action; status = 'WHATIF' }
            }
        }
        'read-reply' {
            $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode diff
            if (-not $ctx.Ok) { throw $ctx.Error }
            $slotKey = [string]$ctx.Project
            if ($PlanReview) {
                $requestPath = Join-Path $paths.Runtime ("{0}.plan.request.json" -f $slotKey)
                if (-not (Test-Path -LiteralPath $requestPath -PathType Leaf)) {
                    throw "No plan request recorded for '$slotKey'. Send the plan with inspect copilot plan first."
                }
                $planRequest = Get-Content -LiteralPath $requestPath -Raw | ConvertFrom-Json
                $hash = [string]$planRequest.planHash
                $driverArgs.AddRange([string[]]@('--review-mode', 'plan'))
            }
            else {
                $hash = Get-MetraInspectDiffContentHash -SlotKey $slotKey
                if ([string]::IsNullOrWhiteSpace($hash)) {
                    throw "No current assess contentHash for '$slotKey'. Build the pack first."
                }
            }
            $driverArgs.AddRange([string[]]@('--project', $slotKey, '--hash', $hash))
            if ($Round2) { [void]$driverArgs.Add('--no-last-line') }
        }
    }

    $exit = Invoke-MetraCopilotDriver -Arguments @($driverArgs.ToArray())
    $state = Read-MetraCopilotDriverState -Project $(if ($slotKey) { $slotKey } else { 'Metra' }) -Mode step
    Write-MetraCopilotStateSummary -State $state -ExitCode $exit
    $result = [PSCustomObject]@{ mode = 'step'; action = $Action; exitCode = $exit; state = $state; review = $null }
    if ($Action -ne 'read-reply' -or $exit -ne 0) { return $result }

    $kind = if ($PlanReview) { 'plan' } else { 'diff' }
    $reviewState = Read-MetraCopilotDriverState -Project $slotKey -Mode $kind
    if ($null -eq $reviewState -or [string]$reviewState.status -ne 'REVIEW_READY') { return $result }
    $summary = [ordered]@{
        project = $slotKey; mode = $kind; status = 'REVIEW_READY'; verdict = $null
        chat = [string](Get-MetraProp -Object $reviewState -Name 'chat' -Default ''); reviewFile = $null
        imported = $false; importError = $null; gateAffirmed = $false; saved = $false
    }
    if ($PlanReview) {
        $result.review = Save-MetraCopilotPlanReview -SlotKey $slotKey -PlanPath ([string]$planRequest.planPath) `
            -PlanHash $hash -State $reviewState -Summary $summary
    }
    else {
        $summary.contentHash = $hash
        $result.review = Complete-MetraCopilotDiffReview -SlotKey $slotKey -State $reviewState -Summary $summary -NoImport:$NoImport
    }
    return $result
}

function Invoke-MetraInspectCopilotReview {
    <#
    .SYNOPSIS
        CLI body for .\metra.ps1 inspect copilot [diff|plan|login|status|session|snapshot|step|cleanup].
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [ValidateSet('diff', 'plan', 'login', 'status', 'session', 'snapshot', 'step', 'cleanup')][string]$Mode = 'diff',
        [string]$Action,
        [string]$Url,
        [string]$TextFile,
        [string[]]$File = @(),
        [switch]$PlanReview,
        [switch]$Round2,
        [string]$Name,
        [switch]$Latest,
        [string]$Path,
        [string]$Fragment,
        [string]$CopilotProject,
        [int]$MaxSourceFiles = 5,
        [switch]$Hold,
        [switch]$NoImport,
        [switch]$CheckOnly,
        [switch]$UseProject,
        [switch]$NewChat,
        [double]$OlderThanHours = 1.0
    )

    switch ($Mode) {
        'login' {
            $paths = Get-MetraCopilotReviewPaths
            New-Item -ItemType Directory -Path $paths.Runtime -Force | Out-Null
            Write-Host 'Opening Copilot with the Metra review profile. Sign in if asked, then close the window.'
            $exit = Invoke-MetraCopilotDriver -Arguments @('login', '--runtime', $paths.Runtime, '--profile', $paths.Profile)
            return [PSCustomObject]@{ mode = 'login'; exitCode = $exit; profile = $paths.Profile }
        }
        'status' {
            return Show-MetraInspectCopilotStatus -Name $Name
        }
        'session' {
            $sessionAction = if ([string]::IsNullOrWhiteSpace($Action)) { 'status' } else { $Action }
            return Invoke-MetraInspectCopilotSession -Action $sessionAction
        }
        'snapshot' {
            return Invoke-MetraInspectCopilotSnapshot
        }
        'cleanup' {
            return Invoke-MetraInspectCopilotCleanup -Name $Name -OlderThanHours $OlderThanHours
        }
        'step' {
            if ([string]::IsNullOrWhiteSpace($Action)) {
                throw 'inspect copilot step needs an action: goto, open-project, click-code, send, or read-reply.'
            }
            return Invoke-MetraInspectCopilotStep -Action $Action -Name $Name -CopilotProject $CopilotProject -Url $Url `
                -TextFile $TextFile -File $File -PlanReview:$PlanReview -Round2:$Round2 -NoImport:$NoImport
        }
        'plan' {
            return Invoke-MetraInspectCopilotPlan -Name $Name -Latest:$Latest -Path $Path -Fragment $Fragment `
                -CopilotProject $CopilotProject -Hold:$Hold -CheckOnly:$CheckOnly -UseProject:$UseProject -NewChat:$NewChat
        }
        default {
            return Invoke-MetraInspectCopilotDiff -Name $Name -CopilotProject $CopilotProject -MaxSourceFiles $MaxSourceFiles `
                -Hold:$Hold -NoImport:$NoImport -CheckOnly:$CheckOnly -UseProject:$UseProject
        }
    }
}
