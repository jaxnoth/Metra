# Cursor build runner - thin CLI over tools/cursor-build/cursor_build.py

function Get-MetraCursorBuildRoot {
    <#
    .SYNOPSIS
        Absolute path to tools/cursor-build under the Metra checkout.
    #>
    [CmdletBinding()]
    param()

    $metraRoot = Get-MetraRoot
    return (Join-Path $metraRoot 'tools\cursor-build')
}

function Get-MetraCursorBuildDriverPath {
    <#
    .SYNOPSIS
        Path to cursor_build.py.
    #>
    [CmdletBinding()]
    param()

    return (Join-Path (Get-MetraCursorBuildRoot) 'cursor_build.py')
}

function Resolve-MetraCursorBuildPython {
    <#
    .SYNOPSIS
        Python for the cursor-build runner (no Playwright required).
    #>
    [CmdletBinding()]
    param()

    $candidates = @(
        $env:METRA_CURSOR_BUILD_PYTHON
        (Get-Command python -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -First 1)
        (Get-Command py -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -First 1)
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }

    foreach ($c in $candidates) {
        if (Test-Path -LiteralPath $c -PathType Leaf) { return $c }
    }
    throw 'No Python for cursor-build. Install Python 3 on PATH, or set METRA_CURSOR_BUILD_PYTHON to python.exe.'
}

function Invoke-MetraCursorBuildCli {
    <#
    .SYNOPSIS
        Run tools/cursor-build/cursor_build.py with Metra-friendly switches.

    .DESCRIPTION
        Usage: .\metra.ps1 cursor-build <Project> <id> [-WhatIf] [-Force] [-Probe] [-Path brief] ...
        Extra Rest tokens after Project/id are forwarded to the Python runner (e.g. --model auto, --key personal).
        -WhatIf / -Check maps to --dry-run (still invokes the runner; nothing is sent to Cursor).
        -Force maps to --force. -Probe maps to --probe.
        -Name or -Project may supply the project when Rest omits it.
    #>
    [CmdletBinding()]
    param(
        [string[]]$Rest = @(),
        [string]$Name,
        [string]$Project,
        [string]$Path,
        [switch]$Force,
        [switch]$Probe,
        [switch]$CheckOnly,
        [switch]$WhatIf
    )

    $driver = Get-MetraCursorBuildDriverPath
    if (-not (Test-Path -LiteralPath $driver -PathType Leaf)) {
        throw "cursor-build driver missing: $driver"
    }

    $argsList = [System.Collections.Generic.List[string]]::new()
    $tokens = @($Rest | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })

    $projectToken = $null
    if (-not [string]::IsNullOrWhiteSpace($Project)) { $projectToken = $Project.Trim() }
    elseif (-not [string]::IsNullOrWhiteSpace($Name)) { $projectToken = $Name.Trim() }
    elseif ($tokens.Count -ge 1 -and $tokens[0] -notmatch '^-') {
        $projectToken = [string]$tokens[0]
        $tokens = @($tokens | Select-Object -Skip 1)
    }
    if ([string]::IsNullOrWhiteSpace($projectToken)) {
        throw 'cursor-build requires a project (folder under C:\Projects, or -Name/-Project). Example: .\metra.ps1 cursor-build Wayside 048 -WhatIf'
    }
    [void]$argsList.Add($projectToken)

    $idToken = $null
    if ($tokens.Count -ge 1 -and $tokens[0] -notmatch '^-') {
        $idToken = [string]$tokens[0]
        $tokens = @($tokens | Select-Object -Skip 1)
    }
    if ([string]::IsNullOrWhiteSpace($idToken)) {
        if ($Probe) { $idToken = 'probe-1' }
        else {
            throw 'cursor-build requires a build id (or -Probe). Example: .\metra.ps1 cursor-build Wayside 048'
        }
    }
    [void]$argsList.Add($idToken)

    foreach ($t in $tokens) { [void]$argsList.Add([string]$t) }

    if (-not [string]::IsNullOrWhiteSpace($Path)) {
        [void]$argsList.Add('--brief')
        [void]$argsList.Add($Path)
    }
    if ($WhatIf -or $CheckOnly) {
        if ($argsList -notcontains '--dry-run') { [void]$argsList.Add('--dry-run') }
    }
    if ($Force -and $argsList -notcontains '--force') { [void]$argsList.Add('--force') }
    if ($Probe -and $argsList -notcontains '--probe') { [void]$argsList.Add('--probe') }

    $python = Resolve-MetraCursorBuildPython
    & $python -I $driver @($argsList) 2>&1 | ForEach-Object { Write-Host ([string]$_) }
    $exit = [int]$LASTEXITCODE

    $status = switch ($exit) {
        0 { if ($WhatIf -or $CheckOnly) { 'CHECK_OK' } else { 'BUILD_OK' } }
        2 { 'USAGE' }
        3 { 'SETUP' }
        4 { 'NO_SUMMARY' }
        5 { 'NO_KEY' }
        default { 'FAILED' }
    }

    return [PSCustomObject]@{
        ok       = ($exit -eq 0)
        status   = $status
        exitCode = $exit
        project  = $projectToken
        id       = $idToken
        driver   = $driver
    }
}
