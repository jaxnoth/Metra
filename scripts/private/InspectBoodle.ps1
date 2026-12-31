#Requires -Version 7.0
# BoodleBox review lane: required external reviewer for code (diff) packs; optional emergency path for plans.
# Manual / primary diff imports use reviewKind primary and count toward the external-review gate.
# Auto-fallback from a failed Copilot diff keeps reviewKind fallback. Plans stay on Copilot by default
# (no plan auto-fallback). Plan: plans/boodlebox-lane.plan.md; Decision 2026-12-15 external review lanes.
# Nothing here affirms the gate or approves a plan.
#
# Acceptance states: Sent and Complete come from the driver's send sequence, Valid from its review checks
# (the same checks as Copilot), Accepted only when inspect review import (diff) or the plan filing (plan) succeeds
# against the immutable submission manifest: same hash as the current pack or plan, and for diffs the same
# branch and HEAD as when the review was sent.

function Get-MetraBoodleGitTarget {
    <#
    .SYNOPSIS
        Branch name and HEAD commit of a project root, or Error when either cannot be read.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root
    )

    $branch = (& git -C $Root branch --show-current 2>$null | Select-Object -First 1)
    $head = (& git -C $Root rev-parse HEAD 2>$null | Select-Object -First 1)
    $branch = if ($branch) { ([string]$branch).Trim() } else { '' }
    $head = if ($head) { ([string]$head).Trim() } else { '' }
    $err = $null
    if ([string]::IsNullOrWhiteSpace($branch)) { $err = "No branch checked out in $Root (detached HEAD); a diff review needs a branch." }
    elseif ($head -notmatch '^[0-9a-f]{40}$') { $err = "Cannot read HEAD in $Root." }
    return [PSCustomObject]@{ Branch = $branch; Head = $head; Error = $err }
}

function New-MetraBoodleSummary {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Project,
        [Parameter(Mandatory)][ValidateSet('diff', 'plan')][string]$Kind,
        [Parameter(Mandatory)][string]$Bot,
        [string]$Trigger,
        [string]$CopilotChat,
        [switch]$Fallback
    )

    $reviewKind = if ($Fallback) { 'fallback' } else { 'primary' }
    return [ordered]@{
        project      = $Project
        lane         = 'review'
        mode         = $Kind
        reviewer     = "BoodleBox $Bot"
        bot          = $Bot
        reviewKind   = $reviewKind
        trigger      = $(if ($Trigger) { $Trigger } else { 'manual' })
        copilotChat  = $CopilotChat
        status       = 'CHECK_OK'
        reasons      = @()
        attempt      = $null
        chat         = $null
        verdict      = $null
        reviewFile   = $null
        acceptance   = [ordered]@{ sent = $false; complete = $false; valid = $false; accepted = $false }
        imported     = $false
        importError  = $null
        deleted      = $false
        deleteStatus = $null
        laneReady    = (Test-MetraBoodleLaneReady -Lane review)
        gateAffirmed = $false
    }
}

function Test-MetraBoodleDeleteAfterImportEnabled {
    <#
    .SYNOPSIS
        Post-import BoodleBox chat delete for diff reviews. On by default; set METRA_BOODLE_DELETE_AFTER_IMPORT=0 to disable.
    .NOTES
        Plan / research / media chats are never deleted by this gate. Mirrors Copilot's dispose-after-import intent
        for disposable code-review chats (live UI probe 2026-12-16).
    #>
    [CmdletBinding()]
    param()

    $v = [string]$env:METRA_BOODLE_DELETE_AFTER_IMPORT
    if ([string]::IsNullOrWhiteSpace($v)) { return $true }
    return -not ($v -match '^(?i)0|false|no|off$')
}

function Test-MetraBoodleChatDeleteEligible {
    <#
    .SYNOPSIS
        True when a BoodleBox review chat may be deleted after verified diff import.
    .NOTES
        Diff only. Import result is authoritative. REPLY_READY alone is never enough. -NoImport blocks.
    #>
    [CmdletBinding()]
    param(
        [bool]$Imported,
        [string]$ChatUrl,
        [string]$ExpectHash,
        [string]$ActualHash,
        [ValidateSet('diff', 'plan')][string]$Mode = 'diff',
        [switch]$NoImport
    )

    if ($Mode -ne 'diff') { return $false }
    if (-not (Test-MetraBoodleDeleteAfterImportEnabled)) { return $false }
    if ($NoImport) { return $false }
    if (-not $Imported) { return $false }
    if ([string]::IsNullOrWhiteSpace($ChatUrl) -or -not (Test-MetraBoodleChatUrl -Url $ChatUrl)) { return $false }
    $expect = ([string]$ExpectHash).Trim().ToLowerInvariant()
    $actual = ([string]$ActualHash).Trim().ToLowerInvariant()
    if ([string]::IsNullOrWhiteSpace($expect) -or [string]::IsNullOrWhiteSpace($actual) -or $expect -ne $actual) {
        return $false
    }
    return $true
}

function Test-MetraBoodleChatUrl {
    [CmdletBinding()]
    param([string]$Url)

    return ([string]$Url) -match '(?i)^https://box\.boodle\.ai/c/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
}

function Invoke-MetraBoodleDeleteChat {
    <#
    .SYNOPSIS
        Best-effort verified delete of one BoodleBox conversation after import. Never undoes import.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Project,
        [Parameter(Mandatory)][string]$ChatUrl,
        [Parameter(Mandatory)][string]$ExpectHash
    )

    $paths = Get-MetraBoodlePaths
    $driverArgs = @(
        'delete-chat',
        '--project', $Project,
        '--runtime', $paths.Runtime,
        '--profile', $paths.Profile,
        '--chat-url', $ChatUrl,
        '--expect-hash', $ExpectHash.Trim().ToLowerInvariant()
    )
    $exit = Invoke-MetraBoodleDriver -Arguments $driverArgs
    $state = Read-MetraBoodleDriverState -Project $Project -Label 'delete-chat'
    $status = if ($state) { [string]$state.status } else { "DRIVER_EXIT_$exit" }
    $note = if ($state) { [string](Get-MetraProp -Object $state -Name 'note' -Default '') } else { '' }
    return [PSCustomObject]@{
        exitCode         = $exit
        status           = $status
        chat             = $ChatUrl
        expectHash       = $ExpectHash.Trim().ToLowerInvariant()
        mode             = 'diff'
        note             = $note
    }
}

function Complete-MetraBoodleDiffChatDelete {
    <#
    .SYNOPSIS
        After ACCEPTED diff import, optionally delete the disposable BoodleBox chat.
        ExpectHash is the submission pack hash; ActualHash is the import-bound contentHash.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Summary,
        [Parameter(Mandatory)][string]$ExpectHash,
        [Parameter(Mandatory)][string]$ActualHash,
        [switch]$NoImport
    )

    $Summary.deleted = $false
    $Summary.deleteStatus = $null
    $chat = [string]$Summary.chat
    if (-not (Test-MetraBoodleChatDeleteEligible -Imported:([bool]$Summary.imported) -ChatUrl $chat `
                -ExpectHash $ExpectHash -ActualHash $ActualHash -Mode diff -NoImport:$NoImport)) {
        return
    }
    try {
        $del = Invoke-MetraBoodleDeleteChat -Project $SlotKey -ChatUrl $chat -ExpectHash $ActualHash
        $Summary.deleteStatus = [string]$del.status
        $Summary.deleted = ($del.status -eq 'DELETED')
        if ($Summary.deleted) {
            Write-Host ("BoodleBox review chat deleted: {0}" -f $chat)
        }
        else {
            Write-Warning ("BoodleBox review chat delete did not confirm: {0}. {1}" -f $del.status, $del.note)
        }
    }
    catch {
        $Summary.deleteStatus = 'DELETE_FAILED'
        Write-Warning ("BoodleBox review chat delete failed: {0}" -f $_.Exception.Message)
    }
}

function Resolve-MetraBoodleBot {
    <#
    .SYNOPSIS
        Normalize a BoodleBox bot handle. Defaults to boodlebox.reviewBot when -Bot is empty.
    #>
    [CmdletBinding()]
    param(
        [string]$Bot,
        [ValidateSet('reviewBot', 'researchBot', 'imageBot')][string]$ConfigKey = 'reviewBot'
    )

    return Resolve-MetraBoodleHandle -Bot $Bot -ConfigKey $ConfigKey
}

function Assert-MetraBoodleLaneUsable {
    <#
    .SYNOPSIS
        Config and project gates shared by every review run. Returns a refusal status, or '' when usable.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Project
    )

    if (-not [bool](Get-MetraBoodleConfig).enabled) { return 'BOODLE_DISABLED' }
    try {
        $null = Get-MetraProjectRegistry
    }
    catch {
        return 'REGISTRY_UNAVAILABLE'
    }
    if (-not (Test-MetraBoodleProjectAllowed -Project $Project)) { return 'PROJECT_OPTED_OUT' }
    return ''
}

function Complete-MetraBoodleSummaryFromState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Summary,
        $State,
        [int]$ExitCode
    )

    $Summary.status = if ($ExitCode -eq 8) { 'BUSY' } elseif ($State) { [string]$State.status } else { "DRIVER_EXIT_$ExitCode" }
    if ($State) {
        $Summary.attempt = [string](Get-MetraProp -Object $State -Name 'attempt' -Default '')
        $Summary.chat = [string](Get-MetraProp -Object $State -Name 'chat' -Default '')
        $Summary.verdict = [string](Get-MetraProp -Object $State -Name 'verdict' -Default '')
        $Summary.reviewFile = [string](Get-MetraProp -Object $State -Name 'reviewFile' -Default '')
        $acc = Get-MetraProp -Object $State -Name 'acceptance' -Default $null
        if ($null -ne $acc) {
            foreach ($k in @('sent', 'complete', 'valid')) {
                $Summary.acceptance[$k] = [bool](Get-MetraProp -Object $acc -Name $k -Default $false)
            }
        }
        # Metra's own checks of a diff review: read check, cases answered, whether it counts for the gate.
        $Summary.checks = Get-MetraProp -Object $State -Name 'checks' -Default $null
        $problems = @(Get-MetraProp -Object $State -Name 'problems' -Default @())
        if ($problems.Count -gt 0) { $Summary.reasons = $problems }
    }
}

function Write-MetraBoodleOutcome {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Summary,
        $State
    )

    if ($Summary.status -eq 'BUSY') {
        Write-Warning 'BUSY: another BoodleBox driver run is active; wait for it to finish.'
        return
    }
    if ($Summary.acceptance.accepted) { return }
    $note = if ($State) { [string](Get-MetraProp -Object $State -Name 'note' -Default '') } else { '' }
    Write-Warning ("BoodleBox {0} review for {1} did not reach Accepted: {2}. {3}" -f $Summary.mode, $Summary.project, $Summary.status, $note)
    foreach ($r in @($Summary.reasons)) { Write-Host ("  - {0}" -f $r) }
    if ($Summary.status -in @('REVIEW_NOT_PROVEN_READ', 'REVIEW_INCOMPLETE', 'REVIEW_UNSETTLED') -and $Summary.reviewFile) {
        Write-Host ("  Saved for reading: {0}" -f $Summary.reviewFile)
    }
    if ($Summary.status -eq 'POST_SEND_UNRESOLVED' -and $Summary.attempt) {
        Write-Host ("  Not resent. Read it with .\metra.ps1 inspect boodle step read-reply -Attempt {0}, or close it with inspect boodle abandon -Attempt {0}." -f $Summary.attempt)
    }
    if ($Summary.status -eq 'AUTH_NEEDED') {
        Write-Host '  Sign in once with .\metra.ps1 inspect boodle login.'
    }
    if ($State) {
        $shot = [string](Get-MetraProp -Object $State -Name 'screenshot' -Default '')
        if ($shot) { Write-Host ("  Evidence: {0}" -f $shot) }
    }
}

function Get-MetraBoodleDiffPack {
    <#
    .SYNOPSIS
        Local validation for a diff review (same as the Copilot lane): current contentHash, complete pack, handoff
        bound to that hash. Throws on any failure; these are never fallback triggers.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey
    )

    $currentHash = Get-MetraInspectDiffContentHash -SlotKey $SlotKey
    if ([string]::IsNullOrWhiteSpace($currentHash)) {
        throw "No current assess contentHash for '$SlotKey'. Run .\metra.ps1 inspect prepare-code -Name $SlotKey (or bite pack) first."
    }
    # The assess hash must still describe the tree on disk; otherwise the review would be filed
    # under a hash for code nobody reviewed.
    $fresh = Get-MetraInspectDiffAssessFreshness -SlotKey $SlotKey
    if (-not $fresh.Fresh) {
        throw ("Not sending {0} to BoodleBox: {1}" -f $SlotKey, $fresh.Detail)
    }
    $contract = Get-MetraInspectReviewContractPaths -SlotKey $SlotKey
    $packFiles = @($contract.HandoffPath, $contract.ManifestPath, $contract.ReviewStatePath, $contract.PackDiffPath)
    $missing = @($packFiles | Where-Object { -not (Test-Path -LiteralPath $_ -PathType Leaf) })
    if ($missing.Count -gt 0) {
        throw ("Pack is incomplete for '{0}' (missing: {1}). Run .\metra.ps1 inspect prepare-code -Name {0} or inspect pack-only." -f $SlotKey, ($missing -join ', '))
    }
    $enc = Get-MetraUtf8NoBomEncoding
    $handoffText = [System.IO.File]::ReadAllText($contract.HandoffPath, $enc)
    $handoffHash = if ($handoffText -match '(?m)^contentHash:\s*([0-9a-f]{64})\s*$') { $Matches[1] } else { '' }
    if ($handoffHash -ne $currentHash) {
        throw ("Pack is stale for '{0}': handoff contentHash={1}, current={2}. Rebuild the pack before sending it to BoodleBox." -f $SlotKey, $(if ($handoffHash) { $handoffHash } else { '(none)' }), $currentHash)
    }
    $texts = @($packFiles | ForEach-Object {
            [PSCustomObject]@{ Label = [System.IO.Path]::GetFileName($_); Text = [System.IO.File]::ReadAllText($_, $enc) }
        })
    return [PSCustomObject]@{
        Hash      = $currentHash
        PackFiles = $packFiles
        PackText  = [System.IO.File]::ReadAllText($contract.PackDiffPath, $enc)
        Texts     = $texts
    }
}

function Get-MetraBoodleRound2AllowList {
    <#
    .SYNOPSIS
        Source files round 2 may send: the changed files, then the project's other tracked source files, minus any
        file that fails the outbound checks. The unchanged ones let a reviewer settle a case that depends on code
        the pack does not carry.
        Policy: eligibility only permits. Round 2 attaches only files the reviewer named, and every candidate must
        pass the outbound checks (never-send, secrets, personal data), be tracked source with a listed extension,
        and be at most 400KB. To bound the scan, at most 500 unchanged files are read per call; changed files are
        always scanned.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Project,
        [Parameter(Mandatory)][AllowEmptyString()][string]$PackText,
        [Parameter(Mandatory)][string]$Root
    )

    $out = @()
    $enc = Get-MetraUtf8NoBomEncoding
    $extensions = @($script:MetraCopilotSourceExtensions) + @('.swift', '.kt', '.java', '.go', '.rs', '.html', '.css')
    $changed = @(Get-MetraInspectPackFileListFromText -PackText $PackText | ForEach-Object { ([string]$_).Trim().Replace('\', '/') })
    $trackedRaw = @(& git -C $Root -c core.quotepath=off ls-files 2>$null)
    $gitExit = $LASTEXITCODE
    if ($gitExit -ne 0) {
        Write-Warning ("Round 2 tracked-file enumeration failed (git ls-files exit {0}) for {1}; only changed pack files are eligible." -f $gitExit, $Root)
        $trackedRaw = @()
    }
    $tracked = @($trackedRaw | ForEach-Object { [string]$_ })
    $rootFull = [System.IO.Path]::GetFullPath($Root)
    $changedSet = @{}
    foreach ($c in $changed) { $changedSet[[string]$c] = $true }
    $unchangedScans = 0
    foreach ($rel in @(@($changed) + @($tracked) | Where-Object { $_ } | Select-Object -Unique)) {
        if ($extensions -notcontains [System.IO.Path]::GetExtension($rel).ToLowerInvariant()) { continue }
        $full = [System.IO.Path]::GetFullPath((Join-Path $rootFull $rel))
        if (-not (Test-MetraPathWithinRoot -Path $full -Root $rootFull)) { continue }
        if (-not (Test-Path -LiteralPath $full -PathType Leaf) -or (Get-Item -LiteralPath $full).Length -gt 400KB) { continue }
        if (-not $changedSet.ContainsKey($rel)) {
            $unchangedScans++
            if ($unchangedScans -gt 500) { continue }
        }
        $text = try { [System.IO.File]::ReadAllText($full, $enc) } catch { $null }
        if ($null -eq $text) { continue }
        $check = Test-MetraBoodleOutbound -Project $Project -Paths @($rel) -Texts @([PSCustomObject]@{ Label = $rel; Text = $text })
        if ($check.Ok) { $out += $rel } else { Write-Verbose ("Round 2 excludes {0}: {1}" -f $rel, $check.Status) }
    }
    return @($out)
}

function Get-MetraBoodleReviewChecks {
    <#
    .SYNOPSIS
        The driver's check record for a saved diff review, or $null when there is none that fits this exact file.
    .NOTES
        Only files in the BoodleBox replies folder qualify, and the record must match the file's SHA-256 and the
        contentHash, so an edited or pasted review has no checks. This binds the record to the saved bytes inside
        Metra's local runtime; it is not proof of who wrote the reply. A passing case check means every case was
        answered, not that the answers are correct.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ReviewPath,
        [Parameter(Mandatory)][string]$ContentHash
    )

    $replies = Join-Path (Get-MetraBoodlePaths).Runtime 'replies'
    $recordPath = "$ReviewPath.checks.json"
    if (-not (Test-MetraPathWithinRoot -Path $ReviewPath -Root $replies)) { return $null }
    if (-not (Test-Path -LiteralPath $recordPath -PathType Leaf)) { return $null }
    try {
        $rec = Get-Content -LiteralPath $recordPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        $expected = [int]$rec.casesExpected
        $answered = [int]$rec.casesAnswered
        $sha = (Get-FileHash -LiteralPath $ReviewPath -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
    }
    catch {
        Write-Warning ("Review check record not readable: {0} ({1})" -f $recordPath, $_.Exception.Message)
        return $null
    }
    if (([string]$rec.sha256).ToLowerInvariant() -ne $sha -or [string]$rec.contentHash -ne $ContentHash) { return $null }
    return [PSCustomObject]@{
        Status        = [string]$rec.status
        ReadCheck     = [string]$rec.readCheck
        CaseCheck     = if ($expected -eq 0) { 'no numbered cases' } else { '{0} of {1} answered' -f $answered, $expected }
        CountsForGate = ($rec.countsForGate -eq $true -and [string]$rec.readCheck -eq 'passed' -and
            [string]::IsNullOrEmpty([string]$rec.status) -and $answered -eq $expected)
    }
}

function Invoke-MetraInspectBoodleDiff {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string]$Name,
        [string]$Bot,
        [int]$MaxSourceFiles = 5,
        [string]$Trigger,
        [string]$CopilotChat,
        [switch]$Fallback,
        [switch]$NoImport,
        [switch]$CheckOnly
    )

    $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode diff
    if (-not $ctx.Ok) { throw $ctx.Error }
    $slotKey = [string]$ctx.Project
    $handle = Resolve-MetraBoodleBot -Bot $Bot
    $summary = New-MetraBoodleSummary -Project $slotKey -Kind diff -Bot $handle -Trigger $Trigger -CopilotChat $CopilotChat -Fallback:$Fallback
    $refusal = Assert-MetraBoodleLaneUsable -Project $slotKey
    if ($refusal) {
        $summary.status = $refusal
        Write-Warning ("BoodleBox review refused for {0}: {1}." -f $slotKey, $refusal)
        return [PSCustomObject]$summary
    }

    $pack = Get-MetraBoodleDiffPack -SlotKey $slotKey
    $summary.contentHash = $pack.Hash
    $listed = @(Get-MetraInspectPackFileListFromText -PackText $pack.PackText)
    $check = Test-MetraBoodleOutbound -Project $slotKey -Paths $listed -Texts $pack.Texts
    if (-not $check.Ok) {
        $summary.status = $check.Status
        $summary.reasons = $check.Reasons
        Write-Warning ("BoodleBox review refused for {0}: {1}. Nothing sent; Copilot is unaffected." -f $slotKey, $check.Status)
        foreach ($r in $check.Reasons) { Write-Host ("  - {0}" -f $r) }
        return [PSCustomObject]$summary
    }
    $target = Get-MetraBoodleGitTarget -Root ([string]$ctx.Root)
    if ($target.Error) { throw $target.Error }
    $summary.gateBranch = $target.Branch
    $summary.gateHead = $target.Head
    if (-not $summary.laneReady) {
        if ($Fallback) {
            $summary.status = 'LANE_NOT_READY'
            Write-Warning 'BoodleBox fallback skipped: LANE_NOT_READY (the review lane has not passed its live acceptance run).'
            return [PSCustomObject]$summary
        }
        Write-Warning 'LANE_NOT_READY: the BoodleBox review lane has not passed its live acceptance run; this run counts as part of it.'
    }
    $allowed = @()
    if ($CheckOnly) {
        # Check-only exists to report eligibility, so building the list (the scan) is its job.
        if ($MaxSourceFiles -gt 0) {
            $allowed = @(Get-MetraBoodleRound2AllowList -Project $slotKey -PackText $pack.PackText -Root ([string]$ctx.Root))
        }
        Write-Host ("BoodleBox check-only: pack for {0} matches contentHash {1}; outbound checks passed; {2} file(s) eligible for round 2; {3} at {4}. Nothing sent." -f `
                $slotKey, $pack.Hash.Substring(0, 12), $allowed.Count, $target.Branch, $target.Head.Substring(0, 12))
        return [PSCustomObject]$summary
    }
    if (-not $PSCmdlet.ShouldProcess("BoodleBox $handle", "Upload the $slotKey pack and request a review")) {
        $summary.status = 'WHATIF'
        return [PSCustomObject]$summary
    }
    # Built only once the send is confirmed, so -WhatIf describes the run without doing the scan.
    if ($MaxSourceFiles -gt 0) {
        $allowed = @(Get-MetraBoodleRound2AllowList -Project $slotKey -PackText $pack.PackText -Root ([string]$ctx.Root))
    }

    $paths = Get-MetraBoodlePaths
    New-Item -ItemType Directory -Path $paths.Runtime -Force | Out-Null
    $allowPath = Join-Path $paths.Runtime ("{0}.allowed.json" -f $slotKey)
    Write-MetraAtomicUtf8Text -Path $allowPath -Text (ConvertTo-Json -InputObject @($allowed) -Depth 2)
    $statePath = Join-Path $paths.Runtime ("{0}.review-diff.state.json" -f $slotKey)
    Remove-Item -LiteralPath $statePath -ErrorAction SilentlyContinue

    $driverArgs = @('review', '--kind', 'diff', '--project', $slotKey, '--bot', $handle, '--hash', $pack.Hash,
        '--runtime', $paths.Runtime, '--profile', $paths.Profile, '--repo-root', ([string]$ctx.Root),
        '--allowed-json', $allowPath, '--max-files', [string]$MaxSourceFiles,
        '--gate-branch', $target.Branch, '--gate-head', $target.Head,
        '--timeout', [string][int](Get-MetraBoodleConfig).replyTimeoutSec)
    foreach ($f in $pack.PackFiles) { $driverArgs += @('--pack-file', $f) }
    if ($Trigger) { $driverArgs += @('--trigger', $Trigger) }
    if ($CopilotChat) { $driverArgs += @('--copilot-chat', $CopilotChat) }

    Write-Host ("Sending the {0} pack ({1}) to BoodleBox {2}. A browser window opens (or the session is used); leave it alone until the review lands." -f $slotKey, $pack.Hash.Substring(0, 12), $handle)
    $exit = Invoke-MetraBoodleDriver -Arguments $driverArgs
    $state = Read-MetraBoodleDriverState -Project $slotKey -Label 'review-diff'
    Complete-MetraBoodleSummaryFromState -Summary $summary -State $state -ExitCode $exit
    if ($summary.status -eq 'REVIEW_READY') {
        Complete-MetraBoodleDiffReview -SlotKey $slotKey -Root ([string]$ctx.Root) -Summary $summary -NoImport:$NoImport
    }
    Write-MetraBoodleOutcome -Summary $summary -State $state
    return [PSCustomObject]$summary
}

function Complete-MetraBoodleDiffReview {
    <#
    .SYNOPSIS
        Accept a Valid diff review: bind it to its submission manifest, then import with primary or fallback labels.
    .NOTES
        Rejected as stale (nothing filed) when the pack hash changed or the branch moved while the review ran.
        reviewKind primary is the required code-pack gate path; fallback is only for Copilot-side auto-fallback.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey,
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Summary,
        [switch]$NoImport
    )

    $sub = Read-MetraBoodleSubmission -Attempt ([string]$Summary.attempt)
    if ($null -eq $sub) {
        $Summary.status = 'SUBMISSION_MISSING'
        $Summary.importError = "No submission manifest for attempt $($Summary.attempt)."
        return
    }
    $gate = Get-MetraProp -Object $sub -Name 'gate' -Default $null
    $current = Get-MetraInspectDiffContentHash -SlotKey $SlotKey
    $target = Get-MetraBoodleGitTarget -Root $Root
    $stale = @()
    if ([string]$sub.project -ne $SlotKey) { $stale += "submission is for project $($sub.project)" }
    if ([string]$sub.kind -ne 'diff') { $stale += 'submission is not a diff review' }
    if ([string]$sub.hash -ne $current) { $stale += "pack hash changed (sent $(([string]$sub.hash).Substring(0, 12)), now $(if ($current) { $current.Substring(0, 12) } else { '(none)' }))" }
    # Reviewed-identity freshness only. Working-tree cleanliness for a bound ship identity is
    # checked by the shared Import-MetraInspectExternalReview, so every lane refuses alike.
    $identityFresh = Get-MetraInspectDiffAssessFreshness -SlotKey $SlotKey
    if (-not $identityFresh.Fresh) { $stale += "the tree no longer matches the reviewed hash: $($identityFresh.Detail)" }
    if ($null -eq $gate -or [string]$gate.head -ne $target.Head) { $stale += 'branch HEAD moved while the review ran' }
    if ($null -eq $gate -or [string]$gate.branch -ne $target.Branch) { $stale += 'a different branch is checked out' }
    $body = if ($Summary.reviewFile -and (Test-Path -LiteralPath $Summary.reviewFile -PathType Leaf)) {
        [System.IO.File]::ReadAllText($Summary.reviewFile, (Get-MetraUtf8NoBomEncoding))
    } else { '' }
    if (-not $body.Contains([string]$sub.hash)) { $stale += 'review does not echo the submitted hash' }
    if ($stale.Count -gt 0) {
        $Summary.status = 'REVIEW_STALE'
        $Summary.reasons = $stale
        $Summary.importError = 'Review rejected as stale; nothing filed.'
        return
    }
    if ($NoImport) {
        Write-Host ("BoodleBox review saved (not imported): {0}" -f $Summary.reviewFile)
        return
    }
    $reviewKind = if ([string]$Summary.reviewKind -eq 'fallback') { 'fallback' } else { 'primary' }
    $Summary.reviewKind = $reviewKind
    $labels = [ordered]@{
        reviewer      = $Summary.reviewer
        reviewKind    = $reviewKind
        copilotChat   = $Summary.copilotChat
        boodleChat    = $Summary.chat
        boodleAttempt = $Summary.attempt
        submission    = Join-Path (Get-MetraBoodlePaths).Submissions ("{0}.json" -f $Summary.attempt)
        gateBranch    = [string]$gate.branch
        gateHead      = [string]$gate.head
    }
    if ($reviewKind -eq 'fallback') { $labels.fallbackTrigger = $Summary.trigger }
    try {
        $imp = Import-MetraInspectExternalReview -Name $SlotKey -Path $Summary.reviewFile -ReviewLabels $labels
        $Summary.imported = [bool]$imp.ok
        $Summary.verdict = [string]$imp.verdict
        $Summary.importHash = [string](Get-MetraProp -Object $imp -Name 'contentHash' -Default '')
    }
    catch {
        $Summary.importError = $_.Exception.Message
        Write-Warning ("BoodleBox review saved but import failed: {0}. File: {1}" -f $Summary.importError, $Summary.reviewFile)
        return
    }
    if ($Summary.imported) {
        $Summary.status = 'ACCEPTED'
        $Summary.acceptance.accepted = $true
        if (Add-MetraBoodleAcceptance -Kind diff -Attempt ([string]$Summary.attempt) -Project $SlotKey) {
            Write-Host 'The BoodleBox review lane passed its live acceptance (one diff and one plan review Accepted) and is now ready.'
        }
        $kindNote = if ($reviewKind -eq 'fallback') { "fallback review, trigger $($Summary.trigger)" } else { 'primary code-pack review' }
        Write-Host ("BoodleBox {0} verdict for {1}: {2} ({3}). Gate not affirmed; affirm with .\metra.ps1 inspect gate affirm -Name {1} when you agree." -f `
                $Summary.bot, $SlotKey, $Summary.verdict, $kindNote)
        $expectHash = [string]$sub.hash
        $actualHash = if (-not [string]::IsNullOrWhiteSpace([string]$Summary.importHash)) {
            [string]$Summary.importHash
        }
        else {
            ''
        }
        Complete-MetraBoodleDiffChatDelete -SlotKey $SlotKey -Summary $Summary `
            -ExpectHash $expectHash -ActualHash $actualHash -NoImport:$NoImport
    }
}

function Invoke-MetraInspectBoodlePlan {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string]$Name,
        [switch]$Latest,
        [string]$Path,
        [string]$Fragment,
        [string]$Bot,
        [string]$Trigger,
        [string]$CopilotChat,
        [switch]$Fallback,
        [switch]$CheckOnly
    )

    if ([string]::IsNullOrWhiteSpace($Name)) { throw 'inspect boodle plan requires -Name <Project>.' }
    $resolved = Resolve-MetraInspectPlanPath -Latest:$Latest -Path $Path -Fragment $Fragment
    if ($resolved.ListOnly) { throw 'inspect boodle plan needs -Latest, -Path <plan>, or a plan filename fragment.' }
    if (-not $resolved.Ok) { throw $resolved.Error }
    $planFull = [System.IO.Path]::GetFullPath([string]$resolved.Path)
    $planText = [System.IO.File]::ReadAllText($planFull, (Get-MetraUtf8NoBomEncoding))
    $planHash = Get-MetraInspectSha256HexUtf8 -Text $planText

    $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode plan
    if (-not $ctx.Ok) { throw $ctx.Error }
    $slotKey = [string]$ctx.Project
    $handle = Resolve-MetraBoodleBot -Bot $Bot
    $summary = New-MetraBoodleSummary -Project $slotKey -Kind plan -Bot $handle -Trigger $Trigger -CopilotChat $CopilotChat -Fallback:$Fallback
    $summary.planPath = $planFull
    $summary.planHash = $planHash
    $refusal = Assert-MetraBoodleLaneUsable -Project $slotKey
    if ($refusal) {
        $summary.status = $refusal
        Write-Warning ("BoodleBox plan review refused for {0}: {1}." -f $slotKey, $refusal)
        return [PSCustomObject]$summary
    }
    # Plans are read from the project root or the Metra checkout (where most plans live); nothing else.
    $relPlan = $null
    foreach ($root in @([string]$ctx.Root, (Get-MetraRoot)) | Where-Object { $_ }) {
        if (Test-MetraPathWithinRoot -Path $planFull -Root $root) {
            $relPlan = [System.IO.Path]::GetRelativePath($root, $planFull).Replace('\', '/')
            break
        }
    }
    if ($null -eq $relPlan) {
        $summary.status = 'PATH_OUTSIDE_PROJECT'
        Write-Warning ("BoodleBox plan review refused: {0} is outside the project and the Metra checkout." -f $planFull)
        return [PSCustomObject]$summary
    }
    $check = Test-MetraBoodleOutbound -Project $slotKey -Paths @($relPlan) -Texts @([PSCustomObject]@{ Label = $relPlan; Text = $planText })
    if (-not $check.Ok) {
        $summary.status = $check.Status
        $summary.reasons = $check.Reasons
        Write-Warning ("BoodleBox plan review refused for {0}: {1}. Nothing sent." -f $slotKey, $check.Status)
        foreach ($r in $check.Reasons) { Write-Host ("  - {0}" -f $r) }
        return [PSCustomObject]$summary
    }
    if (-not $summary.laneReady) {
        if ($Fallback) {
            $summary.status = 'LANE_NOT_READY'
            Write-Warning 'BoodleBox fallback skipped: LANE_NOT_READY (the review lane has not passed its live acceptance run).'
            return [PSCustomObject]$summary
        }
        Write-Warning 'LANE_NOT_READY: the BoodleBox review lane has not passed its live acceptance run; this run counts as part of it.'
    }
    if ($CheckOnly) {
        Write-Host ("BoodleBox check-only: plan {0} (planHash {1}) for {2}; outbound checks passed. Nothing sent." -f $planFull, $planHash.Substring(0, 12), $slotKey)
        return [PSCustomObject]$summary
    }
    if (-not $PSCmdlet.ShouldProcess("BoodleBox $handle", "Upload plan $planFull and request a review")) {
        $summary.status = 'WHATIF'
        return [PSCustomObject]$summary
    }

    $pack = Invoke-MetraInspectPackOnly -Mode plan -Name $slotKey -Path $planFull -NoClipboard
    $packText = [System.IO.File]::ReadAllText([string]$pack.Path, (Get-MetraUtf8NoBomEncoding))
    $packCheck = Test-MetraBoodleOutbound -Project $slotKey -Texts @([PSCustomObject]@{ Label = 'plan pack'; Text = $packText })
    if (-not $packCheck.Ok) {
        $summary.status = $packCheck.Status
        $summary.reasons = $packCheck.Reasons
        Write-Warning ("BoodleBox plan review refused for {0}: {1} in the plan pack. Nothing sent." -f $slotKey, $packCheck.Status)
        return [PSCustomObject]$summary
    }
    $paths = Get-MetraBoodlePaths
    New-Item -ItemType Directory -Path $paths.Runtime -Force | Out-Null
    $statePath = Join-Path $paths.Runtime ("{0}.review-plan.state.json" -f $slotKey)
    Remove-Item -LiteralPath $statePath -ErrorAction SilentlyContinue
    $driverArgs = @('review', '--kind', 'plan', '--project', $slotKey, '--bot', $handle, '--hash', $planHash,
        '--runtime', $paths.Runtime, '--profile', $paths.Profile, '--pack-file', ([string]$pack.Path),
        '--plan-path', $planFull, '--timeout', [string][int](Get-MetraBoodleConfig).replyTimeoutSec)
    if ($Trigger) { $driverArgs += @('--trigger', $Trigger) }
    if ($CopilotChat) { $driverArgs += @('--copilot-chat', $CopilotChat) }

    Write-Host ("Sending plan {0} to BoodleBox {1}. A browser window opens (or the session is used); leave it alone until the review lands." -f [System.IO.Path]::GetFileName($planFull), $handle)
    $exit = Invoke-MetraBoodleDriver -Arguments $driverArgs
    $state = Read-MetraBoodleDriverState -Project $slotKey -Label 'review-plan'
    Complete-MetraBoodleSummaryFromState -Summary $summary -State $state -ExitCode $exit
    if ($summary.status -eq 'REVIEW_READY') {
        Save-MetraBoodlePlanReview -SlotKey $slotKey -Summary $summary
    }
    Write-MetraBoodleOutcome -Summary $summary -State $state
    return [PSCustomObject]$summary
}

function Save-MetraBoodlePlanReview {
    <#
    .SYNOPSIS
        Accept a Valid plan review: the plan must still hash to the submitted planHash. Filed beside the inspect slot
        like a Copilot plan review, with fallback labels. The plan stays unapproved.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Summary
    )

    $sub = Read-MetraBoodleSubmission -Attempt ([string]$Summary.attempt)
    if ($null -eq $sub) {
        $Summary.status = 'SUBMISSION_MISSING'
        return
    }
    $gate = Get-MetraProp -Object $sub -Name 'gate' -Default $null
    $planPath = if ($gate) { [string](Get-MetraProp -Object $gate -Name 'planPath' -Default '') } else { '' }
    $stale = @()
    if ([string]$sub.project -ne $SlotKey -or [string]$sub.kind -ne 'plan') { $stale += 'submission is for another project or kind' }
    $nowHash = if ($planPath -and (Test-Path -LiteralPath $planPath -PathType Leaf)) {
        Get-MetraInspectSha256HexUtf8 -Text ([System.IO.File]::ReadAllText($planPath, (Get-MetraUtf8NoBomEncoding)))
    } else { '' }
    if ($nowHash -ne [string]$sub.hash) { $stale += 'the plan changed while the review ran' }
    $enc = Get-MetraUtf8NoBomEncoding
    $body = if ($Summary.reviewFile -and (Test-Path -LiteralPath $Summary.reviewFile -PathType Leaf)) {
        [System.IO.File]::ReadAllText($Summary.reviewFile, $enc)
    } else { '' }
    if (-not $body.Contains([string]$sub.hash)) { $stale += 'review does not echo the planHash' }
    if ($stale.Count -gt 0) {
        $Summary.status = 'REVIEW_STALE'
        $Summary.reasons = $stale
        return
    }
    $scrub = Invoke-MetraAskSecretsScrubText -Text $body
    if ($scrub.Refuse) {
        $Summary.status = 'SECRETS_REFUSED'
        $Summary.reasons = @([string]$scrub.Reason)
        return
    }
    $out = Get-MetraCopilotPlanReviewPaths -SlotKey $SlotKey
    $reviewKind = if ([string]$Summary.reviewKind -eq 'fallback') { 'fallback' } else { 'primary' }
    $Summary.reviewKind = $reviewKind
    $meta = [ordered]@{
        schemaVersion = 1
        project       = $SlotKey
        planPath      = $planPath
        planHash      = [string]$sub.hash
        verdict       = $Summary.verdict
        reviewer      = $Summary.reviewer
        reviewKind    = $reviewKind
        copilotChat   = $Summary.copilotChat
        chat          = $Summary.chat
        boodleAttempt = $Summary.attempt
        savedAtUtc    = [datetime]::UtcNow.ToString('o')
        approved      = $false
    }
    if ($reviewKind -eq 'fallback') { $meta.fallbackTrigger = $Summary.trigger }
    [void](Ensure-MetraInspectSlotDirectory -SlotKey $SlotKey)
    Write-MetraAtomicUtf8Text -Path $out.BodyPath -Text ([string]$scrub.Text)
    Write-MetraAtomicUtf8Text -Path $out.MetaPath -Text (($meta | ConvertTo-Json -Depth 4) + "`n")
    $Summary.reviewFile = $out.BodyPath
    $Summary.status = 'ACCEPTED'
    $Summary.acceptance.accepted = $true
    if (Add-MetraBoodleAcceptance -Kind plan -Attempt ([string]$Summary.attempt) -Project $SlotKey) {
        Write-Host 'The BoodleBox review lane passed its live acceptance (one diff and one plan review Accepted) and is now ready.'
    }
    $kindNote = if ($reviewKind -eq 'fallback') { 'fallback review' } else { 'emergency/manual BoodleBox plan review' }
    Write-Host ("BoodleBox {0} plan verdict for {1}: {2} ({3}). Saved to {4}. The plan is not approved until you approve it." -f `
            $Summary.bot, $SlotKey, $(if ($Summary.verdict) { $Summary.verdict } else { '(none)' }), $kindNote, $out.BodyPath)
}

function Test-MetraBoodleFallbackEligible {
    <#
    .SYNOPSIS
        Whether a finished Copilot run may fall back to BoodleBox (plan section 5.1). Returns Eligible and Reason.
    .NOTES
        Only Copilot-side failures after Metra's own checks passed: COPILOT_REFUSED, AUTH_NEEDED, REPLY_TIMEOUT,
        DRIVER_ERROR, PROJECT_MISSING (the Copilot project is missing in Copilot's sidebar). Never BUSY, local
        validation failures (those throw before the driver runs), or any other status. Needs boodlebox.enabled,
        boodlebox.autoFallback, and a ready review lane.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$CopilotStatus
    )

    $cfg = Get-MetraBoodleConfig
    if (-not [bool]$cfg.enabled) { return [PSCustomObject]@{ Eligible = $false; Reason = 'BoodleBox is disabled (boodlebox.enabled: false).' } }
    if (-not [bool]$cfg.autoFallback) { return [PSCustomObject]@{ Eligible = $false; Reason = 'Automatic fallback is off (boodlebox.autoFallback: false).' } }
    if ($script:MetraBoodleReviewTriggers -notcontains [string]$CopilotStatus) {
        return [PSCustomObject]@{ Eligible = $false; Reason = ("{0} is not a fallback trigger." -f $(if ($CopilotStatus) { $CopilotStatus } else { '(no status)' })) }
    }
    if (-not (Test-MetraBoodleLaneReady -Lane review)) {
        return [PSCustomObject]@{ Eligible = $false; Reason = 'LANE_NOT_READY: the BoodleBox review lane has not passed its live acceptance run.' }
    }
    return [PSCustomObject]@{ Eligible = $true; Reason = ("Copilot ended with {0}." -f $CopilotStatus) }
}

function Invoke-MetraBoodleReviewFallback {
    <#
    .SYNOPSIS
        Called once by the Copilot diff lane after a run that did not complete. Runs inspect boodle diff once with
        boodlebox.reviewBot when eligible; never loops, never falls back from BoodleBox. Plan auto-fallback is
        disabled (plans stay on Copilot; Decision 2026-12-15).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('diff', 'plan')][string]$Kind,
        [Parameter(Mandatory)][string]$Name,
        [AllowEmptyString()][string]$CopilotStatus,
        [AllowEmptyString()][string]$CopilotChat,
        [string]$PlanPath,
        [switch]$NoImport
    )

    if ($Kind -eq 'plan') {
        Write-Host 'No BoodleBox fallback for plan reviews: plans stay on Copilot (retained chats).'
        return $null
    }
    $eligible = Test-MetraBoodleFallbackEligible -CopilotStatus $CopilotStatus
    if (-not $eligible.Eligible) {
        Write-Host ("No BoodleBox fallback: {0}" -f $eligible.Reason)
        return $null
    }
    Write-Host ("Copilot outcome: {0}. Falling back to BoodleBox once ({1})." -f $CopilotStatus, (Get-MetraBoodleConfig).reviewBot)
    try {
        $result = Invoke-MetraInspectBoodleDiff -Name $Name -Trigger $CopilotStatus -CopilotChat $CopilotChat -Fallback -NoImport:$NoImport
    }
    catch {
        Write-Warning ("BoodleBox fallback stopped: {0}" -f $_.Exception.Message)
        return [PSCustomObject]@{ status = 'FALLBACK_ERROR'; note = $_.Exception.Message; trigger = $CopilotStatus }
    }
    Write-Host ("Outcomes: Copilot {0}; BoodleBox {1}." -f $CopilotStatus, $result.status)
    return $result
}

function Show-MetraInspectBoodleStatus {
    [CmdletBinding()]
    param(
        [string]$Name
    )

    $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode diff
    if (-not $ctx.Ok) { throw $ctx.Error }
    $slotKey = [string]$ctx.Project
    $paths = Get-MetraBoodlePaths
    $cfg = Get-MetraBoodleConfig
    $rows = @()
    if (Test-Path -LiteralPath $paths.Ledger -PathType Leaf) {
        $rows = @(Get-Content -LiteralPath $paths.Ledger -Tail 300 | ForEach-Object {
                try { $_ | ConvertFrom-Json } catch { $null }
            } | Where-Object { $_ -and [string]$_.project -eq $slotKey } | Select-Object -Last 8)
    }
    $unresolved = @($rows | Where-Object { [string](Get-MetraProp -Object $_ -Name 'phase' -Default '') -eq 'unresolved' })
    Write-Host ("BoodleBox review lane for {0}" -f $slotKey)
    Write-Host ("  Enabled: {0}; autoFallback: {1}; reviewBot: {2}" -f $cfg.enabled, $cfg.autoFallback, $cfg.reviewBot)
    Write-Host ("  Lane ready: {0}" -f $(if (Test-MetraBoodleLaneReady -Lane review) { 'yes' } else { 'no (LANE_NOT_READY until one diff and one plan review are Accepted)' }))
    Write-Host ("  Allowed for this project: {0}" -f (Test-MetraBoodleProjectAllowed -Project $slotKey))
    Write-Host ("  Browser profile: {0}" -f $(if (Test-Path -LiteralPath $paths.Profile) { $paths.Profile } else { 'missing; run .\metra.ps1 inspect boodle login first' }))
    foreach ($kind in @('diff', 'plan')) {
        $s = Read-MetraBoodleDriverState -Project $slotKey -Label ("review-{0}" -f $kind)
        if ($s) {
            Write-Host ("  Last {0}: {1} at {2}; attempt={3}; chat={4}" -f $kind, $s.status, $s.updatedUtc,
                [string](Get-MetraProp -Object $s -Name 'attempt' -Default '(none)'), [string](Get-MetraProp -Object $s -Name 'chat' -Default '(none)'))
        }
        else {
            Write-Host ("  Last {0}: (no run yet)" -f $kind)
        }
    }
    foreach ($u in $unresolved) {
        Write-Host ("  Unresolved attempt {0} ({1}); read it with inspect boodle step read-reply -Attempt {0} or close it with inspect boodle abandon -Attempt {0}." -f $u.attempt, [string](Get-MetraProp -Object $u -Name 'chat' -Default 'no chat'))
    }
    return [PSCustomObject]@{
        project    = $slotKey
        enabled    = [bool]$cfg.enabled
        laneReady  = Test-MetraBoodleLaneReady -Lane review
        recent     = $rows
        unresolved = $unresolved
        runtime    = $paths.Runtime
    }
}

function Write-MetraBoodleStateSummary {
    [CmdletBinding()]
    param($State, [int]$ExitCode)

    if ($ExitCode -eq 8) {
        Write-Warning 'BUSY: another BoodleBox driver run is active. Wait for it, or check it with inspect boodle status.'
        return
    }
    if ($null -eq $State) {
        Write-Warning ("BoodleBox driver exited {0} without a state file." -f $ExitCode)
        return
    }
    Write-Host ("BoodleBox {0}: {1}" -f [string]$State.mode, [string]$State.status)
    foreach ($name in @('attempt', 'url', 'chat', 'port', 'picker', 'verdict', 'reviewFile', 'screenshot', 'note')) {
        $v = Get-MetraProp -Object $State -Name $name -Default $null
        if ($null -ne $v -and -not [string]::IsNullOrWhiteSpace([string]$v)) { Write-Host ("  {0}: {1}" -f $name, $v) }
    }
    foreach ($name in @('problems', 'modes')) {
        $v = @(Get-MetraProp -Object $State -Name $name -Default @())
        if ($v.Count -gt 0) { Write-Host ("  {0}: {1}" -f $name, ($v -join ' | ')) }
    }
}

function Invoke-MetraInspectBoodleStep {
    <#
    .SYNOPSIS
        inspect boodle step read-reply -Attempt ID: read (never resend) an unresolved attempt; a review attempt that
        turns out Valid is then accepted exactly as a normal run would be.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Attempt,
        [switch]$NoImport
    )

    $sub = Read-MetraBoodleSubmission -Attempt $Attempt
    if ($null -eq $sub) { throw "No submission manifest for attempt '$Attempt'." }
    $paths = Get-MetraBoodlePaths
    $project = [string]$sub.project
    $exit = Invoke-MetraBoodleDriver -Arguments @('step', 'read-reply', '--attempt', $Attempt, '--project', $project,
        '--runtime', $paths.Runtime, '--profile', $paths.Profile, '--timeout', [string][int](Get-MetraBoodleConfig).replyTimeoutSec)
    $isReview = [string](Get-MetraProp -Object $sub -Name 'lane' -Default '') -eq 'review'
    if (-not $isReview) {
        $state = Read-MetraBoodleDriverState -Project $project -Label 'step'
        Write-MetraBoodleStateSummary -State $state -ExitCode $exit
        return [PSCustomObject]@{ mode = 'step'; exitCode = $exit; state = $state }
    }
    $kind = [string]$sub.kind
    $state = Read-MetraBoodleDriverState -Project $project -Label ("review-{0}" -f $kind)
    if ($null -eq $state -or [string](Get-MetraProp -Object $state -Name 'attempt' -Default '') -ne $Attempt) {
        $state = Read-MetraBoodleDriverState -Project $project -Label 'step'
        Write-MetraBoodleStateSummary -State $state -ExitCode $exit
        return [PSCustomObject]@{ mode = 'step'; exitCode = $exit; state = $state }
    }
    $trig = [string](Get-MetraProp -Object $sub -Name 'trigger' -Default '')
    $asFallback = (-not [string]::IsNullOrWhiteSpace($trig)) -and ($trig -ne 'manual')
    $summary = New-MetraBoodleSummary -Project $project -Kind $kind -Bot ([string]$sub.bot) `
        -Trigger $trig -CopilotChat ([string](Get-MetraProp -Object $sub -Name 'copilotChat' -Default '')) -Fallback:$asFallback
    Complete-MetraBoodleSummaryFromState -Summary $summary -State $state -ExitCode $exit
    if ($summary.status -eq 'REVIEW_READY') {
        if ($kind -eq 'diff') {
            $ctx = Resolve-MetraInspectProjectContext -Name $project -Mode diff
            if (-not $ctx.Ok) { throw $ctx.Error }
            Complete-MetraBoodleDiffReview -SlotKey $project -Root ([string]$ctx.Root) -Summary $summary -NoImport:$NoImport
        }
        else {
            Save-MetraBoodlePlanReview -SlotKey $project -Summary $summary
        }
    }
    Write-MetraBoodleOutcome -Summary $summary -State $state
    return [PSCustomObject]$summary
}

function Invoke-MetraInspectBoodleReview {
    <#
    .SYNOPSIS
        CLI body for .\metra.ps1 inspect boodle [diff|plan|login|status|session|snapshot|step|abandon].
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [ValidateSet('diff', 'plan', 'login', 'status', 'session', 'snapshot', 'step', 'abandon')][string]$Mode = 'diff',
        [string]$Action,
        [string]$Attempt,
        [string]$Name,
        [switch]$Latest,
        [string]$Path,
        [string]$Fragment,
        [string]$Bot,
        [int]$MaxSourceFiles = 5,
        [switch]$NoImport,
        [switch]$CheckOnly
    )

    $paths = Get-MetraBoodlePaths
    $mutating = @{ login = 'Open the sign-in window'; step = 'Read an unresolved attempt and import it when valid'; abandon = 'Close an attempt in the ledger' }
    if ($Mode -eq 'session' -and @('start', 'stop') -contains $Action) { $mutating.session = "Session $Action" }
    if ($mutating.ContainsKey($Mode) -and -not $PSCmdlet.ShouldProcess('BoodleBox driver', $mutating[$Mode])) {
        return [PSCustomObject]@{ mode = $Mode; status = 'WHATIF' }
    }
    switch ($Mode) {
        'login' {
            New-Item -ItemType Directory -Path $paths.Runtime -Force | Out-Null
            Write-Host 'Opening BoodleBox with the Metra profile. Sign in there; the window stays open until session stop.'
            $exit = Invoke-MetraBoodleDriver -Arguments @('login', '--runtime', $paths.Runtime, '--profile', $paths.Profile, '--auth-wait', '900')
            Write-MetraBoodleStateSummary -State (Read-MetraBoodleDriverState -Project 'Metra' -Label 'login') -ExitCode $exit
            return [PSCustomObject]@{ mode = 'login'; exitCode = $exit; profile = $paths.Profile }
        }
        'status' { return Show-MetraInspectBoodleStatus -Name $Name }
        'session' {
            $sessionAction = if ([string]::IsNullOrWhiteSpace($Action)) { 'status' } else { $Action }
            if (@('start', 'stop', 'status') -notcontains $sessionAction) { throw 'inspect boodle session takes start, stop, or status.' }
            New-Item -ItemType Directory -Path $paths.Runtime -Force | Out-Null
            $exit = Invoke-MetraBoodleDriver -Arguments @('session', $sessionAction, '--runtime', $paths.Runtime, '--profile', $paths.Profile)
            $state = Read-MetraBoodleDriverState -Project 'Metra' -Label 'session'
            Write-MetraBoodleStateSummary -State $state -ExitCode $exit
            return [PSCustomObject]@{ mode = 'session'; action = $sessionAction; exitCode = $exit; state = $state }
        }
        'snapshot' {
            $exit = Invoke-MetraBoodleDriver -Arguments @('snapshot', '--runtime', $paths.Runtime, '--profile', $paths.Profile)
            $state = Read-MetraBoodleDriverState -Project 'Metra' -Label 'snapshot'
            Write-MetraBoodleStateSummary -State $state -ExitCode $exit
            return [PSCustomObject]@{ mode = 'snapshot'; exitCode = $exit; state = $state }
        }
        'step' {
            if ($Action -ne 'read-reply') { throw 'inspect boodle step takes read-reply -Attempt <id>.' }
            if ([string]::IsNullOrWhiteSpace($Attempt)) { throw 'inspect boodle step read-reply needs -Attempt <id>.' }
            return Invoke-MetraInspectBoodleStep -Attempt $Attempt -NoImport:$NoImport
        }
        'abandon' {
            if ([string]::IsNullOrWhiteSpace($Attempt)) { throw 'inspect boodle abandon needs -Attempt <id>.' }
            $sub = Read-MetraBoodleSubmission -Attempt $Attempt
            $project = if ($sub) { [string]$sub.project } else { 'Metra' }
            $exit = Invoke-MetraBoodleDriver -Arguments @('abandon', '--attempt', $Attempt, '--project', $project, '--runtime', $paths.Runtime)
            $state = Read-MetraBoodleDriverState -Project $project -Label 'abandon'
            Write-MetraBoodleStateSummary -State $state -ExitCode $exit
            return [PSCustomObject]@{ mode = 'abandon'; exitCode = $exit; state = $state }
        }
        'plan' {
            return Invoke-MetraInspectBoodlePlan -Name $Name -Latest:$Latest -Path $Path -Fragment $Fragment -Bot $Bot -CheckOnly:$CheckOnly
        }
        default {
            return Invoke-MetraInspectBoodleDiff -Name $Name -Bot $Bot -MaxSourceFiles $MaxSourceFiles -NoImport:$NoImport -CheckOnly:$CheckOnly
        }
    }
}
