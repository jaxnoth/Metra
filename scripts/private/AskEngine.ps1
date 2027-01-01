# Ask engine: multi-engine settings, capability, invoke, start/stop.
# Implementers: cursor (Node sidecar) + openai_compat (PowerShell) for ollama / enterprise / llamacpp.

function Get-MetraAskModelPinTable {
    # Frozen 2026-08-08 from Accept / desk smoke (medium = qwen2.5:7b).
    return [ordered]@{
        small  = 'qwen2.5:3b'
        medium = 'qwen2.5:7b'
        large  = 'qwen2.5:14b'
    }
}

function Resolve-MetraAskCursorModelSelection {
    <#
    .SYNOPSIS
        Normalizes Cursor Ask model + optimizeFor from config or CLI input.
    .NOTES
        Default pin is composer-2.5 (Ask API slug). IDE agent names like
        composer-2.5-fast are aliased. auto-* tokens still map to auto-smart.
    #>
    [CmdletBinding()]
    param(
        [string]$Model,
        [string]$OptimizeFor = 'cost'
    )

    $cursorModel = if ([string]::IsNullOrWhiteSpace($Model)) { 'composer-2.5' } else { $Model.Trim() }
    $cursorOptimizeFor = if ([string]::IsNullOrWhiteSpace($OptimizeFor)) { 'cost' } else { $OptimizeFor.Trim().ToLowerInvariant() }
    $cursorModelLower = $cursorModel.ToLowerInvariant()

    if ($cursorModelLower -eq 'composer-2.5-fast') {
        $cursorModel = 'composer-2.5'
    }
    elseif ($cursorModelLower -in @('auto-cost', 'auto cost', 'cost', 'auto')) {
        $cursorModel = 'auto-smart'
        $cursorOptimizeFor = 'cost'
    }
    elseif ($cursorModelLower -in @('auto-balance', 'auto balance', 'balance', 'balanced')) {
        $cursorModel = 'auto-smart'
        $cursorOptimizeFor = 'balanced'
    }
    elseif ($cursorModelLower -in @('auto-intelligence', 'auto intelligence', 'intelligence')) {
        $cursorModel = 'auto-smart'
        $cursorOptimizeFor = 'intelligence'
    }
    if ($cursorModel -eq 'auto-smart' -and $cursorOptimizeFor -notin @('cost', 'balanced', 'intelligence')) {
        $cursorOptimizeFor = 'cost'
    }

    $displayModel = if ($cursorModel -eq 'auto-smart') { "auto-smart/$cursorOptimizeFor" } else { $cursorModel }
    return [PSCustomObject]@{
        cursorModel       = $cursorModel
        cursorOptimizeFor = $cursorOptimizeFor
        model             = $displayModel
    }
}

function Get-MetraAskConfigPath {
    <#
    .SYNOPSIS
        Resolves metra.config.json (or legacy meta.config.json) for Ask read/write.
    .NOTES
        Same preferred/legacy order as Get-MetraConfig / Get-MetraConfigFilePath.
        Returns the preferred path when neither file exists (Save throws separately).
    #>
    param([string]$MetraRoot = (Get-MetraRoot))
    $preferred = Join-Path $MetraRoot 'metra.config.json'
    $legacy = Join-Path $MetraRoot 'meta.config.json'
    if (Test-Path -LiteralPath $preferred) { return $preferred }
    if (Test-Path -LiteralPath $legacy) { return $legacy }
    return $preferred
}

function Get-MetraAskSettings {
    <#
    .SYNOPSIS
        Reads ask.* settings from metra.config.json (multi-engine).
    .NOTES
        Loads via Get-MetraAskConfigPath under MetraRoot so Save-MetraAskConfigPatch
        and settings share preferred/legacy path rules. Default MetraRoot uses Get-MetraConfig cache.
    #>
    [CmdletBinding()]
    param([string]$MetraRoot = (Get-MetraRoot))

    $cfg = $null
    $configPath = Get-MetraAskConfigPath -MetraRoot $MetraRoot
    $moduleRoot = Get-MetraRoot
    if ($MetraRoot -eq $moduleRoot) {
        try { $cfg = Get-MetraConfig } catch { $cfg = $null }
    }
    if ($null -eq $cfg -and (Test-Path -LiteralPath $configPath)) {
        try { $cfg = Get-Content -Raw -LiteralPath $configPath | ConvertFrom-Json } catch { $cfg = $null }
    }
    $ask = Get-MetraProp -Object $cfg -Name 'ask' -Default $null

    $enabled = $true
    $engine = 'ollama'
    if ($null -ne $ask) {
        $rawEnabled = Get-MetraProp -Object $ask -Name 'enabled' -Default $true
        $enabled = [bool]$rawEnabled
        $engine = [string](Get-MetraProp -Object $ask -Name 'engine' -Default 'ollama').Trim().ToLowerInvariant()
    }
    if ([string]::IsNullOrWhiteSpace($engine)) { $engine = 'none' }
    if ($engine -eq 'gpt4all') {
        # Cut from first-class ladder 1 - treat as unsupported.
        $engine = 'none'
    }

    $pins = Get-MetraAskModelPinTable
    $cursor = Get-MetraProp -Object $ask -Name 'cursor' -Default $null
    $cursorPort = 7381
    $rawCursorModel = $null
    $rawCursorOptimizeFor = 'cost'
    if ($null -ne $cursor) {
        $p = Get-MetraProp -Object $cursor -Name 'port' -Default 7381
        if ($p -as [int]) { $cursorPort = [int]$p }
        $m = [string](Get-MetraProp -Object $cursor -Name 'model' -Default '')
        if (-not [string]::IsNullOrWhiteSpace($m)) { $rawCursorModel = $m.Trim() }
        $of = [string](Get-MetraProp -Object $cursor -Name 'optimizeFor' -Default 'cost')
        if (-not [string]::IsNullOrWhiteSpace($of)) { $rawCursorOptimizeFor = $of.Trim().ToLowerInvariant() }
    }
    $cursorResolved = Resolve-MetraAskCursorModelSelection -Model $rawCursorModel -OptimizeFor $rawCursorOptimizeFor
    $cursorModel = $cursorResolved.cursorModel
    $cursorOptimizeFor = $cursorResolved.cursorOptimizeFor

    $ollama = Get-MetraProp -Object $ask -Name 'ollama' -Default $null
    $ollamaBase = 'http://127.0.0.1:11434'
    $ollamaModel = [string]$pins['medium']
    $sizeBand = 'medium'
    if ($null -ne $ollama) {
        $b = [string](Get-MetraProp -Object $ollama -Name 'baseUrl' -Default $ollamaBase)
        if (-not [string]::IsNullOrWhiteSpace($b)) { $ollamaBase = $b.TrimEnd('/') }
        $sb = [string](Get-MetraProp -Object $ollama -Name 'sizeBand' -Default 'medium').Trim().ToLowerInvariant()
        if ($sb -in @('small', 'medium', 'large')) { $sizeBand = $sb }
        $om = [string](Get-MetraProp -Object $ollama -Name 'model' -Default '')
        if (-not [string]::IsNullOrWhiteSpace($om)) { $ollamaModel = $om.Trim() }
        else { $ollamaModel = [string]$pins[$sizeBand] }
    }

    $enterprise = Get-MetraProp -Object $ask -Name 'enterprise' -Default $null
    $entBase = ''
    $entModel = ''
    $entApiKeyEnv = 'METRA_ASK_ENTERPRISE_KEY'
    $entRequireApiKey = $false
    if ($null -ne $enterprise) {
        $entBase = [string](Get-MetraProp -Object $enterprise -Name 'baseUrl' -Default '').Trim().TrimEnd('/')
        $entModel = [string](Get-MetraProp -Object $enterprise -Name 'model' -Default '').Trim()
        $ek = [string](Get-MetraProp -Object $enterprise -Name 'apiKeyEnv' -Default 'METRA_ASK_ENTERPRISE_KEY')
        if (-not [string]::IsNullOrWhiteSpace($ek)) { $entApiKeyEnv = $ek.Trim() }
        # apiKeyEnv is optional for internal unauthenticated endpoints unless requireApiKey is true.
        $entRequireApiKey = [bool](Get-MetraProp -Object $enterprise -Name 'requireApiKey' -Default $false)
    }

    $llamacpp = Get-MetraProp -Object $ask -Name 'llamacpp' -Default $null
    $llamaBase = 'http://127.0.0.1:8080'
    $llamaModel = [string]$pins['large']
    if ($null -ne $llamacpp) {
        $lb = [string](Get-MetraProp -Object $llamacpp -Name 'baseUrl' -Default $llamaBase)
        if (-not [string]::IsNullOrWhiteSpace($lb)) { $llamaBase = $lb.TrimEnd('/') }
        $lm = [string](Get-MetraProp -Object $llamacpp -Name 'model' -Default $llamaModel)
        if (-not [string]::IsNullOrWhiteSpace($lm)) { $llamaModel = $lm.Trim() }
    }

    $activeModel = switch ($engine) {
        'cursor' {
            if ($cursorModel -eq 'auto-smart') { "auto-smart/$cursorOptimizeFor" }
            else { $cursorModel }
        }
        'ollama' { $ollamaModel }
        'enterprise' { $entModel }
        'llamacpp' { $llamaModel }
        default { '' }
    }

    return [PSCustomObject]@{
        enabled            = $enabled
        engine             = $engine
        cursorPort         = $cursorPort
        cursorModel        = $cursorModel
        cursorOptimizeFor  = $cursorOptimizeFor
        ollamaBaseUrl      = $ollamaBase
        ollamaModel        = $ollamaModel
        ollamaSizeBand     = $sizeBand
        enterpriseBaseUrl  = $entBase
        enterpriseModel    = $entModel
        enterpriseApiKeyEnv = $entApiKeyEnv
        enterpriseRequireApiKey = $entRequireApiKey
        enterpriseConfigured = (-not [string]::IsNullOrWhiteSpace($entBase) -and -not [string]::IsNullOrWhiteSpace($entModel))
        llamacppBaseUrl    = $llamaBase
        llamacppModel      = $llamaModel
        model              = $activeModel
        metraRoot          = $MetraRoot
    }
}

function Save-MetraAskConfigPatch {
    <#
    .SYNOPSIS
        Shallow-merges a hashtable into ask.* in metra.config.json and clears config cache.
    .DESCRIPTION
        Performs a shallow merge into ask.* only. Top-level keys in Patch replace ask.<key>
        wholesale. Nested engine settings (ask.ollama, ask.cursor, ask.enterprise, ask.llamacpp)
        must be passed as complete objects - this function does not deep-merge nested hashtables.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$Patch,
        [string]$MetraRoot = (Get-MetraRoot)
    )

    $path = Get-MetraAskConfigPath -MetraRoot $MetraRoot
    if (-not (Test-Path -LiteralPath $path)) {
        throw "Missing config: $path"
    }
    $cfg = Get-Content -Raw -LiteralPath $path | ConvertFrom-Json
    # StrictMode: never read $cfg.ask when the note property is absent.
    $ask = Get-MetraProp -Object $cfg -Name 'ask' -Default $null
    if ($null -eq $ask) {
        $ask = [PSCustomObject]@{}
        $cfg | Add-Member -NotePropertyName ask -NotePropertyValue $ask -Force
    }
    # Shallow merge only - nested objects replace, they do not deep-merge.
    foreach ($key in $Patch.Keys) {
        $val = $Patch[$key]
        if ($null -eq $ask.PSObject.Properties[$key]) {
            $ask | Add-Member -NotePropertyName $key -NotePropertyValue $val -Force
        }
        else {
            $ask.$key = $val
        }
    }
    # Keep $cfg.ask pointing at the mutated object (Add-Member -Force already set it).
    $cfg.ask = $ask
    $json = $cfg | ConvertTo-Json -Depth 12
    Set-Content -LiteralPath $path -Value $json -Encoding UTF8
    if ($script:MetraCache) {
        $script:MetraCache.Config = $null
        $script:MetraCache.ConfigPath = $null
        $script:MetraCache.ConfigLwt = $null
    }
}

function Test-MetraCursorInstall {
    <#
    .SYNOPSIS
        True when Cursor.exe is present (IDE probe - not Ask readiness).
    #>
    [CmdletBinding()]
    param()
    foreach ($p in @(Get-MetraEditorCandidatePaths -Editor cursor)) {
        if ($p -and (Test-Path -LiteralPath $p)) { return $true }
    }
    return $false
}

function Get-MetraAskNodePath {
    <#
    .SYNOPSIS
        Resolves Node for Cursor Ask - private runtime first, then PATH.
    #>
    [CmdletBinding()]
    param([string]$MetraRoot = (Get-MetraRoot))

    $private = Join-Path $MetraRoot 'runtimes\node\node.exe'
    if (Test-Path -LiteralPath $private) { return $private }
    $cmd = Get-Command node -ErrorAction SilentlyContinue
    if ($cmd) { return [string]$cmd.Source }
    return $null
}

function Get-MetraAskCursorSidecarPath {
    param([string]$MetraRoot = (Get-MetraRoot))

    $dir = Join-Path $MetraRoot 'engines\cursor'
    $candidates = @(
        (Join-Path $dir 'server.mjs'),
        (Join-Path $dir 'server.js'),
        (Join-Path $dir 'dist\server.js')
    )
    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c) { return $c }
    }
    return $null
}

function Test-MetraAskCursorSidecarDeps {
    param([string]$MetraRoot = (Get-MetraRoot))
    $dir = Join-Path $MetraRoot 'engines\cursor'
    $sdk = Join-Path $dir 'node_modules\@cursor\sdk'
    return (Test-Path -LiteralPath $sdk)
}

function Get-MetraAskEnginePidFile {
    param([int]$Port = 7381)

    $dir = Join-Path $env:LOCALAPPDATA 'Metra'
    if (-not (Test-Path -LiteralPath $dir)) {
        $null = New-Item -ItemType Directory -Path $dir -Force
    }
    return Join-Path $dir "ask-engine-$Port.pid"
}

function Get-MetraAskEngineLogPath {
    param(
        [int]$Port = 7381,
        [ValidateSet('stderr', 'stdout', 'runs', 'base')]
        [string]$Stream = 'stderr'
    )

    $dir = Join-Path $env:LOCALAPPDATA 'Metra\logs'
    if (-not (Test-Path -LiteralPath $dir)) {
        $null = New-Item -ItemType Directory -Path $dir -Force
    }
    switch ($Stream) {
        'stdout' { return Join-Path $dir "ask-engine-$Port.out.log" }
        'runs' { return Join-Path $dir "ask-engine-$Port.runs.log" }
        'base' { return Join-Path $dir "ask-engine-$Port" }
        default { return Join-Path $dir "ask-engine-$Port.err.log" }
    }
}

function Write-MetraAskEnginePidFile {
    <#
    .SYNOPSIS
        Writes the Ask Cursor sidecar PID file (ASCII digits only).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$Port,
        [Parameter(Mandatory)][int]$ProcessId
    )

    if ($ProcessId -le 0) { return }
    $pidFile = Get-MetraAskEnginePidFile -Port $Port
    Set-Content -LiteralPath $pidFile -Value $ProcessId -Encoding ASCII
}

function Sync-MetraAskEnginePidFile {
    <#
    .SYNOPSIS
        Aligns ask-engine-PORT.pid with a live Metra Cursor sidecar listener on the port.
    .OUTPUTS
        [int] Chosen listener PID, or $null when none.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$Port
    )

    $listeners = @(Get-MetraAskCursorSidecarListenerProcessIds -Port $Port)
    if ($listeners.Count -eq 0) { return $null }

    $pidFile = Get-MetraAskEnginePidFile -Port $Port
    $recorded = 0
    $hasRecorded = $false
    if (Test-Path -LiteralPath $pidFile) {
        $hasRecorded = [int]::TryParse((Get-Content -LiteralPath $pidFile -Raw).Trim(), [ref]$recorded)
    }

    $chosen = $listeners[0]
    if ($hasRecorded -and $recorded -gt 0 -and $listeners -contains $recorded) {
        $chosen = $recorded
    }

    Write-MetraAskEnginePidFile -Port $Port -ProcessId $chosen
    return $chosen
}

function Clear-MetraAskEngineStalePidFile {
    <#
    .SYNOPSIS
        Removes the PID file when it points at a dead process (or unreadable content).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$Port
    )

    $pidFile = Get-MetraAskEnginePidFile -Port $Port
    if (-not (Test-Path -LiteralPath $pidFile)) { return }
    $recorded = 0
    if (-not [int]::TryParse((Get-Content -LiteralPath $pidFile -Raw).Trim(), [ref]$recorded) -or $recorded -le 0) {
        Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
        return
    }
    if ($recorded -eq $PID) {
        Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
        return
    }
    if (-not (Get-Process -Id $recorded -ErrorAction SilentlyContinue)) {
        Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
    }
}

function Test-MetraAskCursorHealthResponseOk {
    <#
    .SYNOPSIS
        True only when health JSON has Boolean ok -eq $true (not string "false" / missing).
    #>
    [CmdletBinding()]
    param($Response)

    if ($null -eq $Response) { return $false }
    $ok = Get-MetraProp -Object $Response -Name 'ok' -Default $null
    if ($ok -is [bool]) { return ($ok -eq $true) }
    # Reject string/"1"/missing - operational health must be a real Boolean true.
    return $false
}

function Get-MetraAskCursorPortHealthPayload {
    <#
    .SYNOPSIS
        GET /health JSON from the Cursor Ask loopback port (or $null on failure).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$Port,
        [int]$TimeoutSec = 1
    )

    try {
        $url = "http://127.0.0.1:$Port/health"
        return Invoke-RestMethod -Uri $url -Method Get -TimeoutSec $TimeoutSec
    }
    catch {
        return $null
    }
}

function Test-MetraAskCursorPortHealth {
    <#
    .SYNOPSIS
        True when GET /health on the Cursor Ask loopback port returns ok Boolean true.
    .NOTES
        ok means operationally usable (sidecar consecutive-run gate), not merely HTTP 200.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$Port,
        [int]$TimeoutSec = 1
    )

    try {
        $response = Get-MetraAskCursorPortHealthPayload -Port $Port -TimeoutSec $TimeoutSec
        return [bool](Test-MetraAskCursorHealthResponseOk -Response $response)
    }
    catch {
        return $false
    }
}

function Wait-MetraAskCursorPortHealth {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$Port,
        [int]$TimeoutSec = 20
    )

    $deadline = [datetime]::UtcNow.AddSeconds([Math]::Max(1, $TimeoutSec))
    while ([datetime]::UtcNow -lt $deadline) {
        if (Test-MetraAskCursorPortHealth -Port $Port -TimeoutSec 1) { return $true }
        Start-Sleep -Milliseconds 400
    }
    return (Test-MetraAskCursorPortHealth -Port $Port -TimeoutSec 1)
}

function Initialize-MetraAskEngineSpawnLogs {
    <#
    .SYNOPSIS
        Rotates non-empty sidecar stdout/stderr logs to *.1 before Start-Process truncates them.
    .NOTES
        Start-Process -RedirectStandard* always truncates the target file. Keep one previous
        generation so EADDRINUSE / SDK errors survive a failed second start.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$Port
    )

    foreach ($stream in @('stdout', 'stderr')) {
        $path = Get-MetraAskEngineLogPath -Port $Port -Stream $stream
        if (-not (Test-Path -LiteralPath $path)) { continue }
        $item = Get-Item -LiteralPath $path -ErrorAction SilentlyContinue
        if (-not $item -or $item.Length -le 0) { continue }
        $prev = "$path.1"
        if (Test-Path -LiteralPath $prev) {
            Remove-Item -LiteralPath $prev -Force -ErrorAction SilentlyContinue
        }
        Move-Item -LiteralPath $path -Destination $prev -Force -ErrorAction SilentlyContinue
    }
}

function Get-MetraAskCursorSidecarListenerProcessIds {
    <#
    .SYNOPSIS
        Returns Metra Cursor sidecar node PIDs listening on the Ask port (orphan recovery).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$Port
    )

    $pids = New-Object System.Collections.Generic.List[int]
    try {
        $conns = @(Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction Stop)
        foreach ($conn in $conns) {
            $localAddress = [string]$conn.LocalAddress
            if ($localAddress -notin @('127.0.0.1', '::1')) { continue }
            $listenerPid = [int]$conn.OwningProcess
            if ($listenerPid -le 0 -or $listenerPid -eq $PID) { continue }
            if (-not (Test-MetraAskCursorSidecarProcessId -ProcessId $listenerPid)) { continue }
            if (-not $pids.Contains($listenerPid)) {
                [void]$pids.Add($listenerPid)
            }
        }
    }
    catch {
        $patterns = @(
            "127\.0\.0\.1:$Port\s+0\.0\.0\.0:0\s+LISTENING\s+(\d+)",
            "\[\:\:1\]:$Port\s+\[\:\:\]:0\s+LISTENING\s+(\d+)"
        )
        foreach ($pattern in $patterns) {
            foreach ($line in @(netstat -ano | Select-String -Pattern $pattern)) {
                $m = [regex]::Match([string]$line, $pattern)
                if (-not $m.Success) { continue }
                $listenerPid = [int]$m.Groups[1].Value
                if ($listenerPid -le 0 -or $listenerPid -eq $PID) { continue }
                if (-not (Test-MetraAskCursorSidecarProcessId -ProcessId $listenerPid)) { continue }
                if (-not $pids.Contains($listenerPid)) {
                    [void]$pids.Add($listenerPid)
                }
            }
        }
    }
    return @($pids)
}

function Get-MetraAskEngineBaseUrl {
    param([string]$MetraRoot = (Get-MetraRoot))

    $settings = Get-MetraAskSettings -MetraRoot $MetraRoot
    switch ($settings.engine) {
        'cursor' { return "http://127.0.0.1:$($settings.cursorPort)" }
        'ollama' { return $settings.ollamaBaseUrl }
        'enterprise' { return $settings.enterpriseBaseUrl }
        'llamacpp' { return $settings.llamacppBaseUrl }
        default { return '' }
    }
}

function Test-MetraAskEngineHealth {
    <#
    .SYNOPSIS
        True when the selected Ask engine is reachable for completions.
    .NOTES
        enterprise / llamacpp use Get-MetraAskOpenAICompatHealthResult (GET /v1/models, /health).
        Only HTTP 2xx is healthy; 401/403/404 are distinct reachable-but-not-ready states.
        Endpoints that only expose chat completions may still look unhealthy here.
    #>
    [CmdletBinding()]
    param(
        [string]$MetraRoot = (Get-MetraRoot),
        [int]$TimeoutSec = 2
    )

    $settings = Get-MetraAskSettings -MetraRoot $MetraRoot
    if (-not $settings.enabled -or $settings.engine -eq 'none') { return $false }

    switch ($settings.engine) {
        'cursor' {
            try {
                $url = "http://127.0.0.1:$($settings.cursorPort)/health"
                $response = Invoke-RestMethod -Uri $url -Method Get -TimeoutSec $TimeoutSec
                return [bool](Test-MetraAskCursorHealthResponseOk -Response $response)
            }
            catch { return $false }
        }
        'ollama' {
            return [bool](Test-MetraAskOpenAICompatHealth -BaseUrl $settings.ollamaBaseUrl -Kind ollama -TimeoutSec $TimeoutSec)
        }
        'enterprise' {
            if (-not $settings.enterpriseConfigured) { return $false }
            return [bool](Test-MetraAskOpenAICompatHealth -BaseUrl $settings.enterpriseBaseUrl -Kind openai -TimeoutSec $TimeoutSec)
        }
        'llamacpp' {
            return [bool](Test-MetraAskOpenAICompatHealth -BaseUrl $settings.llamacppBaseUrl -Kind openai -TimeoutSec $TimeoutSec)
        }
        default { return $false }
    }
}

function Get-MetraAskCapability {
    <#
    .SYNOPSIS
        Discover Ask engine capability: selected vs available vs reason.
    #>
    [CmdletBinding()]
    param([string]$MetraRoot = (Get-MetraRoot))

    $settings = Get-MetraAskSettings -MetraRoot $MetraRoot
    $providerLabel = switch ($settings.engine) {
        'cursor' { 'Cursor' }
        'ollama' { 'Ollama' }
        'enterprise' { 'Enterprise' }
        'llamacpp' { 'llama.cpp' }
        default { $settings.engine }
    }

    $ideInstalled = Test-MetraCursorInstall
    # Ask is usable when either root has its own key; each request still sends only the key of
    # the project it runs for (Resolve-MetraCursorKey). CURSOR_API_KEY is not read.
    $apiKeyPresent = Test-MetraAnyCursorKeyResolves
    $nodePath = Get-MetraAskNodePath -MetraRoot $MetraRoot
    $nodeReady = -not [string]::IsNullOrWhiteSpace($nodePath)
    $sidecar = Get-MetraAskCursorSidecarPath -MetraRoot $MetraRoot
    $sidecarReady = ($null -ne $sidecar) -and (Test-MetraAskCursorSidecarDeps -MetraRoot $MetraRoot)

    $base = [PSCustomObject]@{
        enabled          = [bool]$settings.enabled
        selected         = $false
        available        = $false
        engine           = $settings.engine
        providerLabel    = $providerLabel
        reason           = 'ok'
        message          = ''
        port             = $settings.cursorPort
        model            = $settings.model
        ideInstalled     = $ideInstalled
        apiKeyPresent    = $apiKeyPresent
        nodeReady        = $nodeReady
        sidecarReady     = $sidecarReady
        engineHealthy    = $false
        runtimeReady     = $false
        modelPresent     = $false
        enterpriseConfigured = [bool]$settings.enterpriseConfigured
        enterpriseKeyPresent = $false
        sizeBand         = $settings.ollamaSizeBand
    }

    if (-not $settings.enabled -or $settings.engine -eq 'none') {
        $base.reason = 'disabled'
        $base.message = @"
Ask engine unavailable.

Metra can still classify work and show routing,
but no AI engine is currently configured.
"@.Trim()
        return $base
    }

    $base.selected = $true

    switch ($settings.engine) {
        'cursor' {
            if (-not $nodeReady) {
                $base.reason = 'node_missing'
                $base.message = @"
Ask engine unavailable.

Cursor Ask needs the bundled Node runtime under runtimes/node (or a repair via Setup).
Metra can still classify work and show routing.
"@.Trim()
                return $base
            }
            if (-not $sidecar) {
                $base.reason = 'sidecar_missing'
                $base.message = @"
Ask engine unavailable.

The Cursor Ask sidecar is not installed under engines/cursor.
Metra can still classify work and show routing.
"@.Trim()
                return $base
            }
            if (-not $sidecarReady) {
                $base.reason = 'sidecar_deps_missing'
                $base.message = @"
Ask engine unavailable.

Cursor Ask sidecar dependencies are missing (engines/cursor/node_modules).
Repair Cursor Ask via Setup or reinstall the Cursor Ask component.
Metra can still classify work and show routing.
"@.Trim()
                return $base
            }
            if (-not $apiKeyPresent) {
                $base.reason = 'key_missing'
                $base.message = @"
Ask engine unavailable.

No usable Cursor key is stored for the work or personal root.
Use: .\metra.ps1 keys set -Root work (or -Root personal)
Metra can still classify work and show routing.
"@.Trim()
                return $base
            }
            $healthy = Test-MetraAskEngineHealth -MetraRoot $MetraRoot -TimeoutSec 2
            $base.engineHealthy = $healthy
            $base.runtimeReady = $true
            $base.modelPresent = $true
            if (-not $healthy) {
                $base.reason = 'sidecar_down'
                $base.message = @"
Ask engine unavailable.

The Ask engine is selected but not running.
Metra can still classify work and show routing.
"@.Trim()
                return $base
            }
            $base.available = $true
            $base.reason = 'ok'
            return $base
        }
        'ollama' {
            $runtime = Test-MetraAskOpenAICompatHealth -BaseUrl $settings.ollamaBaseUrl -Kind ollama -TimeoutSec 2
            $base.runtimeReady = $runtime
            if (-not $runtime) {
                $base.reason = 'runtime_missing'
                $base.message = @"
Ask engine unavailable.

Ollama is not reachable at $($settings.ollamaBaseUrl).
Accept recommended settings or run: .\metra.ps1 ask accept
Metra can still classify work and show routing.
"@.Trim()
                return $base
            }
            $modelOk = Test-MetraAskOllamaModelPresent -BaseUrl $settings.ollamaBaseUrl -Model $settings.ollamaModel -TimeoutSec 5
            $base.modelPresent = $modelOk
            if (-not $modelOk) {
                $base.reason = 'model_missing'
                $base.message = @"
Ask engine unavailable.

Ollama is running but model '$($settings.ollamaModel)' is not pulled yet.
Run: .\metra.ps1 ask accept
Metra can still classify work and show routing.
"@.Trim()
                return $base
            }
            $base.engineHealthy = $true
            $base.available = $true
            $base.reason = 'ok'
            return $base
        }
        'enterprise' {
            if (-not $settings.enterpriseConfigured) {
                $base.reason = 'enterprise_unconfigured'
                $base.message = @"
Ask engine unavailable.

Enterprise Ask needs ask.enterprise.baseUrl and ask.enterprise.model in metra.config.json.
Metra can still classify work and show routing.
"@.Trim()
                return $base
            }
            $entKey = Get-MetraAskEnterpriseApiKey -Settings $settings
            $base.enterpriseKeyPresent = -not [string]::IsNullOrWhiteSpace($entKey)
            # apiKeyEnv is optional for internal endpoints; requireApiKey makes missing cred a distinct reason.
            if ([bool]$settings.enterpriseRequireApiKey -and -not $base.enterpriseKeyPresent) {
                $base.reason = 'enterprise_key_missing'
                $base.message = @"
Ask engine unavailable.

Enterprise Ask requires an API key in env '$($settings.enterpriseApiKeyEnv)' (ask.enterprise.requireApiKey).
Metra can still classify work and show routing.
"@.Trim()
                return $base
            }
            $healthHeaders = @{}
            if ($base.enterpriseKeyPresent) {
                $healthHeaders['Authorization'] = "Bearer $entKey"
            }
            $health = Get-MetraAskOpenAICompatHealthResult -BaseUrl $settings.enterpriseBaseUrl -Kind openai `
                -TimeoutSec 3 -Headers $healthHeaders
            # Reachable diagnostics (401/403/404) still mean the host answered.
            $base.runtimeReady = [string]$health.status -in @('ok', 'auth_required', 'forbidden', 'not_found')
            $base.modelPresent = [bool]$health.ok
            if (-not $health.ok) {
                switch ([string]$health.status) {
                    'auth_required' {
                        $base.reason = 'enterprise_key_missing'
                        $base.message = @"
Ask engine unavailable.

Enterprise endpoint responded unauthorized - set env '$($settings.enterpriseApiKeyEnv)' or fix the API key.
Metra can still classify work and show routing.
"@.Trim()
                    }
                    'forbidden' {
                        $base.reason = 'enterprise_forbidden'
                        $base.message = @"
Ask engine unavailable.

Enterprise endpoint refused the health probe (forbidden).
Metra can still classify work and show routing.
"@.Trim()
                    }
                    'not_found' {
                        $base.reason = 'enterprise_api_missing'
                        $base.message = @"
Ask engine unavailable.

Enterprise OpenAI-compatible API path was not found (check baseUrl /v1/models).
Metra can still classify work and show routing.
"@.Trim()
                    }
                    default {
                        $base.reason = 'enterprise_unreachable'
                        $base.message = @"
Ask engine unavailable.

Enterprise endpoint is configured but not reachable.
Metra can still classify work and show routing.
"@.Trim()
                    }
                }
                return $base
            }
            $base.engineHealthy = $true
            $base.available = $true
            $base.reason = 'ok'
            return $base
        }
        'llamacpp' {
            $runtime = Test-MetraAskOpenAICompatHealth -BaseUrl $settings.llamacppBaseUrl -Kind openai -TimeoutSec 2
            $base.runtimeReady = $runtime
            $base.modelPresent = $runtime
            if (-not $runtime) {
                $base.reason = 'runtime_missing'
                $base.message = @"
Ask engine unavailable.

llama.cpp server is not reachable at $($settings.llamacppBaseUrl) (Advanced / experimental).
Metra can still classify work and show routing.
"@.Trim()
                return $base
            }
            $base.engineHealthy = $true
            $base.available = $true
            $base.reason = 'ok'
            return $base
        }
        default {
            $base.reason = 'engine_unsupported'
            $base.message = @"
Ask engine unavailable.

Engine '$($settings.engine)' is selected but not implemented.
Metra can still classify work and show routing.
"@.Trim()
            return $base
        }
    }
}

function Get-MetraAskRouteCwd {
    [CmdletBinding()]
    param(
        [string]$Where,
        [string]$MetraRoot = (Get-MetraRoot)
    )

    if ([string]::IsNullOrWhiteSpace($Where) -or $Where -eq 'Metra') {
        return $MetraRoot
    }

    $projects = @(Get-MetraProjects -IncludeNonGit -ErrorAction SilentlyContinue)
    $match = $projects | Where-Object { [string]$_.Name -ieq $Where } | Select-Object -First 1
    if ($match -and $match.Path -and (Test-Path -LiteralPath $match.Path)) {
        return [string]$match.Path
    }
    return $MetraRoot
}

function New-MetraAskEngineRefuseResult {
    param(
        $Settings,
        [string]$SessionId,
        $Scrub,
        [string]$Source = 'prompt'
    )
    return [PSCustomObject]@{
        ok              = $false
        message         = ''
        engine          = $Settings.engine
        model           = $Settings.model
        sessionId       = $SessionId
        status          = 'refused'
        error           = 'secrets_refuse'
        secretsRefuse   = $true
        secretsReason   = [string]$Scrub.Reason
        secretsNotice   = [string]$Scrub.Notice
        secretsScrubbed = $true
        secretsKinds    = @($Scrub.Kinds)
        scrubbedPrompt  = $(if ($Source -eq 'prompt') { [string]$Scrub.Text } else { '' })
    }
}

function New-MetraAskSettingsWithOverrides {
    <#
    .SYNOPSIS
        Returns a copy of Ask settings with optional engine/model overrides (no mutation of source).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Settings,
        [string]$Engine,
        [string]$Model
    )

    $eng = [string](Get-MetraProp -Object $Settings -Name 'engine' -Default 'ollama')
    if (-not [string]::IsNullOrWhiteSpace($Engine)) {
        $eng = $Engine.Trim().ToLowerInvariant()
    }

    $cursorModel = [string](Get-MetraProp -Object $Settings -Name 'cursorModel' -Default 'composer-2.5')
    $cursorOptimizeFor = [string](Get-MetraProp -Object $Settings -Name 'cursorOptimizeFor' -Default 'cost')
    $ollamaModel = [string](Get-MetraProp -Object $Settings -Name 'ollamaModel' -Default '')
    $entModel = [string](Get-MetraProp -Object $Settings -Name 'enterpriseModel' -Default '')
    $llamaModel = [string](Get-MetraProp -Object $Settings -Name 'llamacppModel' -Default '')

    if (-not [string]::IsNullOrWhiteSpace($Model)) {
        $m = $Model.Trim()
        switch ($eng) {
            'cursor' {
                $sel = Resolve-MetraAskCursorModelSelection -Model $m -OptimizeFor $cursorOptimizeFor
                $cursorModel = $sel.cursorModel
                $cursorOptimizeFor = $sel.cursorOptimizeFor
            }
            'ollama' { $ollamaModel = $m }
            'enterprise' { $entModel = $m }
            'llamacpp' { $llamaModel = $m }
        }
    }

    $activeModel = switch ($eng) {
        'cursor' {
            if ($cursorModel -eq 'auto-smart') { "auto-smart/$cursorOptimizeFor" }
            else { $cursorModel }
        }
        'ollama' { $ollamaModel }
        'enterprise' { $entModel }
        'llamacpp' { $llamaModel }
        default { '' }
    }

    return [PSCustomObject]@{
        enabled                 = [bool](Get-MetraProp -Object $Settings -Name 'enabled' -Default $true)
        engine                  = $eng
        cursorPort              = [int](Get-MetraProp -Object $Settings -Name 'cursorPort' -Default 7381)
        cursorModel             = $cursorModel
        cursorOptimizeFor       = $cursorOptimizeFor
        ollamaBaseUrl           = [string](Get-MetraProp -Object $Settings -Name 'ollamaBaseUrl' -Default 'http://127.0.0.1:11434')
        ollamaModel             = $ollamaModel
        ollamaSizeBand          = [string](Get-MetraProp -Object $Settings -Name 'ollamaSizeBand' -Default 'medium')
        enterpriseBaseUrl       = [string](Get-MetraProp -Object $Settings -Name 'enterpriseBaseUrl' -Default '')
        enterpriseModel         = $entModel
        enterpriseApiKeyEnv     = [string](Get-MetraProp -Object $Settings -Name 'enterpriseApiKeyEnv' -Default 'METRA_ASK_ENTERPRISE_KEY')
        enterpriseRequireApiKey = [bool](Get-MetraProp -Object $Settings -Name 'enterpriseRequireApiKey' -Default $false)
        enterpriseConfigured    = (-not [string]::IsNullOrWhiteSpace([string](Get-MetraProp -Object $Settings -Name 'enterpriseBaseUrl' -Default '')) -and -not [string]::IsNullOrWhiteSpace($entModel))
        llamacppBaseUrl         = [string](Get-MetraProp -Object $Settings -Name 'llamacppBaseUrl' -Default 'http://127.0.0.1:8080')
        llamacppModel           = $llamaModel
        model                   = $activeModel
        metraRoot               = [string](Get-MetraProp -Object $Settings -Name 'metraRoot' -Default '')
    }
}

function Get-MetraAskCursorForeignListenerProcessIds {
    <#
    .SYNOPSIS
        Returns PIDs listening on the Ask port that are NOT proven Metra Cursor sidecars.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$Port
    )

    $owned = New-Object 'System.Collections.Generic.HashSet[int]'
    foreach ($id in @(Get-MetraAskCursorSidecarListenerProcessIds -Port $Port)) {
        [void]$owned.Add([int]$id)
    }

    $foreign = New-Object System.Collections.Generic.List[int]
    # Any bind on the Ask port counts (loopback, 0.0.0.0, ::, *). Owned Metra PIDs are excluded above.
    try {
        $conns = @(Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction Stop)
        foreach ($conn in $conns) {
            $listenerPid = [int]$conn.OwningProcess
            if ($listenerPid -le 0 -or $listenerPid -eq $PID) { continue }
            if ($owned.Contains($listenerPid)) { continue }
            if (-not $foreign.Contains($listenerPid)) {
                [void]$foreign.Add($listenerPid)
            }
        }
    }
    catch {
        $patterns = @(
            "127\.0\.0\.1:$Port\s+\S+\s+LISTENING\s+(\d+)",
            "0\.0\.0\.0:$Port\s+\S+\s+LISTENING\s+(\d+)",
            "\[\:\:1\]:$Port\s+\S+\s+LISTENING\s+(\d+)",
            "\[\:\:\]:$Port\s+\S+\s+LISTENING\s+(\d+)",
            "\*\:$Port\s+\S+\s+LISTENING\s+(\d+)"
        )
        foreach ($pattern in $patterns) {
            foreach ($line in @(netstat -ano | Select-String -Pattern $pattern)) {
                $m = [regex]::Match([string]$line, $pattern)
                if (-not $m.Success) { continue }
                $listenerPid = [int]$m.Groups[1].Value
                if ($listenerPid -le 0 -or $listenerPid -eq $PID) { continue }
                if ($owned.Contains($listenerPid)) { continue }
                if (-not $foreign.Contains($listenerPid)) {
                    [void]$foreign.Add($listenerPid)
                }
            }
        }
    }
    return @($foreign)
}

if (-not (Get-Variable -Name MetraAskSidecarEnsureMutexDepth -Scope Script -ErrorAction SilentlyContinue)) {
    $script:MetraAskSidecarEnsureMutexDepth = 0
}

function Invoke-MetraAskCursorSidecarEnsure {
    <#
    .SYNOPSIS
        Ensures one healthy Cursor Ask sidecar on the port: adopt listeners first, spawn only if needed.
    .NOTES
        Writes the PID file only after /health succeeds (or after adopting a live Metra listener).
        Failed second starts no longer overwrite a good PID with a dead process id.
        Cross-runspace single-flight: named mutex ask-sidecar-ensure (poll Ensure + opaque
        Restart share one primitive). Per-runspace depth skips a second WaitOne when Restart
        already holds the mutex and calls Start->Ensure.
    #>
    [CmdletBinding()]
    param(
        [string]$MetraRoot = (Get-MetraRoot),
        [int]$CursorPort = 7381,
        [string]$CursorModel = 'composer-2.5',
        [string]$CursorOptimizeFor = 'cost'
    )

    $runCore = {
        if (Test-MetraAskCursorPortHealth -Port $CursorPort -TimeoutSec 1) {
            $null = Sync-MetraAskEnginePidFile -Port $CursorPort
            return $true
        }

        $existing = @(Get-MetraAskCursorSidecarListenerProcessIds -Port $CursorPort)
        if ($existing.Count -gt 0) {
            if (Wait-MetraAskCursorPortHealth -Port $CursorPort -TimeoutSec 2) {
                $null = Sync-MetraAskEnginePidFile -Port $CursorPort
                return $true
            }
            # Owned Metra listener present but health not ok - recycle (do not adopt wedged process).
            Write-Warning ("Ask Cursor sidecar listener(s) on port {0} unhealthy; recycling owned process. See {1}" -f `
                $CursorPort, (Get-MetraAskEngineLogPath -Port $CursorPort -Stream stderr))
            try {
                $null = Stop-MetraAskEngine -MetraRoot $MetraRoot -Port $CursorPort -IncludePortListeners -Confirm:$false
            }
            catch {
                Write-Warning "Ask Cursor sidecar stop failed before recycle spawn: $($_.Exception.Message)"
                return $false
            }
            $stillOwned = @(Get-MetraAskCursorSidecarListenerProcessIds -Port $CursorPort)
            if ($stillOwned.Count -gt 0) {
                Write-Warning ("Ask Cursor sidecar still listening after stop on port {0}; not spawning. See {1}" -f `
                    $CursorPort, (Get-MetraAskEngineLogPath -Port $CursorPort -Stream stderr))
                return $false
            }
            # Fall through to cold spawn below (foreign check is shared with no-owned path).
        }

        # Before any cold spawn (including after owned recycle): fail closed on non-Metra occupants.
        $foreign = @(Get-MetraAskCursorForeignListenerProcessIds -Port $CursorPort)
        if ($foreign.Count -gt 0) {
            Write-Warning ("Port {0} is in use by non-Metra process(es) ({1}); not starting Ask sidecar." -f `
                $CursorPort, ($foreign -join ','))
            return $false
        }

        $nodePath = Get-MetraAskNodePath -MetraRoot $MetraRoot
        $sidecar = Get-MetraAskCursorSidecarPath -MetraRoot $MetraRoot
        # The sidecar is shared by work and personal projects, so it starts with no key: every
        # /v1/complete carries the project's own key in X-Metra-Api-Key (Decisions 2026-12-25).
        if (-not $nodePath -or -not $sidecar -or -not (Test-MetraAskCursorSidecarDeps -MetraRoot $MetraRoot)) {
            return $false
        }

        Clear-MetraAskEngineStalePidFile -Port $CursorPort
        Initialize-MetraAskEngineSpawnLogs -Port $CursorPort

        $logOut = Get-MetraAskEngineLogPath -Port $CursorPort -Stream stdout
        $logErr = Get-MetraAskEngineLogPath -Port $CursorPort -Stream stderr
        $logDir = Split-Path -Parent $logOut
        $proc = $null
        $prevPort = $env:METRA_ASK_PORT
        $prevModel = $env:METRA_ASK_MODEL
        $prevOpt = $env:METRA_ASK_OPTIMIZE_FOR
        $prevEng = $env:METRA_ASK_ENGINE
        $prevLogDir = $env:METRA_ASK_LOG_DIR
        try {
            # A legacy CURSOR_API_KEY in this process must not leak into the shared sidecar.
            $previous = $env:CURSOR_API_KEY
            Remove-Item Env:CURSOR_API_KEY -ErrorAction SilentlyContinue
            $env:METRA_ASK_PORT = "$CursorPort"
            $env:METRA_ASK_MODEL = $CursorModel
            $env:METRA_ASK_OPTIMIZE_FOR = $CursorOptimizeFor
            $env:METRA_ASK_ENGINE = 'cursor'
            $env:METRA_ASK_LOG_DIR = $logDir
            try {
                # Temporary process environment: Windows PowerShell Start-Process lacks per-child -Environment.
                $proc = Start-Process -FilePath $nodePath -ArgumentList @($sidecar) `
                    -WorkingDirectory (Split-Path -Parent $sidecar) `
                    -PassThru -WindowStyle Hidden `
                    -RedirectStandardOutput $logOut `
                    -RedirectStandardError $logErr
            }
            finally {
                if ($null -ne $previous) { $env:CURSOR_API_KEY = $previous }
                if ($null -eq $prevPort) { Remove-Item Env:METRA_ASK_PORT -ErrorAction SilentlyContinue } else { $env:METRA_ASK_PORT = $prevPort }
                if ($null -eq $prevModel) { Remove-Item Env:METRA_ASK_MODEL -ErrorAction SilentlyContinue } else { $env:METRA_ASK_MODEL = $prevModel }
                if ($null -eq $prevOpt) { Remove-Item Env:METRA_ASK_OPTIMIZE_FOR -ErrorAction SilentlyContinue } else { $env:METRA_ASK_OPTIMIZE_FOR = $prevOpt }
                if ($null -eq $prevEng) { Remove-Item Env:METRA_ASK_ENGINE -ErrorAction SilentlyContinue } else { $env:METRA_ASK_ENGINE = $prevEng }
                if ($null -eq $prevLogDir) { Remove-Item Env:METRA_ASK_LOG_DIR -ErrorAction SilentlyContinue } else { $env:METRA_ASK_LOG_DIR = $prevLogDir }
            }
        }
        catch {
            Write-Warning "Ask Cursor sidecar start failed: $($_.Exception.Message)"
            return $false
        }

        if (-not $proc) {
            Write-Warning 'Ask Cursor sidecar Start-Process returned no process handle.'
            return $false
        }

        # Do not write the PID file until /health succeeds - a failed bind (EADDRINUSE) must not replace a good PID.
        if (Wait-MetraAskCursorPortHealth -Port $CursorPort -TimeoutSec 20) {
            $synced = Sync-MetraAskEnginePidFile -Port $CursorPort
            if ($null -eq $synced -and -not $proc.HasExited -and (Test-MetraAskCursorSidecarProcessId -ProcessId $proc.Id)) {
                Write-MetraAskEnginePidFile -Port $CursorPort -ProcessId $proc.Id
            }
            return $true
        }

        $listenersNow = @(Get-MetraAskCursorSidecarListenerProcessIds -Port $CursorPort)
        if ($listenersNow.Count -gt 0 -and (Wait-MetraAskCursorPortHealth -Port $CursorPort -TimeoutSec 5)) {
            $null = Sync-MetraAskEnginePidFile -Port $CursorPort
            if (-not $proc.HasExited -and -not ($listenersNow -contains $proc.Id) -and (Test-MetraAskCursorSidecarProcessId -ProcessId $proc.Id)) {
                try { Stop-Process -Id $proc.Id -Force -ErrorAction Stop } catch { }
            }
            return $true
        }

        if ($proc -and -not $proc.HasExited) {
            Write-Warning ("Ask Cursor sidecar started (PID {0}) but health is still false on port {1}. Port may be held by another process - not killing automatically. See {2} (and {2}.1 if rotated)." -f `
                $proc.Id, $CursorPort, $logErr)
        }
        else {
            Write-Warning ("Ask Cursor sidecar exited before health on port {0}. See {1} (and {1}.1 if rotated)." -f $CursorPort, $logErr)
        }
        return $false
    }

    if ($script:MetraAskSidecarEnsureMutexDepth -gt 0) {
        return (& $runCore)
    }

    # 90s: spawn + Wait-MetraAskCursorPortHealth (20s) + recycle paths; poll waits rather than racing.
    return Invoke-MetraWithNamedMutex -Name 'ask-sidecar-ensure' -TimeoutMs 90000 -Script {
        $script:MetraAskSidecarEnsureMutexDepth++
        try {
            return (& $runCore)
        }
        finally {
            $script:MetraAskSidecarEnsureMutexDepth--
        }
    }
}

function Start-MetraAskCursorSidecar {
    <#
    .SYNOPSIS
        Starts the Cursor Ask sidecar for a port/model regardless of ask.engine (Inspect override path).
    #>
    [CmdletBinding()]
    param(
        [string]$MetraRoot = (Get-MetraRoot),
        [int]$CursorPort = 7381,
        [string]$CursorModel = 'composer-2.5',
        [string]$CursorOptimizeFor = 'cost'
    )

    return (Invoke-MetraAskCursorSidecarEnsure -MetraRoot $MetraRoot -CursorPort $CursorPort `
            -CursorModel $CursorModel -CursorOptimizeFor $CursorOptimizeFor)
}

function Invoke-MetraAskEngine {
    <#
    .SYNOPSIS
        Calls the selected Ask engine (cursor loopback or openai_compat).
    .NOTES
        Optional -Engine / -Model override the loaded ask.* selection for this call only
        (Inspect reviewer pin). Does not mutate metra.config.json or process Ask settings.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Prompt,
        [Parameter(Mandatory)][string]$Cwd,
        [hashtable]$Context = @{},
        [string]$SessionId,
        [object[]]$Images = @(),
        [string]$MetraRoot = (Get-MetraRoot),
        [int]$TimeoutSec = 180,
        [string]$Engine,
        [string]$Model,
        [ValidateSet('', 'work', 'personal')]
        [string]$KeyRoot,
        # When callers already scrubbed the exact Prompt / Context, pass results to skip a second walk.
        $PromptScrub = $null,
        $ContextScrub = $null
    )

    $baseSettings = Get-MetraAskSettings -MetraRoot $MetraRoot
    $hasEngineOverride = $PSBoundParameters.ContainsKey('Engine') -and -not [string]::IsNullOrWhiteSpace($Engine)
    $hasModelOverride = $PSBoundParameters.ContainsKey('Model') -and -not [string]::IsNullOrWhiteSpace($Model)
    $settings = if ($hasEngineOverride -or $hasModelOverride) {
        New-MetraAskSettingsWithOverrides -Settings $baseSettings -Engine $(if ($hasEngineOverride) { $Engine } else { '' }) -Model $(if ($hasModelOverride) { $Model } else { '' })
    }
    else {
        $baseSettings
    }

    # Short-circuit only when the immutable scrubbed text still matches Prompt.
    if ($null -ne $PromptScrub -and [string](Get-MetraProp -Object $PromptScrub -Name 'Text' -Default '') -eq $Prompt) {
        $promptScrub = $PromptScrub
    }
    else {
        $promptScrub = Invoke-MetraAskSecretsScrubText -Text $Prompt
    }
    if ($promptScrub.Refuse) {
        return New-MetraAskEngineRefuseResult -Settings $settings -SessionId $SessionId -Scrub $promptScrub -Source prompt
    }
    if ($null -ne $ContextScrub -and $null -ne (Get-MetraProp -Object $ContextScrub -Name 'Value' -Default $null)) {
        $ctxScrub = $ContextScrub
    }
    else {
        $ctxScrub = Invoke-MetraAskSecretsScrubObject -InputObject $Context
    }
    if ($ctxScrub.Refuse) {
        return New-MetraAskEngineRefuseResult -Settings $settings -SessionId $SessionId -Scrub $ctxScrub -Source context
    }

    $safeContext = if ($null -ne $ctxScrub.Value) { $ctxScrub.Value } else { @{} }

    # MVP: Cursor sidecar only for vision. Ollama/enterprise/llamacpp always degrade before call.
    $imageRefs = @(
        foreach ($img in @($Images)) {
            if ($null -eq $img) { continue }
            $id = [string](Get-MetraProp -Object $img -Name 'id' -Default '')
            $fileName = [string](Get-MetraProp -Object $img -Name 'fileName' -Default '')
            $path = [string](Get-MetraProp -Object $img -Name 'path' -Default '')
            if ([string]::IsNullOrWhiteSpace($id) -and [string]::IsNullOrWhiteSpace($path)) { continue }
            [ordered]@{
                id       = $id
                fileName = $fileName
                path     = $path
            }
        }
    )
    if ($imageRefs.Count -gt 0 -and $settings.engine -ne 'cursor') {
        $deg = "Ask image intake needs the Cursor Ask engine for vision in this release. Current engine is '$($settings.engine)'. Switch Ask to Cursor, or remove the image and ask in text."
        return [PSCustomObject]@{
            ok              = $false
            message         = $deg
            engine          = $settings.engine
            model           = $settings.model
            sessionId       = $SessionId
            status          = 'degraded'
            error           = 'image_vision_unsupported'
            secretsRefuse   = $false
            secretsReason   = $null
            secretsNotice   = $(if ($promptScrub.Matched -or $ctxScrub.Matched) {
                    Join-MetraAskSecretsNotices -Notices @($promptScrub.Notice, $ctxScrub.Notice)
                } else { $null })
            secretsScrubbed = [bool]($promptScrub.Matched -or $ctxScrub.Matched)
            secretsKinds    = @($promptScrub.Kinds) + @($ctxScrub.Kinds)
            scrubbedPrompt  = [string]$promptScrub.Text
        }
    }

    if ($settings.engine -eq 'cursor') {
        # The project's own root key goes first (explicit -KeyRoot, else the root of -Cwd), via
        # Resolve-MetraCursorKey. A missing or bad key stops here with the reason: no other-root
        # fallback, no CURSOR_API_KEY or env. Only cursor_usage_limit and cursor_billing_limit get
        # one retry, through Resolve-MetraCursorKey for the other root (Decisions 2026-12-31; see below).
        $keyResolve = if (-not [string]::IsNullOrWhiteSpace($KeyRoot)) {
            Resolve-MetraCursorKey -Root $KeyRoot.Trim().ToLowerInvariant()
        }
        else {
            Resolve-MetraCursorKey -Path $Cwd
        }
        $effectiveKeyRoot = $keyResolve.Root
        $reqKey = $keyResolve.Key
        if (-not $keyResolve.Ok) {
            $keyMiss = New-MetraAskEngineErrorResult -Settings $settings -SessionId $SessionId -ErrorMessage 'key_missing' -PromptScrub $promptScrub -CtxScrub $ctxScrub
            $keyMiss.message = [string]$keyResolve.Message
            # error stays the generic 'key_missing' category; errorCode is the resolver's own code
            # (root_unresolved, key_missing, key_shape, key_profile_mismatch).
            $keyCode = if ([string]::IsNullOrWhiteSpace([string]$keyResolve.Code)) { 'key_missing' } else { [string]$keyResolve.Code }
            $keyMiss.error = 'key_missing'
            $keyMiss.errorCode = $keyCode
            $keyMiss | Add-Member -NotePropertyName keyProblem -NotePropertyValue ([string]$keyResolve.Code) -Force
            $keyMiss.retryClass = 'credential'
            return $keyMiss
        }
        $null = Start-MetraAskCursorSidecar -MetraRoot $MetraRoot -CursorPort $settings.cursorPort `
            -CursorModel $settings.cursorModel -CursorOptimizeFor $settings.cursorOptimizeFor
        $url = "http://127.0.0.1:$($settings.cursorPort)/v1/complete"
        $body = @{
            prompt  = [string]$promptScrub.Text
            cwd     = $Cwd
            context = $safeContext
            mode    = 'answer'
            model   = [string]$settings.model
        }
        if ($SessionId) { $body.sessionId = $SessionId }
        if ($imageRefs.Count -gt 0) {
            # Path/id only - sidecar reads quarantine bytes. Never put base64 in this JSON.
            $body.images = @($imageRefs)
        }
        # Sidecar aborts Agent.wait() slightly before the HTTP client budget so Inspect gets a
        # structured ask_timeout (status:error) instead of a hung socket past the Ops 180s ceiling.
        $sidecarBudgetSec = [Math]::Max(30, $TimeoutSec - 15)
        $body.timeoutSec = $sidecarBudgetSec
        $json = $body | ConvertTo-Json -Depth 8 -Compress
        # One request with the project's key, plus at most one retry request with the other root's
        # stored key on those two codes; the key always goes in the loopback-only header.
        $invokeCursorOnce = {
            param([string]$AttemptKey)
            try {
                $attemptParams = @{
                    Uri         = $url
                    Method      = 'Post'
                    Body        = $json
                    ContentType = 'application/json; charset=utf-8'
                    TimeoutSec  = $TimeoutSec
                    Headers     = @{ 'X-Metra-Api-Key' = $AttemptKey }
                }
                $attemptResponse = Invoke-RestMethod @attemptParams
                return Convert-MetraAskCursorResponse -Response $attemptResponse -Settings $settings -SessionId $SessionId -PromptScrub $promptScrub -CtxScrub $ctxScrub
            }
            catch {
                return New-MetraAskEngineErrorResult -Settings $settings -SessionId $SessionId -ErrorMessage $_.Exception.Message -PromptScrub $promptScrub -CtxScrub $ctxScrub
            }
        }

        $result = & $invokeCursorOnce $reqKey
        $resultErrorCode = [string](Get-MetraProp -Object $result -Name 'errorCode' -Default '')
        $retryCodes = @('cursor_usage_limit', 'cursor_billing_limit')
        if ($resultErrorCode -in $retryCodes) {
            # Owner decision (Decisions 2026-12-22, narrowed 2026-12-31): when the project's key is
            # out of usage or billing, retry this request
            # exactly once with the other root's STORED key, then stop. The other key goes through
            # Resolve-MetraCursorKey (store only: never CURSOR_API_KEY or env). Skipped when the other
            # root has no usable key or it is the same key. The sidecar binds sessions to the creating
            # key, so the retry runs on a fresh agent even when SessionId is reused. A plain missing
            # key (above) never falls back. Loom and cursor-build do not retry.
            $firstErrorCode = $resultErrorCode
            $fallbackRoot = if ($effectiveKeyRoot -eq 'work') { 'personal' } else { 'work' }
            $fallback = $null
            try { $fallback = Resolve-MetraCursorKey -Root $fallbackRoot } catch { $fallback = $null }
            $fallbackKey = if ($fallback -and $fallback.Ok) { ([string]$fallback.Key).Trim() } else { '' }
            $retried = $false
            if (-not [string]::IsNullOrWhiteSpace($fallbackKey) -and $fallbackKey -ne ([string]$reqKey).Trim()) {
                Write-Warning ("Ask: the {0} key hit {1}; retrying this request once with the {2} root's key." -f $effectiveKeyRoot, $firstErrorCode, $fallbackRoot)
                $result = & $invokeCursorOnce $fallbackKey
                $retried = $true
                $resultErrorCode = [string](Get-MetraProp -Object $result -Name 'errorCode' -Default '')
            }
            $result | Add-Member -NotePropertyName keyRetry -NotePropertyValue ([PSCustomObject]@{
                    attempted  = $retried
                    fromRoot   = $effectiveKeyRoot
                    toRoot     = $(if ($retried) { $fallbackRoot } else { $null })
                    firstError = $firstErrorCode
                }) -Force
            $resultRoot = if ($retried) { $fallbackRoot } else { $effectiveKeyRoot }
            $result | Add-Member -NotePropertyName keyRoot -NotePropertyValue $resultRoot -Force
            if ($resultErrorCode -in ($retryCodes + 'cursor_auth_error')) {
                $hint = if ($resultErrorCode -eq 'cursor_auth_error') {
                    "Cursor refused the $resultRoot key (expired or revoked). Store a new one: .\metra.ps1 keys set -Root $resultRoot -Force"
                }
                else {
                    "The $resultRoot key is out of usage or billing. Raise its limit or store another $resultRoot key: .\metra.ps1 keys set -Root $resultRoot -Force"
                }
                if ($retried) { $hint = "The $effectiveKeyRoot key hit $firstErrorCode and the one retry with the $fallbackRoot key also failed. $hint" }
                $result | Add-Member -NotePropertyName keyHint -NotePropertyValue $hint -Force
            }
        }
        elseif ($resultErrorCode -eq 'cursor_auth_error') {
            # A refused key is a fault to fix, not a reason to spend the other account.
            $result | Add-Member -NotePropertyName keyRoot -NotePropertyValue $effectiveKeyRoot -Force
            $result | Add-Member -NotePropertyName keyHint -NotePropertyValue (
                "Restart the engine once: .\metra.ps1 ask engine restart. If Cursor still refuses the $effectiveKeyRoot key, store a new one: .\metra.ps1 keys set -Root $effectiveKeyRoot -Force") -Force
        }
        return $result
    }

    if ($settings.engine -in @('ollama', 'enterprise', 'llamacpp')) {
        return Invoke-MetraAskOpenAICompatComplete `
            -Settings $settings `
            -Prompt ([string]$promptScrub.Text) `
            -Cwd $Cwd `
            -Context $safeContext `
            -SessionId $SessionId `
            -PromptScrub $promptScrub `
            -CtxScrub $ctxScrub `
            -TimeoutSec $TimeoutSec
    }

    return New-MetraAskEngineErrorResult -Settings $settings -SessionId $SessionId -ErrorMessage "engine_unsupported:$($settings.engine)" -PromptScrub $promptScrub -CtxScrub $ctxScrub
}

function Convert-MetraAskCursorResponse {
    param($Response, $Settings, [string]$SessionId, $PromptScrub, $CtxScrub)

    $statusRaw = [string](Get-MetraProp -Object $Response -Name 'status' -Default '')
    $status = if ([string]::IsNullOrWhiteSpace($statusRaw)) { 'unknown' } else { $statusRaw.Trim() }
    $resolvedRaw = Get-MetraProp -Object $Response -Name 'resolvedModel' -Default $null
    $resolvedModel = if ($null -eq $resolvedRaw -or [string]::IsNullOrWhiteSpace([string]$resolvedRaw)) { $null } else { [string]$resolvedRaw }
    if ($status -eq 'refused' -or [bool](Get-MetraProp -Object $Response -Name 'secretsRefuse' -Default $false)) {
        $refuseNotice = [string](Get-MetraProp -Object $Response -Name 'message' -Default '')
        if ([string]::IsNullOrWhiteSpace($refuseNotice)) {
            $refuseNotice = 'Private-key material was blocked and not sent to the Ask engine. Rephrase without the key block.'
        }
        return [PSCustomObject]@{
            ok              = $false
            message         = ''
            engine          = [string](Get-MetraProp -Object $Response -Name 'engine' -Default $Settings.engine)
            model           = [string](Get-MetraProp -Object $Response -Name 'model' -Default $Settings.model)
            resolvedModel   = $resolvedModel
            sessionId       = [string](Get-MetraProp -Object $Response -Name 'sessionId' -Default $SessionId)
            status          = 'refused'
            error           = 'secrets_refuse'
            secretsRefuse   = $true
            secretsReason   = [string](Get-MetraProp -Object $Response -Name 'secretsReason' -Default 'pem_private_key')
            secretsNotice   = $refuseNotice
            secretsScrubbed = $true
            secretsKinds    = @($PromptScrub.Kinds) + @($CtxScrub.Kinds)
            scrubbedPrompt  = [string]$PromptScrub.Text
        }
    }
    $rawMessage = [string](Get-MetraProp -Object $Response -Name 'message' -Default '')
    $msgScrub = Invoke-MetraAskSecretsScrubText -Text $rawMessage
    if ($msgScrub.Refuse) {
        return New-MetraAskEngineRefuseResult -Settings $settings -SessionId $SessionId -Scrub $msgScrub -Source output
    }
    $notice = Join-MetraAskSecretsNotices -Notices @(
        $(if ($PromptScrub.Matched) { $PromptScrub.Notice }),
        $(if ($CtxScrub.Matched) { $CtxScrub.Notice }),
        $(if ($msgScrub.Matched) { $msgScrub.Notice })
    )
    if ($status -ne 'finished') {
        $errMsg = [string]$msgScrub.Text
        if ([string]::IsNullOrWhiteSpace($errMsg)) {
            $errMsg = 'Ask engine request failed.'
        }
        $errorDetail = [string](Get-MetraProp -Object $Response -Name 'errorDetail' -Default '')
        $errorCode = [string](Get-MetraProp -Object $Response -Name 'errorCode' -Default '')
        $retryClass = [string](Get-MetraProp -Object $Response -Name 'retryClass' -Default '')
        if ([string]::IsNullOrWhiteSpace($errorCode)) { $errorCode = 'engine_request_failed' }
        if ([string]::IsNullOrWhiteSpace($retryClass) -and [string]::IsNullOrWhiteSpace($errorDetail)) {
            $retryClass = 'opaque_sdk_failure'
        }
        elseif ([string]::IsNullOrWhiteSpace($retryClass)) {
            $retryClass = 'sdk_run_error'
        }
        # Prefer structured sidecar codes (ask_timeout, cursor_auth_error) over a generic label
        # so Inspect recovery and operator messages stay machine-readable.
        $errorLabel = if (-not [string]::IsNullOrWhiteSpace($errorCode)) { $errorCode } else { 'engine_request_failed' }
        return [PSCustomObject]@{
            ok               = $false
            message          = $errMsg
            engine           = [string](Get-MetraProp -Object $Response -Name 'engine' -Default $Settings.engine)
            model            = [string](Get-MetraProp -Object $Response -Name 'model' -Default $Settings.model)
            resolvedModel    = $resolvedModel
            sessionId        = [string](Get-MetraProp -Object $Response -Name 'sessionId' -Default $SessionId)
            status           = $status
            error            = $errorLabel
            errorCode        = $errorCode
            errorDetail      = $errorDetail
            retryClass       = $retryClass
            cancelAttempted  = [bool](Get-MetraProp -Object $Response -Name 'cancelAttempted' -Default $false)
            cancelSucceeded  = [bool](Get-MetraProp -Object $Response -Name 'cancelSucceeded' -Default $false)
            cancelDetail     = [string](Get-MetraProp -Object $Response -Name 'cancelDetail' -Default '')
            secretsRefuse    = $false
            secretsReason    = $null
            secretsNotice    = $notice
            secretsScrubbed  = [bool]($PromptScrub.Matched -or $CtxScrub.Matched -or $msgScrub.Matched)
            secretsKinds     = @($PromptScrub.Kinds) + @($CtxScrub.Kinds) + @($msgScrub.Kinds)
            scrubbedPrompt   = [string]$PromptScrub.Text
        }
    }
    return [PSCustomObject]@{
        ok              = $true
        message         = [string]$msgScrub.Text
        engine          = [string](Get-MetraProp -Object $Response -Name 'engine' -Default $Settings.engine)
        model           = [string](Get-MetraProp -Object $Response -Name 'model' -Default $Settings.model)
        resolvedModel   = $resolvedModel
        sessionId       = [string](Get-MetraProp -Object $Response -Name 'sessionId' -Default $SessionId)
        status          = $status
        error           = $null
        secretsRefuse   = $false
        secretsReason   = $null
        secretsNotice   = $notice
        secretsScrubbed = [bool]($PromptScrub.Matched -or $CtxScrub.Matched -or $msgScrub.Matched)
        secretsKinds    = @($PromptScrub.Kinds) + @($CtxScrub.Kinds) + @($msgScrub.Kinds)
        scrubbedPrompt  = [string]$PromptScrub.Text
    }
}

function ConvertTo-MetraAskEngineSafeError {
    <#
    .SYNOPSIS
        Maps raw engine exceptions to operator-safe error codes / messages.
    .NOTES
        Stable reason codes pass through with generic operator messages.
        Raw HTTP / host / auth exception text becomes engine_request_failed.
    #>
    [CmdletBinding()]
    param([string]$ErrorMessage)

    $raw = [string]$ErrorMessage
    if ($raw -match '^(engine_unsupported:|image_vision_unsupported$|secrets_refuse$)') {
        return [PSCustomObject]@{
            Code    = $raw
            Message = ''
        }
    }
    $known = @{
        enterprise_request_failed = 'Enterprise Ask request failed.'
        enterprise_auth_failed    = 'Enterprise Ask authentication failed.'
        ollama_unreachable        = 'Ollama Ask request failed.'
        llamacpp_unreachable      = 'llama.cpp Ask request failed.'
        engine_request_failed     = 'Ask engine request failed.'
    }
    if ($known.ContainsKey($raw)) {
        return [PSCustomObject]@{
            Code    = $raw
            Message = [string]$known[$raw]
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($raw)) {
        Write-Verbose "Ask engine error detail: $raw"
    }
    return [PSCustomObject]@{
        Code    = 'engine_request_failed'
        Message = 'Ask engine request failed.'
    }
}

function New-MetraAskEngineErrorResult {
    param($Settings, [string]$SessionId, [string]$ErrorMessage, $PromptScrub, $CtxScrub)
    $raw = [string]$ErrorMessage
    $isTimeout = $raw -match '(?i)timed?\s*out|timeout|TaskCanceled|HttpClient\.Timeout|operation was canceled'
    $safe = ConvertTo-MetraAskEngineSafeError -ErrorMessage $ErrorMessage
    $message = if ($isTimeout) {
        'Ask engine timed out waiting for a response (sidecar may be wedged; Inspect may recycle sidecar-only once).'
    }
    else {
        [string]$safe.Message
    }
    $code = if ($isTimeout) { 'ask_timeout' } else { [string]$safe.Code }
    return [PSCustomObject]@{
        ok              = $false
        message         = $message
        engine          = $Settings.engine
        model           = $Settings.model
        sessionId       = $SessionId
        status          = 'error'
        error           = $code
        errorCode       = $(if ($isTimeout) { 'ask_timeout' } else { $null })
        errorDetail     = $(if ($isTimeout) { $raw } else { $null })
        retryClass      = $(if ($isTimeout) { 'transport_timeout' } else { $null })
        secretsRefuse   = $false
        secretsReason   = $null
        secretsNotice   = $(if ($PromptScrub.Matched -or $CtxScrub.Matched) {
                Join-MetraAskSecretsNotices -Notices @($PromptScrub.Notice, $CtxScrub.Notice)
            } else { $null })
        secretsScrubbed = [bool]($PromptScrub.Matched -or $CtxScrub.Matched)
        secretsKinds    = @($PromptScrub.Kinds) + @($CtxScrub.Kinds)
        scrubbedPrompt  = [string]$PromptScrub.Text
    }
}

function Test-MetraAskCursorSidecarProcessId {
    <#
    .SYNOPSIS
        True when a PID is provably the Metra Cursor Ask node sidecar (fail closed when CommandLine is unavailable).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][int]$ProcessId)

    if ($ProcessId -le 0 -or $ProcessId -eq $PID) { return $false }
    $p = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if (-not $p) { return $false }
    if ([string]$p.ProcessName -notmatch '^(?i)node(\.exe)?$') { return $false }

    try {
        $cim = Get-CimInstance -ClassName Win32_Process -Filter "ProcessId=$ProcessId" -ErrorAction SilentlyContinue
        $cmd = if ($cim) { [string]$cim.CommandLine } else { '' }
        if ([string]::IsNullOrWhiteSpace($cmd)) { return $false }
        return [bool]($cmd -match '(?i)(engines[\\/]+cursor|server\.mjs)')
    }
    catch { return $false }
}

function Start-MetraAskEngine {
    <#
    .SYNOPSIS
        Starts Cursor sidecar when selected; openai_compat engines need no Metra process.
    .NOTES
        When ask.engine is cursor, always runs adopt/ensure so a stale PID file is repaired
        even if /health is already ok.
    #>
    [CmdletBinding()]
    param([string]$MetraRoot = (Get-MetraRoot))

    $cap = Get-MetraAskCapability -MetraRoot $MetraRoot
    if (-not $cap.selected) { return $cap }

    $settings = Get-MetraAskSettings -MetraRoot $MetraRoot
    if ($settings.engine -ne 'cursor') {
        return Get-MetraAskCapability -MetraRoot $MetraRoot
    }

    $null = Invoke-MetraAskCursorSidecarEnsure -MetraRoot $MetraRoot -CursorPort $settings.cursorPort `
        -CursorModel $settings.cursorModel -CursorOptimizeFor $settings.cursorOptimizeFor

    return Get-MetraAskCapability -MetraRoot $MetraRoot
}

function Stop-MetraAskEngine {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param(
        [string]$MetraRoot = (Get-MetraRoot),
        [int]$Port = 0,
        [switch]$IncludePortListeners
    )

    $settings = Get-MetraAskSettings -MetraRoot $MetraRoot
    if ($Port -le 0) { $Port = $settings.cursorPort }

    $pidFile = Get-MetraAskEnginePidFile -Port $Port
    $targets = New-Object System.Collections.Generic.List[int]
    $recordedPid = $null
    $removeStalePidFile = $false
    if (Test-Path -LiteralPath $pidFile) {
        $recorded = 0
        if ([int]::TryParse((Get-Content -LiteralPath $pidFile -Raw).Trim(), [ref]$recorded)) {
            if ($recorded -ne $PID -and (Test-MetraAskCursorSidecarProcessId -ProcessId $recorded)) {
                [void]$targets.Add($recorded)
                $recordedPid = $recorded
            }
            elseif ($recorded -ne $PID -and (Get-Process -Id $recorded -ErrorAction SilentlyContinue)) {
                Write-Warning "Ask engine PID file $recorded is not a Metra Cursor sidecar node process; not stopping it."
                $removeStalePidFile = $true
            }
            else {
                $removeStalePidFile = $true
            }
        }
        else {
            $removeStalePidFile = $true
        }
    }

    if ($IncludePortListeners) {
        foreach ($listenerPid in @(Get-MetraAskCursorSidecarListenerProcessIds -Port $Port)) {
            if (-not $targets.Contains($listenerPid)) {
                [void]$targets.Add($listenerPid)
            }
        }
    }

    $stoppedRecorded = $false
    foreach ($target in @($targets)) {
        if (-not $PSCmdlet.ShouldProcess("Ask engine process $target on port $Port", 'Stop')) { continue }
        try {
            Stop-Process -Id $target -Force -ErrorAction Stop
            Write-Host "Stopped Ask engine on port $Port (process $target)." -ForegroundColor DarkGray
            if ($null -ne $recordedPid -and $target -eq $recordedPid) {
                $stoppedRecorded = $true
            }
        }
        catch {
            Write-Warning "Could not stop Ask engine process $target - $($_.Exception.Message)"
        }
    }

    if ($stoppedRecorded -and (Test-Path -LiteralPath $pidFile)) {
        if ($PSCmdlet.ShouldProcess($pidFile, 'Remove Ask engine PID file')) {
            Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
        }
    }
    elseif ($removeStalePidFile -and (Test-Path -LiteralPath $pidFile)) {
        if ($PSCmdlet.ShouldProcess($pidFile, 'Remove stale Ask engine PID file')) {
            Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
        }
    }
}

function Get-MetraAskCursorSidecarGeneration {
    <#
    .SYNOPSIS
        Sidecar generation identity: owned listener PID + process StartTime (or recorded PID).
    #>
    [CmdletBinding()]
    param(
        [string]$MetraRoot = (Get-MetraRoot),
        [int]$Port = 0
    )

    $settings = Get-MetraAskSettings -MetraRoot $MetraRoot
    if ($Port -le 0) { $Port = [int]$settings.cursorPort }
    $listenerIds = @(Get-MetraAskCursorSidecarListenerProcessIds -Port $Port)
    $pidValue = if ($listenerIds.Count -gt 0) { [int]$listenerIds[0] } else { Get-MetraAskEngineRecordedProcessId -MetraRoot $MetraRoot }
    if (-not $pidValue -or $pidValue -le 0) {
        return [PSCustomObject]@{ ProcessId = $null; StartTimeUtc = $null; Token = 'none' }
    }
    $proc = Get-Process -Id $pidValue -ErrorAction SilentlyContinue
    $start = if ($proc -and $proc.StartTime) { $proc.StartTime.ToUniversalTime().ToString('o') } else { 'unknown' }
    return [PSCustomObject]@{
        ProcessId     = $pidValue
        StartTimeUtc  = $start
        Token         = "$pidValue|$start"
    }
}

function Test-MetraAskOpaqueSdkFailure {
    <#
    .SYNOPSIS
        True when a cursor engine result is classified as opaque_sdk_failure (structured fields).
    #>
    [CmdletBinding()]
    param($EngineResult)

    if ($null -eq $EngineResult) { return $false }
    if ([bool](Get-MetraProp -Object $EngineResult -Name 'ok' -Default $false)) { return $false }
    if ([bool](Get-MetraProp -Object $EngineResult -Name 'secretsRefuse' -Default $false)) { return $false }
    $status = [string](Get-MetraProp -Object $EngineResult -Name 'status' -Default '')
    if ($status -eq 'finished' -or $status -eq 'refused' -or $status -eq 'degraded') { return $false }
    $retryClass = [string](Get-MetraProp -Object $EngineResult -Name 'retryClass' -Default '')
    if ($retryClass -eq 'opaque_sdk_failure') { return $true }
    $error = [string](Get-MetraProp -Object $EngineResult -Name 'error' -Default '')
    $detail = [string](Get-MetraProp -Object $EngineResult -Name 'errorDetail' -Default '')
    if ($error -eq 'engine_request_failed' -and [string]::IsNullOrWhiteSpace($detail)) { return $true }
    return $false
}

function Test-MetraAskCredentialFailure {
    <#
    .SYNOPSIS
        True when the failure is a credential/config/model-policy problem that sidecar restart will not fix.
    .NOTES
        Includes Cursor auth/usage/model codes. Cursor often returns "Authentication error... log out
        and back in" for session/model policy blips; recycling the sidecar (or Ops desk) does not fix those.
    #>
    [CmdletBinding()]
    param($EngineResult)

    if ($null -eq $EngineResult) { return $false }
    if ([bool](Get-MetraProp -Object $EngineResult -Name 'secretsRefuse' -Default $false)) { return $true }

    $errorCode = [string](Get-MetraProp -Object $EngineResult -Name 'errorCode' -Default '')
    if ($errorCode -in @('cursor_auth_error', 'cursor_usage_limit', 'cursor_billing_limit', 'cursor_model_unavailable')) {
        return $true
    }
    # Project key resolver codes (Resolve-MetraCursorKey): a missing, malformed or wrong-root key,
    # or a project outside both roots. Restarting the sidecar never fixes these.
    $keyProblem = [string](Get-MetraProp -Object $EngineResult -Name 'keyProblem' -Default '')
    if ($errorCode -in @('key_missing', 'key_shape', 'key_profile_mismatch', 'root_unresolved') -or
        $keyProblem -in @('key_missing', 'key_shape', 'key_profile_mismatch', 'root_unresolved')) {
        return $true
    }

    $blob = @(
        [string](Get-MetraProp -Object $EngineResult -Name 'message' -Default '')
        [string](Get-MetraProp -Object $EngineResult -Name 'errorDetail' -Default '')
        [string](Get-MetraProp -Object $EngineResult -Name 'error' -Default '')
        [string](Get-MetraProp -Object $EngineResult -Name 'retryClass' -Default '')
        $errorCode
    ) -join ' '

    if ($blob -match '(?i)invalid.?api.?key|api.?key.?not|missing.?api.?key|credential(s)? (invalid|missing|not configured)|forbidden.?key') {
        return $true
    }
    # Cursor SDK auth/session wording - not a dead sidecar. Do not recycle on these.
    if ($blob -match '(?i)authentication error|not authenticated|unauthorized|\b401\b|log(?:ging)? out and back in') {
        return $true
    }
    return $false
}

function Test-MetraAskTimeoutCancelCleared {
    <#
    .SYNOPSIS
        True when ask_timeout already unstuck via SDK Run.cancel() (soft-retry; no SidecarOnly).
    #>
    [CmdletBinding()]
    param($EngineResult)

    if ($null -eq $EngineResult) { return $false }
    if (-not [bool](Get-MetraProp -Object $EngineResult -Name 'cancelSucceeded' -Default $false)) {
        return $false
    }
    $errorCode = [string](Get-MetraProp -Object $EngineResult -Name 'errorCode' -Default '')
    $retryClass = [string](Get-MetraProp -Object $EngineResult -Name 'retryClass' -Default '')
    return ($errorCode -eq 'ask_timeout' -or $retryClass -eq 'transport_timeout')
}

function Test-MetraAskSidecarRestartableFailure {
    <#
    .SYNOPSIS
        True when recycling the Cursor Ask sidecar may fix the failure (opaque SDK, transport).
    .NOTES
        Auth, usage, and model-pin failures are not restartable - see Test-MetraAskCredentialFailure.
        Inspect/opaque recovery must use Restart-MetraAskEngine -SidecarOnly so Ops desk stays up.
        ask_timeout after a successful Run.cancel() is soft-retry only on the *first* failure
        (Inspect escalates a second timeout to SidecarOnly even when cancelSucceeded).
    #>
    [CmdletBinding()]
    param($EngineResult)

    if (Test-MetraAskCredentialFailure -EngineResult $EngineResult) { return $false }
    if (Test-MetraAskOpaqueSdkFailure -EngineResult $EngineResult) { return $true }
    if ($null -eq $EngineResult) { return $false }
    if ([bool](Get-MetraProp -Object $EngineResult -Name 'ok' -Default $false)) { return $false }
    if ([bool](Get-MetraProp -Object $EngineResult -Name 'secretsRefuse' -Default $false)) { return $false }

    $errorCode = [string](Get-MetraProp -Object $EngineResult -Name 'errorCode' -Default '')
    $retryClass = [string](Get-MetraProp -Object $EngineResult -Name 'retryClass' -Default '')
    if ($errorCode -eq 'ask_timeout' -or $retryClass -eq 'transport_timeout') {
        # Cancel cleared the wait in-process - first recovery is soft-retry without killing Node.
        # Invoke-MetraInspectEngine escalates a second timeout to SidecarOnly itself.
        if (Test-MetraAskTimeoutCancelCleared -EngineResult $EngineResult) { return $false }
        return $true
    }

    $blob = @(
        [string](Get-MetraProp -Object $EngineResult -Name 'message' -Default '')
        [string](Get-MetraProp -Object $EngineResult -Name 'errorDetail' -Default '')
        [string](Get-MetraProp -Object $EngineResult -Name 'error' -Default '')
        $retryClass
        $errorCode
    ) -join ' '

    # Transport / dead-sidecar / hung complete only. Auth strings are credential failures above.
    if ($blob -match '(?i)connection reset|econnreset|engine run failed|sidecar|ECONNREFUSED|actively refused|timed?\s*out|timeout|TaskCanceled|ask_timeout|transport_timeout') {
        return $true
    }
    return $false
}

if (-not (Get-Variable -Name MetraAskSidecarRestartLock -Scope Script -ErrorAction SilentlyContinue)) {
    $script:MetraAskSidecarRestartLock = New-Object object
    $script:MetraAskSidecarRestartGate = @{
        InFlightToken  = $null
        CompletedToken = $null
        CompletedOk    = $null
        CompletedAt    = $null
    }
}

function Invoke-MetraAskCursorSingleFlightRestart {
    <#
    .SYNOPSIS
        Restarts the Cursor sidecar at most once per generation (PID+start). Concurrent callers wait or skip.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$FailedGenerationToken,
        [string]$MetraRoot = (Get-MetraRoot)
    )

    $gate = $script:MetraAskSidecarRestartGate
    $lock = $script:MetraAskSidecarRestartLock
    $current = Get-MetraAskCursorSidecarGeneration -MetraRoot $MetraRoot
    # 'none' is not a reusable generation - each dead-sidecar failure must attempt restart.
    if ($FailedGenerationToken -ne 'none' -and $current.Token -ne $FailedGenerationToken -and $current.Token -ne 'none') {
        # Another caller already recycled; skip restart.
        return [PSCustomObject]@{
            restarted = $false
            skipped   = $true
            reason    = 'generation_changed'
            ok        = [bool](Test-MetraAskEngineHealth -MetraRoot $MetraRoot -TimeoutSec 2)
            capability = Get-MetraAskCapability -MetraRoot $MetraRoot
        }
    }

    $ownRestart = $false
    $deadline = [datetime]::UtcNow.AddSeconds(90)
    $flightToken = if ($FailedGenerationToken -eq 'none') {
        "none|$([guid]::NewGuid().ToString('n'))"
    } else {
        $FailedGenerationToken
    }
    while ([datetime]::UtcNow -lt $deadline) {
        $shouldStart = $false
        [System.Threading.Monitor]::Enter($lock)
        try {
            if ($FailedGenerationToken -ne 'none' -and $gate.CompletedToken -eq $FailedGenerationToken -and $null -ne $gate.CompletedOk) {
                $okDone = [bool]$gate.CompletedOk
                return [PSCustomObject]@{
                    restarted  = $true
                    skipped    = $false
                    reason     = 'joined_completed'
                    ok         = $okDone
                    capability = Get-MetraAskCapability -MetraRoot $MetraRoot
                }
            }
            if ([string]::IsNullOrWhiteSpace([string]$gate.InFlightToken)) {
                $gate.InFlightToken = $flightToken
                $gate.CompletedToken = $null
                $gate.CompletedOk = $null
                $shouldStart = $true
                $ownRestart = $true
            }
        }
        finally {
            [System.Threading.Monitor]::Exit($lock)
        }

        if ($shouldStart) { break }

        $nowGen = Get-MetraAskCursorSidecarGeneration -MetraRoot $MetraRoot
        if ($FailedGenerationToken -ne 'none' -and $nowGen.Token -ne $FailedGenerationToken -and $nowGen.Token -ne 'none') {
            return [PSCustomObject]@{
                restarted  = $false
                skipped    = $true
                reason     = 'generation_changed_while_waiting'
                ok         = [bool](Test-MetraAskEngineHealth -MetraRoot $MetraRoot -TimeoutSec 2)
                capability = Get-MetraAskCapability -MetraRoot $MetraRoot
            }
        }
        Start-Sleep -Milliseconds 200
    }

    if (-not $ownRestart) {
        return [PSCustomObject]@{
            restarted  = $false
            skipped    = $true
            reason     = 'restart_wait_timeout'
            ok         = [bool](Test-MetraAskEngineHealth -MetraRoot $MetraRoot -TimeoutSec 2)
            capability = Get-MetraAskCapability -MetraRoot $MetraRoot
        }
    }

    try {
        # Opaque recovery never recycles Ops desk - sidecar-only under the ensure mutex.
        $cap = Restart-MetraAskEngine -MetraRoot $MetraRoot -SidecarOnly -Confirm:$false
        $ok = [bool](Get-MetraProp -Object $cap -Name 'available' -Default $false) -and `
            [bool](Get-MetraProp -Object $cap -Name 'engineHealthy' -Default $false)
        if (-not $ok) {
            $ok = [bool](Test-MetraAskEngineHealth -MetraRoot $MetraRoot -TimeoutSec 2)
        }
        [System.Threading.Monitor]::Enter($lock)
        try {
            # Never persist CompletedToken='none' - that would short-circuit future dead-sidecar restarts.
            $gate.CompletedToken = $(if ($FailedGenerationToken -eq 'none') { $null } else { $FailedGenerationToken })
            $gate.CompletedOk = $ok
            $gate.CompletedAt = [datetime]::UtcNow
            $gate.InFlightToken = $null
        }
        finally {
            [System.Threading.Monitor]::Exit($lock)
        }
        return [PSCustomObject]@{
            restarted  = $true
            skipped    = $false
            reason     = $(if ($ok) { 'restart_ok' } else { 'restart_failed' })
            ok         = $ok
            capability = $cap
        }
    }
    catch {
        [System.Threading.Monitor]::Enter($lock)
        try {
            $gate.CompletedToken = $(if ($FailedGenerationToken -eq 'none') { $null } else { $FailedGenerationToken })
            $gate.CompletedOk = $false
            $gate.CompletedAt = [datetime]::UtcNow
            $gate.InFlightToken = $null
        }
        finally {
            [System.Threading.Monitor]::Exit($lock)
        }
        return [PSCustomObject]@{
            restarted  = $true
            skipped    = $false
            reason     = 'restart_threw'
            ok         = $false
            capability = Get-MetraAskCapability -MetraRoot $MetraRoot
            error      = $_.Exception.Message
        }
    }
}

function Invoke-MetraAskCursorOpaqueRecovery {
    <#
    .SYNOPSIS
        Soft retry after cancel-cleared timeout, else one Restart (single-flight) + one retry.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$EngineResult,
        [Parameter(Mandatory)][string]$Prompt,
        [Parameter(Mandatory)][string]$Cwd,
        [hashtable]$Context = @{},
        [string]$SessionId,
        [object[]]$Images = @(),
        [string]$MetraRoot = (Get-MetraRoot),
        [int]$TimeoutSec = 180
    )

    $safeContext = @{}
    if ($null -ne $Context) {
        foreach ($k in @($Context.Keys)) {
            $safeContext[$k] = $Context[$k]
        }
    }
    $safeContext['forceContinuity'] = $true

    # Timeout path already called Run.cancel() and wait settled - retry without killing Node.
    if (Test-MetraAskTimeoutCancelCleared -EngineResult $EngineResult) {
        $retry = Invoke-MetraAskEngine -Prompt $Prompt -Cwd $Cwd -Context $safeContext `
            -SessionId $SessionId -Images $Images -MetraRoot $MetraRoot -TimeoutSec $TimeoutSec
        $trail = if ([bool](Get-MetraProp -Object $retry -Name 'ok' -Default $false)) {
            'ask_timeout: run.cancel() cleared wait; soft retry succeeded (no sidecar recycle)'
        }
        else {
            'ask_timeout: run.cancel() cleared wait; soft retry still failed (no sidecar recycle)'
        }
        $retry | Add-Member -NotePropertyName recoveryTrail -NotePropertyValue $trail -Force
        return [PSCustomObject]@{
            attempted = $true
            result    = $retry
            restart   = [PSCustomObject]@{
                ok      = $true
                skipped = $true
                reason  = 'cancel_cleared'
            }
        }
    }

    if (-not (Test-MetraAskSidecarRestartableFailure -EngineResult $EngineResult)) {
        return [PSCustomObject]@{
            attempted = $false
            result    = $EngineResult
        }
    }

    $failedGen = Get-MetraAskCursorSidecarGeneration -MetraRoot $MetraRoot
    $restart = Invoke-MetraAskCursorSingleFlightRestart -FailedGenerationToken $failedGen.Token -MetraRoot $MetraRoot

    if (-not [bool]$restart.ok -and -not [bool]$restart.skipped) {
        $trail = "Cursor Ask failed after one sidecar recycle attempt. Initial failure: opaque SDK error. Restart: $($restart.reason)."
        $failed = $EngineResult | Select-Object *
        $failed | Add-Member -NotePropertyName message -NotePropertyValue $trail -Force
        $failed | Add-Member -NotePropertyName recoveryTrail -NotePropertyValue $trail -Force
        $failed | Add-Member -NotePropertyName restartReason -NotePropertyValue $restart.reason -Force
        return [PSCustomObject]@{
            attempted = $true
            result    = $failed
            restart   = $restart
        }
    }

    $retry = Invoke-MetraAskEngine -Prompt $Prompt -Cwd $Cwd -Context $safeContext `
        -SessionId $SessionId -Images $Images -MetraRoot $MetraRoot -TimeoutSec $TimeoutSec

    if ([bool](Get-MetraProp -Object $retry -Name 'ok' -Default $false)) {
        $retry | Add-Member -NotePropertyName recoveryTrail -NotePropertyValue 'opaque_sdk_failure: recycled once and retry succeeded' -Force
        return [PSCustomObject]@{
            attempted = $true
            result    = $retry
            restart   = $restart
        }
    }

    $detail = [string](Get-MetraProp -Object $retry -Name 'errorDetail' -Default '')
    if ([string]::IsNullOrWhiteSpace($detail)) {
        $detail = [string](Get-MetraProp -Object $retry -Name 'message' -Default 'engine_request_failed')
    }
    $trail = @(
        'Cursor Ask failed after one sidecar recycle and retry.'
        'Initial failure: opaque SDK error'
        "Restart: $($restart.reason)"
        "Retry: $(Get-MetraProp -Object $retry -Name 'error' -Default 'engine_request_failed'), detail: $detail"
    ) -join "`n"
    $retry | Add-Member -NotePropertyName recoveryTrail -NotePropertyValue $trail -Force
    $retry | Add-Member -NotePropertyName message -NotePropertyValue $trail -Force
    return [PSCustomObject]@{
        attempted = $true
        result    = $retry
        restart   = $restart
    }
}

function Restart-MetraAskEngine {
    <#
    .SYNOPSIS
        Stops then starts the Cursor Ask sidecar (no-op start path for non-cursor engines).
    .PARAMETER SidecarOnly
        Recycle only the Ask node sidecar. Default (CLI / key change) still recycles Ops desk when
        the desk is up so Ask stays one product lifecycle with Ops. Inspect and opaque recovery
        must pass -SidecarOnly - desk recycle on every SDK blip was killing MetraHost child and
        cascading listen-ok restarts during Wayside/inspect work.
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param(
        [string]$MetraRoot = (Get-MetraRoot),
        [switch]$SidecarOnly
    )

    $settings = Get-MetraAskSettings -MetraRoot $MetraRoot
    if ($settings.engine -ne 'cursor') {
        return Get-MetraAskCapability -MetraRoot $MetraRoot
    }

    $targetLabel = if ($SidecarOnly) { 'Ask Cursor sidecar (sidecar-only)' } else { 'Ask Cursor sidecar' }
    if (-not $PSCmdlet.ShouldProcess($targetLabel, 'Restart')) {
        $cancelled = Get-MetraAskCapability -MetraRoot $MetraRoot
        $cancelled | Add-Member -NotePropertyName available -NotePropertyValue $false -Force
        $cancelled | Add-Member -NotePropertyName reason -NotePropertyValue 'restart_cancelled' -Force
        return $cancelled
    }

    if (-not $SidecarOnly) {
        $port = [int](Resolve-MetraOpsDeskBinding -MetraRoot $MetraRoot).Port
        if (Test-MetraOpsDeskResponding -Port $port -TimeoutSec 2) {
            $null = Restart-MetraOpsDesk -Port $port -MetraRoot $MetraRoot -NoRefresh
            return Get-MetraAskCapability -MetraRoot $MetraRoot
        }
    }

    # Same ask-sidecar-ensure mutex as poll Ensure: no interleave of Stop between another Ensure spawn.
    # Depth lets nested Start->Ensure skip a second WaitOne while this thread holds the mutex.
    return Invoke-MetraWithNamedMutex -Name 'ask-sidecar-ensure' -TimeoutMs 90000 -Script {
        $script:MetraAskSidecarEnsureMutexDepth++
        try {
            $pidBefore = Get-MetraAskEngineRecordedProcessId -MetraRoot $MetraRoot

            $null = Stop-MetraAskEngine -MetraRoot $MetraRoot -IncludePortListeners -Confirm:$false

            $deadline = [datetime]::UtcNow.AddSeconds(10)
            while ([datetime]::UtcNow -lt $deadline) {
                if (-not (Test-MetraAskEngineHealth -MetraRoot $MetraRoot -TimeoutSec 1)) { break }
                Start-Sleep -Milliseconds 250
            }
            if (Test-MetraAskEngineHealth -MetraRoot $MetraRoot -TimeoutSec 1) {
                Write-Warning 'Ask sidecar still healthy after stop; forcing port listener recycle.'
                $null = Stop-MetraAskEngine -MetraRoot $MetraRoot -IncludePortListeners -Confirm:$false
                $deadline = [datetime]::UtcNow.AddSeconds(10)
                while ([datetime]::UtcNow -lt $deadline) {
                    if (-not (Test-MetraAskEngineHealth -MetraRoot $MetraRoot -TimeoutSec 1)) { break }
                    Start-Sleep -Milliseconds 250
                }
            }
            if (Test-MetraAskEngineHealth -MetraRoot $MetraRoot -TimeoutSec 1) {
                $logErr = Get-MetraAskEngineLogPath -Port $settings.cursorPort -Stream stderr
                Write-Warning "Ask sidecar still healthy after forced stop; restart did not recycle the process. See $logErr (and matching .out.log)"
                $stale = Get-MetraAskCapability -MetraRoot $MetraRoot
                $stale | Add-Member -NotePropertyName reason -NotePropertyValue 'restart_stale_process' -Force
                $stale | Add-Member -NotePropertyName available -NotePropertyValue $false -Force
                return $stale
            }

            $cap = Start-MetraAskEngine -MetraRoot $MetraRoot
            $pidAfter = Get-MetraAskEngineRecordedProcessId -MetraRoot $MetraRoot
            if ($cap.available -and $null -ne $pidBefore -and $null -ne $pidAfter -and $pidBefore -eq $pidAfter) {
                Write-Warning "Ask sidecar restart completed but PID unchanged ($pidAfter)."
                $cap | Add-Member -NotePropertyName reason -NotePropertyValue 'restart_same_pid' -Force
                $cap | Add-Member -NotePropertyName available -NotePropertyValue $false -Force
            }
            return $cap
        }
        finally {
            $script:MetraAskSidecarEnsureMutexDepth--
        }
    }
}

function Get-MetraAskEngineRecordedProcessId {
    [CmdletBinding()]
    param([string]$MetraRoot = (Get-MetraRoot))

    $settings = Get-MetraAskSettings -MetraRoot $MetraRoot
    $pidFile = Get-MetraAskEnginePidFile -Port $settings.cursorPort
    if (-not (Test-Path -LiteralPath $pidFile)) { return $null }
    $recorded = 0
    if ([int]::TryParse((Get-Content -LiteralPath $pidFile -Raw).Trim(), [ref]$recorded) -and $recorded -gt 0) {
        return $recorded
    }
    return $null
}

function Get-MetraAskEngineFailureMessage {
    <#
    .SYNOPSIS
        Operator-safe Ask engine failure text (surfaces licensing/quota when present).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$EngineResult,
        [string]$HandoffNext = ''
    )

    $engineErr = [string](Get-MetraProp -Object $EngineResult -Name 'message' -Default '')
    $errorCode = [string](Get-MetraProp -Object $EngineResult -Name 'errorCode' -Default '')
    $errorDetail = [string](Get-MetraProp -Object $EngineResult -Name 'errorDetail' -Default '')
    $keyRootUsed = [string](Get-MetraProp -Object $EngineResult -Name 'keyRoot' -Default '')
    # Never print 'keys set -Root work|personal': name the resolved root, else two real commands.
    $keyRootKnown = $keyRootUsed -in @('work', 'personal')
    $keyRootLabel = if ($keyRootKnown) { "the $keyRootUsed" } else { 'this project''s' }
    $keySetCmd = if ($keyRootKnown) {
        ".\metra.ps1 keys set -Root $keyRootUsed -Force"
    }
    else {
        '.\metra.ps1 keys set -Root work -Force (work project) or .\metra.ps1 keys set -Root personal -Force (personal project)'
    }
    # What the one-time other-root retry did (Invoke-MetraAskEngine sets keyRetry and keyHint).
    $keyHint = [string](Get-MetraProp -Object $EngineResult -Name 'keyHint' -Default '')
    $keyRetry = Get-MetraProp -Object $EngineResult -Name 'keyRetry' -Default $null
    $retryLine = if ($keyRetry -and [bool](Get-MetraProp -Object $keyRetry -Name 'attempted' -Default $false)) {
        $fromRoot = [string](Get-MetraProp -Object $keyRetry -Name 'fromRoot' -Default '')
        $toRoot = [string](Get-MetraProp -Object $keyRetry -Name 'toRoot' -Default '')
        "Both roots were tried: the $fromRoot key failed first, and the one retry with the $toRoot root's stored key also failed. Metra never uses env or CURSOR_API_KEY."
    }
    elseif ($keyRetry) {
        $fromRoot = [string](Get-MetraProp -Object $keyRetry -Name 'fromRoot' -Default '')
        $otherRoot = if ($fromRoot -eq 'work') { 'personal' } elseif ($fromRoot -eq 'personal') { 'work' } else { 'other' }
        "Metra retries once with the other root's stored key on this error, but skipped it: the $otherRoot root has no usable stored key, or it is the same key. Metra never uses env or CURSOR_API_KEY."
    }
    elseif ($errorCode -eq 'cursor_auth_error') {
        'Metra did not switch to the other root''s key: that happens only when a key is out of usage or billing.'
    }
    else {
        "On this error Metra retries the request once with the other root's stored key (never env or CURSOR_API_KEY)."
    }

    if ($errorCode -eq 'cursor_usage_limit' -or $errorCode -eq 'cursor_billing_limit') {
        $detail = if (-not [string]::IsNullOrWhiteSpace($errorDetail)) { $errorDetail } else { $engineErr }
        $detail = ($detail -replace '^The Ask engine run failed:\s*', '').Trim()
        $detail = ($detail -replace '^Ask engine could not start:\s*', '').Trim()
        return @"
Cursor Ask billing or usage limit:

$detail

$retryLine

$(if ($keyHint) { $keyHint } else { "Store $keyRootLabel key again with quota remaining: $keySetCmd" })
Metra can still route work and recommend durable homes; you can also switch Ask to Ollama (.\metra.ps1 ask recommend).
"@.Trim()
    }

    if ($errorCode -eq 'cursor_model_unavailable') {
        $detail = if (-not [string]::IsNullOrWhiteSpace($errorDetail)) { $errorDetail } else { $engineErr }
        $detail = ($detail -replace '^The Ask engine run failed:\s*', '').Trim()
        $detail = ($detail -replace '^Ask engine could not start:\s*', '').Trim()
        return @"
Ask model not available for this API key:

$detail

Pin a supported model: .\metra.ps1 ask engine set cursor -Model default
(or gemini-3.8-flash, composer-2.5). Team keys usually support auto-smart; when auto-smart is missing, Metra falls back to a concrete catalog id. gemini-3.8-flash is valid on personal keys when listed for the key.
"@.Trim()
    }

    if ($errorCode -eq 'cursor_auth_error') {
        $detail = if (-not [string]::IsNullOrWhiteSpace($errorDetail)) { $errorDetail } else { $engineErr }
        $detail = ($detail -replace '^The Ask engine run failed:\s*', '').Trim()
        $detail = ($detail -replace '^Ask engine could not start:\s*', '').Trim()
        return @"
Cursor Ask authentication failed (key or session), not a model restriction:

$detail

$retryLine

$(if ($keyHint) { $keyHint } else { "Cursor refused $keyRootLabel key (expired or revoked). Store a new one with $keySetCmd, then re-run." })
"@.Trim()
    }

    if (-not [string]::IsNullOrWhiteSpace($engineErr)) {
        return $engineErr.Trim()
    }

    $next = if (-not [string]::IsNullOrWhiteSpace($HandoffNext)) { $HandoffNext } else { 'Try .\metra.ps1 ops -Stop then .\metra.ps1 ops -NoBrowser, or .\metra.ps1 ask engine restart -Confirm:$false.' }
    return @"
Ask engine unavailable.

The Ask engine returned an error. Metra can still route work and recommend durable homes.

$next
"@.Trim()
}

function Restart-MetraAskDeskAfterKeyChange {
    <#
    .SYNOPSIS
        Recycles Ops desk + Ask sidecar after a key change (one product lifecycle).
    #>
    [CmdletBinding()]
    param([string]$MetraRoot = (Get-MetraRoot))

    $settings = Get-MetraAskSettings -MetraRoot $MetraRoot
    $port = [int](Resolve-MetraOpsDeskBinding -MetraRoot $MetraRoot).Port

    if (Test-MetraOpsDeskResponding -Port $port -TimeoutSec 2) {
        try {
            $deskResult = Restart-MetraOpsDesk -Port $port -MetraRoot $MetraRoot -NoRefresh
            return [PSCustomObject]@{
                sidecarRestarted      = $true
                sidecarRestartWarning = $null
                deskRestarted         = [bool]$deskResult.restarted
                deskRestartWarning    = $(if ($deskResult.restarted) { $null } else { [string]$deskResult.reason })
            }
        }
        catch {
            return [PSCustomObject]@{
                sidecarRestarted      = $false
                sidecarRestartWarning = $_.Exception.Message
                deskRestarted         = $false
                deskRestartWarning    = $_.Exception.Message
            }
        }
    }

    if ($settings.engine -ne 'cursor') {
        return [PSCustomObject]@{
            sidecarRestarted      = $null
            sidecarRestartWarning = $null
            deskRestarted         = $null
            deskRestartWarning    = 'Ops desk was not running.'
        }
    }

    try {
        $pidBefore = Get-MetraAskEngineRecordedProcessId -MetraRoot $MetraRoot
        $cap = Restart-MetraAskEngine -MetraRoot $MetraRoot -Confirm:$false
        $pidAfter = Get-MetraAskEngineRecordedProcessId -MetraRoot $MetraRoot
        $restarted = [bool]$cap.available
        if ($restarted -and $null -ne $pidBefore -and $null -ne $pidAfter -and $pidBefore -eq $pidAfter) {
            $restarted = $false
        }
        return [PSCustomObject]@{
            sidecarRestarted      = $restarted
            sidecarRestartWarning = $(if ($restarted) { $null } else { [string]$cap.reason })
            deskRestarted         = $null
            deskRestartWarning    = 'Ops desk was not running; sidecar-only recycle.'
        }
    }
    catch {
        $msg = 'Ask sidecar restart failed after key change.'
        Write-Warning $msg
        Write-Verbose $_.Exception.Message
        return [PSCustomObject]@{
            sidecarRestarted      = $false
            sidecarRestartWarning = $msg
            deskRestarted         = $null
            deskRestartWarning    = $null
        }
    }
}

function Restart-MetraAskSidecarAfterKeyChange {
    <#
    .SYNOPSIS
        Recycles the Cursor Ask sidecar when ask.engine is cursor.
    .NOTES
        Prefer Restart-MetraAskDeskAfterKeyChange for operator key set (Ops + Ask together).
    #>
    [CmdletBinding()]
    param([string]$MetraRoot = (Get-MetraRoot))

    return Restart-MetraAskDeskAfterKeyChange -MetraRoot $MetraRoot
}

function Test-MetraLegacyCursorEnvPresent {
    <#
    .SYNOPSIS
        Whether a legacy CURSOR_API_KEY is set at Scope (User, Machine or Process). Returns a
        bool only; never returns or prints the value.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateSet('User', 'Machine', 'Process')][string]$Scope)

    return -not [string]::IsNullOrEmpty([Environment]::GetEnvironmentVariable('CURSOR_API_KEY', $Scope))
}

function Get-MetraMachineCursorEnvWarning {
    <#
    .SYNOPSIS
        A warning (no value) when a Machine-scope CURSOR_API_KEY is set, or $null. Metra never
        removes it itself: that needs administrator rights.
    #>
    [CmdletBinding()]
    param()

    if (-not (Test-MetraLegacyCursorEnvPresent -Scope 'Machine')) { return $null }
    return "A Machine-scope CURSOR_API_KEY is still set. Metra does not read it, but other tools on this box may spend it, and new processes inherit it. Remove it from an elevated PowerShell: [Environment]::SetEnvironmentVariable('CURSOR_API_KEY',`$null,'Machine')"
}

function Clear-MetraLegacyCursorEnv {
    <#
    .SYNOPSIS
        Removes the legacy CURSOR_API_KEY from the User environment and this process.
        Returns whether a User value existed. Never reads or prints the value itself.
    #>
    [CmdletBinding()]
    param()

    $hadUser = Test-MetraLegacyCursorEnvPresent -Scope 'User'
    [Environment]::SetEnvironmentVariable('CURSOR_API_KEY', $null, 'User')
    Remove-Item Env:CURSOR_API_KEY -ErrorAction SilentlyContinue
    return $hadUser
}

function Set-MetraCursorApiKey {
    <#
    .SYNOPSIS
        Migration only: clears the legacy User-scope CURSOR_API_KEY, which Metra no longer reads.
    .DESCRIPTION
        Cursor keys live per root (.\metra.ps1 keys set -Root work|personal, masked prompt).
        -Clear removes CURSOR_API_KEY from the User environment and this process so nothing
        else on the box keeps spending it, then recycles Ops + Ask. Never prints the value.
        It takes no credential: without -Clear it only refuses and points to keys set -Root (a
        key on the command line lands in shell history, and a User variable cannot tell a work
        project from a personal one).
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param(
        [switch]$Clear
    )

    if (-not $Clear) {
        return [PSCustomObject]@{
            status  = 'refused'
            message = 'Metra no longer stores a Cursor key in CURSOR_API_KEY or takes one on the command line. Store each root key with the masked prompt: .\metra.ps1 keys set -Root work (or -Root personal).'
        }
    }

    if (-not $PSCmdlet.ShouldProcess('User CURSOR_API_KEY (legacy, unused)', 'Clear and restart Ask sidecar')) {
        return [PSCustomObject]@{ status = 'cancelled' }
    }
    if ($WhatIfPreference) {
        return [PSCustomObject]@{ status = 'whatif'; action = 'clear'; sidecarRestarted = $null }
    }
    $hadUser = Clear-MetraLegacyCursorEnv
    $result = [PSCustomObject]@{ status = 'cleared'; hadUserKey = $hadUser }
    $restart = Restart-MetraAskSidecarAfterKeyChange
    # No rollback: the variable is unused by Metra, so restoring it would only put an unread key
    # back in the User environment. A failed recycle gets one stop/start attempt and is reported.
    if ($null -ne $restart.sidecarRestarted -and -not [bool]$restart.sidecarRestarted) {
        try { $null = Stop-MetraAskEngine -IncludePortListeners -Confirm:$false } catch { }
        $retryOk = $false
        try { $cap = Start-MetraAskEngine; $retryOk = [bool](Get-MetraProp -Object $cap -Name 'available' -Default $false) } catch { $retryOk = $false }
        $why = if ($restart.sidecarRestartWarning) { [string]$restart.sidecarRestartWarning } else { 'Ask sidecar did not come back after the clear.' }
        if ($retryOk) {
            $restart.sidecarRestarted = $true
            $restart.sidecarRestartWarning = "$why Recovered on a second start."
        }
        else {
            $restart.sidecarRestartWarning = "$why The legacy variable stays cleared; restart Ask with .\metra.ps1 ask engine restart -Confirm:`$false and verify Ask before use."
            Write-Warning $restart.sidecarRestartWarning
        }
    }
    $result | Add-Member -NotePropertyName sidecarRestarted -NotePropertyValue $restart.sidecarRestarted -Force
    if ($null -ne $restart.deskRestarted) {
        $result | Add-Member -NotePropertyName deskRestarted -NotePropertyValue $restart.deskRestarted -Force
    }
    if ($restart.sidecarRestartWarning) {
        $result | Add-Member -NotePropertyName sidecarRestartWarning -NotePropertyValue $restart.sidecarRestartWarning -Force
    }
    if ($restart.deskRestartWarning) {
        $result | Add-Member -NotePropertyName deskRestartWarning -NotePropertyValue $restart.deskRestartWarning -Force
    }
    # A Machine-scope value needs admin rights to remove: report it, never touch it.
    $machineWarning = Get-MetraMachineCursorEnvWarning
    $result | Add-Member -NotePropertyName legacyMachineEnv -NotePropertyValue ([bool]$machineWarning) -Force
    if ($machineWarning) {
        $result | Add-Member -NotePropertyName machineEnvWarning -NotePropertyValue $machineWarning -Force
        Write-Warning $machineWarning
    }
    return $result
}

function Get-MetraAskEngineMenu {
    <#
    .SYNOPSIS
        Engine options for Advanced UI / CLI (enterprise hidden unless configured).
    #>
    [CmdletBinding()]
    param([string]$MetraRoot = (Get-MetraRoot))

    $settings = Get-MetraAskSettings -MetraRoot $MetraRoot
    $cap = Get-MetraAskCapability -MetraRoot $MetraRoot
    $items = @(
        [PSCustomObject]@{ id = 'ollama'; label = 'Ollama (recommended)'; kind = 'recommended'; disabled = $false; note = "Pin: $($settings.ollamaModel)" }
        [PSCustomObject]@{ id = 'llamacpp'; label = 'llama.cpp (experimental)'; kind = 'advanced'; disabled = $false; note = 'Never auto-recommended' }
        [PSCustomObject]@{
            id       = 'cursor'
            label    = $(if ($cap.apiKeyPresent) { 'Cursor Ask' } else { 'Cursor Ask - Needs API key' })
            kind     = 'premium'
            disabled = $false
            note     = $(if ($cap.ideInstalled) { 'IDE detected' } else { 'IDE optional' })
        }
    )
    if ($settings.enterpriseConfigured) {
        $items += [PSCustomObject]@{ id = 'enterprise'; label = 'Enterprise'; kind = 'it'; disabled = $false; note = $settings.enterpriseBaseUrl }
    }
    return $items
}
