#Requires -Version 7.0
# Copilot review lane: sends the current inspect pack (or a plan pack) to Microsoft 365 Copilot through the
# headed Playwright driver in tools/copilot-review, then imports the hash-bound reply. Copilot and Bing are
# the same reviewer. The verdict is a recommendation; nothing here affirms the Bing gate or approves a plan.

$script:MetraCopilotSourceExtensions = @(
    '.ps1', '.psm1', '.psd1', '.json', '.py', '.cs', '.ts', '.tsx', '.js', '.mjs', '.sql', '.yml', '.yaml', '.xml', '.sh', '.config', '.csproj'
)

function Get-MetraCopilotReviewPaths {
    <#
    .SYNOPSIS
        Driver, runtime, and browser-profile paths for the Copilot review lane.
    .NOTES
        METRA_COPILOT_RUNTIME overrides the runtime folder (default %LOCALAPPDATA%\Metra\copilot).
        The signed-in Copilot browser profile lives in <runtime>\profile.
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
    }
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
        [Parameter(Mandatory)][ValidateSet('diff', 'plan')][string]$Mode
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
        [switch]$CheckOnly
    )

    $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode diff
    if (-not $ctx.Ok) { throw $ctx.Error }
    $slotKey = [string]$ctx.Project
    $currentHash = Get-MetraInspectDiffContentHash -SlotKey $slotKey
    if ([string]::IsNullOrWhiteSpace($currentHash)) {
        throw "No current assess contentHash for '$slotKey'. Run .\metra.ps1 inspect prepare-bing -Name $slotKey (or bite pack) first."
    }

    $contract = Get-MetraInspectReviewContractPaths -SlotKey $slotKey
    $packFiles = @($contract.HandoffPath, $contract.ManifestPath, $contract.ReviewStatePath, $contract.PackDiffPath)
    $missing = @($packFiles | Where-Object { -not (Test-Path -LiteralPath $_ -PathType Leaf) })
    if ($missing.Count -gt 0) {
        throw ("Pack is incomplete for '{0}' (missing: {1}). Run .\metra.ps1 inspect prepare-bing -Name {0} or inspect pack-only." -f $slotKey, ($missing -join ', '))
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
    }
    if ($CheckOnly) {
        Write-Host ("Copilot check-only: pack for {0} matches contentHash {1}; {2} changed source file(s) eligible for round 2. Nothing sent." -f $slotKey, $currentHash.Substring(0, 12), $allowed.Count)
        return [PSCustomObject]$summary
    }
    if (-not $PSCmdlet.ShouldProcess("Copilot project '$copilotName'", "Upload the $slotKey pack and request a review")) {
        $summary.status = 'WHATIF'
        return [PSCustomObject]$summary
    }

    New-Item -ItemType Directory -Path $paths.Runtime -Force | Out-Null
    $allowPath = Join-Path $paths.Runtime ("{0}.allowed.json" -f $slotKey)
    Write-MetraAtomicUtf8Text -Path $allowPath -Text (ConvertTo-Json -InputObject @($allowed) -Depth 2)
    $statePath = Join-Path $paths.Runtime ("{0}.diff.state.json" -f $slotKey)
    Remove-Item -LiteralPath $statePath -ErrorAction SilentlyContinue

    $driverArgs = @('diff', '--project', $slotKey, '--copilot-project', $copilotName, '--hash', $currentHash,
        '--runtime', $paths.Runtime, '--profile', $paths.Profile,
        '--repo-root', ([string]$ctx.Root), '--allowed-json', $allowPath, '--max-files', [string]$MaxSourceFiles)
    foreach ($f in $packFiles) { $driverArgs += @('--pack-file', $f) }
    if ($Hold) { $driverArgs += '--hold' }

    Write-Host ("Sending the {0} pack ({1}) to Copilot. A browser window opens; leave it alone until the review lands." -f $slotKey, $currentHash.Substring(0, 12))
    $exit = Invoke-MetraCopilotDriver -Arguments $driverArgs
    $state = Read-MetraCopilotDriverState -Project $slotKey -Mode diff
    $summary.status = if ($state) { [string]$state.status } else { "DRIVER_EXIT_$exit" }
    $summary.chat = if ($state) { [string](Get-MetraProp -Object $state -Name 'chat' -Default '') } else { $null }

    if ($summary.status -ne 'REVIEW_READY') {
        $note = if ($state) { [string](Get-MetraProp -Object $state -Name 'note' -Default '') } else { '' }
        Write-Warning ("Copilot review did not complete: {0}. {1}" -f $summary.status, $note)
        if ($summary.status -eq 'AUTH_NEEDED') {
            Write-Host ("Sign in once with .\metra.ps1 inspect copilot login, or upload these files by hand: {0}" -f ($packFiles -join '; '))
        }
        return [PSCustomObject]$summary
    }

    $summary.verdict = [string](Get-MetraProp -Object $state -Name 'verdict' -Default '')
    $summary.reviewFile = [string](Get-MetraProp -Object $state -Name 'reviewFile' -Default '')
    $echoed = [bool](Get-MetraProp -Object $state -Name 'contentHashEchoed' -Default $false)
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
        [switch]$CheckOnly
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
    }
    if ($CheckOnly) {
        Write-Host ("Copilot check-only: plan {0} (planHash {1}) resolved for {2}. Nothing sent." -f $planFull, $planHash.Substring(0, 12), $slotKey)
        return [PSCustomObject]$summary
    }
    if (-not $PSCmdlet.ShouldProcess("Copilot project '$copilotName'", "Upload plan $planFull and request a review")) {
        $summary.status = 'WHATIF'
        return [PSCustomObject]$summary
    }

    # Scrubbed plan pack (same text Bing gets from pack-only plan); clipboard left alone.
    $pack = Invoke-MetraInspectPackOnly -Mode plan -Name $slotKey -Path $planFull -NoClipboard
    $paths = Get-MetraCopilotReviewPaths
    New-Item -ItemType Directory -Path $paths.Runtime -Force | Out-Null
    $statePath = Join-Path $paths.Runtime ("{0}.plan.state.json" -f $slotKey)
    Remove-Item -LiteralPath $statePath -ErrorAction SilentlyContinue

    $driverArgs = @('plan', '--project', $slotKey, '--copilot-project', $copilotName, '--hash', $planHash,
        '--runtime', $paths.Runtime, '--profile', $paths.Profile, '--pack-file', ([string]$pack.Path))
    if ($Hold) { $driverArgs += '--hold' }
    Write-Host ("Sending plan {0} to Copilot. A browser window opens; leave it alone until the review lands." -f [System.IO.Path]::GetFileName($planFull))
    $exit = Invoke-MetraCopilotDriver -Arguments $driverArgs
    $state = Read-MetraCopilotDriverState -Project $slotKey -Mode plan
    $summary.status = if ($state) { [string]$state.status } else { "DRIVER_EXIT_$exit" }
    $summary.chat = if ($state) { [string](Get-MetraProp -Object $state -Name 'chat' -Default '') } else { $null }
    if ($summary.status -ne 'REVIEW_READY') {
        $note = if ($state) { [string](Get-MetraProp -Object $state -Name 'note' -Default '') } else { '' }
        Write-Warning ("Copilot plan review did not complete: {0}. {1}" -f $summary.status, $note)
        return [PSCustomObject]$summary
    }

    $reviewSource = [string](Get-MetraProp -Object $state -Name 'reviewFile' -Default '')
    $body = [System.IO.File]::ReadAllText($reviewSource, (Get-MetraUtf8NoBomEncoding))
    $summary.verdict = [string](Get-MetraProp -Object $state -Name 'verdict' -Default '')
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
    Write-Host ("Copilot plan verdict for {0}: {1}. Saved to {2}. The plan is not approved until you approve it." -f $slotKey, $(if ($summary.verdict) { $summary.verdict } else { '(none)' }), $out.BodyPath)
    return [PSCustomObject]$summary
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

function Invoke-MetraInspectCopilotReview {
    <#
    .SYNOPSIS
        CLI body for .\metra.ps1 inspect copilot [diff|plan|login|status].
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [ValidateSet('diff', 'plan', 'login', 'status')][string]$Mode = 'diff',
        [string]$Name,
        [switch]$Latest,
        [string]$Path,
        [string]$Fragment,
        [string]$CopilotProject,
        [int]$MaxSourceFiles = 5,
        [switch]$Hold,
        [switch]$NoImport,
        [switch]$CheckOnly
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
        'plan' {
            return Invoke-MetraInspectCopilotPlan -Name $Name -Latest:$Latest -Path $Path -Fragment $Fragment `
                -CopilotProject $CopilotProject -Hold:$Hold -CheckOnly:$CheckOnly
        }
        default {
            return Invoke-MetraInspectCopilotDiff -Name $Name -CopilotProject $CopilotProject -MaxSourceFiles $MaxSourceFiles `
                -Hold:$Hold -NoImport:$NoImport -CheckOnly:$CheckOnly
        }
    }
}
