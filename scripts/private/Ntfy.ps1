# Metra operator reach via ntfy (personal push). Topic is a secret; config is machine-local.

function Get-MetraNtfyDefaultConfig {
    return [ordered]@{
        schemaVersion = 1
        enabled       = $true
        server        = 'https://ntfy.sh'
        topic         = ''
        defaultTitle  = 'Metra'
        defaultPriority = 'default'
    }
}

function Test-MetraNtfyTopicName {
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Topic)

    if ([string]::IsNullOrWhiteSpace($Topic)) { return $false }
    if ($Topic.Length -gt 64) { return $false }
    return [bool]($Topic -match '^[A-Za-z0-9_-]+$')
}

function Get-MetraNtfyMaskedTopic {
    <#
    .SYNOPSIS
        Topic is a secret. Results that may be logged or pasted show only a masked form.
    #>
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Topic)

    if (-not (Test-MetraNtfyTopicName -Topic $Topic)) { return '' }
    if ($Topic.Length -le 12) { return '****' }
    return ('{0}...{1}' -f $Topic.Substring(0, 6), $Topic.Substring($Topic.Length - 4))
}

function Test-MetraNtfyServerUrl {
    <#
    .SYNOPSIS
        Server must be an absolute https URL with no embedded credentials.
        Plain http is allowed only for localhost (local test servers).
    #>
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Server)

    if ([string]::IsNullOrWhiteSpace($Server)) { return $false }
    $uri = $null
    if (-not [Uri]::TryCreate($Server, [UriKind]::Absolute, [ref]$uri)) { return $false }
    if ($uri.UserInfo) { return $false }
    # Query or fragment would change where "/$topic" is appended, so reject them outright.
    if ($uri.Query -or $uri.Fragment) { return $false }
    if ($uri.Scheme -eq 'https') { return $true }
    if ($uri.Scheme -eq 'http' -and $uri.Host -in @('localhost', '127.0.0.1')) { return $true }
    return $false
}

function New-MetraNtfyTopicName {
    <#
    .SYNOPSIS
        Mint an unguessable Metra-* topic (letters, digits, underscore, hyphen; max 64).
    #>
    [CmdletBinding()]
    param()

    $bytes = New-Object byte[] 16
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $rng.GetBytes($bytes)
    }
    finally {
        $rng.Dispose()
    }
    $hex = -join ($bytes | ForEach-Object { $_.ToString('x2') })
    return "Metra-ops-$hex"
}

function Get-MetraNtfyConfig {
    [CmdletBinding()]
    param([string]$MetraRoot = (Get-MetraRoot))

    $defaults = Get-MetraNtfyDefaultConfig
    $path = Get-MetraNtfyLocalConfigPath -MetraRoot $MetraRoot
    if (-not (Test-Path -LiteralPath $path)) {
        return [PSCustomObject]$defaults
    }
    try {
        $raw = Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json
    }
    catch {
        return [PSCustomObject]$defaults
    }

    $cfg = [ordered]@{}
    foreach ($key in $defaults.Keys) {
        $val = Get-MetraProp -Object $raw -Name $key -Default $null
        if ($null -eq $val) {
            $cfg[$key] = $defaults[$key]
        }
        else {
            $cfg[$key] = $val
        }
    }
    return [PSCustomObject]$cfg
}

function Save-MetraNtfyConfig {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Config,
        [string]$MetraRoot = (Get-MetraRoot)
    )

    $path = Get-MetraNtfyLocalConfigPath -MetraRoot $MetraRoot
    $dir = Split-Path -Parent $path
    if ($dir) { [void][System.IO.Directory]::CreateDirectory($dir) }

    $topic = [string](Get-MetraProp -Object $Config -Name 'topic' -Default '')
    if (-not (Test-MetraNtfyTopicName -Topic $topic)) {
        throw 'ntfy topic must be 1-64 chars of letters, digits, underscore, or hyphen.'
    }

    $server = ([string](Get-MetraProp -Object $Config -Name 'server' -Default 'https://ntfy.sh')).Trim().TrimEnd('/')
    if ([string]::IsNullOrWhiteSpace($server)) {
        throw 'ntfy server URL is required.'
    }
    if (-not (Test-MetraNtfyServerUrl -Server $server)) {
        throw 'ntfy server must be an absolute https URL without credentials (http is allowed only for localhost).'
    }

    $enabledRaw = Get-MetraProp -Object $Config -Name 'enabled' -Default $true
    $enabled = $true
    if ($enabledRaw -is [bool]) {
        $enabled = [bool]$enabledRaw
    }
    elseif ($null -ne $enabledRaw) {
        $enabled = [System.Convert]::ToBoolean($enabledRaw)
    }

    $payload = [ordered]@{
        schemaVersion   = 1
        enabled         = $enabled
        server          = $server
        topic           = $topic.Trim()
        defaultTitle    = [string](Get-MetraProp -Object $Config -Name 'defaultTitle' -Default 'Metra')
        defaultPriority = [string](Get-MetraProp -Object $Config -Name 'defaultPriority' -Default 'default')
    }

    $json = ($payload | ConvertTo-Json -Depth 4)
    [System.IO.File]::WriteAllText($path, $json + [Environment]::NewLine, [System.Text.UTF8Encoding]::new($false))
    return Get-MetraNtfyConfig -MetraRoot $MetraRoot
}

function Initialize-MetraNtfyConfig {
    <#
    .SYNOPSIS
        Ensure machine-local ntfy config exists; mint a Metra-* topic when missing.
    #>
    [CmdletBinding()]
    param(
        [string]$MetraRoot = (Get-MetraRoot),
        [string]$Server = 'https://ntfy.sh',
        [string]$Topic,
        [switch]$Force
    )

    $path = Get-MetraNtfyLocalConfigPath -MetraRoot $MetraRoot
    $existing = $null
    if ((Test-Path -LiteralPath $path) -and -not $Force) {
        $existing = Get-MetraNtfyConfig -MetraRoot $MetraRoot
        if (-not [string]::IsNullOrWhiteSpace([string]$existing.topic)) {
            return [PSCustomObject]@{
                created     = $false
                configPath  = $path
                server      = [string]$existing.server
                topic       = [string]$existing.topic
                subscribeUrl = ("{0}/{1}" -f ([string]$existing.server).TrimEnd('/'), [string]$existing.topic)
                config      = $existing
            }
        }
    }

    $topicName = if (-not [string]::IsNullOrWhiteSpace($Topic)) { $Topic.Trim() } else { New-MetraNtfyTopicName }
    if (-not (Test-MetraNtfyTopicName -Topic $topicName)) {
        throw "Invalid ntfy topic name: $topicName"
    }

    $cfg = [PSCustomObject]@{
        schemaVersion   = 1
        enabled         = $true
        server          = $Server.Trim().TrimEnd('/')
        topic           = $topicName
        defaultTitle    = 'Metra'
        defaultPriority = 'default'
    }
    $saved = Save-MetraNtfyConfig -Config $cfg -MetraRoot $MetraRoot
    return [PSCustomObject]@{
        created      = $true
        configPath   = $path
        server       = [string]$saved.server
        topic        = [string]$saved.topic
        subscribeUrl = ("{0}/{1}" -f ([string]$saved.server).TrimEnd('/'), [string]$saved.topic)
        config       = $saved
    }
}

function Get-MetraNtfyStatus {
    [CmdletBinding()]
    param([string]$MetraRoot = (Get-MetraRoot))

    $path = Get-MetraNtfyLocalConfigPath -MetraRoot $MetraRoot
    $cfg = Get-MetraNtfyConfig -MetraRoot $MetraRoot
    $topicOk = Test-MetraNtfyTopicName -Topic ([string]$cfg.topic)
    $ready = [bool]$cfg.enabled -and $topicOk -and -not [string]::IsNullOrWhiteSpace([string]$cfg.server)

    return [PSCustomObject]@{
        enabled      = [bool]$cfg.enabled
        ready        = $ready
        server       = [string]$cfg.server
        topic        = Get-MetraNtfyMaskedTopic -Topic ([string]$cfg.topic)
        topicSet     = $topicOk
        configPath   = $path
        configExists = (Test-Path -LiteralPath $path)
        exampleConfig = 'docs/examples/ntfy.local.example.json'
        defaultTitle = [string]$cfg.defaultTitle
        defaultPriority = [string]$cfg.defaultPriority
    }
}

function Send-MetraNtfy {
    <#
    .SYNOPSIS
        Publish a push notification to the configured ntfy topic.
    .NOTES
        FailOpen returns ok=false instead of throwing (agent/automation path).
        Topic is a secret; do not log subscribe URLs to shared ticket/redistribution sinks.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Message,
        [string]$Title,
        [string]$Priority,
        [string]$Tags,
        [string]$Project,
        [string]$MetraRoot = (Get-MetraRoot),
        [switch]$FailOpen,
        [int]$TimeoutSec = 15
    )

    $result = [ordered]@{
        ok       = $false
        skipped  = $false
        reason   = ''
        server   = ''
        topic    = ''
        title    = ''
        priority = ''
        project  = ''
    }

    $rawTopic = ''
    try {
        $cfg = Get-MetraNtfyConfig -MetraRoot $MetraRoot
        $rawTopic = [string]$cfg.topic
        $result.server = [string]$cfg.server
        $result.topic = Get-MetraNtfyMaskedTopic -Topic $rawTopic

        if (-not [bool]$cfg.enabled) {
            $result.skipped = $true
            $result.reason = 'ntfy disabled in config'
            if ($FailOpen) { return [PSCustomObject]$result }
            throw $result.reason
        }

        if (-not (Test-MetraNtfyTopicName -Topic ([string]$cfg.topic))) {
            $result.reason = 'ntfy topic not configured. Run: .\metra.ps1 notify init'
            if ($FailOpen) { return [PSCustomObject]$result }
            throw $result.reason
        }

        if (-not (Test-MetraNtfyServerUrl -Server ([string]$cfg.server))) {
            $result.reason = 'ntfy server must be an absolute https URL (see notify status).'
            if ($FailOpen) { return [PSCustomObject]$result }
            throw $result.reason
        }

        $body = [string]$Message
        if ([string]::IsNullOrWhiteSpace($body)) {
            $result.reason = 'Message is required'
            if ($FailOpen) { return [PSCustomObject]$result }
            throw $result.reason
        }
        if ($body.Length -gt 4000) {
            $body = $body.Substring(0, 3997) + '...'
        }

        $title = if (-not [string]::IsNullOrWhiteSpace($Title)) { $Title.Trim() } else { [string]$cfg.defaultTitle }
        if (-not [string]::IsNullOrWhiteSpace($Project)) {
            $proj = $Project.Trim()
            if ($title -notmatch [regex]::Escape($proj)) {
                $title = "$proj - $title"
            }
            $result.project = $proj
        }
        if ($title.Length -gt 200) { $title = $title.Substring(0, 197) + '...' }
        # HTTP headers must be ASCII; body may be UTF-8.
        $title = [regex]::Replace($title, '[^\x20-\x7E]', '-')

        $prio = if (-not [string]::IsNullOrWhiteSpace($Priority)) { $Priority.Trim() } else { [string]$cfg.defaultPriority }
        if ([string]::IsNullOrWhiteSpace($prio)) { $prio = 'default' }
        $prio = [regex]::Replace($prio, '[^\x20-\x7E]', '')

        $uri = ("{0}/{1}" -f ([string]$cfg.server).TrimEnd('/'), [string]$cfg.topic)
        $headers = @{
            Title    = $title
            Priority = $prio
        }
        if (-not [string]::IsNullOrWhiteSpace($Tags)) {
            $tagVal = [regex]::Replace($Tags.Trim(), '[^\x20-\x7E]', '')
            if (-not [string]::IsNullOrWhiteSpace($tagVal)) {
                $headers['Tags'] = $tagVal
            }
        }

        # Use byte body so UTF-8 message text is preserved without header encoding issues.
        $bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($body)
        $null = Invoke-RestMethod -Uri $uri -Method Post -Body $bodyBytes -ContentType 'text/plain; charset=utf-8' `
            -Headers $headers -TimeoutSec $TimeoutSec

        $result.ok = $true
        $result.title = $title
        $result.priority = $prio
        $result.reason = 'sent'
        return [PSCustomObject]$result
    }
    catch {
        $result.ok = $false
        $reason = [string]$_.Exception.Message
        if ($rawTopic) { $reason = $reason.Replace($rawTopic, (Get-MetraNtfyMaskedTopic -Topic $rawTopic)) }
        $result.reason = $reason
        if ($FailOpen) { return [PSCustomObject]$result }
        # Rethrow the sanitized reason, not the original exception (its message can carry the request URL).
        throw $result.reason
    }
}

function ConvertFrom-MetraNtfyCliArgs {
    [CmdletBinding()]
    param([string[]]$ArgsRest = @())

    $cli = [ordered]@{
        Message  = ''
        Title    = ''
        Priority = ''
        Tags     = ''
        Project  = ''
        Server   = ''
        Topic    = ''
        Force    = $false
        FailOpen = $false
        Json     = $false
        Positionals = [System.Collections.Generic.List[string]]::new()
    }

    $ArgsRest = @($ArgsRest)
    $i = 0
    while ($i -lt $ArgsRest.Count) {
        $a = [string]$ArgsRest[$i]
        switch -Regex ($a) {
            '^(?i)-Title$' {
                if ($i + 1 -ge $ArgsRest.Count) { throw 'notify -Title requires a value' }
                $cli.Title = [string]$ArgsRest[$i + 1]; $i += 2; continue
            }
            '^(?i)-Priority$' {
                if ($i + 1 -ge $ArgsRest.Count) { throw 'notify -Priority requires a value' }
                $cli.Priority = [string]$ArgsRest[$i + 1]; $i += 2; continue
            }
            '^(?i)-Tags$' {
                if ($i + 1 -ge $ArgsRest.Count) { throw 'notify -Tags requires a value' }
                $cli.Tags = [string]$ArgsRest[$i + 1]; $i += 2; continue
            }
            '^(?i)-Project$' {
                if ($i + 1 -ge $ArgsRest.Count) { throw 'notify -Project requires a value' }
                $cli.Project = [string]$ArgsRest[$i + 1]; $i += 2; continue
            }
            '^(?i)-Server$' {
                if ($i + 1 -ge $ArgsRest.Count) { throw 'notify -Server requires a value' }
                $cli.Server = [string]$ArgsRest[$i + 1]; $i += 2; continue
            }
            '^(?i)-Topic$' {
                if ($i + 1 -ge $ArgsRest.Count) { throw 'notify -Topic requires a value' }
                $cli.Topic = [string]$ArgsRest[$i + 1]; $i += 2; continue
            }
            '^(?i)-Message$' {
                if ($i + 1 -ge $ArgsRest.Count) { throw 'notify -Message requires a value' }
                $cli.Message = [string]$ArgsRest[$i + 1]; $i += 2; continue
            }
            '^(?i)-Force$' { $cli.Force = $true; $i++; continue }
            '^(?i)-FailOpen$' { $cli.FailOpen = $true; $i++; continue }
            '^(?i)-Json$' { $cli.Json = $true; $i++; continue }
            '^(?i)-.+' { throw "Unknown notify switch: $a" }
            default {
                [void]$cli.Positionals.Add($a)
                $i++
            }
        }
    }

    if ([string]::IsNullOrWhiteSpace($cli.Message) -and $cli.Positionals.Count -gt 0) {
        $cli.Message = [string]::Join(' ', @($cli.Positionals))
        $cli.Positionals.Clear()
    }

    return [PSCustomObject]$cli
}

function Invoke-MetraNtfyCommand {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Subcommand,
        [string[]]$ArgsRest = @(),
        [string]$MetraRoot = (Get-MetraRoot)
    )

    $sub = $Subcommand.ToLowerInvariant()
    $cli = ConvertFrom-MetraNtfyCliArgs -ArgsRest $ArgsRest

    switch ($sub) {
        'status' {
            return Get-MetraNtfyStatus -MetraRoot $MetraRoot
        }
        'init' {
            $initParams = @{ MetraRoot = $MetraRoot }
            if (-not [string]::IsNullOrWhiteSpace($cli.Server)) { $initParams.Server = $cli.Server }
            if (-not [string]::IsNullOrWhiteSpace($cli.Topic)) { $initParams.Topic = $cli.Topic }
            if ($cli.Force) { $initParams.Force = $true }
            return Initialize-MetraNtfyConfig @initParams
        }
        'send' {
            if ([string]::IsNullOrWhiteSpace($cli.Message)) {
                throw 'notify send requires a message. Example: .\metra.ps1 notify send "Need your eyes on Colleague"'
            }
            $sendParams = @{
                Message  = $cli.Message
                MetraRoot = $MetraRoot
            }
            if ($cli.Title) { $sendParams.Title = $cli.Title }
            if ($cli.Priority) { $sendParams.Priority = $cli.Priority }
            if ($cli.Tags) { $sendParams.Tags = $cli.Tags }
            if ($cli.Project) { $sendParams.Project = $cli.Project }
            if ($cli.FailOpen) { $sendParams.FailOpen = $true }
            return Send-MetraNtfy @sendParams
        }
        'test' {
            $msg = if (-not [string]::IsNullOrWhiteSpace($cli.Message)) {
                $cli.Message
            }
            else {
                'Metra ntfy test - subscribe to this topic if you see this.'
            }
            return Send-MetraNtfy -Message $msg -Title 'Metra - ntfy test' -Tags 'white_check_mark' `
                -Priority 'high' -MetraRoot $MetraRoot
        }
        default {
            throw "Unknown notify subcommand '$Subcommand'. Try: status, init, send, test"
        }
    }
}
