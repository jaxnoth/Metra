# Generated from the original Metra.psm1 domain split. Edit this file directly.

function Update-MetraWorkspace {
    <#
    .SYNOPSIS
        Rebuilds Metra.code-workspace file(s) with Metra plus projects active in the lookback window.
    .DESCRIPTION
        Finds recently active projects across configured roots, adds always-included projects,
        drops names listed in workspace.exclude, and writes each workspace output configured
        in metra.config.json. Outputs whose metraFolderPath does not resolve on disk are
        skipped with a warning; if every output is skipped the command throws.

        Folder order: Metra first, then the workspace.recentFirst (default 9) most recently
        committed projects, then the rest alphabetically. When workspace.mountRecentOnly is
        true, only Metra, those recent-first slots, and alwaysInclude are mounted - the
        alphabetical remainder stays routable but unmounted so Cursor does not load every
        project AGENTS.md into agent context. Cursor starts Remote Control workers for the
        first folders only, so recent work stays reachable. An output whose content is
        already identical is not rewritten, so an unchanged run does not reload Cursor.

        Prefer native -WhatIf for dry runs. -WhatIfPreview (alias -Preview) remains for
        metra.ps1 workspace -Preview compatibility and will be treated as legacy.
    .PARAMETER Months
        Number of months of project activity to include (1-120). Uses workspace.months when omitted.
    .PARAMETER ScanDepth
        Maximum depth used when finding recent file activity (1-100). Uses workspace.scanDepth when omitted.
    .PARAMETER WhatIfPreview
        Legacy preview switch (alias Preview). Prefer -WhatIf. Displays intended workspace
        writes without writing files (same planning intent as metra.ps1 workspace -Preview).
    .PARAMETER Quiet
        Suppresses host-formatted lookback and write messages.
    .EXAMPLE
        Update-MetraWorkspace
    .EXAMPLE
        Update-MetraWorkspace -Months 3 -WhatIf
    .EXAMPLE
        Update-MetraWorkspace -WhatIfPreview
    .OUTPUTS
        PSCustomObject with Months, ScanDepth, Preview, MountRecentOnly, CandidateCount,
        ProjectCount, Projects (mounted folder order), RecentFirst, Files (written paths),
        Unchanged, and Skipped.
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Low')]
    [OutputType([PSCustomObject])]
    param(
        [ValidateRange(1, 120)]
        [Nullable[int]]$Months,

        [ValidateRange(1, 100)]
        [Nullable[int]]$ScanDepth,

        [Alias('Preview')]
        [switch]$WhatIfPreview,

        [switch]$Quiet
    )

    $cfg = Get-MetraConfig
    $metraRoot = Get-MetraRoot
    $ws = $cfg.workspace
    if (-not $ws) {
        throw 'metra.config.json is missing a workspace section.'
    }

    if (-not $PSBoundParameters.ContainsKey('Months') -or $null -eq $Months) {
        $Months = [int](Get-MetraProp -Object $ws -Name 'months' -Default 6)
    }
    else {
        $Months = [int]$Months
    }
    if (-not $PSBoundParameters.ContainsKey('ScanDepth') -or $null -eq $ScanDepth) {
        $ScanDepth = [int](Get-MetraProp -Object $ws -Name 'scanDepth' -Default 2)
    }
    else {
        $ScanDepth = [int]$ScanDepth
    }

    if ($Months -lt 1 -or $Months -gt 120) {
        throw ("Months must be between 1 and 120 (got {0})." -f $Months)
    }
    if ($ScanDepth -lt 1 -or $ScanDepth -gt 100) {
        throw ("ScanDepth must be between 1 and 100 (got {0})." -f $ScanDepth)
    }

    $isPreview = [bool]$WhatIfPreview -or $WhatIfPreference
    $recent = Get-RecentMetraProjects -Months $Months -ScanDepth $ScanDepth

    # Registered projects can stay routable while staying out of the mounted workspace,
    # so their AGENTS.md does not load as an always-applied rule.
    $wsExclude = @(Get-MetraProp -Object $ws -Name 'exclude' -Default @())
    if ($wsExclude.Count -gt 0) {
        $excludeSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($name in $wsExclude) { [void]$excludeSet.Add([string]$name) }
        $recent = @($recent | Where-Object { -not $excludeSet.Contains([string]$_.Name) })
    }

    $recentFirstRaw = Get-MetraProp -Object $ws -Name 'recentFirst' -Default 9
    $recentFirst = 0
    if (-not [int]::TryParse([string]$recentFirstRaw, [ref]$recentFirst) -or $recentFirst -lt 0 -or $recentFirst -gt 1000) {
        throw ("workspace.recentFirst must be a whole number from 0 to 1000 (got '{0}') in metra.config.json." -f $recentFirstRaw)
    }
    $order = Get-MetraWorkspaceProjectOrder -Projects $recent -RecentFirst $recentFirst
    $recentNames = @($order.Recent | ForEach-Object { $_.Name })
    $mountRecentRaw = Get-MetraProp -Object $ws -Name 'mountRecentOnly' -Default $false
    $mountRecentOnly = $false
    if ($mountRecentRaw -is [bool]) {
        $mountRecentOnly = [bool]$mountRecentRaw
    }
    elseif ($null -ne $mountRecentRaw -and -not [string]::IsNullOrWhiteSpace([string]$mountRecentRaw)) {
        $parsedMount = $false
        if (-not [bool]::TryParse([string]$mountRecentRaw, [ref]$parsedMount)) {
            throw ("workspace.mountRecentOnly must be a boolean (got '{0}') in metra.config.json." -f $mountRecentRaw)
        }
        $mountRecentOnly = $parsedMount
    }
    $candidateCount = @($order.Projects).Count
    $alwaysInclude = @(Get-MetraProp -Object $ws -Name 'alwaysInclude' -Default @())
    $alwaysSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($name in $alwaysInclude) {
        if (-not [string]::IsNullOrWhiteSpace([string]$name)) {
            [void]$alwaysSet.Add([string]$name)
        }
    }

    if ($mountRecentOnly) {
        # Keep Remote Control / active slots plus pinned alwaysInclude; drop the alpha tail.
        # order.Recent is Name/LastCommit only - resolve projects from the ordered list by name.
        $byName = @{}
        foreach ($proj in @($order.Projects)) {
            $n = [string](Get-MetraProp -Object $proj -Name 'Name' -Default '')
            if ([string]::IsNullOrWhiteSpace($n)) { continue }
            $key = $n.ToLowerInvariant()
            if (-not $byName.ContainsKey($key)) { $byName[$key] = $proj }
        }
        $mounted = [System.Collections.Generic.List[object]]::new()
        $mountedNames = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($rn in $recentNames) {
            $key = ([string]$rn).ToLowerInvariant()
            if (-not $byName.ContainsKey($key) -or $mountedNames.Contains([string]$rn)) { continue }
            [void]$mountedNames.Add([string]$rn)
            $mounted.Add($byName[$key])
        }
        $alwaysExtras = [System.Collections.Generic.List[object]]::new()
        foreach ($proj in @($order.Rest)) {
            $n = [string](Get-MetraProp -Object $proj -Name 'Name' -Default '')
            if ($alwaysSet.Contains($n) -and -not $mountedNames.Contains($n)) {
                [void]$mountedNames.Add($n)
                $mounted.Add($proj)
                $alwaysExtras.Add($proj)
            }
        }
        $recent = @($mounted)
        $order = [PSCustomObject]@{
            Projects = $recent
            Recent   = @($order.Recent)
            Rest     = @($alwaysExtras)
        }
    }
    else {
        $recent = @($order.Projects)
    }

    $outputs = @(Get-MetraProp -Object $ws -Name 'outputs' -Default @())
    if ($outputs.Count -eq 0) {
        throw 'workspace.outputs is empty in metra.config.json.'
    }
    if ($outputs.Count -gt 1) {
        Write-Warning ("workspace.outputs has {0} entries. Extra copies split Cursor chat history and can bind a stale Metra folder after a checkout rename. Keep one output unless a second workspace file is deliberate." -f $outputs.Count)
    }

    $primaryRootName = (@(Get-MetraRoots -IncludeMissing) | Where-Object { $_.Primary } | Select-Object -First 1).Name

    if (-not $Quiet) {
        if ($mountRecentOnly) {
            Write-Host ("Lookback: {0} month(s) | {1} candidate(s); mounting {2} (+ Metra) [mountRecentOnly]" -f $Months, $candidateCount, $recent.Count) -ForegroundColor Cyan
        }
        else {
            Write-Host ("Lookback: {0} month(s) | {1} project(s) (+ Metra)" -f $Months, $recent.Count) -ForegroundColor Cyan
        }
        $alphaRest = @($order.Rest)
        if ($order.Recent.Count -gt 0) {
            Write-Host ("Recent first ({0}, by last commit):" -f $order.Recent.Count) -ForegroundColor Cyan
            $order.Recent | ForEach-Object {
                Write-Host ("  {0,-24} {1:yyyy-MM-dd}" -f $_.Name, $_.LastCommit)
            }
            if ($alphaRest.Count -gt 0) {
                if ($mountRecentOnly) {
                    Write-Host 'Also alwaysInclude:' -ForegroundColor Cyan
                }
                else {
                    Write-Host 'Then alphabetical:' -ForegroundColor Cyan
                }
            }
        }
        elseif ($alphaRest.Count -gt 0 -and $mountRecentOnly) {
            Write-Host 'alwaysInclude only:' -ForegroundColor Cyan
        }
        $alphaRest | ForEach-Object {
            Write-Host ("  {0,-24} {1,-10} {2:yyyy-MM-dd}" -f $_.Name, $_.Root, $_.LastActivity)
        }
    }

    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)
    $written = @()
    $unchanged = @()
    $skipped = @()
    foreach ($out in $outputs) {
        $outPath = Join-Path $metraRoot $out.path
        $prefix = [string]$out.projectPathPrefix
        $folderLabel = [string](Get-MetraProp -Object $out -Name 'metraFolderName' -Default $null)
        if ([string]::IsNullOrWhiteSpace($folderLabel)) {
            $folderLabel = [string](Get-MetraProp -Object $out -Name 'metaFolderName' -Default 'Metra')
        }
        if ([string]::IsNullOrWhiteSpace($folderLabel)) { $folderLabel = 'Metra' }
        $folderPathValue = Get-MetraProp -Object $out -Name 'metraFolderPath' -Default $null
        if ($null -eq $folderPathValue -or [string]::IsNullOrWhiteSpace([string]$folderPathValue)) {
            $folderPathValue = Get-MetraProp -Object $out -Name 'metaFolderPath' -Default '.'
        }

        # Cursor cannot bind a Metra folder that does not exist, and an unbound workspace
        # cannot start agent chat. Skip the output instead of writing a broken file.
        $outDir = Split-Path -Parent $outPath
        if ([string]::IsNullOrWhiteSpace($outDir)) { $outDir = $metraRoot }
        $metraFolderFull = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($outDir, [string]$folderPathValue))
        if (-not (Test-Path -LiteralPath $metraFolderFull -PathType Container)) {
            Write-Warning ("Skipping workspace output '{0}': metraFolderPath '{1}' does not resolve to a folder ({2})." -f $out.path, [string]$folderPathValue, $metraFolderFull)
            $skipped += [string]$out.path
            continue
        }

        $folders = @(
            [ordered]@{
                name = $folderLabel
                path = [string]$folderPathValue
            }
        )
        foreach ($project in $recent) {
            $projName = [string]$project.Name
            if ($projName -match '[\\/:*?"<>|]') {
                Write-Warning ("Skipping project with invalid folder name: {0}" -f $projName)
                continue
            }

            # Projects outside the primary root cannot be reached by the relative prefix.
            $folderPath = if ($project.Root -eq $primaryRootName) {
                $prefix + $projName
            }
            else {
                $project.Path
            }
            $folders += [ordered]@{
                name = $projName
                path = $folderPath
            }
        }

        $doc = [ordered]@{
            folders    = $folders
            settings   = $ws.settings
            extensions = $ws.extensions
        }

        $json = $doc | ConvertTo-Json -Depth 8
        # WhatIfPreview keeps CLI Preview; native -WhatIf uses ShouldProcess (no write).
        if ($WhatIfPreview -or $PSCmdlet.ShouldProcess($outPath, 'Write workspace')) {
            if ($isPreview) {
                if (-not $Quiet) {
                    Write-Host ("Would write: {0}" -f $outPath) -ForegroundColor Yellow
                }
            }
            else {
                $content = $json + "`r`n"
                # Cursor reloads the window when the workspace file changes; leave an identical file alone.
                $same = (Test-Path -LiteralPath $outPath -PathType Leaf) -and
                    ([System.IO.File]::ReadAllText($outPath) -ceq $content)
                if ($same) {
                    if (-not $Quiet) {
                        Write-Host ("Unchanged {0}" -f $outPath) -ForegroundColor DarkGray
                    }
                    $unchanged += $outPath
                }
                else {
                    $dir = Split-Path -Parent $outPath
                    if ($dir -and -not (Test-Path -LiteralPath $dir)) {
                        [void][System.IO.Directory]::CreateDirectory($dir)
                    }
                    [System.IO.File]::WriteAllText($outPath, $content, $utf8NoBom)
                    if (-not $Quiet) {
                        Write-Host ("Wrote {0}" -f $outPath) -ForegroundColor Green
                    }
                    $written += $outPath
                }
            }
        }
    }

    if ($skipped.Count -eq $outputs.Count) {
        throw ("No workspace output could be written. Every metraFolderPath is missing: {0}. Fix workspace.outputs in metra.config.json." -f ($skipped -join ', '))
    }

    return [PSCustomObject]@{
        Months          = $Months
        ScanDepth       = $ScanDepth
        Preview         = $isPreview
        MountRecentOnly = $mountRecentOnly
        CandidateCount  = $candidateCount
        ProjectCount    = $recent.Count
        Projects        = @(foreach ($project in $recent) { $project.Name })
        RecentFirst     = $recentNames
        Files           = $written
        Unchanged       = $unchanged
        Skipped         = $skipped
    }
}
