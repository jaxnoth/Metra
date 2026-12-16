#Requires -Version 7.0
# BoodleBox lanes: shared guards (every lane), research (bite 3), and media images (bite 4).
# Plan: plans/boodlebox-lane.plan.md sections 5.3-5.4 (research, media), section 6 (data boundary), section 7 (config).
# Every send passes the never-send list, the secrets scrub, and the personal-data check, in that order; any
# refusal stops the send. This is a rule-based boundary, not a guarantee: sensitive content that matches no
# rule can still pass.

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
        mediaOrigins    = @(
            'box.boodle.ai'
            'boodleai-public-image-prod.s3.us-east-2.amazonaws.com'
            'boodleai-dev-storage.s3.amazonaws.com'
        )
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
    $cfg.mediaOrigins = @($cfg.mediaOrigins | ForEach-Object { ([string]$_).Trim().ToLowerInvariant() } |
        Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
    return [PSCustomObject]$cfg
}

$script:MetraBoodleMediaMaxBytes = 25MB
$script:MetraBoodleMediaMinBytes = 1KB
$script:MetraBoodleMediaTimeoutSec = 30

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

function Set-MetraBoodleLaneReady {
    <#
    .SYNOPSIS
        Record a passed live acceptance run for research or media (plan section 9). Returns $true when this call
        made the lane ready. Review readiness stays on Add-MetraBoodleAcceptance (one diff and one plan).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('research', 'media')][string]$Lane,
        [Parameter(Mandatory)][string]$Attempt,
        [string]$Project = '',
        [string]$Note = ''
    )

    $paths = Get-MetraBoodlePaths
    $all = Get-MetraBoodleReadiness
    $wasReady = Test-MetraBoodleLaneReady -Lane $Lane
    $prior = Get-MetraProp -Object $all -Name $Lane -Default $null
    $readyUtc = if ($null -ne $prior) { [string](Get-MetraProp -Object $prior -Name 'readyUtc' -Default '') } else { '' }
    $attempts = if ($null -ne $prior) { @(Get-MetraProp -Object $prior -Name 'attempts' -Default @()) } else { @() }
    if ([string]::IsNullOrWhiteSpace($readyUtc)) {
        $readyUtc = [datetime]::UtcNow.ToString('o')
    }
    if ($attempts -notcontains $Attempt) { $attempts = @($attempts) + @($Attempt) }
    $entry = [ordered]@{
        readyUtc = $readyUtc
        attempts = @($attempts)
        last     = [ordered]@{
            attempt = $Attempt
            project = $Project
            note    = $Note
            atUtc   = [datetime]::UtcNow.ToString('o')
        }
    }
    $out = [ordered]@{}
    foreach ($p in $all.PSObject.Properties) { $out[$p.Name] = $p.Value }
    $out[$Lane] = $entry
    New-Item -ItemType Directory -Path $paths.Runtime -Force | Out-Null
    Write-MetraAtomicUtf8Text -Path $paths.Readiness -Text (($out | ConvertTo-Json -Depth 6) + "`n")
    return (-not $wasReady)
}

function Resolve-MetraBoodleHandle {
    <#
    .SYNOPSIS
        Normalize a BoodleBox bot handle. Empty -Bot uses the named boodlebox config key (reviewBot, researchBot, imageBot).
    #>
    [CmdletBinding()]
    param(
        [string]$Bot,
        [ValidateSet('reviewBot', 'researchBot', 'imageBot')][string]$ConfigKey = 'reviewBot'
    )

    $cfg = Get-MetraBoodleConfig
    $fallback = [string](Get-MetraProp -Object $cfg -Name $ConfigKey -Default '')
    $b = if ([string]::IsNullOrWhiteSpace($Bot)) { $fallback } else { $Bot }
    $b = ([string]$b).Trim().ToLowerInvariant()
    if (-not $b.StartsWith('@')) { $b = '@' + $b }
    if ($b -notmatch '^@[a-z0-9][a-z0-9.\-]{0,62}$') { throw "Not a BoodleBox bot handle: '$Bot'." }
    return $b
}

function Resolve-MetraBoodleProjectContext {
    <#
    .SYNOPSIS
        Registry project name and root for research/media writes. Unknown names refuse. Metra/_meta/_metra map to
        the orchestration checkout.
    #>
    [CmdletBinding()]
    param(
        [string]$Project
    )

    if ([string]::IsNullOrWhiteSpace($Project)) {
        return [PSCustomObject]@{ Ok = $true; Project = ''; Root = ''; Error = $null }
    }
    $n = $Project.Trim()
    if ($n -ieq 'Metra' -or $n -ieq '_meta' -or $n -ieq '_metra') {
        $orch = Get-MetraOrchestrationProject
        return [PSCustomObject]@{ Ok = $true; Project = [string]$orch.Name; Root = [string]$orch.Path; Error = $null }
    }
    try {
        $null = Get-MetraProjectRegistry
    }
    catch {
        return [PSCustomObject]@{ Ok = $false; Project = $n; Root = ''; Error = 'REGISTRY_UNAVAILABLE' }
    }
    $hit = @(Get-MetraProject -Name $n | Where-Object { -not $_.Shadowed }) | Select-Object -First 1
    if (-not $hit) {
        return [PSCustomObject]@{ Ok = $false; Project = $n; Root = ''; Error = "Unknown project '$n'." }
    }
    return [PSCustomObject]@{ Ok = $true; Project = [string]$hit.Name; Root = [string]$hit.Path; Error = $null }
}

function Get-MetraBoodleResolvedPath {
    <#
    .SYNOPSIS
        Full path with a leaf junction/symlink resolved when present (plan section 6).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path
    )

    $full = [System.IO.Path]::GetFullPath($Path)
    if (-not (Test-Path -LiteralPath $full)) { return $full }
    $item = Get-Item -LiteralPath $full -Force -ErrorAction Stop
    if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) { return $full }
    $target = $item.Target
    if ($target -is [System.Array]) { $target = $target | Select-Object -First 1 }
    if ([string]::IsNullOrWhiteSpace([string]$target)) { return $full }
    return [System.IO.Path]::GetFullPath([string]$target)
}

function Assert-MetraBoodlePathInProject {
    <#
    .SYNOPSIS
        Canonical path inside Root, or $null with Status PATH_OUTSIDE_PROJECT when it escapes.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [Parameter(Mandatory)][string]$Root
    )

    try {
        $resolved = Get-MetraBoodleResolvedPath -Path $Path
        $rootFull = Get-MetraBoodleResolvedPath -Path $Root
    }
    catch {
        return [PSCustomObject]@{ Ok = $false; Status = 'PATH_OUTSIDE_PROJECT'; Path = $Path; Relative = '' }
    }
    if (-not (Test-MetraPathWithinRoot -Path $resolved -Root $rootFull)) {
        return [PSCustomObject]@{ Ok = $false; Status = 'PATH_OUTSIDE_PROJECT'; Path = $resolved; Relative = '' }
    }
    $rel = [System.IO.Path]::GetRelativePath($rootFull, $resolved).Replace('\', '/')
    return [PSCustomObject]@{ Ok = $true; Status = 'OK'; Path = $resolved; Relative = $rel }
}

function ConvertTo-MetraBoodleResearchSlug {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Question
    )

    $slug = ($Question.ToLowerInvariant() -replace '[^a-z0-9]+', '-').Trim('-')
    if ([string]::IsNullOrWhiteSpace($slug)) { $slug = 'research' }
    if ($slug.Length -gt 48) { $slug = $slug.Substring(0, 48).TrimEnd('-') }
    return $slug
}

function New-MetraBoodleResearchPrompt {
    <#
    .SYNOPSIS
        Research prompt: numbered inline citations and a numbered Sources list (plan section 5.3).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Question,
        [string]$ContextNote = ''
    )

    $lines = @(
        'Answer the research question below with accuracy first.',
        'Use numbered inline citations like [1], [2] that match a numbered Sources list at the end.',
        'Each Sources entry must be a real URL you used. If you cannot cite sources, still write a Sources heading and say none were found.',
        'Do not invent URLs.',
        ''
    )
    if ($ContextNote) {
        $lines += @('Attached context may help; prefer primary sources over the attachment when they disagree.', '')
    }
    $lines += @('Research question:', $Question.Trim())
    return ($lines -join "`n")
}

function New-MetraBoodleCrossCheckPrompt {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Question,
        [Parameter(Mandatory)][string]$PrimaryReply
    )

    $trimmed = $PrimaryReply
    if ($trimmed.Length -gt 12000) { $trimmed = $trimmed.Substring(0, 12000) + "`n[truncated]" }
    return @(
        'You are cross-checking another research answer for factual disagreements only.',
        'If you agree with the substance overall, reply with a first line that is exactly: AGREEMENT',
        'If you disagree with any material claim, reply with a first line that is exactly: DISAGREEMENT',
        'Then briefly list the disagreed claims with sources when you have them.',
        '',
        'Original question:',
        $Question.Trim(),
        '',
        'Answer to check:',
        $trimmed
    ) -join "`n"
}

function Test-MetraBoodleCrossCheckDisagreed {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$ReplyText
    )

    $first = (($ReplyText -split "`r?`n") | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -First 1)
    if ([string]::IsNullOrWhiteSpace($first)) { return $false }
    if ($first -match '(?i)^\s*DISAGREEMENT\b') { return $true }
    return $false
}

function Write-MetraBoodleResearchDocument {
    <#
    .SYNOPSIS
        Build the research markdown (front matter + body), write via staging, then move into place as one file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Destination,
        [Parameter(Mandatory)][string]$StagingDir,
        [Parameter(Mandatory)][string]$Question,
        [Parameter(Mandatory)][string]$Bot,
        [Parameter(Mandatory)][string]$Body,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Sources,
        [Parameter(Mandatory)]$CitationsMapped,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$UnmappedCitations,
        [string]$Attempt = '',
        [string]$Chat = '',
        [string]$Project = '',
        [hashtable]$CrossCheck = $null
    )

    $mappedCount = 0
    if ($null -ne $CitationsMapped) {
        if ($CitationsMapped -is [System.Collections.IDictionary]) {
            $mappedCount = @($CitationsMapped.Keys).Count
        }
        elseif ($CitationsMapped.PSObject -and $CitationsMapped.PSObject.Properties) {
            $mappedCount = @($CitationsMapped.PSObject.Properties).Count
        }
    }
    $fm = [ordered]@{
        question           = $Question
        bot                = $Bot
        project            = $(if ($Project) { $Project } else { $null })
        sources            = @($Sources).Count
        citationsMapped    = $mappedCount
        unmappedCitations  = @($UnmappedCitations)
        humanVerified      = $false
        attempt            = $Attempt
        chat               = $Chat
        savedUtc           = [datetime]::UtcNow.ToString('o')
    }
    if ($null -ne $CitationsMapped) {
        $mapOut = [ordered]@{}
        if ($CitationsMapped -is [System.Collections.IDictionary]) {
            foreach ($k in @($CitationsMapped.Keys | Sort-Object)) { $mapOut[[string]$k] = [string]$CitationsMapped[$k] }
        }
        else {
            foreach ($p in @($CitationsMapped.PSObject.Properties | Sort-Object Name)) { $mapOut[[string]$p.Name] = [string]$p.Value }
        }
        $fm.citationMap = $mapOut
    }
    if ($null -ne $CrossCheck) {
        $fm.crossCheck = [ordered]@{
            bot       = [string]$CrossCheck.bot
            disagreed = [bool]$CrossCheck.disagreed
            attempt   = [string]$CrossCheck.attempt
            chat      = [string]$CrossCheck.chat
        }
    }

    $yamlLines = @('---')
    foreach ($key in $fm.Keys) {
        $val = $fm[$key]
        if ($null -eq $val) { continue }
        if ($key -eq 'citationMap' -or $key -eq 'crossCheck') {
            $yamlLines += "${key}:"
            if ($val -is [System.Collections.IDictionary]) {
                foreach ($k in @($val.Keys)) {
                    $v = $val[$k]
                    if ($v -is [bool]) { $yamlLines += ("  {0}: {1}" -f $k, $(if ($v) { 'true' } else { 'false' })) }
                    else { $yamlLines += ("  {0}: {1}" -f $k, (ConvertTo-MetraBoodleYamlScalar -Value ([string]$v))) }
                }
            }
            continue
        }
        if ($val -is [bool]) {
            $yamlLines += ("{0}: {1}" -f $key, $(if ($val) { 'true' } else { 'false' }))
        }
        elseif ($val -is [System.Array] -or $val -is [System.Collections.IList]) {
            if (@($val).Count -eq 0) { $yamlLines += "${key}: []" }
            else {
                $yamlLines += "${key}:"
                foreach ($item in @($val)) { $yamlLines += ("  - {0}" -f (ConvertTo-MetraBoodleYamlScalar -Value ([string]$item))) }
            }
        }
        elseif ($val -is [int] -or $val -is [long]) {
            $yamlLines += ("{0}: {1}" -f $key, $val)
        }
        else {
            $yamlLines += ("{0}: {1}" -f $key, (ConvertTo-MetraBoodleYamlScalar -Value ([string]$val)))
        }
    }
    $yamlLines += '---'
    $doc = (($yamlLines -join "`n") + "`n`n" + ($Body.TrimEnd() + "`n"))

    New-Item -ItemType Directory -Path $StagingDir -Force | Out-Null
    $stageFile = Join-Path $StagingDir 'research.md'
    Write-MetraAtomicUtf8Text -Path $stageFile -Text $doc
    $destDir = Split-Path -Parent $Destination
    New-Item -ItemType Directory -Path $destDir -Force | Out-Null
    if (Test-Path -LiteralPath $Destination) {
        $base = [System.IO.Path]::GetFileNameWithoutExtension($Destination)
        $ext = [System.IO.Path]::GetExtension($Destination)
        $n = 2
        do {
            $Destination = Join-Path $destDir ("{0}-{1}{2}" -f $base, $n, $ext)
            $n++
        } while (Test-Path -LiteralPath $Destination)
    }
    Move-Item -LiteralPath $stageFile -Destination $Destination -Force
    return $Destination
}

function ConvertTo-MetraBoodleYamlScalar {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Value
    )

    if ($Value -match '[:#\[\]\{\},&*?|>!%@`]|^\s|\s$|\n|"' -or [string]::IsNullOrEmpty($Value)) {
        $escaped = $Value.Replace('\', '\\').Replace('"', '\"').Replace("`n", '\n').Replace("`r", '')
        return '"' + $escaped + '"'
    }
    return $Value
}

function Invoke-MetraBoodleResearchSend {
    <#
    .SYNOPSIS
        One research (or cross-check) ask through the driver. Returns exit code and driver state.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$ProjectLabel,
        [Parameter(Mandatory)][string]$LaneLabel,
        [Parameter(Mandatory)][string]$Bot,
        [Parameter(Mandatory)][string]$Prompt,
        [string[]]$AttachFiles = @(),
        [ValidateSet('none', 'sources')][string]$Terminal = 'sources',
        [switch]$CheckOnly
    )

    $paths = Get-MetraBoodlePaths
    New-Item -ItemType Directory -Path $paths.Runtime -Force | Out-Null
    $promptPath = Join-Path $paths.Runtime ("{0}.{1}.prompt.txt" -f $ProjectLabel, $LaneLabel)
    if ($CheckOnly) {
        return [PSCustomObject]@{ ExitCode = 0; State = $null; Status = 'CHECK_OK' }
    }
    if (-not $PSCmdlet.ShouldProcess("BoodleBox $Bot", "Send research prompt ($LaneLabel)")) {
        return [PSCustomObject]@{ ExitCode = 0; State = $null; Status = 'WHATIF' }
    }
    Write-MetraAtomicUtf8Text -Path $promptPath -Text $Prompt
    $statePath = Join-Path $paths.Runtime ("{0}.{1}.state.json" -f $ProjectLabel, $LaneLabel)
    Remove-Item -LiteralPath $statePath -ErrorAction SilentlyContinue
    $driverArgs = @('ask', '--project', $ProjectLabel, '--lane', $LaneLabel, '--bot', $Bot,
        '--text-file', $promptPath, '--terminal', $Terminal,
        '--runtime', $paths.Runtime, '--profile', $paths.Profile,
        '--timeout', [string][int](Get-MetraBoodleConfig).replyTimeoutSec)
    foreach ($f in @($AttachFiles)) { $driverArgs += @('--file', $f) }
    Write-Host ("Sending research to BoodleBox {0} (lane {1}). Leave the browser alone until the reply lands." -f $Bot, $LaneLabel)
    $exit = Invoke-MetraBoodleDriver -Arguments $driverArgs
    $state = Read-MetraBoodleDriverState -Project $ProjectLabel -Label $LaneLabel
    $status = if ($exit -eq 8) { 'BUSY' } elseif ($state) { [string]$state.status } else { "DRIVER_EXIT_$exit" }
    return [PSCustomObject]@{ ExitCode = $exit; State = $state; Status = $status }
}

function Read-MetraBoodleReplyMeta {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$State
    )

    $metaPath = [string](Get-MetraProp -Object $State -Name 'metaFile' -Default '')
    if (-not $metaPath -or -not (Test-Path -LiteralPath $metaPath -PathType Leaf)) { return $null }
    try {
        return (Get-Content -LiteralPath $metaPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop)
    }
    catch {
        return $null
    }
}

function Invoke-MetraBoodleResearch {
    <#
    .SYNOPSIS
        Research lane: ask a web-grounded BoodleBox bot, map citations from reply links, write a research file.
    .NOTES
        .\metra.ps1 research "<question>" [-Bot @perplexity] [-Project <name>] [-File <context>] [-CrossCheck @tavily-web]
        Output: <project>/docs/research/YYYY-MM-DD-<slug>.md with -Project, else <runtime>/research/.
        Zero sources still writes the file and returns status NO_SOURCES. Live acceptance with -CrossCheck marks
        the research lane ready. Never affirms anything else.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$Question,
        [string]$Bot,
        [string]$Project,
        [string]$File,
        [string]$CrossCheck,
        [switch]$CheckOnly
    )

    $q = $Question.Trim()
    if ([string]::IsNullOrWhiteSpace($q)) { throw 'research requires a non-empty question.' }

    $summary = [ordered]@{
        lane              = 'research'
        question          = $q
        project           = ''
        bot               = ''
        status            = 'CHECK_OK'
        reasons           = @()
        attempt           = $null
        chat              = $null
        outputFile        = $null
        sources           = 0
        citationsMapped   = 0
        unmappedCitations = @()
        crossCheck        = $null
        humanVerified     = $false
        laneReady         = (Test-MetraBoodleLaneReady -Lane research)
    }

    if (-not [bool](Get-MetraBoodleConfig).enabled) {
        $summary.status = 'BOODLE_DISABLED'
        Write-Warning 'BoodleBox research refused: BOODLE_DISABLED.'
        return [PSCustomObject]$summary
    }

    $ctx = Resolve-MetraBoodleProjectContext -Project $Project
    if (-not $ctx.Ok) {
        $summary.status = if ($ctx.Error -eq 'REGISTRY_UNAVAILABLE') { 'REGISTRY_UNAVAILABLE' } else { 'PROJECT_UNKNOWN' }
        $summary.reasons = @([string]$ctx.Error)
        Write-Warning ("BoodleBox research refused: {0}." -f $ctx.Error)
        return [PSCustomObject]$summary
    }
    $summary.project = [string]$ctx.Project
    if ($ctx.Project -and -not (Test-MetraBoodleProjectAllowed -Project $ctx.Project)) {
        $summary.status = 'PROJECT_OPTED_OUT'
        Write-Warning ("BoodleBox research refused for {0}: PROJECT_OPTED_OUT." -f $ctx.Project)
        return [PSCustomObject]$summary
    }

    $handle = Resolve-MetraBoodleHandle -Bot $Bot -ConfigKey researchBot
    $summary.bot = $handle
    # Validate -CrossCheck before any send so a bad handle cannot leave a completed primary ask without a research file.
    $crossBot = ''
    if (-not [string]::IsNullOrWhiteSpace($CrossCheck)) {
        $crossBot = Resolve-MetraBoodleHandle -Bot $CrossCheck -ConfigKey researchBot
    }

    $attach = @()
    $texts = @([PSCustomObject]@{ Label = 'question'; Text = $q })
    $pathsForNever = @()
    if (-not [string]::IsNullOrWhiteSpace($File)) {
        if (-not $ctx.Root) {
            $summary.status = 'PATH_OUTSIDE_PROJECT'
            Write-Warning 'BoodleBox research refused: -File requires -Project so the path can stay inside a project root.'
            return [PSCustomObject]$summary
        }
        $contained = Assert-MetraBoodlePathInProject -Path $File -Root $ctx.Root
        if (-not $contained.Ok) {
            $summary.status = 'PATH_OUTSIDE_PROJECT'
            Write-Warning ("BoodleBox research refused: {0} is outside project {1}." -f $File, $ctx.Project)
            return [PSCustomObject]$summary
        }
        if (-not (Test-Path -LiteralPath $contained.Path -PathType Leaf)) {
            $summary.status = 'FILE_MISSING'
            Write-Warning ("BoodleBox research refused: context file not found: {0}." -f $contained.Path)
            return [PSCustomObject]$summary
        }
        $fileText = [System.IO.File]::ReadAllText($contained.Path, (Get-MetraUtf8NoBomEncoding))
        $attach = @($contained.Path)
        $pathsForNever = @($contained.Relative)
        $texts += [PSCustomObject]@{ Label = $contained.Relative; Text = $fileText }
    }

    $projectForOutbound = if ($ctx.Project) { $ctx.Project } else { 'Metra' }
    $check = Test-MetraBoodleOutbound -Project $projectForOutbound -Paths $pathsForNever -Texts $texts
    if (-not $check.Ok) {
        $summary.status = $check.Status
        $summary.reasons = $check.Reasons
        Write-Warning ("BoodleBox research refused: {0}. Nothing sent." -f $check.Status)
        foreach ($r in $check.Reasons) { Write-Host ("  - {0}" -f $r) }
        return [PSCustomObject]$summary
    }

    if (-not $summary.laneReady) {
        Write-Warning 'LANE_NOT_READY: the BoodleBox research lane has not passed its live acceptance run; this run can count toward it when -CrossCheck is used and sources are present.'
    }

    $prompt = New-MetraBoodleResearchPrompt -Question $q -ContextNote $(if ($attach.Count -gt 0) { 'attached' } else { '' })
    $promptCheck = Test-MetraBoodleOutbound -Project $projectForOutbound -Texts @([PSCustomObject]@{ Label = 'prompt'; Text = $prompt })
    if (-not $promptCheck.Ok) {
        $summary.status = $promptCheck.Status
        $summary.reasons = $promptCheck.Reasons
        Write-Warning ("BoodleBox research refused: {0} in the built prompt. Nothing sent." -f $promptCheck.Status)
        return [PSCustomObject]$summary
    }

    if ($CheckOnly) {
        Write-Host ("BoodleBox research check-only: question ok; outbound checks passed; bot {0}; project {1}. Nothing sent." -f `
                $handle, $(if ($ctx.Project) { $ctx.Project } else { '(runtime)' }))
        return [PSCustomObject]$summary
    }

    $labelProject = if ($ctx.Project) { $ctx.Project } else { 'Metra' }
    $sendParams = @{
        ProjectLabel = $labelProject
        LaneLabel    = 'research'
        Bot          = $handle
        Prompt       = $prompt
        AttachFiles  = $attach
        Terminal     = 'sources'
    }
    if ($WhatIfPreference) { $sendParams.WhatIf = $true }
    $send = Invoke-MetraBoodleResearchSend @sendParams
    if ($send.Status -eq 'WHATIF') {
        $summary.status = 'WHATIF'
        return [PSCustomObject]$summary
    }
    $summary.status = $send.Status
    $state = $send.State
    if ($state) {
        $summary.attempt = [string](Get-MetraProp -Object $state -Name 'attempt' -Default '')
        $summary.chat = [string](Get-MetraProp -Object $state -Name 'chat' -Default '')
    }
    if ($send.Status -ne 'REPLY_READY') {
        if ($send.Status -eq 'BUSY') {
            Write-Warning 'BUSY: another BoodleBox driver run is active; wait for it to finish (inspect boodle status).'
        }
        else {
            Write-Warning ("BoodleBox research did not complete: {0}." -f $send.Status)
            if ($send.Status -eq 'POST_SEND_UNRESOLVED' -and $summary.attempt) {
                Write-Host ("  Not resent. Read it with .\metra.ps1 inspect boodle step read-reply -Attempt {0}, or close it with inspect boodle abandon -Attempt {0}." -f $summary.attempt)
            }
            if ($send.Status -eq 'AUTH_NEEDED') {
                Write-Host '  Sign in once with .\metra.ps1 inspect boodle login.'
            }
        }
        return [PSCustomObject]$summary
    }

    $meta = Read-MetraBoodleReplyMeta -State $state
    $replyPath = [string](Get-MetraProp -Object $state -Name 'replyFile' -Default '')
    $body = if ($replyPath -and (Test-Path -LiteralPath $replyPath -PathType Leaf)) {
        [System.IO.File]::ReadAllText($replyPath, (Get-MetraUtf8NoBomEncoding))
    } else { '' }
    $sources = @()
    $mapped = [ordered]@{}
    $unmapped = @()
    if ($null -ne $meta) {
        $sources = @((Get-MetraProp -Object $meta -Name 'sources' -Default @()) | ForEach-Object { [string]$_ })
        $mapObj = Get-MetraProp -Object $meta -Name 'citationsMapped' -Default $null
        if ($null -ne $mapObj) {
            foreach ($p in @($mapObj.PSObject.Properties)) { $mapped[[string]$p.Name] = [string]$p.Value }
        }
        $unmapped = @((Get-MetraProp -Object $meta -Name 'unmappedCitations' -Default @()) | ForEach-Object { $_ })
    }
    $summary.sources = $sources.Count
    $summary.citationsMapped = $mapped.Count
    $summary.unmappedCitations = $unmapped

    $crossInfo = $null
    if ($crossBot) {
        $xPrompt = New-MetraBoodleCrossCheckPrompt -Question $q -PrimaryReply $body
        $xCheck = Test-MetraBoodleOutbound -Project $projectForOutbound -Texts @([PSCustomObject]@{ Label = 'cross-check prompt'; Text = $xPrompt })
        if (-not $xCheck.Ok) {
            Write-Warning ("Cross-check skipped: {0}." -f $xCheck.Status)
            $summary.reasons = @($summary.reasons) + @("cross-check skipped: $($xCheck.Status)")
        }
        else {
            $xSend = Invoke-MetraBoodleResearchSend -ProjectLabel $labelProject -LaneLabel 'research-xcheck' -Bot $crossBot `
                -Prompt $xPrompt -Terminal none
            $xBody = ''
            $xState = $xSend.State
            if ($xState) {
                $xReply = [string](Get-MetraProp -Object $xState -Name 'replyFile' -Default '')
                if ($xReply -and (Test-Path -LiteralPath $xReply -PathType Leaf)) {
                    $xBody = [System.IO.File]::ReadAllText($xReply, (Get-MetraUtf8NoBomEncoding))
                }
            }
            $disagreed = $false
            if ($xSend.Status -eq 'REPLY_READY') {
                $disagreed = Test-MetraBoodleCrossCheckDisagreed -ReplyText $xBody
            }
            else {
                Write-Warning ("Cross-check did not complete: {0}." -f $xSend.Status)
                $summary.reasons = @($summary.reasons) + @("cross-check status $($xSend.Status)")
            }
            $crossInfo = @{
                bot       = $crossBot
                disagreed = $disagreed
                attempt   = if ($xState) { [string](Get-MetraProp -Object $xState -Name 'attempt' -Default '') } else { '' }
                chat      = if ($xState) { [string](Get-MetraProp -Object $xState -Name 'chat' -Default '') } else { '' }
                status    = $xSend.Status
            }
            $summary.crossCheck = [PSCustomObject]$crossInfo
        }
    }

    $slug = ConvertTo-MetraBoodleResearchSlug -Question $q
    $stamp = [datetime]::UtcNow.ToString('yyyy-MM-dd')
    $fileName = "{0}-{1}.md" -f $stamp, $slug
    $paths = Get-MetraBoodlePaths
    if ($ctx.Root) {
        $destRoot = Join-Path $ctx.Root 'docs\research'
        $containedDest = Assert-MetraBoodlePathInProject -Path (Join-Path $destRoot $fileName) -Root $ctx.Root
        if (-not $containedDest.Ok) {
            $summary.status = 'PATH_OUTSIDE_PROJECT'
            Write-Warning 'BoodleBox research refused to write outside the project root.'
            return [PSCustomObject]$summary
        }
        $destination = $containedDest.Path
    }
    else {
        $destination = Join-Path $paths.Runtime (Join-Path 'research' $fileName)
    }
    $staging = Join-Path $paths.Runtime (Join-Path 'staging' $(if ($summary.attempt) { $summary.attempt } else { [guid]::NewGuid().ToString('N') }))
    $written = Write-MetraBoodleResearchDocument -Destination $destination -StagingDir $staging -Question $q `
        -Bot $handle -Body $body -Sources $sources -CitationsMapped $mapped -UnmappedCitations $unmapped `
        -Attempt ([string]$summary.attempt) -Chat ([string]$summary.chat) -Project ([string]$ctx.Project) `
        -CrossCheck $crossInfo
    $summary.outputFile = $written

    if ($sources.Count -eq 0) {
        $summary.status = 'NO_SOURCES'
        Write-Warning ("Research saved with no sources: {0}" -f $written)
    }
    else {
        $summary.status = 'RESEARCH_READY'
        Write-Host ("Research saved: {0} (sources={1}, citationsMapped={2}, unmapped={3}). humanVerified=false." -f `
                $written, $sources.Count, $mapped.Count, $unmapped.Count)
    }

    # Live acceptance proves the plumbing (primary + cross-check completed with sources), not factual agreement.
    # A DISAGREEMENT cross-check still writes disagreed=true in the file but does not mark the lane ready.
    if ($null -ne $crossInfo -and $crossInfo.status -eq 'REPLY_READY' -and $sources.Count -gt 0 -and -not [bool]$crossInfo.disagreed) {
        if (Set-MetraBoodleLaneReady -Lane research -Attempt ([string]$summary.attempt) -Project ([string]$ctx.Project) -Note 'live acceptance with -CrossCheck') {
            Write-Host 'The BoodleBox research lane passed its live acceptance (-CrossCheck with sources, no DISAGREEMENT) and is now ready.'
            $summary.laneReady = $true
        }
    }
    elseif ($null -ne $crossInfo -and [bool]$crossInfo.disagreed) {
        Write-Host 'Cross-check reported DISAGREEMENT; research file saved, but the research lane is not marked ready.'
    }

    return [PSCustomObject]$summary
}

function Invoke-MetraBoodleResearchCli {
    <#
    .SYNOPSIS
        CLI body for .\metra.ps1 research "<question>" [-Bot ...] [-Project ...] [-File ...] [-CrossCheck ...] [-CheckOnly]
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Rest,
        [string[]]$Name,
        [string]$Project,
        [switch]$CheckOnly
    )

    $question = ''
    $bot = ''
    $project = if (-not [string]::IsNullOrWhiteSpace($Project)) { $Project.Trim() } else { '' }
    $file = ''
    $cross = ''
    $check = [bool]$CheckOnly
    $i = 0
    while ($i -lt $Rest.Count) {
        $tok = [string]$Rest[$i]
        if ($tok -ieq '-Bot' -and ($i + 1) -lt $Rest.Count) { $bot = [string]$Rest[$i + 1]; $i += 2; continue }
        if ($tok -ieq '-Project' -and ($i + 1) -lt $Rest.Count) { $project = [string]$Rest[$i + 1]; $i += 2; continue }
        if ($tok -ieq '-File' -and ($i + 1) -lt $Rest.Count) { $file = [string]$Rest[$i + 1]; $i += 2; continue }
        if ($tok -ieq '-CrossCheck' -and ($i + 1) -lt $Rest.Count) { $cross = [string]$Rest[$i + 1]; $i += 2; continue }
        if ($tok -ieq '-CheckOnly') { $check = $true; $i++; continue }
        if ($tok -ieq '-WhatIf') { $i++; continue }
        if ($tok.StartsWith('-')) { throw "Unknown research switch: $tok" }
        if ([string]::IsNullOrWhiteSpace($question)) { $question = $tok; $i++; continue }
        throw "Unexpected research argument: $tok"
    }
    if ([string]::IsNullOrWhiteSpace($project) -and $Name -and $Name.Count -gt 0) {
        $project = [string]$Name[0]
    }
    if ([string]::IsNullOrWhiteSpace($question)) {
        throw 'research requires a question. Example: .\metra.ps1 research "What changed in Playwright 1.49?" -Project Metra'
    }
    $invokeParams = @{
        Question   = $question
        Bot        = $bot
        Project    = $project
        File       = $file
        CrossCheck = $cross
        CheckOnly  = $check
    }
    if ($WhatIfPreference) { $invokeParams.WhatIf = $true }
    return Invoke-MetraBoodleResearch @invokeParams
}

function Get-MetraBoodleMediaOrigins {
    [CmdletBinding()]
    param()

    return @((Get-MetraBoodleConfig).mediaOrigins)
}

function Expand-MetraBoodleMediaSrcUrls {
    <#
    .SYNOPSIS
        Collect the outer https URL and any inner url= target from a BoodleBox /_next/image wrapper.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Src
    )

    $urls = @()
    $uri = $null
    if (-not [System.Uri]::TryCreate($Src.Trim(), [System.UriKind]::Absolute, [ref]$uri)) { return @() }
    if ($uri.Scheme -ne 'https') { return @() }
    $urls += $uri.AbsoluteUri
    if ($uri.AbsolutePath -ieq '/_next/image') {
        $inner = ''
        $query = $uri.Query.TrimStart('?')
        foreach ($pair in @($query.Split('&', [StringSplitOptions]::RemoveEmptyEntries))) {
            $kv = $pair.Split('=', 2)
            if ($kv.Count -ge 2 -and $kv[0] -eq 'url') {
                $inner = [uri]::UnescapeDataString($kv[1])
                break
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($inner)) {
            $innerUri = $null
            if ([System.Uri]::TryCreate($inner, [System.UriKind]::Absolute, [ref]$innerUri) -and $innerUri.Scheme -eq 'https') {
                $urls += $innerUri.AbsoluteUri
            }
        }
    }
    return @($urls | Select-Object -Unique)
}

function Test-MetraBoodleMediaHostPrivate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$HostName
    )

    $hostName = $hostName.Trim().TrimEnd('.')
    if ([string]::IsNullOrWhiteSpace($hostName)) { return $true }
    if ($hostName -ieq 'localhost') { return $true }
    try {
        $addrs = [System.Net.Dns]::GetHostAddresses($hostName)
    }
    catch {
        return $true
    }
    foreach ($a in $addrs) {
        if ($a.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork) {
            $b = $a.GetAddressBytes()
            if ($b[0] -eq 10) { return $true }
            if ($b[0] -eq 172 -and $b[1] -ge 16 -and $b[1] -le 31) { return $true }
            if ($b[0] -eq 192 -and $b[1] -eq 168) { return $true }
            if ($b[0] -eq 127) { return $true }
            if ($b[0] -eq 169 -and $b[1] -eq 254) { return $true }
            if ($b[0] -eq 0) { return $true }
        }
        elseif ($a.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetworkV6) {
            if ($a.IsIPv6LinkLocal -or $a.IsIPv6SiteLocal -or $a.IsIPv6UniqueLocal) { return $true }
            if ($a.Equals([System.Net.IPAddress]::IPv6Loopback)) { return $true }
        }
    }
    return $false
}

function Test-MetraBoodleMediaUrlAllowed {
    <#
    .SYNOPSIS
        https only, host on mediaOrigins allowlist, host must not resolve to private/link-local/loopback.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Url,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Origins
    )

    $uri = $null
    if (-not [System.Uri]::TryCreate($Url.Trim(), [System.UriKind]::Absolute, [ref]$uri)) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'not an absolute https URL' }
    }
    if ($uri.Scheme -ne 'https') {
        return [PSCustomObject]@{ Ok = $false; Reason = 'scheme is not https' }
    }
    $dnsHost = $uri.Host.ToLowerInvariant()
    if ($Origins -notcontains $dnsHost) {
        return [PSCustomObject]@{ Ok = $false; Reason = "host '$dnsHost' is not on mediaOrigins" }
    }
    if (Test-MetraBoodleMediaHostPrivate -HostName $dnsHost) {
        return [PSCustomObject]@{ Ok = $false; Reason = "host '$dnsHost' resolves to a private or loopback address" }
    }
    return [PSCustomObject]@{ Ok = $true; Reason = '' }
}

function Test-MetraBoodleMediaSrcAllowed {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Src,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Origins
    )

    foreach ($u in @(Expand-MetraBoodleMediaSrcUrls -Src $Src)) {
        $t = Test-MetraBoodleMediaUrlAllowed -Url $u -Origins $Origins
        if (-not $t.Ok) { return $t }
    }
    if (@(Expand-MetraBoodleMediaSrcUrls -Src $Src).Count -eq 0) {
        return [PSCustomObject]@{ Ok = $false; Reason = 'invalid image src URL' }
    }
    return [PSCustomObject]@{ Ok = $true; Reason = '' }
}

function Get-MetraBoodleMediaFormatFromBytes {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][byte[]]$Bytes
    )

    if ($Bytes.Length -ge 8 -and $Bytes[0] -eq 0x89 -and $Bytes[1] -eq 0x50 -and $Bytes[2] -eq 0x4E -and $Bytes[3] -eq 0x47) {
        return 'png'
    }
    if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xD8 -and $Bytes[2] -eq 0xFF) {
        return 'jpeg'
    }
    if ($Bytes.Length -ge 12 -and $Bytes[0] -eq 0x52 -and $Bytes[1] -eq 0x49 -and $Bytes[2] -eq 0x46 -and $Bytes[3] -eq 0x46) {
        if ($Bytes[8] -eq 0x57 -and $Bytes[9] -eq 0x45 -and $Bytes[10] -eq 0x42 -and $Bytes[11] -eq 0x50) {
            return 'webp'
        }
    }
    if ($Bytes.Length -ge 6) {
        $sig = [string]::Join('', ($Bytes[0..5] | ForEach-Object { [char]$_ }))
        if ($sig -match '^(GIF87|GIF89)') { return 'gif' }
    }
    return ''
}

function Test-MetraBoodleMediaMagicMatch {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][byte[]]$Bytes,
        [Parameter(Mandatory)][string]$Extension
    )

    $fmt = Get-MetraBoodleMediaFormatFromBytes -Bytes $Bytes
    if ([string]::IsNullOrWhiteSpace($fmt)) { return $false }
    $ext = $Extension.TrimStart('.').ToLowerInvariant()
    if ($ext -eq 'jpg') { $ext = 'jpeg' }
    return $fmt -eq $ext
}

function Test-MetraBoodleScreenshotFileName {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$FileName
    )

    $name = [System.IO.Path]::GetFileName($FileName)
    if ($name -match '(?i)screenshot') { return $true }
    if ($name -match '(?i)Screen[\s_\-]?Shot') { return $true }
    if ($name -match '(?i)Capture') { return $true }
    return $false
}

function ConvertTo-MetraBoodleMediaStripPath {
    <#
    .SYNOPSIS
        Copy a JPEG/PNG reference into staging with metadata stripped via System.Drawing re-encode.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SourcePath,
        [Parameter(Mandatory)][string]$StagingDir
    )

    $ext = [System.IO.Path]::GetExtension($SourcePath).ToLowerInvariant()
    if ($ext -in @('.webp', '.gif')) {
        throw "Reference image type '$ext' is not supported for -Ref (use JPEG or PNG)."
    }
    if ($ext -notin @('.jpg', '.jpeg', '.png')) {
        throw "Reference image must be JPEG or PNG; got '$ext'."
    }
    New-Item -ItemType Directory -Path $StagingDir -Force | Out-Null
    $out = Join-Path $StagingDir ('ref-stripped{0}' -f $(if ($ext -eq '.png') { '.png' } else { '.jpg' }))
    Add-Type -AssemblyName System.Drawing
    $img = $null
    $bmp = $null
    try {
        $img = [System.Drawing.Image]::FromFile($SourcePath)
        $bmp = New-Object System.Drawing.Bitmap $img
        if ($ext -eq '.png') {
            $bmp.Save($out, [System.Drawing.Imaging.ImageFormat]::Png)
        }
        else {
            $bmp.Save($out, [System.Drawing.Imaging.ImageFormat]::Jpeg)
        }
    }
    finally {
        if ($bmp) { $bmp.Dispose() }
        if ($img) { $img.Dispose() }
    }
    return $out
}

function Invoke-MetraBoodleMediaHttpDownload {
    <#
    .SYNOPSIS
        Stream-download one https URL with redirect-hop allowlist checks (mockable in tests).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Url,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Origins,
        [int]$TimeoutSec = $script:MetraBoodleMediaTimeoutSec,
        [long]$MaxBytes = $script:MetraBoodleMediaMaxBytes
    )

    $handler = [System.Net.Http.HttpClientHandler]::new()
    $handler.AllowAutoRedirect = $false
    $client = [System.Net.Http.HttpClient]::new($handler)
    $client.Timeout = [TimeSpan]::FromSeconds($TimeoutSec)
    try {
        $current = $Url
        $hops = 0
        while ($true) {
            if (++$hops -gt 16) {
                return [PSCustomObject]@{ Ok = $false; Status = 'MEDIA_INVALID'; Reason = 'too many redirects'; Bytes = $null }
            }
            $chk = Test-MetraBoodleMediaUrlAllowed -Url $current -Origins $Origins
            if (-not $chk.Ok) {
                return [PSCustomObject]@{ Ok = $false; Status = 'MEDIA_INVALID'; Reason = $chk.Reason; Bytes = $null }
            }
            $resp = $client.GetAsync($current, [System.Net.Http.HttpCompletionOption]::ResponseHeadersRead).GetAwaiter().GetResult()
            $code = [int]$resp.StatusCode
            if ($code -ge 300 -and $code -lt 400) {
                $loc = [string]$resp.Headers.Location
                if ([string]::IsNullOrWhiteSpace($loc)) {
                    return [PSCustomObject]@{ Ok = $false; Status = 'MEDIA_INVALID'; Reason = 'redirect without Location'; Bytes = $null }
                }
                $next = $null
                if (-not [System.Uri]::TryCreate($loc, [System.UriKind]::Absolute, [ref]$next)) {
                    $base = [System.Uri]$current
                    if (-not [System.Uri]::TryCreate($base, $loc, [ref]$next)) {
                        return [PSCustomObject]@{ Ok = $false; Status = 'MEDIA_INVALID'; Reason = 'invalid redirect Location'; Bytes = $null }
                    }
                }
                $current = $next.AbsoluteUri
                $resp.Dispose()
                continue
            }
            if ($code -ne 200) {
                return [PSCustomObject]@{ Ok = $false; Status = 'MEDIA_INVALID'; Reason = "HTTP $code"; Bytes = $null }
            }
            $stream = $resp.Content.ReadAsStreamAsync().GetAwaiter().GetResult()
            $ms = [System.IO.MemoryStream]::new()
            try {
                $buf = [byte[]]::new(81920)
                $total = 0L
                while ($true) {
                    $read = $stream.Read($buf, 0, $buf.Length)
                    if ($read -le 0) { break }
                    $total += $read
                    if ($total -gt $MaxBytes) {
                        return [PSCustomObject]@{ Ok = $false; Status = 'MEDIA_INVALID'; Reason = 'download exceeds 25 MB cap'; Bytes = $null }
                    }
                    $ms.Write($buf, 0, $read)
                }
            }
            finally {
                $stream.Dispose()
                $resp.Dispose()
            }
            return [PSCustomObject]@{ Ok = $true; Status = 'OK'; Reason = ''; Bytes = $ms.ToArray() }
        }
    }
    finally {
        $client.Dispose()
        $handler.Dispose()
    }
}

function Invoke-MetraBoodleMediaFetchValidated {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Src,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Origins
    )

    $srcOk = Test-MetraBoodleMediaSrcAllowed -Src $Src -Origins $Origins
    if (-not $srcOk.Ok) {
        return [PSCustomObject]@{ Ok = $false; Status = 'MEDIA_INVALID'; Reason = $srcOk.Reason; Bytes = $null; Extension = '' }
    }
    $fetchUrl = (Expand-MetraBoodleMediaSrcUrls -Src $Src | Select-Object -First 1)
    $dl = Invoke-MetraBoodleMediaHttpDownload -Url $fetchUrl -Origins $Origins
    if (-not $dl.Ok) {
        return [PSCustomObject]@{ Ok = $false; Status = $dl.Status; Reason = $dl.Reason; Bytes = $null; Extension = '' }
    }
    $bytes = [byte[]]$dl.Bytes
    if ($bytes.Length -lt $script:MetraBoodleMediaMinBytes) {
        return [PSCustomObject]@{ Ok = $false; Status = 'MEDIA_INVALID'; Reason = 'image smaller than 1 KB'; Bytes = $null; Extension = '' }
    }
    $fmt = Get-MetraBoodleMediaFormatFromBytes -Bytes $bytes
    if ([string]::IsNullOrWhiteSpace($fmt)) {
        return [PSCustomObject]@{ Ok = $false; Status = 'MEDIA_INVALID'; Reason = 'unrecognized image magic bytes'; Bytes = $null; Extension = '' }
    }
    $ext = switch ($fmt) { 'jpeg' { '.jpg' } 'png' { '.png' } 'webp' { '.webp' } 'gif' { '.gif' } default { '.bin' } }
    if (-not (Test-MetraBoodleMediaMagicMatch -Bytes $bytes -Extension $ext)) {
        return [PSCustomObject]@{ Ok = $false; Status = 'MEDIA_INVALID'; Reason = 'magic bytes do not match extension'; Bytes = $null; Extension = '' }
    }
    return [PSCustomObject]@{ Ok = $true; Status = 'OK'; Reason = ''; Bytes = $bytes; Extension = $ext }
}

function ConvertTo-MetraBoodleMediaSlug {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Prompt
    )

    return ConvertTo-MetraBoodleResearchSlug -Question $Prompt
}

function New-MetraBoodleMediaPrompt {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Prompt,
        [string]$StyleNote = ''
    )

    $lines = @(
        'Generate one image that matches the description below.',
        'Reply with the image visible in the chat (no download links only).',
        ''
    )
    if ($StyleNote) {
        $lines += @('A reference image is attached for style; match its look where it fits the description.', '')
    }
    $lines += @('Image description:', $Prompt.Trim())
    return ($lines -join "`n")
}

function Write-MetraBoodleMediaAssetSet {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DestinationImage,
        [Parameter(Mandatory)][string]$StagingDir,
        [Parameter(Mandatory)][byte[]]$ImageBytes,
        [Parameter(Mandatory)][string]$Extension,
        [Parameter(Mandatory)][string]$Prompt,
        [Parameter(Mandatory)][string]$Bot,
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Refs,
        [string]$Chat = '',
        [string]$Attempt = '',
        [string]$Sha256 = ''
    )

    New-Item -ItemType Directory -Path $StagingDir -Force | Out-Null
    $stageImage = Join-Path $StagingDir ('image' + $Extension)
    [System.IO.File]::WriteAllBytes($stageImage, $ImageBytes)
    $sidecar = [ordered]@{
        prompt    = $Prompt
        bot       = $Bot
        refs      = @($Refs)
        chat      = $Chat
        attempt   = $Attempt
        date      = [datetime]::UtcNow.ToString('yyyy-MM-dd')
        sha256    = $Sha256
        savedUtc  = [datetime]::UtcNow.ToString('o')
    }
    $stageJson = Join-Path $StagingDir ('image' + $Extension + '.json')
    Write-MetraAtomicUtf8Text -Path $stageJson -Text (($sidecar | ConvertTo-Json -Depth 4) + "`n")

    $destDir = Split-Path -Parent $DestinationImage
    New-Item -ItemType Directory -Path $destDir -Force | Out-Null
    if (Test-Path -LiteralPath $DestinationImage) {
        $base = [System.IO.Path]::GetFileNameWithoutExtension($DestinationImage)
        $ext = [System.IO.Path]::GetExtension($DestinationImage)
        $n = 2
        do {
            $DestinationImage = Join-Path $destDir ("{0}-{1}{2}" -f $base, $n, $ext)
            $n++
        } while (Test-Path -LiteralPath $DestinationImage)
    }
    $destJson = $DestinationImage + '.json'
    if (Test-Path -LiteralPath $destJson) {
        $base = [System.IO.Path]::GetFileNameWithoutExtension($DestinationImage)
        $ext = [System.IO.Path]::GetExtension($DestinationImage)
        $destDir = Split-Path -Parent $DestinationImage
        $n = 2
        do {
            $DestinationImage = Join-Path $destDir ("{0}-{1}{2}" -f ($base -replace '-\d+$', ''), $n, $ext)
            $destJson = $DestinationImage + '.json'
            $n++
        } while ((Test-Path -LiteralPath $DestinationImage) -or (Test-Path -LiteralPath $destJson))
    }
    Move-Item -LiteralPath $stageImage -Destination $DestinationImage -Force
    Move-Item -LiteralPath $stageJson -Destination $destJson -Force
    return [PSCustomObject]@{ Image = $DestinationImage; Sidecar = $destJson }
}

function Invoke-MetraBoodleMediaSend {
    <#
    .SYNOPSIS
        One media ask through the driver (terminal images).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$ProjectLabel,
        [Parameter(Mandatory)][string]$Bot,
        [Parameter(Mandatory)][string]$Prompt,
        [string[]]$AttachFiles = @(),
        [switch]$CheckOnly
    )

    $paths = Get-MetraBoodlePaths
    New-Item -ItemType Directory -Path $paths.Runtime -Force | Out-Null
    $promptPath = Join-Path $paths.Runtime ("{0}.media.prompt.txt" -f $ProjectLabel)
    if ($CheckOnly) {
        return [PSCustomObject]@{ ExitCode = 0; State = $null; Status = 'CHECK_OK' }
    }
    if (-not $PSCmdlet.ShouldProcess("BoodleBox $Bot", 'Send media prompt')) {
        return [PSCustomObject]@{ ExitCode = 0; State = $null; Status = 'WHATIF' }
    }
    Write-MetraAtomicUtf8Text -Path $promptPath -Text $Prompt
    $statePath = Join-Path $paths.Runtime ("{0}.media.state.json" -f $ProjectLabel)
    Remove-Item -LiteralPath $statePath -ErrorAction SilentlyContinue
    $driverArgs = @('ask', '--project', $ProjectLabel, '--lane', 'media', '--bot', $Bot,
        '--text-file', $promptPath, '--terminal', 'images',
        '--runtime', $paths.Runtime, '--profile', $paths.Profile,
        '--timeout', [string][int](Get-MetraBoodleConfig).replyTimeoutSec)
    foreach ($f in @($AttachFiles)) { $driverArgs += @('--file', $f) }
    Write-Host ("Sending media request to BoodleBox {0}. Leave the browser alone until images land." -f $Bot)
    $exit = Invoke-MetraBoodleDriver -Arguments $driverArgs
    $state = Read-MetraBoodleDriverState -Project $ProjectLabel -Label 'media'
    $status = if ($exit -eq 8) { 'BUSY' } elseif ($state) { [string]$state.status } else { "DRIVER_EXIT_$exit" }
    return [PSCustomObject]@{ ExitCode = $exit; State = $state; Status = $status }
}

function Invoke-MetraBoodleMedia {
    <#
    .SYNOPSIS
        Media lane: generate images in BoodleBox and save validated files under assets/generated/.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$Prompt,
        [string]$Bot,
        [Parameter(Mandatory)][string]$Project,
        [string]$Ref,
        [ValidateRange(1, 4)][int]$Count = 1,
        [switch]$AllowScreenshot,
        [switch]$CheckOnly
    )

    $p = $Prompt.Trim()
    if ([string]::IsNullOrWhiteSpace($p)) { throw 'media image requires a non-empty prompt.' }
    if ([string]::IsNullOrWhiteSpace($Project)) {
        throw 'media image requires -Project <name> (unlike research, media always writes into a project).'
    }

    $summary = [ordered]@{
        lane       = 'media'
        prompt     = $p
        project    = ''
        bot        = ''
        status     = 'CHECK_OK'
        reasons    = @()
        attempt    = $null
        chat       = $null
        saved      = @()
        count      = $Count
        laneReady  = (Test-MetraBoodleLaneReady -Lane media)
    }

    if (-not [bool](Get-MetraBoodleConfig).enabled) {
        $summary.status = 'BOODLE_DISABLED'
        Write-Warning 'BoodleBox media refused: BOODLE_DISABLED.'
        return [PSCustomObject]$summary
    }

    $ctx = Resolve-MetraBoodleProjectContext -Project $Project
    if (-not $ctx.Ok) {
        $summary.status = if ($ctx.Error -eq 'REGISTRY_UNAVAILABLE') { 'REGISTRY_UNAVAILABLE' } else { 'PROJECT_UNKNOWN' }
        $summary.reasons = @([string]$ctx.Error)
        Write-Warning ("BoodleBox media refused: {0}." -f $ctx.Error)
        return [PSCustomObject]$summary
    }
    $summary.project = [string]$ctx.Project
    if (-not $ctx.Root) {
        $summary.status = 'PROJECT_UNKNOWN'
        Write-Warning 'BoodleBox media refused: could not resolve a project root.'
        return [PSCustomObject]$summary
    }
    if (-not (Test-MetraBoodleProjectAllowed -Project $ctx.Project)) {
        $summary.status = 'PROJECT_OPTED_OUT'
        Write-Warning ("BoodleBox media refused for {0}: PROJECT_OPTED_OUT." -f $ctx.Project)
        return [PSCustomObject]$summary
    }

    $entry = Get-MetraBoodleProjectEntry -Project $ctx.Project
    $registryBot = if ($entry) { [string](Get-MetraProp -Object $entry -Name 'mediaBot' -Default '') } else { '' }
    $botArg = if (-not [string]::IsNullOrWhiteSpace($Bot)) { $Bot } elseif (-not [string]::IsNullOrWhiteSpace($registryBot)) { $registryBot } else { '' }
    $handle = Resolve-MetraBoodleHandle -Bot $botArg -ConfigKey imageBot
    $summary.bot = $handle

    $attach = @()
    $refRels = @()
    $styleRef = if ($entry) { [string](Get-MetraProp -Object $entry -Name 'mediaStyleRef' -Default '') } else { '' }
    $refPaths = @()
    if (-not [string]::IsNullOrWhiteSpace($Ref)) { $refPaths += $Ref.Trim() }
    if (-not [string]::IsNullOrWhiteSpace($styleRef)) { $refPaths += $styleRef.Trim() }
    $paths = Get-MetraBoodlePaths
    $stripDir = Join-Path $paths.Runtime (Join-Path 'staging' 'ref-prep')
    foreach ($refPath in @($refPaths | Select-Object -Unique)) {
        $contained = Assert-MetraBoodlePathInProject -Path $refPath -Root $ctx.Root
        if (-not $contained.Ok) {
            $summary.status = 'PATH_OUTSIDE_PROJECT'
            Write-Warning ("BoodleBox media refused: reference '{0}' is outside the project root." -f $refPath)
            return [PSCustomObject]$summary
        }
        if (-not (Test-Path -LiteralPath $contained.Path -PathType Leaf)) {
            $summary.status = 'FILE_MISSING'
            Write-Warning ("BoodleBox media refused: reference file not found: {0}." -f $contained.Path)
            return [PSCustomObject]$summary
        }
        if (-not $AllowScreenshot -and (Test-MetraBoodleScreenshotFileName -FileName $contained.Path)) {
            $summary.status = 'NEVER_SEND'
            $summary.reasons = @('screenshot-like reference filename (pass -AllowScreenshot to override)')
            Write-Warning 'BoodleBox media refused: screenshot-like -Ref / mediaStyleRef filename.'
            return [PSCustomObject]$summary
        }
        $never = Get-MetraBoodleNeverSendMatch -RelativePath $contained.Relative -Project $ctx.Project
        if ($never) {
            $summary.status = 'NEVER_SEND'
            $summary.reasons = @($never)
            Write-Warning ("BoodleBox media refused: reference matches never-send ({0})." -f $never)
            return [PSCustomObject]$summary
        }
        try {
            $stripped = ConvertTo-MetraBoodleMediaStripPath -SourcePath $contained.Path -StagingDir $stripDir
        }
        catch {
            $summary.status = 'MEDIA_INVALID'
            $summary.reasons = @($_.Exception.Message)
            Write-Warning ("BoodleBox media refused reference preparation: {0}" -f $_.Exception.Message)
            return [PSCustomObject]$summary
        }
        $attach += $stripped
        $refRels += $contained.Relative
    }

    $texts = @([PSCustomObject]@{ Label = 'prompt'; Text = $p })
    $check = Test-MetraBoodleOutbound -Project $ctx.Project -Paths $refRels -Texts $texts
    if (-not $check.Ok) {
        $summary.status = $check.Status
        $summary.reasons = $check.Reasons
        Write-Warning ("BoodleBox media refused: {0}. Nothing sent." -f $check.Status)
        return [PSCustomObject]$summary
    }

    $built = New-MetraBoodleMediaPrompt -Prompt $p -StyleNote $(if ($attach.Count -gt 0) { 'style' } else { '' })
    $promptCheck = Test-MetraBoodleOutbound -Project $ctx.Project -Texts @([PSCustomObject]@{ Label = 'built prompt'; Text = $built })
    if (-not $promptCheck.Ok) {
        $summary.status = $promptCheck.Status
        $summary.reasons = $promptCheck.Reasons
        Write-Warning ("BoodleBox media refused: {0} in the built prompt." -f $promptCheck.Status)
        return [PSCustomObject]$summary
    }

    if (-not $summary.laneReady) {
        Write-Warning 'LANE_NOT_READY: the BoodleBox media lane has not passed its live acceptance run; a successful save can mark it ready.'
    }

    if ($CheckOnly) {
        Write-Host ("BoodleBox media check-only: prompt ok; outbound checks passed; bot {0}; project {1}. Nothing sent." -f $handle, $ctx.Project)
        return [PSCustomObject]$summary
    }

    $sendParams = @{
        ProjectLabel = $ctx.Project
        Bot          = $handle
        Prompt       = $built
        AttachFiles  = $attach
    }
    if ($WhatIfPreference) { $sendParams.WhatIf = $true }
    $send = Invoke-MetraBoodleMediaSend @sendParams
    if ($send.Status -eq 'WHATIF') {
        $summary.status = 'WHATIF'
        return [PSCustomObject]$summary
    }
    $summary.status = $send.Status
    $state = $send.State
    if ($state) {
        $summary.attempt = [string](Get-MetraProp -Object $state -Name 'attempt' -Default '')
        $summary.chat = [string](Get-MetraProp -Object $state -Name 'chat' -Default '')
    }
    if ($send.Status -ne 'REPLY_READY') {
        if ($send.Status -eq 'BUSY') {
            Write-Warning 'BUSY: another BoodleBox driver run is active.'
        }
        elseif ($send.Status -eq 'AUTH_NEEDED') {
            Write-Host '  Sign in once with .\metra.ps1 inspect boodle login.'
        }
        else {
            Write-Warning ("BoodleBox media did not complete: {0}." -f $send.Status)
            if ($send.Status -eq 'POST_SEND_UNRESOLVED' -and $summary.attempt) {
                Write-Host ("  Not resent. Read it with .\metra.ps1 inspect boodle step read-reply -Attempt {0}, then re-run media or close with inspect boodle abandon -Attempt {0}." -f $summary.attempt)
            }
        }
        return [PSCustomObject]$summary
    }

    $meta = Read-MetraBoodleReplyMeta -State $state
    $images = @()
    if ($null -ne $meta) {
        $images = @(Get-MetraProp -Object $meta -Name 'images' -Default @())
    }
    $origins = Get-MetraBoodleMediaOrigins
    $slug = ConvertTo-MetraBoodleMediaSlug -Prompt $p
    $stamp = [datetime]::UtcNow.ToString('yyyy-MM-dd')
    $destRoot = Join-Path $ctx.Root 'assets\generated'
    $staging = Join-Path $paths.Runtime (Join-Path 'staging' $(if ($summary.attempt) { $summary.attempt } else { [guid]::NewGuid().ToString('N') }))
    $saved = @()
    $rejectReasons = @()
    $idx = 0
    foreach ($img in $images) {
        if ($saved.Count -ge $Count) { break }
        $src = [string](Get-MetraProp -Object $img -Name 'src' -Default '')
        if ([string]::IsNullOrWhiteSpace($src)) { continue }
        $idx++
        $validated = Invoke-MetraBoodleMediaFetchValidated -Src $src -Origins $origins
        if (-not $validated.Ok) {
            $rejectReasons += "image $idx`: $($validated.Reason)"
            continue
        }
        $hash = [BitConverter]::ToString(([System.Security.Cryptography.SHA256]::Create().ComputeHash($validated.Bytes))).Replace('-', '').ToLowerInvariant()
        $fileName = '{0}-{1}-{2}{3}' -f $stamp, $slug, ($saved.Count + 1), $validated.Extension
        $destCandidate = Join-Path $destRoot $fileName
        $containedDest = Assert-MetraBoodlePathInProject -Path $destCandidate -Root $ctx.Root
        if (-not $containedDest.Ok) {
            $summary.status = 'PATH_OUTSIDE_PROJECT'
            Write-Warning 'BoodleBox media refused to write outside the project root.'
            return [PSCustomObject]$summary
        }
        $written = Write-MetraBoodleMediaAssetSet -DestinationImage $containedDest.Path -StagingDir (Join-Path $staging ("img-{0}" -f ($saved.Count + 1))) `
            -ImageBytes $validated.Bytes -Extension $validated.Extension -Prompt $p -Bot $handle -Refs $refRels `
            -Chat ([string]$summary.chat) -Attempt ([string]$summary.attempt) -Sha256 $hash
        $saved += $written.Image
    }

    $summary.saved = $saved
    if ($saved.Count -eq 0) {
        $summary.status = 'MEDIA_INVALID'
        $summary.reasons = @($rejectReasons)
        Write-Warning 'BoodleBox media: no images passed validation; nothing written.'
        foreach ($r in $rejectReasons) { Write-Host ("  - {0}" -f $r) }
        return [PSCustomObject]$summary
    }

    $summary.status = 'MEDIA_READY'
    Write-Host ("Media saved {0} image(s) under assets/generated/." -f $saved.Count)
    foreach ($s in $saved) { Write-Host ("  {0}" -f $s) }

    if (Set-MetraBoodleLaneReady -Lane media -Attempt ([string]$summary.attempt) -Project ([string]$ctx.Project) -Note 'live acceptance media image') {
        Write-Host 'The BoodleBox media lane passed its live acceptance and is now ready.'
        $summary.laneReady = $true
    }

    return [PSCustomObject]$summary
}

function Invoke-MetraBoodleMediaCli {
    <#
    .SYNOPSIS
        CLI body for .\metra.ps1 media image "<prompt>" -Project <name> [-Bot ...] [-Ref ...] [-Count 1-4] ...
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][string[]]$Rest,
        [string[]]$Name,
        [string]$Project,
        [switch]$CheckOnly
    )

    if (-not $Rest -or $Rest.Count -eq 0) {
        throw 'media requires a subcommand. Example: .\metra.ps1 media image "A simple icon" -Project Metra'
    }
    $sub = [string]$Rest[0]
    if ($sub -ine 'image') {
        throw "Unknown media subcommand '$sub'. Only 'image' is implemented."
    }
    $prompt = ''
    $bot = ''
    $project = if (-not [string]::IsNullOrWhiteSpace($Project)) { $Project.Trim() } else { '' }
    $ref = ''
    $count = 1
    $allowShot = $false
    $check = [bool]$CheckOnly
    $i = 1
    while ($i -lt $Rest.Count) {
        $tok = [string]$Rest[$i]
        if ($tok -ieq '-Bot' -and ($i + 1) -lt $Rest.Count) { $bot = [string]$Rest[$i + 1]; $i += 2; continue }
        if ($tok -ieq '-Project' -and ($i + 1) -lt $Rest.Count) { $project = [string]$Rest[$i + 1]; $i += 2; continue }
        if ($tok -ieq '-Ref' -and ($i + 1) -lt $Rest.Count) { $ref = [string]$Rest[$i + 1]; $i += 2; continue }
        if ($tok -ieq '-Count' -and ($i + 1) -lt $Rest.Count) {
            $count = [int]$Rest[$i + 1]
            if ($count -lt 1 -or $count -gt 4) { throw '-Count must be between 1 and 4.' }
            $i += 2
            continue
        }
        if ($tok -ieq '-AllowScreenshot') { $allowShot = $true; $i++; continue }
        if ($tok -ieq '-CheckOnly' -or $tok -ieq '-Check') { $check = $true; $i++; continue }
        if ($tok -ieq '-WhatIf') { $i++; continue }
        if ($tok.StartsWith('-')) { throw "Unknown media switch: $tok" }
        if ([string]::IsNullOrWhiteSpace($prompt)) { $prompt = $tok; $i++; continue }
        throw "Unexpected media argument: $tok"
    }
    if ([string]::IsNullOrWhiteSpace($project) -and $Name -and $Name.Count -gt 0) {
        $project = [string]$Name[0]
    }
    if ([string]::IsNullOrWhiteSpace($prompt)) {
        throw 'media image requires a prompt. Example: .\metra.ps1 media image "Sunset over campus" -Project Metra -Bot @sdxl'
    }
    $invokeParams = @{
        Prompt           = $prompt
        Bot              = $bot
        Project          = $project
        Ref              = $ref
        Count            = $count
        AllowScreenshot  = $allowShot
        CheckOnly        = $check
    }
    if ($WhatIfPreference) { $invokeParams.WhatIf = $true }
    return Invoke-MetraBoodleMedia @invokeParams
}
