#Requires -Version 7.0
# Plan manager records: plan identity hash, per-plan lock, and the review record that backs
# plan-sticky.json. plan-sticky.json alone chooses the chat and holds pass counts; the record only
# holds results. Nothing here approves a plan or writes a gate.

$script:MetraPlanHashVersion = 2
$script:MetraPlanRecordSchemaVersion = 1
$script:MetraPlanRecordMaxResults = 50
$script:MetraPlanVerdicts = @('approve', 'changes-requested', 'blocked')

function Get-MetraPlanIdentity {
    <#
    .SYNOPSIS
        Plan hash and todo-status hash for one plan text.
    .DESCRIPTION
        The plan hash covers the whole file with line endings normalized and each front-matter todo's
        status value removed. Todo statuses get their own hash. Front matter is optional, but when it is
        present it must parse: malformed lines, duplicate keys, inline todo lists, and todos without a
        plain-text status throw, so no hash is produced. Separate from Yarn's plan hash on purpose.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text
    )

    $body = $Text.TrimStart([char]0xFEFF) -replace "`r`n?", "`n"
    $lines = $body.Split("`n")
    $todos = [System.Collections.Generic.List[string]]::new()

    if ($lines[0] -match '^---[ \t]*$') {
        $end = -1
        for ($i = 1; $i -lt $lines.Count; $i++) {
            if ($lines[$i] -match '^---[ \t]*$') { $end = $i; break }
        }
        if ($end -lt 0) { throw 'Plan front matter has no closing --- line.' }

        $topKeys = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        $currentKey = ''
        $currentInline = ''
        $dashIndent = -1
        $keyIndent = -1
        $itemKeys = $null
        $itemId = ''
        $itemStatus = ''
        $lastItemKey = ''

        for ($i = 1; $i -lt $end; $i++) {
            $line = $lines[$i]
            if ([string]::IsNullOrWhiteSpace($line)) { continue }

            if ($line -match '^(?:"([^"]+)"|([A-Za-z0-9_-]+))\s*:(?:\s+(.*))?$' -and $line -notmatch '^-\s') {
                $currentKey = if ($Matches[1]) { $Matches[1] } else { $Matches[2] }
                $currentInline = ([string]$Matches[3]).Trim()
                if (-not $topKeys.Add($currentKey)) { throw "Plan front matter repeats the key '$currentKey'." }
                if ($currentKey -ieq 'todos' -and $currentInline -and $currentInline -notmatch '^(\[\s*\]\s*)?(#.*)?$') {
                    throw 'Plan front matter todos must be a block list, not an inline value.'
                }
                continue
            }
            if ($line -match '^#') { continue }
            if (-not $currentKey -or $line -notmatch '^(\s|-(\s|$))') {
                throw "Plan front matter line $($i + 1) is malformed."
            }
            if ($currentKey -ine 'todos') { continue }
            if ($line -match '^\s*#') { continue }
            if ($currentInline -match '^\[') { throw "Plan front matter line $($i + 1) follows an empty todos list." }
            if ($line -match "^ *`t") { throw "Plan front matter line $($i + 1) is indented with a tab." }

            $indent = $line.Length - $line.TrimStart(' ').Length
            $field = $line.Substring($indent)
            if ($field -match '^-(\s+)\S' -and ($dashIndent -lt 0 -or $indent -eq $dashIndent)) {
                if ($null -ne $itemKeys) {
                    if (-not $itemStatus) { throw "Plan todo '$itemId' has no status." }
                    [void]$todos.Add("$itemId=$itemStatus")
                }
                $dashIndent = $indent
                $keyIndent = $indent + 1 + $Matches[1].Length
                $itemKeys = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
                $itemId = ''
                $itemStatus = ''
                $lastItemKey = ''
                $field = $line.Substring($keyIndent)
                $indent = $keyIndent
            }
            if ($null -eq $itemKeys -or $indent -lt $keyIndent) {
                throw "Plan front matter line $($i + 1) is malformed."
            }
            if ($indent -gt $keyIndent) {
                if ($lastItemKey -ieq 'status') { throw "Plan todo '$itemId' has a status that is not plain text." }
                continue
            }
            if ($field -notmatch '^([A-Za-z0-9_-]+)\s*:(?:\s+(.*))?$') {
                throw "Plan front matter line $($i + 1) is malformed."
            }
            $lastItemKey = $Matches[1]
            $value = ([string]$Matches[2]).Trim()
            if (-not $itemKeys.Add($lastItemKey)) { throw "Plan todo '$itemId' repeats the key '$lastItemKey'." }
            if ($lastItemKey -ieq 'id') { $itemId = $value }
            if ($lastItemKey -ieq 'status') {
                if ($value -notmatch '^(["'']?)([A-Za-z_-]+)\1\s*(#.*)?$') {
                    throw "Plan todo '$itemId' has a status that is not plain text."
                }
                $itemStatus = $Matches[2].ToLowerInvariant()
                $comment = [string]$Matches[3]
                $lines[$i] = $line.Substring(0, $line.IndexOf(':', $keyIndent) + 1) + $comment
            }
        }
        if ($null -ne $itemKeys) {
            if (-not $itemStatus) { throw "Plan todo '$itemId' has no status." }
            [void]$todos.Add("$itemId=$itemStatus")
        }
    }

    return [PSCustomObject]@{
        PlanHash        = Get-MetraInspectSha256HexUtf8 -Text ($lines -join "`n")
        PlanHashVersion = $script:MetraPlanHashVersion
        TodoHash        = Get-MetraInspectSha256HexUtf8 -Text ($todos.ToArray() -join "`n")
        TodoCount       = $todos.Count
    }
}

function Enter-MetraPlanLock {
    <#
    .SYNOPSIS
        Take the lock for one plan (or the shared store). Returns the open stream, or $null when busy.
    .NOTES
        The lock is the open file handle, so the system drops it when the owning process ends. A leftover
        file never blocks, and a reused process id cannot look like the owner. The process id inside is
        for people reading the file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Key,
        [int]$WaitMs = 0
    )

    $dir = Join-Path (Get-MetraCopilotReviewPaths).Runtime 'plan-locks'
    # Not New-Item: -WhatIf would skip it and the missing folder would look like a busy lock.
    [void][System.IO.Directory]::CreateDirectory($dir)
    $path = Join-Path $dir ((Get-MetraInspectSha256HexUtf8 -Text $Key).Substring(0, 24) + '.lock')
    $deadline = [datetime]::UtcNow.AddMilliseconds($WaitMs)
    while ($true) {
        try {
            $stream = [System.IO.File]::Open($path, [System.IO.FileMode]::OpenOrCreate, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::Read)
            break
        }
        catch [System.IO.IOException] {
            # DirectoryNotFound and similar are IOExceptions too, but the folder was just created.
            if ([datetime]::UtcNow -ge $deadline) { return $null }
            Start-Sleep -Milliseconds 50
        }
    }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes((@{ pid = $PID; key = $Key; startedUtc = [datetime]::UtcNow.ToString('o') } | ConvertTo-Json -Compress))
    $stream.SetLength(0)
    $stream.Write($bytes, 0, $bytes.Length)
    $stream.Flush()
    return $stream
}

function Get-MetraPlanRecordPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey,
        [Parameter(Mandatory)][string]$PlanPath
    )

    $slot = Resolve-MetraInspectReviewSlotRoot -SlotKey $SlotKey
    $key = Get-MetraCopilotPlanStickyKey -PlanPath $PlanPath
    $slug = [System.IO.Path]::GetFileName($key) -replace '\.plan\.md$|\.md$', '' -replace '[^a-z0-9._-]+', '-'
    if ($slug.Length -gt 60) { $slug = $slug.Substring(0, 60) }
    $short = (Get-MetraInspectSha256HexUtf8 -Text $key).Substring(0, 12)
    return Join-Path $slot.SlotRoot (Join-Path 'plan-manager' "$slug-$short.json")
}

function Read-MetraPlanRecord {
    <#
    .SYNOPSIS
        The plan record, or $null when none exists. Throws on damaged JSON, a newer schema, or a record
        for another project or plan; the file is left untouched.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey,
        [Parameter(Mandatory)][string]$PlanPath
    )

    $path = Get-MetraPlanRecordPath -SlotKey $SlotKey -PlanPath $PlanPath
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    try {
        $record = Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw "Plan record is damaged and was left untouched: $path ($($_.Exception.Message))"
    }
    $version = Get-MetraProp -Object $record -Name 'schemaVersion' -Default $null
    if ($version -isnot [long] -and $version -isnot [int]) { throw "Plan record is damaged and was left untouched: $path (no schema version)" }
    if ($version -gt $script:MetraPlanRecordSchemaVersion) { throw "Plan record has a newer schema ($version) and was left untouched: $path" }
    if ([string](Get-MetraProp -Object $record -Name 'project' -Default '') -ne $SlotKey -or
        [string](Get-MetraProp -Object $record -Name 'planPath' -Default '') -ne (Get-MetraCopilotPlanStickyKey -PlanPath $PlanPath)) {
        throw "Plan record names another project or plan and was left untouched: $path"
    }
    return $record
}

function Get-MetraPlanResultHash {
    <#
    .SYNOPSIS
        Integrity hash over every field of one result except resultHash itself.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Result)

    $parts = foreach ($name in @('complete', 'checkpoint', 'runId', 'previousRunId', 'priorPassCount', 'project', 'planPath',
            'conversationId', 'conversationUrl', 'verdict', 'packHash', 'headCommit', 'planHash', 'planHashVersion', 'todoHash',
            'evidenceHash', 'stale', 'completedUtc')) {
        $value = Get-MetraProp -Object $Result -Name $name -Default ''
        # ConvertFrom-Json turns the timestamp into a DateTime; hash one spelling of it.
        if ($value -is [datetime]) { $value = $value.ToUniversalTime().ToString('o') }
        "$name=$value"
    }
    return Get-MetraInspectSha256HexUtf8 -Text ($parts -join "`n")
}

function Get-MetraPlanLatestResult {
    [CmdletBinding()]
    param([AllowNull()]$Record)

    if ($null -eq $Record) { return $null }
    $results = @(Get-MetraProp -Object $Record -Name 'results' -Default @())
    if ($results.Count -eq 0) { return $null }
    return $results[-1]
}

function Get-MetraPlanResultProblem {
    <#
    .SYNOPSIS
        Why a saved result cannot be trusted for this saved chat, or '' when it can.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Result,
        [AllowNull()]$Sticky,
        [Parameter(Mandatory)][string]$SlotKey,
        [Parameter(Mandatory)][string]$PlanPath
    )

    if ((Get-MetraProp -Object $Result -Name 'complete' -Default $false) -ne $true) { return 'incomplete' }
    if ([string](Get-MetraProp -Object $Result -Name 'resultHash' -Default '') -ne (Get-MetraPlanResultHash -Result $Result)) { return 'altered' }
    if ([string]$Result.project -ne $SlotKey -or [string]$Result.planPath -ne (Get-MetraCopilotPlanStickyKey -PlanPath $PlanPath)) { return 'other-plan' }
    if ($null -eq $Sticky) { return 'no-saved-chat' }
    if ([string](Get-MetraProp -Object $Sticky -Name 'project' -Default '') -ne $SlotKey) { return 'other-project' }
    $chat = [string](Get-MetraProp -Object $Sticky -Name 'conversationId' -Default '')
    if (-not $chat -or [string]$Result.conversationId -ne $chat) { return 'other-conversation' }
    return ''
}

function Test-MetraPlanResultCounts {
    <#
    .SYNOPSIS
        True when the latest result is intact, came from the saved chat, and its pass was counted.
        Says nothing about whether the plan or code has moved since; callers compare hashes for that.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey,
        [Parameter(Mandatory)][string]$PlanPath
    )

    $result = Get-MetraPlanLatestResult -Record (Read-MetraPlanRecord -SlotKey $SlotKey -PlanPath $PlanPath)
    if ($null -eq $result) { return $false }
    $sticky = Get-MetraCopilotPlanSticky -PlanPath $PlanPath
    if (Get-MetraPlanResultProblem -Result $result -Sticky $sticky -SlotKey $SlotKey -PlanPath $PlanPath) { return $false }
    return ([string]$result.runId -eq [string](Get-MetraProp -Object $sticky -Name 'lastRunId' -Default ''))
}

function Add-MetraPlanResult {
    <#
    .SYNOPSIS
        Append one completed result to the plan record in a single atomic write.
    .NOTES
        The caller must hold this plan's lock (Enter-MetraPlanLock); this reads, changes, and rewrites the file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey,
        [Parameter(Mandatory)][string]$PlanPath,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Result
    )

    $record = Read-MetraPlanRecord -SlotKey $SlotKey -PlanPath $PlanPath
    $Result.project = $SlotKey
    $Result.planPath = Get-MetraCopilotPlanStickyKey -PlanPath $PlanPath
    $Result.complete = $true
    $Result.completedUtc = [datetime]::UtcNow.ToString('o')
    $entry = [PSCustomObject]$Result
    $entry | Add-Member -NotePropertyName resultHash -NotePropertyValue (Get-MetraPlanResultHash -Result $entry)

    $prior = @(if ($null -ne $record) { Get-MetraProp -Object $record -Name 'results' -Default @() })
    $results = @($prior + $entry | Select-Object -Last $script:MetraPlanRecordMaxResults)
    if ($null -eq $record) {
        $record = [PSCustomObject][ordered]@{
            schemaVersion = $script:MetraPlanRecordSchemaVersion
            project       = $SlotKey
            planPath      = $Result.planPath
            results       = @()
        }
    }
    $record.results = $results
    $path = Get-MetraPlanRecordPath -SlotKey $SlotKey -PlanPath $PlanPath
    New-Item -ItemType Directory -Path (Split-Path -Parent $path) -Force | Out-Null
    Write-MetraAtomicUtf8Text -Path $path -Text (($record | ConvertTo-Json -Depth 8) + "`n")
    return $entry
}

function Complete-MetraPlanPass {
    <#
    .SYNOPSIS
        Count one saved result in plan-sticky.json. Used right after the record write and by repair.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey,
        [Parameter(Mandatory)][string]$PlanPath,
        [Parameter(Mandatory)]$Result,
        [Parameter(Mandatory)]$Sticky
    )

    return Set-MetraCopilotPlanSticky -PlanPath $PlanPath -Project $SlotKey `
        -ConversationUrl ([string]$Sticky.conversationUrl) -ConversationId ([string]$Sticky.conversationId) `
        -PassCount ([int]$Result.priorPassCount + 1) -LastPlanHash ([string]$Result.planHash) `
        -PlanHashVersion ([int]$Result.planHashVersion) -LastRunId ([string]$Result.runId) `
        -CheckPassCount ([int](Get-MetraProp -Object $Sticky -Name 'checkPassCount' -Default 0))
}

function Repair-MetraPlanPass {
    <#
    .SYNOPSIS
        Finish a sticky write that failed after its result was saved. Never contacts Copilot.
    .OUTPUTS
        Status none | pending | repaired | refused, with a Reason when refused.
    .NOTES
        Counts only when the sticky entry is exactly as it was before that result: same chat, same pass
        count, same last run. Anything else means another run or tool moved it, so counting could double.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey,
        [Parameter(Mandatory)][string]$PlanPath,
        [switch]$CheckOnly
    )

    $result = Get-MetraPlanLatestResult -Record (Read-MetraPlanRecord -SlotKey $SlotKey -PlanPath $PlanPath)
    if ($null -eq $result) { return [PSCustomObject]@{ Status = 'none'; Reason = '' } }
    $sticky = Get-MetraCopilotPlanSticky -PlanPath $PlanPath
    $lastRun = [string](Get-MetraProp -Object $sticky -Name 'lastRunId' -Default '')
    if ($lastRun -and $lastRun -eq [string](Get-MetraProp -Object $result -Name 'runId' -Default '')) {
        return [PSCustomObject]@{ Status = 'none'; Reason = '' }
    }
    $problem = Get-MetraPlanResultProblem -Result $result -Sticky $sticky -SlotKey $SlotKey -PlanPath $PlanPath
    if (-not $problem -and ($lastRun -ne [string]$result.previousRunId -or
            [int](Get-MetraProp -Object $sticky -Name 'passCount' -Default 0) -ne [int]$result.priorPassCount)) {
        $problem = 'counter-moved'
    }
    if ($problem) { return [PSCustomObject]@{ Status = 'refused'; Reason = $problem } }
    if ($CheckOnly) { return [PSCustomObject]@{ Status = 'pending'; Reason = '' } }
    [void](Complete-MetraPlanPass -SlotKey $SlotKey -PlanPath $PlanPath -Result $result -Sticky $sticky)
    return [PSCustomObject]@{ Status = 'repaired'; Reason = '' }
}

function Get-MetraPlanHeadCommit {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Root)

    if ([string]::IsNullOrWhiteSpace($Root) -or -not (Test-Path -LiteralPath $Root -PathType Container)) { return '' }
    $head = & git -C $Root rev-parse -q --verify HEAD 2>$null
    if ($LASTEXITCODE -ne 0) { return '' }
    return ([string]$head).Trim()
}
