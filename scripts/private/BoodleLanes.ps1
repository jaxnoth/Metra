#Requires -Version 7.0
# BoodleBox lanes: shared guards used by every lane (review now; research and media in later bites).
# Plan: plans/boodlebox-lane.plan.md section 6 (data boundary) and section 7 (config). Every send passes the
# never-send list, the secrets scrub, and the personal-data check, in that order; any refusal stops the send.
# This is a rule-based boundary, not a guarantee: sensitive content that matches no rule can still pass.

$script:MetraBoodleNeverSendDefaults = @(
    '.env*', '*.pfx', '*.pem', '*.key', 'secrets/**', '**/private/**', '*.local.json',
    'projects.local.json', 'projects.personal.json', 'docs/profile-sync.local.json'
)
# An exemption widens what may be sent, so it is an owner decision recorded in the registry (2026-12-15: Metra
# exempts scripts/private/**, public source code). A project's boodleNeverSendExempt can lift only these folder rules for the paths it names (Metra keeps public
# source code in scripts/private/). File rules (.env*, keys, certificates, local config) are never lifted.
$script:MetraBoodleExemptableDefaults = @('secrets/**', '**/private/**')

# Addresses that never count toward the personal-data email limit (commit trailers, placeholders).
$script:MetraBoodleEmailExempt = @('noreply@anthropic.com', 'noreply@github.com')
$script:MetraBoodleEmailExemptDomains = @('example.com', 'example.org', 'example.net', 'test', 'invalid', 'localhost')

$script:MetraBoodleReviewTriggers = @('COPILOT_REFUSED', 'AUTH_NEEDED', 'REPLY_TIMEOUT', 'DRIVER_ERROR', 'PROJECT_MISSING')

function Get-MetraBoodleConfig {
    <#
    .SYNOPSIS
        The boodlebox block of metra.config.json over its defaults (plan section 7).
    #>
    [CmdletBinding()]
    param()

    $cfg = [ordered]@{
        enabled         = $true
        reviewBot       = '@chatgpt-6.1'
        researchBot     = '@perplexity'
        imageBot        = '@nano-banana-pro'
        autoFallback    = $true
        replyTimeoutSec = 900
        evidenceReaders = @()
    }
    $block = $null
    try {
        $block = Get-MetraProp -Object (Get-MetraConfig) -Name 'boodlebox' -Default $null
    }
    catch {
        Write-Verbose ("metra.config.json not read for boodlebox: {0}" -f $_.Exception.Message)
    }
    if ($null -ne $block) {
        foreach ($key in @($cfg.Keys)) {
            $v = Get-MetraProp -Object $block -Name $key -Default $null
            if ($null -ne $v) { $cfg[$key] = $v }
        }
    }
    $cfg.evidenceReaders = @($cfg.evidenceReaders | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
    return [PSCustomObject]$cfg
}

function Get-MetraBoodlePaths {
    <#
    .SYNOPSIS
        Driver, runtime, profile, ledger and readiness paths. METRA_BOODLEBOX_RUNTIME overrides the runtime.
    #>
    [CmdletBinding()]
    param()

    $runtime = $env:METRA_BOODLEBOX_RUNTIME
    if ([string]::IsNullOrWhiteSpace($runtime)) {
        $runtime = Join-Path $env:LOCALAPPDATA 'Metra\boodlebox'
    }
    return [PSCustomObject]@{
        Runtime     = $runtime
        Profile     = Join-Path $runtime 'profile'
        Driver      = Join-Path (Get-MetraRoot) 'tools\boodlebox\boodlebox_driver.py'
        Ledger      = Join-Path $runtime 'boodle-chats.jsonl'
        Readiness   = Join-Path $runtime 'readiness.json'
        Submissions = Join-Path $runtime 'submissions'
    }
}

function Invoke-MetraBoodleDriver {
    <#
    .SYNOPSIS
        Run the BoodleBox driver with the given arguments, streaming its output. Returns the exit code.
    .NOTES
        Uses the Copilot driver's Python (METRA_COPILOT_PYTHON or the BrowseKit venv). The configured
        evidenceReaders reach the driver as METRA_BOODLEBOX_EVIDENCE_READERS for this call only.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$Arguments
    )

    $python = Resolve-MetraCopilotPython
    $paths = Get-MetraBoodlePaths
    if (-not (Test-Path -LiteralPath $paths.Driver -PathType Leaf)) {
        throw "BoodleBox driver missing: $($paths.Driver)"
    }
    $cfg = Get-MetraBoodleConfig
    $savedReaders = $env:METRA_BOODLEBOX_EVIDENCE_READERS
    try {
        $readers = @(@($cfg.evidenceReaders) + @(([string]$savedReaders) -split ';') |
                Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | Select-Object -Unique)
        $env:METRA_BOODLEBOX_EVIDENCE_READERS = ($readers -join ';')
        & $python -I $paths.Driver @Arguments 2>&1 | ForEach-Object { Write-Host ([string]$_) }
        return [int]$LASTEXITCODE
    }
    finally {
        $env:METRA_BOODLEBOX_EVIDENCE_READERS = $savedReaders
    }
}

function Read-MetraBoodleDriverState {
    <#
    .SYNOPSIS
        The driver's state file <runtime>/<Project>.<Label>.state.json (Label: review-diff, review-plan, step, ...).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Project,
        [Parameter(Mandatory)][string]$Label
    )

    $statePath = Join-Path (Get-MetraBoodlePaths).Runtime ("{0}.{1}.state.json" -f $Project, $Label)
    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) { return $null }
    try {
        return (Get-Content -LiteralPath $statePath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop)
    }
    catch {
        return $null
    }
}

function Read-MetraBoodleSubmission {
    <#
    .SYNOPSIS
        The immutable submission manifest of an attempt, or $null.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Attempt
    )

    if ($Attempt -notmatch '^\d{8}T\d{6}Z-[0-9a-f]{6}$') { return $null }
    $path = Join-Path (Get-MetraBoodlePaths).Submissions ("{0}.json" -f $Attempt)
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $null }
    try {
        return (Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop)
    }
    catch {
        return $null
    }
}

function Get-MetraBoodleProjectEntry {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Project
    )

    try {
        return Get-MetraRegistryProject -Registry (Get-MetraProjectRegistry) -Name $Project
    }
    catch {
        Write-Verbose ("Registry lookup for {0} failed: {1}" -f $Project, $_.Exception.Message)
        return $null
    }
}

function Test-MetraBoodleProjectAllowed {
    <#
    .SYNOPSIS
        $false when the project's registry entry sets boodleAllowed: false (PROJECT_OPTED_OUT).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Project
    )

    $entry = Get-MetraBoodleProjectEntry -Project $Project
    if ($null -eq $entry) { return $true }
    $allowed = Get-MetraProp -Object $entry -Name 'boodleAllowed' -Default $true
    return -not ($allowed -is [bool] -and -not $allowed)
}

function ConvertTo-MetraBoodleGlobRegex {
    <#
    .SYNOPSIS
        Regex for one never-send glob: ** spans folders, * and ? stay inside one path segment.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Glob
    )

    $g = $Glob.Trim().Replace('\', '/')
    $sb = [System.Text.StringBuilder]::new()
    for ($i = 0; $i -lt $g.Length; $i++) {
        $c = $g[$i]
        if ($c -eq '*' -and ($i + 1) -lt $g.Length -and $g[$i + 1] -eq '*') {
            if (($i + 2) -lt $g.Length -and $g[$i + 2] -eq '/') {
                [void]$sb.Append('(?:.*/)?'); $i += 2
            }
            else {
                [void]$sb.Append('.*'); $i += 1
            }
        }
        elseif ($c -eq '*') { [void]$sb.Append('[^/]*') }
        elseif ($c -eq '?') { [void]$sb.Append('[^/]') }
        else { [void]$sb.Append([regex]::Escape([string]$c)) }
    }
    return '^' + $sb.ToString() + '$'
}

function Test-MetraBoodleGlobMatch {
    <#
    .SYNOPSIS
        True when a repository-relative path matches a glob. A glob without a slash matches the file name; a glob
        with a slash matches the path from any folder boundary (so secrets/** also catches app/secrets/x).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RelativePath,
        [Parameter(Mandatory)][string]$Glob
    )

    $path = $RelativePath.Trim().Replace('\', '/').TrimStart('/')
    while ($path.StartsWith('./')) { $path = $path.Substring(2) }
    $rx = ConvertTo-MetraBoodleGlobRegex -Glob $Glob
    $opts = [System.Text.RegularExpressions.RegexOptions]::IgnoreCase
    if (-not $Glob.Contains('/')) {
        return [regex]::IsMatch(($path -split '/')[-1], $rx, $opts)
    }
    $segments = $path -split '/'
    for ($i = 0; $i -lt $segments.Count; $i++) {
        if ([regex]::IsMatch((($segments[$i..($segments.Count - 1)]) -join '/'), $rx, $opts)) { return $true }
    }
    return $false
}

function Get-MetraBoodleNeverSendMatch {
    <#
    .SYNOPSIS
        The never-send rule a path hits, or ''. The project's own boodleNeverSend globs always apply; a default applies
        unless it is a folder rule and the project's boodleNeverSendExempt covers the path.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RelativePath,
        [string]$Project
    )

    $own = @()
    $exempt = @()
    if (-not [string]::IsNullOrWhiteSpace($Project)) {
        $entry = Get-MetraBoodleProjectEntry -Project $Project
        if ($null -ne $entry) {
            $own = @(Get-MetraProp -Object $entry -Name 'boodleNeverSend' -Default @()) | Where-Object { $_ }
            $exempt = @(Get-MetraProp -Object $entry -Name 'boodleNeverSendExempt' -Default @()) | Where-Object { $_ }
        }
    }
    foreach ($glob in $own) {
        if (Test-MetraBoodleGlobMatch -RelativePath $RelativePath -Glob ([string]$glob)) { return "project rule $glob" }
    }
    foreach ($glob in $script:MetraBoodleNeverSendDefaults) {
        if (Test-MetraBoodleGlobMatch -RelativePath $RelativePath -Glob $glob) {
            $isExempt = ($script:MetraBoodleExemptableDefaults -contains $glob) -and
                (@($exempt | Where-Object { Test-MetraBoodleGlobMatch -RelativePath $RelativePath -Glob ([string]$_) }).Count -gt 0)
            if (-not $isExempt) { return "default rule $glob" }
        }
    }
    return ''
}

function Test-MetraLuhn {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Digits)

    $sum = 0
    $double = $false
    for ($i = $Digits.Length - 1; $i -ge 0; $i--) {
        $d = [int][string]$Digits[$i]
        if ($double) { $d *= 2; if ($d -gt 9) { $d -= 9 } }
        $sum += $d
        $double = -not $double
    }
    return ($sum % 10) -eq 0
}

function Test-MetraOutboundPersonalData {
    <#
    .SYNOPSIS
        Personal-data check for outbound text. Returns Refuse and Reasons (kinds and counts, never the values).
    .NOTES
        Refuses: US SSNs (dashed), payment card numbers (issuer prefix, length, Luhn), a date of birth next to a
        DOB label, more than three distinct email addresses or phone numbers, and any ExtraPatterns (the project's
        boodlePersonalPatterns). Placeholder domains and commit-trailer addresses are not counted.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [string[]]$ExtraPatterns = @()
    )

    $reasons = [System.Collections.Generic.List[string]]::new()
    $ssn = [regex]::Matches($Text, '(?<![\w-])(?!000|666|9\d\d)\d{3}-(?!00)\d{2}-(?!0000)\d{4}(?![\w-])')
    if ($ssn.Count -gt 0) { [void]$reasons.Add(("US SSN ({0})" -f $ssn.Count)) }

    $cards = 0
    foreach ($m in [regex]::Matches($Text, '(?<![\w-])(?:\d[ -]?){12,18}\d(?![\w-])')) {
        $digits = $m.Value -replace '[ -]', ''
        $issuer = ($digits -match '^4\d{12}(\d{3}){0,2}$') -or ($digits -match '^5[1-5]\d{14}$') -or
            ($digits -match '^3[47]\d{13}$') -or ($digits -match '^6(?:011|5\d\d)\d{12}$')
        if ($issuer -and (Test-MetraLuhn -Digits $digits)) { $cards++ }
    }
    if ($cards -gt 0) { [void]$reasons.Add(("payment card number ({0})" -f $cards)) }

    $dob = [regex]::Matches($Text, '(?i)\b(?:DOB|D\.O\.B\.|date of birth|birth\s?date|born on)\b\W{0,5}(?:\d{1,4}[/.-]\d{1,2}[/.-]\d{1,4}|[A-Z][a-z]{2,8}\.? \d{1,2},? \d{4})')
    if ($dob.Count -gt 0) { [void]$reasons.Add(("date of birth ({0})" -f $dob.Count)) }

    $emails = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($m in [regex]::Matches($Text, '(?i)\b[a-z0-9._%+-]+@([a-z0-9-]+(?:\.[a-z0-9-]+)+|localhost)\b')) {
        $addr = $m.Value
        $domain = $m.Groups[1].Value.ToLowerInvariant()
        if ($script:MetraBoodleEmailExempt -contains $addr.ToLowerInvariant()) { continue }
        $tld = ($domain -split '\.')[-1]
        if (($script:MetraBoodleEmailExemptDomains -contains $domain) -or ($script:MetraBoodleEmailExemptDomains -contains $tld)) { continue }
        [void]$emails.Add($addr)
    }
    if ($emails.Count -gt 3) { [void]$reasons.Add(("{0} distinct email addresses (limit 3)" -f $emails.Count)) }

    $phones = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($m in [regex]::Matches($Text, '(?<![\w.-])(?:\+?1[ .-]?)?\(?[2-9]\d{2}\)?[ .-]\d{3}[ .-]\d{4}(?![\w-])')) {
        $digits = ($m.Value -replace '\D', '')
        if ($digits.Length -eq 11) { $digits = $digits.Substring(1) }
        [void]$phones.Add($digits)
    }
    if ($phones.Count -gt 3) { [void]$reasons.Add(("{0} distinct phone numbers (limit 3)" -f $phones.Count)) }

    foreach ($pattern in @($ExtraPatterns | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })) {
        try {
            $n = [regex]::Matches($Text, [string]$pattern).Count
        }
        catch {
            [void]$reasons.Add("project personal pattern is not a valid regex")
            continue
        }
        if ($n -gt 0) { [void]$reasons.Add(("project personal pattern ({0})" -f $n)) }
    }

    return [PSCustomObject]@{
        Refuse  = $reasons.Count -gt 0
        Reasons = @($reasons.ToArray())
    }
}

function Test-MetraBoodleOutbound {
    <#
    .SYNOPSIS
        The three outbound checks for one send. Ok, Status (NEVER_SEND, SECRETS_REFUSED, PERSONAL_DATA) and Reasons.
    .PARAMETER Paths
        Repository-relative paths that are sent or named by the send (pack file list, attachments).
    .PARAMETER Texts
        Labelled text bodies that leave the machine: @{ Label = 'pack-diff.md'; Text = '...' }.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Project,
        [AllowEmptyCollection()][string[]]$Paths = @(),
        [AllowEmptyCollection()][object[]]$Texts = @()
    )

    $never = @()
    foreach ($rel in @($Paths | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })) {
        $hit = Get-MetraBoodleNeverSendMatch -RelativePath ([string]$rel) -Project $Project
        if ($hit) { $never += ("{0} ({1})" -f $rel, $hit) }
    }
    if ($never.Count -gt 0) {
        return [PSCustomObject]@{ Ok = $false; Status = 'NEVER_SEND'; Reasons = @($never) }
    }

    $secret = @()
    foreach ($t in $Texts) {
        $scrub = Invoke-MetraAskSecretsScrubText -Text ([string]$t.Text)
        if ($scrub.Matched -or $scrub.Refuse) {
            $kinds = @($scrub.Kinds | ForEach-Object { '{0}({1})' -f $_.Kind, $_.Count }) -join ', '
            $secret += ("{0}: {1}" -f $t.Label, $(if ($kinds) { $kinds } else { [string]$scrub.Reason }))
        }
    }
    if ($secret.Count -gt 0) {
        return [PSCustomObject]@{ Ok = $false; Status = 'SECRETS_REFUSED'; Reasons = @($secret) }
    }

    $entry = Get-MetraBoodleProjectEntry -Project $Project
    $extra = if ($null -ne $entry) { @(Get-MetraProp -Object $entry -Name 'boodlePersonalPatterns' -Default @()) } else { @() }
    $personal = @()
    foreach ($t in $Texts) {
        $check = Test-MetraOutboundPersonalData -Text ([string]$t.Text) -ExtraPatterns $extra
        if ($check.Refuse) { $personal += ("{0}: {1}" -f $t.Label, ($check.Reasons -join ', ')) }
    }
    if ($personal.Count -gt 0) {
        return [PSCustomObject]@{ Ok = $false; Status = 'PERSONAL_DATA'; Reasons = @($personal) }
    }
    return [PSCustomObject]@{ Ok = $true; Status = 'OUTBOUND_OK'; Reasons = @() }
}

function Get-MetraBoodleReadiness {
    [CmdletBinding()]
    param()

    $path = (Get-MetraBoodlePaths).Readiness
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return [PSCustomObject]@{} }
    try {
        return (Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop)
    }
    catch {
        return [PSCustomObject]@{}
    }
}

function Test-MetraBoodleLaneReady {
    <#
    .SYNOPSIS
        True once the lane's live acceptance run passed (readiness.json has readyUtc and attempts for it).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('review', 'research', 'media')][string]$Lane
    )

    $rec = Get-MetraProp -Object (Get-MetraBoodleReadiness) -Name $Lane -Default $null
    if ($null -eq $rec) { return $false }
    $ready = [string](Get-MetraProp -Object $rec -Name 'readyUtc' -Default '')
    $attempts = @(Get-MetraProp -Object $rec -Name 'attempts' -Default @())
    return (-not [string]::IsNullOrWhiteSpace($ready)) -and $attempts.Count -gt 0
}

function Add-MetraBoodleAcceptance {
    <#
    .SYNOPSIS
        Record an Accepted review attempt. The review lane becomes ready once one diff and one plan review were
        Accepted (plan section 9, live acceptance). Returns $true when this call made the lane ready.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('diff', 'plan')][string]$Kind,
        [Parameter(Mandatory)][string]$Attempt,
        [Parameter(Mandatory)][string]$Project
    )

    $paths = Get-MetraBoodlePaths
    $all = Get-MetraBoodleReadiness
    $review = Get-MetraProp -Object $all -Name 'review' -Default $null
    $accepted = [ordered]@{}
    $readyUtc = ''
    $attempts = @()
    if ($null -ne $review) {
        $prior = Get-MetraProp -Object $review -Name 'accepted' -Default $null
        if ($null -ne $prior) {
            foreach ($p in $prior.PSObject.Properties) { $accepted[$p.Name] = $p.Value }
        }
        $readyUtc = [string](Get-MetraProp -Object $review -Name 'readyUtc' -Default '')
        $attempts = @(Get-MetraProp -Object $review -Name 'attempts' -Default @())
    }
    $wasReady = Test-MetraBoodleLaneReady -Lane review
    if (-not $accepted.Contains($Kind)) {
        $accepted[$Kind] = [ordered]@{ attempt = $Attempt; project = $Project; atUtc = [datetime]::UtcNow.ToString('o') }
    }
    if ([string]::IsNullOrWhiteSpace($readyUtc) -and $accepted.Contains('diff') -and $accepted.Contains('plan')) {
        $readyUtc = [datetime]::UtcNow.ToString('o')
        $attempts = @([string]$accepted['diff'].attempt, [string]$accepted['plan'].attempt)
    }
    $out = [ordered]@{}
    foreach ($p in $all.PSObject.Properties) { $out[$p.Name] = $p.Value }
    $out['review'] = [ordered]@{ accepted = $accepted; readyUtc = $readyUtc; attempts = @($attempts) }
    New-Item -ItemType Directory -Path $paths.Runtime -Force | Out-Null
    Write-MetraAtomicUtf8Text -Path $paths.Readiness -Text (($out | ConvertTo-Json -Depth 6) + "`n")
    return (-not $wasReady) -and -not [string]::IsNullOrWhiteSpace($readyUtc)
}
