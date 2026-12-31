# Metra Inspect Phase 1 - local plan/diff advisory via Ask engine (recommend-only).

function Get-MetraInspectStateRoot {
    <#
    .SYNOPSIS
        Machine-local Inspect persist root under LocalAppData (path only; writers create).
    #>
    [CmdletBinding()]
    param()
    return (Join-Path $env:LOCALAPPDATA 'Metra\inspect')
}

function Get-MetraInspectFileClass {
    <#
    .SYNOPSIS
        Simple scope-reducer classification for a relative path.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RelativePath
    )

    $p = ([string]$RelativePath).Replace('\', '/')

    while ($p.StartsWith('./', [System.StringComparison]::Ordinal)) {
        $p = $p.Substring(2)
    }

    $p = $p.TrimStart('/')

    $leaf = [System.IO.Path]::GetFileName($p)
    $ext = [System.IO.Path]::GetExtension($p).ToLowerInvariant()

    if ($p -match '(^|/)(credentials|node_modules|\.venv|bin|obj|secrets)(/|$)' -or
        $leaf -match '\.local\.json$' -or
        $leaf -match '^\.env' -or
        $leaf -match '(secret|password|credential|apikey|api_key)' -or
        $ext -in @('.pem', '.pfx', '.p12', '.key') -or
        $leaf -in @('package-lock.json', 'yarn.lock', 'pnpm-lock.yaml', 'Cargo.lock') -or
        $ext -in @('.dll', '.exe', '.png', '.jpg', '.jpeg', '.gif', '.zip', '.pdf', '.pbix', '.woff', '.woff2')) {
        return 'skip'
    }

    # Bulk generated corpora (tile dumps, framework output trees) lose the file-cap contest to
    # implementation and tests. Manifests and indexes stay config (see Get-MetraInspectFileClass tests).
    # Scar: Wayside 16e code pack - gems-site/v1/*.json filled MaxFiles before Swift (2026-11-01).
    if ($p -match '(^|/)gems-site/v1(/|$)' -or
        $p -match '(^|/)generated(/|$)' -or
        $p -match '(^|/)brands/[^/]+/generated(/|$)') {
        return 'generated'
    }

    if ($ext -in @('.ps1', '.psm1', '.psd1', '.cs', '.py', '.ts', '.tsx', '.js', '.jsx', '.sql', '.go', '.rs', '.java', '.kt', '.kts', '.swift', '.m', '.mm', '.cpp', '.c', '.h')) {
        return 'code'
    }

    if ($ext -in @('.json', '.yaml', '.yml', '.xml', '.toml', '.ini', '.config') -and $leaf -notmatch 'lock') {
        return 'config'
    }

    if ($ext -eq '.md' -or $leaf -match '^(readme|agents|license)' ) {
        return 'docs'
    }

    if ($ext -in @('.txt', '.csv', '.html', '.css', '.scss')) {
        return 'docs'
    }

    return 'config'
}

function Get-MetraInspectInputHash {
    <#
    .SYNOPSIS
        Stable sha256 hex over ordered path/content pairs.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Parts
    )

    $sb = New-Object System.Text.StringBuilder
    foreach ($part in @($Parts)) {
        $path = [string](Get-MetraProp -Object $part -Name 'path' -Default '')
        $content = [string](Get-MetraProp -Object $part -Name 'content' -Default '')
        [void]$sb.Append($path).Append("`n").Append($content).Append("`n---\n")
    }
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($sb.ToString())
    $algo = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $algo.ComputeHash($bytes)
    }
    finally {
        $algo.Dispose()
    }
    return ([System.BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
}

function Resolve-MetraInspectGitBase {
    <#
    .SYNOPSIS
        Validates Inspect -Base as a safe, resolvable git revision in Root.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$Base
    )

    $trimmed = if ($null -eq $Base) { '' } else { $Base.Trim() }
    if ([string]::IsNullOrWhiteSpace($trimmed)) {
        throw 'Inspect -Base cannot be empty or whitespace.'
    }
    if ($trimmed.StartsWith('-')) {
        throw "Inspect -Base must not start with '-': $trimmed"
    }
    if ($trimmed -notmatch '^[A-Za-z0-9._/@~^+-]+$') {
        throw "Inspect -Base contains invalid characters: $trimmed"
    }
    if ($trimmed -match '(^|/)\.\.(/|$)') {
        throw "Inspect -Base must not contain path traversal segments: $trimmed"
    }

    if (-not (Test-Path -LiteralPath (Join-Path $Root '.git'))) {
        throw "Not a git repository: $Root"
    }

    Push-Location -LiteralPath $Root
    try {
        $null = & git rev-parse --verify --quiet "${trimmed}^{commit}" 2>&1
        if ($LASTEXITCODE -ne 0) {
            $null = & git rev-parse --verify --quiet $trimmed 2>&1
            if ($LASTEXITCODE -ne 0) {
                throw "Inspect -Base is not a valid git revision: $trimmed"
            }
        }
    }
    finally {
        Pop-Location
    }
    return $trimmed
}

function Format-MetraInspectUntrackedAsUnifiedDiff {
    <#
    .SYNOPSIS
        Emit an untracked working-tree file as a git-style add hunk (--- /dev/null).
    .NOTES
        external review packs need unified-diff add shape; prose "UNTRACKED FILE" bodies are hard to read as diffs.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [AllowEmptyString()][AllowNull()][string]$Body = ''
    )

    $normPath = ([string]$Path).Replace('\', '/')
    $raw = if ($null -eq $Body) { '' } else { [string]$Body }

    $contentLines = @()
    $endsWithNewline = $true
    if ($raw.Length -gt 0) {
        $endsWithNewline = $raw.EndsWith("`n")
        # Do not pass a negative Max-substrings to -split (that counts from the end and can keep the whole body as one element).
        $splitParts = [regex]::Split($raw, '\r?\n')
        if ($endsWithNewline -and $splitParts.Count -gt 0 -and [string]$splitParts[-1] -eq '') {
            if ($splitParts.Count -eq 1) {
                $contentLines = @()
            }
            else {
                $contentLines = @($splitParts[0..($splitParts.Count - 2)])
            }
        }
        else {
            $contentLines = @($splitParts)
        }
    }

    # LF-only: matches git unified diffs and keeps (?m)$ anchors reliable for pack tests.
    $nl = "`n"
    $parts = New-Object System.Collections.Generic.List[string]
    [void]$parts.Add("diff --git a/$normPath b/$normPath")
    [void]$parts.Add('new file mode 100644')
    [void]$parts.Add('--- /dev/null')
    [void]$parts.Add("+++ b/$normPath")

    $n = $contentLines.Count
    if ($n -eq 0) {
        [void]$parts.Add('@@ -0,0 +0,0 @@')
    }
    else {
        [void]$parts.Add("@@ -0,0 +1,$n @@")
        foreach ($line in $contentLines) {
            [void]$parts.Add("+$line")
        }
        if (-not $endsWithNewline) {
            [void]$parts.Add('\ No newline at end of file')
        }
    }

    return (($parts -join $nl) + $nl)
}

function Get-MetraInspectUntrackedFiles {
    <#
    .SYNOPSIS
        Reads includable untracked text files for working-tree inspect (cwd must be repo root).
    .NOTES
        Bodies are unified add diffs (--- /dev/null) so code pack review matches staged new-file hunks.
    #>
    [CmdletBinding()]
    param(
        [int]$MaxChars = 40000
    )

    $listed = & git ls-files --others --exclude-standard 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "git ls-files --others failed: $($listed | Out-String)"
    }

    $files = New-Object System.Collections.Generic.List[object]
    foreach ($rawPath in @($listed)) {
        $path = ([string]$rawPath).Trim()
        if ([string]::IsNullOrWhiteSpace($path)) { continue }
        $path = $path.Replace('\', '/')
        if ((Get-MetraInspectFileClass -RelativePath $path) -eq 'skip') { continue }

        $full = Join-Path (Get-Location).Path ($path -replace '/', [System.IO.Path]::DirectorySeparatorChar)
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }

        $body = ''
        try {
            $item = Get-Item -LiteralPath $full -ErrorAction Stop
            $byteCap = $MaxChars * 4
            if ($item.Length -gt $byteCap) {
                $bytes = New-Object byte[] $byteCap
                $stream = [System.IO.File]::OpenRead($full)
                try {
                    $read = $stream.Read($bytes, 0, $byteCap)
                }
                finally {
                    $stream.Dispose()
                }
                $raw = if ($read -gt 0) {
                    [System.Text.Encoding]::UTF8.GetString($bytes, 0, $read)
                }
                else { '' }
            }
            else {
                $raw = Get-Content -LiteralPath $full -Raw -Encoding utf8 -ErrorAction Stop
            }
            if ($null -eq $raw) { $raw = '' }
            if ($raw.Length -gt $MaxChars) {
                $body = $raw.Substring(0, $MaxChars) + "`n...[truncated]..."
            }
            else {
                $body = $raw
            }
        }
        catch {
            # Binary / unreadable - skip rather than poison the inspect set.
            continue
        }

        [void]$files.Add([PSCustomObject]@{
                path    = $path
                content = (Format-MetraInspectUntrackedAsUnifiedDiff -Path $path -Body $body)
            })
    }
    return @($files.ToArray())
}

function Test-MetraInspectWorkingTreeDirty {
    <#
    .SYNOPSIS
        True when porcelain status shows local changes (cwd must be repo root).
    #>
    [CmdletBinding()]
    param()

    $status = & git status --porcelain 2>&1
    if ($LASTEXITCODE -ne 0) {
        throw "git status --porcelain failed: $($status | Out-String)"
    }
    $text = (@($status) | ForEach-Object { [string]$_ } | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }) -join "`n"
    return -not [string]::IsNullOrWhiteSpace($text)
}

function Resolve-MetraInspectProjectContext {
    <#
    .SYNOPSIS
        Resolves project name/path for Inspect. Diff fails closed; plan may be context-limited.
    #>
    [CmdletBinding()]
    param(
        [string]$Name,
        [ValidateSet('diff', 'plan')][string]$Mode = 'diff',
        [string]$Cwd = (Get-Location).Path
    )

    $result = [PSCustomObject]@{
        Ok             = $false
        Project        = $null
        Root           = $null
        ContextLimited = $false
        Warning        = $null
        Error          = $null
    }

    if (-not [string]::IsNullOrWhiteSpace($Name)) {
        $n = $Name.Trim()
        if ($n -ieq 'Metra' -or $n -ieq '_meta' -or $n -ieq '_metra') {
            $orch = Get-MetraOrchestrationProject
            $result.Ok = $true
            $result.Project = [string]$orch.Name
            $result.Root = [string]$orch.Path
            return $result
        }
        $hit = @(Get-MetraProject -Name $n | Where-Object { -not $_.Shadowed }) | Select-Object -First 1
        if (-not $hit) {
            $result.Error = "Unknown project '$n'."
            return $result
        }
        $result.Ok = $true
        $result.Project = [string]$hit.Name
        $result.Root = [string]$hit.Path
        return $result
    }

    $cwdFull = try { [System.IO.Path]::GetFullPath($Cwd) } catch { $null }
    if ($cwdFull) {
        $metraRoot = [System.IO.Path]::GetFullPath((Get-MetraRoot))
        if ($cwdFull.Equals($metraRoot, [System.StringComparison]::OrdinalIgnoreCase) -or
            $cwdFull.StartsWith($metraRoot + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)) {
            $orch = Get-MetraOrchestrationProject
            $result.Ok = $true
            $result.Project = [string]$orch.Name
            $result.Root = [string]$orch.Path
            return $result
        }

        $projects = @(Get-MetraProjects | Where-Object { -not $_.Shadowed -and $_.Path })
        $matches = @(
            foreach ($p in $projects) {
                $pp = [System.IO.Path]::GetFullPath([string]$p.Path)
                if ($cwdFull.Equals($pp, [System.StringComparison]::OrdinalIgnoreCase) -or
                    $cwdFull.StartsWith($pp + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::OrdinalIgnoreCase)) {
                    $p
                }
            }
        )
        if ($matches.Count -eq 1) {
            $result.Ok = $true
            $result.Project = [string]$matches[0].Name
            $result.Root = [string]$matches[0].Path
            return $result
        }
        if ($matches.Count -gt 1) {
            $result.Error = 'Ambiguous project root for cwd. Pass -Name <Project>.'
            return $result
        }
    }

    if ($Mode -eq 'plan') {
        $result.Ok = $true
        $result.ContextLimited = $true
        $result.Warning = 'Project context not resolved; inspecting plan without AGENTS.md / Decisions context.'
        return $result
    }

    $result.Error = 'Could not resolve project root. Pass -Name <Project> or run from a project directory.'
    return $result
}

function Get-MetraInspectPlanRoots {
    [CmdletBinding()]
    param(
        [string]$MetraRoot = (Get-MetraRoot),
        [string]$ProjectRoot
    )

    $roots = New-Object System.Collections.Generic.List[string]
    $userPlans = Join-Path $env:USERPROFILE '.cursor\plans'
    if (Test-Path -LiteralPath $userPlans) { [void]$roots.Add($userPlans) }
    $checkoutPlans = Join-Path $MetraRoot '.cursor\plans'
    if (Test-Path -LiteralPath $checkoutPlans) { [void]$roots.Add($checkoutPlans) }
    # Repo plans/ = index.yaml + authority:repo scars; working bodies live under ~/.cursor/plans.
    foreach ($rel in @('plans', 'docs')) {
        $dir = Join-Path $MetraRoot $rel
        if (Test-Path -LiteralPath $dir) {
            [void]$roots.Add([System.IO.Path]::GetFullPath($dir))
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($ProjectRoot)) {
        foreach ($rel in @('plans', 'docs')) {
            $projectDir = Join-Path $ProjectRoot $rel
            if (Test-Path -LiteralPath $projectDir) {
                $full = [System.IO.Path]::GetFullPath($projectDir)
                if ($roots -notcontains $full) { [void]$roots.Add($full) }
            }
        }
    }
    return @($roots)
}

function Test-MetraInspectPlanPathAllowed {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$MetraRoot = (Get-MetraRoot),
        [string]$ProjectRoot
    )
    $full = [System.IO.Path]::GetFullPath($Path)
    foreach ($planRoot in @(Get-MetraInspectPlanRoots -MetraRoot $MetraRoot -ProjectRoot $ProjectRoot)) {
        if (Test-MetraPathWithinRoot -Path $full -Root $planRoot) { return $true }
    }
    return (Test-MetraInspectPathUnderSiblingProjectDocs -Path $full -MetraRoot $MetraRoot)
}

function Test-MetraInspectPathUnderSiblingProjectDocs {
    <#
    .SYNOPSIS
        True when path is <parent-of-MetraRoot>\<ProjectKey>\(plans|docs)\*.plan.md.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$MetraRoot = (Get-MetraRoot)
    )
    try {
        $full = [System.IO.Path]::GetFullPath($Path)
        $parent = [System.IO.Path]::GetFullPath((Split-Path -Parent $MetraRoot))
        $sep = [string][System.IO.Path]::DirectorySeparatorChar
        if (-not $parent.EndsWith($sep)) { $parent = $parent + $sep }
        if (-not $full.StartsWith($parent, [System.StringComparison]::OrdinalIgnoreCase)) { return $false }
        $rel = $full.Substring($parent.Length)
        $parts = @($rel -split '[\\/]')
        if ($parts.Count -lt 3) { return $false }
        if ($parts[1] -notin @('plans', 'docs')) { return $false }
        if ($parts[0] -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$') { return $false }
        return $full.EndsWith('.plan.md', [System.StringComparison]::OrdinalIgnoreCase)
    }
    catch {
        return $false
    }
}

function Get-MetraInspectRecentPlans {
    <#
    .SYNOPSIS
        Recent *.plan.md under known plan roots (newest first).
    #>
    [CmdletBinding()]
    param(
        [int]$Limit = 10,
        [string]$MetraRoot = (Get-MetraRoot)
    )

    $files = @(
        foreach ($root in @(Get-MetraInspectPlanRoots -MetraRoot $MetraRoot)) {
            Get-ChildItem -LiteralPath $root -Filter '*.plan.md' -File -ErrorAction SilentlyContinue
        }
    )
    return @(
        $files |
            Sort-Object LastWriteTimeUtc -Descending |
            Select-Object -First $Limit |
            ForEach-Object {
                [PSCustomObject]@{
                    Name             = $_.Name
                    Path             = $_.FullName
                    LastWriteTimeUtc = $_.LastWriteTimeUtc
                }
            }
    )
}

function Resolve-MetraInspectPlanPath {
    <#
    .SYNOPSIS
        Resolves plan path from -Latest, fragment, or -Path. Fail closed on conflicts.
    #>
    [CmdletBinding()]
    param(
        [switch]$Latest,
        [string]$Path,
        [string]$Fragment,
        [string]$MetraRoot = (Get-MetraRoot)
    )

    $selectorCount = 0
    if ($Latest) { $selectorCount++ }
    if (-not [string]::IsNullOrWhiteSpace($Path)) { $selectorCount++ }
    if (-not [string]::IsNullOrWhiteSpace($Fragment)) { $selectorCount++ }

    if ($selectorCount -eq 0) {
        return [PSCustomObject]@{
            Ok      = $false
            ListOnly = $true
            Path    = $null
            Error   = $null
            Matches = @(Get-MetraInspectRecentPlans -MetraRoot $MetraRoot)
        }
    }
    if ($selectorCount -gt 1) {
        return [PSCustomObject]@{
            Ok       = $false
            ListOnly = $false
            Path     = $null
            Error    = 'Only one plan selector is allowed: -Latest, filename fragment, or -Path.'
            Matches  = @()
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($Path)) {
        $full = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
            return [PSCustomObject]@{
                Ok       = $false
                ListOnly = $false
                Path     = $null
                Error    = "Plan file not found: $full"
                Matches  = @()
            }
        }
        $fullPath = [System.IO.Path]::GetFullPath($full)
        if (-not $fullPath.EndsWith('.plan.md', [System.StringComparison]::OrdinalIgnoreCase)) {
            return [PSCustomObject]@{
                Ok       = $false
                ListOnly = $false
                Path     = $null
                Error    = "Plan -Path must be a *.plan.md file: $fullPath"
                Matches  = @()
            }
        }
        $allowed = (Test-MetraInspectPlanPathAllowed -Path $fullPath -MetraRoot $MetraRoot)
        if (-not $allowed) {
            return [PSCustomObject]@{
                Ok       = $false
                ListOnly = $false
                Path     = $null
                Error    = "Plan -Path must be under a known plan root (~/.cursor/plans, <metra>/.cursor/plans, <metra>/(plans|docs), or <sibling>/(plans|docs)): $fullPath"
                Matches  = @()
            }
        }
        $mapped = ConvertTo-MetraInspectWorkingPlanPath -Path $fullPath -MetraRoot $MetraRoot
        if (-not [string]::IsNullOrWhiteSpace($mapped)) { $fullPath = $mapped }
        return [PSCustomObject]@{
            Ok       = $true
            ListOnly = $false
            Path     = $fullPath
            Error    = $null
            Matches  = @()
        }
    }

    $all = @(Get-MetraInspectRecentPlans -Limit 200 -MetraRoot $MetraRoot)
    if ($Latest) {
        if ($all.Count -eq 0) {
            return [PSCustomObject]@{
                Ok       = $false
                ListOnly = $false
                Path     = $null
                Error    = 'No *.plan.md files found under known plan roots.'
                Matches  = @()
            }
        }
        $latestPath = [string]$all[0].Path
        $mappedLatest = ConvertTo-MetraInspectWorkingPlanPath -Path $latestPath -MetraRoot $MetraRoot
        if (-not [string]::IsNullOrWhiteSpace($mappedLatest)) { $latestPath = $mappedLatest }
        return [PSCustomObject]@{
            Ok       = $true
            ListOnly = $false
            Path     = $latestPath
            Error    = $null
            Matches  = @($all[0])
        }
    }

    $frag = $Fragment.Trim()
    $indexHits = @(Resolve-MetraInspectPlanPathViaIndex -Fragment $frag -MetraRoot $MetraRoot)
    if ($indexHits.Count -eq 1) {
        return [PSCustomObject]@{
            Ok       = $true
            ListOnly = $false
            Path     = [string]$indexHits[0].Path
            Error    = $null
            Matches  = @($indexHits[0])
        }
    }
    if ($indexHits.Count -gt 1) {
        return [PSCustomObject]@{
            Ok       = $false
            ListOnly = $false
            Path     = $null
            Error    = "Ambiguous plan fragment '$frag' across plan indexes. Pass -Path or a more specific fragment."
            Matches  = $indexHits
        }
    }

    $fragLiteral = [regex]::Escape($frag)
    $hits = @($all | Where-Object { $_.Name -match $fragLiteral })
    if ($hits.Count -eq 0) {
        return [PSCustomObject]@{
            Ok       = $false
            ListOnly = $false
            Path     = $null
            Error    = "No plan filename matched fragment '$frag'."
            Matches  = @()
        }
    }
    if ($hits.Count -gt 1) {
        return [PSCustomObject]@{
            Ok       = $false
            ListOnly = $false
            Path     = $null
            Error    = "Ambiguous plan fragment '$frag'. Pass -Path or a more specific fragment."
            Matches  = $hits
        }
    }
    $hitPath = [string]$hits[0].Path
    $mappedHit = ConvertTo-MetraInspectWorkingPlanPath -Path $hitPath -MetraRoot $MetraRoot
    if (-not [string]::IsNullOrWhiteSpace($mappedHit)) { $hitPath = $mappedHit }
    return [PSCustomObject]@{
        Ok       = $true
        ListOnly = $false
        Path     = $hitPath
        Error    = $null
        Matches  = $hits
    }
}

function Get-MetraInspectProjectKeyFromPlanPath {
    <#
    .SYNOPSIS
        Infer ProjectKey from <parent>\<Project>\(plans|docs)\... under Metra sibling layout.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$MetraRoot = (Get-MetraRoot)
    )
    try {
        $full = [System.IO.Path]::GetFullPath($Path)
        $parent = [System.IO.Path]::GetFullPath((Split-Path -Parent $MetraRoot))
        $sep = [string][System.IO.Path]::DirectorySeparatorChar
        if (-not $parent.EndsWith($sep)) { $parent = $parent + $sep }
        if (-not $full.StartsWith($parent, [System.StringComparison]::OrdinalIgnoreCase)) { return 'Metra' }
        $rel = $full.Substring($parent.Length)
        $parts = @($rel -split '[\\/]')
        $metraLeaf = Split-Path -Leaf $MetraRoot
        if ($parts.Count -ge 2 -and $parts[1] -in @('plans', 'docs')) {
            $candidate = [string]$parts[0]
            if ($candidate -eq $metraLeaf -or $candidate -in @('Metra', '_meta', '_metra')) {
                return 'Metra'
            }
            return $candidate
        }
        if ($parts.Count -ge 1 -and $parts[0] -eq $metraLeaf) { return 'Metra' }
    }
    catch { }
    return 'Metra'
}

function ConvertTo-MetraInspectWorkingPlanPath {
    <#
    .SYNOPSIS
        Soft-map a plans/ scar to Cursor working body via Yarn FormalPlanReadPath when available.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [string]$MetraRoot = (Get-MetraRoot)
    )
    $cmd = Get-Command Resolve-YarnFormalPlanReadPath -ErrorAction SilentlyContinue
    if (-not $cmd) { return $null }
    try {
        $pk = Get-MetraInspectProjectKeyFromPlanPath -Path $Path -MetraRoot $MetraRoot
        $mapped = Resolve-YarnFormalPlanReadPath -FormalPlanPath $Path -ProjectKey $pk -MetraRoot $MetraRoot
        if (-not [string]::IsNullOrWhiteSpace([string]$mapped) -and (Test-Path -LiteralPath $mapped)) {
            return [System.IO.Path]::GetFullPath($mapped)
        }
    }
    catch { }
    return $null
}

function Resolve-MetraInspectPlanPathViaIndex {
    <#
    .SYNOPSIS
        Match fragment against plans/index.yaml stems/leaves; prefer WorkingPath then authority path.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Fragment,
        [string]$MetraRoot = (Get-MetraRoot)
    )
    $readIndex = Get-Command Read-MetraPlanIndex -ErrorAction SilentlyContinue
    $workCmd = Get-Command Resolve-MetraPlanWorkingPath -ErrorAction SilentlyContinue
    $pathCmd = Get-Command Resolve-MetraPlanPath -ErrorAction SilentlyContinue
    if (-not $readIndex -or (-not $workCmd -and -not $pathCmd)) { return @() }

    $frag = $Fragment.Trim()
    $hitList = @()
    $seen = @{}
    $fragEsc = [regex]::Escape($frag)
    foreach ($root in @(Get-MetraInspectPlanRoots -MetraRoot $MetraRoot)) {
        if ((Split-Path -Leaf $root) -ne 'plans') { continue }
        if (-not (Test-Path -LiteralPath (Join-Path $root 'index.yaml'))) { continue }
        $doc = $null
        try { $doc = Read-MetraPlanIndex -PlansDir $root } catch { $doc = $null }
        if ($null -eq $doc) { continue }
        foreach ($entry in @($doc.plans)) {
            $stem = [string]$entry.stem
            $cursorLeaf = [string]$entry.cursorLeaf
            $stemMatch = $false
            $leafMatch = $false
            if (-not [string]::IsNullOrWhiteSpace($stem)) {
                $stemMatch = [regex]::IsMatch($stem, $fragEsc, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
            }
            if (-not [string]::IsNullOrWhiteSpace($cursorLeaf)) {
                $leafMatch = [regex]::IsMatch($cursorLeaf, $fragEsc, [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
            }
            if (-not $stemMatch -and -not $leafMatch) { continue }

            $resolvedPath = $null
            if ($workCmd) {
                try {
                    $w = Resolve-MetraPlanWorkingPath -PlansDir $root -Stem $stem
                    if (($w.status -eq 'Resolved' -or $w.status -eq 'AmbiguousSelected') -and
                        -not [string]::IsNullOrWhiteSpace([string]$w.path)) {
                        $resolvedPath = [string]$w.path
                    }
                }
                catch { }
            }
            if ([string]::IsNullOrWhiteSpace($resolvedPath) -and $pathCmd) {
                try {
                    $p = Resolve-MetraPlanPath -PlansDir $root -Stem $stem
                    if ($p.status -eq 'Resolved' -and -not [string]::IsNullOrWhiteSpace([string]$p.path)) {
                        $resolvedPath = [string]$p.path
                    }
                }
                catch { }
            }
            if ([string]::IsNullOrWhiteSpace($resolvedPath)) { continue }
            $norm = [System.IO.Path]::GetFullPath($resolvedPath).ToLowerInvariant()
            if ($seen.ContainsKey($norm)) { continue }
            $seen[$norm] = $true
            $hitList += [PSCustomObject]@{
                Name = [System.IO.Path]::GetFileName($resolvedPath)
                Path = $resolvedPath
                Stem = $stem
            }
        }
    }
    return @($hitList)
}

function Get-MetraInspectNormalizedRepoPath {
    [CmdletBinding()]
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path)) { return '' }
    $p = ([string]$Path).Replace('\', '/').Trim()
    while ($p.StartsWith('./', [System.StringComparison]::Ordinal)) {
        $p = $p.Substring(2)
    }
    return $p.TrimStart('/')
}

function Get-MetraInspectCommonSuffixSegmentCount {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PathA,
        [Parameter(Mandatory)][string]$PathB
    )

    # @() around the pipeline: a single-segment path (e.g. a root file) yields a scalar string,
    # and .Count on a scalar throws under StrictMode.
    $a = @((Get-MetraInspectNormalizedRepoPath -Path $PathA).Split('/') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $b = @((Get-MetraInspectNormalizedRepoPath -Path $PathB).Split('/') | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $count = 0
    $max = [Math]::Min($a.Count, $b.Count)
    for ($i = 1; $i -le $max; $i++) {
        $segA = $a[$a.Count - $i]
        $segB = $b[$b.Count - $i]
        if (-not [string]::Equals($segA, $segB, [StringComparison]::OrdinalIgnoreCase)) { break }
        $count++
    }
    return $count
}

function Test-MetraInspectDiffFileIsDelete {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$File)

    $content = [string](Get-MetraProp -Object $File -Name 'content' -Default '')
    if ($content -match '(?m)^UNTRACKED FILE:') { return $false }
    if ($content -match '(?m)^deleted file mode ') { return $true }
    if ($content -match '(?m)^--- a/.+\r?\n\+\+\+ /dev/null') { return $true }
    return $false
}

function Test-MetraInspectDiffFileIsAdd {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object]$File)

    $content = [string](Get-MetraProp -Object $File -Name 'content' -Default '')
    if ($content -match '(?m)^UNTRACKED FILE:') { return $true }
    if ($content -match '(?m)^new file mode ') { return $true }
    if ($content -match '(?m)^--- /dev/null\r?\n\+\+\+ b/') { return $true }
    return $false
}

function Merge-MetraInspectRenamePairs {
    <#
    .SYNOPSIS
        Collapses git-rename and deterministic suffix-pair delete+add before file caps.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Files
    )

    $result = New-Object System.Collections.Generic.List[object]
    $collapsedPairs = New-Object System.Collections.Generic.List[object]
    $consumed = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)

    foreach ($f in @($Files)) {
        $path = Get-MetraInspectNormalizedRepoPath -Path ([string](Get-MetraProp -Object $f -Name 'path' -Default ''))
        $pathFromRaw = [string](Get-MetraProp -Object $f -Name 'pathFrom' -Default '')
        $pathFrom = Get-MetraInspectNormalizedRepoPath -Path $pathFromRaw
        if ([string]::IsNullOrWhiteSpace($path)) { continue }
        if (-not [string]::IsNullOrWhiteSpace($pathFrom) -and
            -not [string]::Equals($pathFrom, $path, [StringComparison]::OrdinalIgnoreCase)) {
            $content = [string](Get-MetraProp -Object $f -Name 'content' -Default '')
            if ($content -notmatch '(?m)^DETECTION: git-rename') {
                $content = "RENAMED FROM: $pathFrom`nDETECTION: git-rename`n$content"
            }
            [void]$result.Add([PSCustomObject]@{
                    path         = $path
                    pathFrom     = $pathFrom
                    content      = $content
                    collapseKind = 'git-rename'
                    similarity   = (Get-MetraProp -Object $f -Name 'similarity' -Default $null)
                })
            [void]$consumed.Add($path)
            [void]$collapsedPairs.Add([PSCustomObject]@{ from = $pathFrom; to = $path; kind = 'git-rename' })
        }
    }

    $remaining = @(
        $Files |
            Where-Object {
                $p = Get-MetraInspectNormalizedRepoPath -Path ([string](Get-MetraProp -Object $_ -Name 'path' -Default ''))
                -not [string]::IsNullOrWhiteSpace($p) -and -not $consumed.Contains($p)
            }
    )

    $deletes = @($remaining | Where-Object { Test-MetraInspectDiffFileIsDelete -File $_ })
    $adds = @($remaining | Where-Object { Test-MetraInspectDiffFileIsAdd -File $_ })
    $others = @($remaining | Where-Object {
            -not (Test-MetraInspectDiffFileIsDelete -File $_) -and -not (Test-MetraInspectDiffFileIsAdd -File $_)
        })

    $pairCandidates = @{}
    foreach ($del in @($deletes)) {
        $delPath = Get-MetraInspectNormalizedRepoPath -Path ([string](Get-MetraProp -Object $del -Name 'path' -Default ''))
        $delLeaf = [System.IO.Path]::GetFileName($delPath)
        foreach ($add in @($adds)) {
            $addPath = Get-MetraInspectNormalizedRepoPath -Path ([string](Get-MetraProp -Object $add -Name 'path' -Default ''))
            $addLeaf = [System.IO.Path]::GetFileName($addPath)
            if (-not [string]::Equals($delLeaf, $addLeaf, [StringComparison]::OrdinalIgnoreCase)) { continue }
            if ([string]::Equals($delPath, $addPath, [StringComparison]::OrdinalIgnoreCase)) { continue }
            $suffixCount = Get-MetraInspectCommonSuffixSegmentCount -PathA $delPath -PathB $addPath
            if ($suffixCount -lt 2) { continue }
            if (-not $pairCandidates.ContainsKey($delPath)) {
                $pairCandidates[$delPath] = @()
            }
            $pairCandidates[$delPath] = @($pairCandidates[$delPath]) + @([PSCustomObject]@{
                    delete  = $del
                    add     = $add
                    score   = $suffixCount
                    addPath = $addPath
                })
        }
    }

    $pairedDeletes = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $pairedAdds = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $ambiguousPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $uniquePairByDelete = @{}

    foreach ($delPath in @($pairCandidates.Keys | Sort-Object)) {
        $cands = @($pairCandidates[$delPath])
        if ($cands.Count -eq 0) { continue }
        $maxScore = ($cands | Measure-Object -Property score -Maximum).Maximum
        $best = @($cands | Where-Object { $_.score -eq $maxScore })
        if ($best.Count -ne 1) {
            [void]$ambiguousPaths.Add($delPath)
            foreach ($b in @($best)) {
                [void]$ambiguousPaths.Add([string]$b.addPath)
            }
            continue
        }
        $uniquePairByDelete[$delPath] = [string]$best[0].addPath
    }

    $addToDeletes = @{}
    foreach ($delPath in @($uniquePairByDelete.Keys | Sort-Object)) {
        $addPath = [string]$uniquePairByDelete[$delPath]
        if (-not $addToDeletes.ContainsKey($addPath)) {
            $addToDeletes[$addPath] = New-Object System.Collections.Generic.List[string]
        }
        [void]$addToDeletes[$addPath].Add($delPath)
    }
    foreach ($addPath in @($addToDeletes.Keys | Sort-Object)) {
        if ($addToDeletes[$addPath].Count -gt 1) {
            [void]$ambiguousPaths.Add($addPath)
            foreach ($delPath in @($addToDeletes[$addPath])) {
                [void]$ambiguousPaths.Add($delPath)
                [void]$uniquePairByDelete.Remove($delPath)
            }
        }
    }

    foreach ($delPath in @($uniquePairByDelete.Keys | Sort-Object)) {
        $addPath = [string]$uniquePairByDelete[$delPath]
        if ($ambiguousPaths.Contains($delPath) -or $ambiguousPaths.Contains($addPath)) { continue }
        if ($pairedDeletes.Contains($delPath) -or $pairedAdds.Contains($addPath)) { continue }

        $match = @($pairCandidates[$delPath] | Where-Object { [string]$_.addPath -eq $addPath } | Select-Object -First 1)
        if ($match.Count -eq 0) { continue }
        $match = $match[0]

        $destContent = [string](Get-MetraProp -Object $match.add -Name 'content' -Default '')
        if ($destContent -match '(?m)^UNTRACKED FILE: [^\r\n]+\r?\n(?:[^\r\n]*\r?\n)?') {
            $destContent = ($destContent -replace '(?ms)^UNTRACKED FILE: [^\r\n]+\r?\n(?:[^\r\n]*\r?\n)?', '')
        }
        if ($destContent -notmatch '(?m)^DETECTION: suffix-pair') {
            $destContent = "PAIRED FROM: $delPath`nDETECTION: suffix-pair`n$destContent"
        }

        [void]$result.Add([PSCustomObject]@{
                path         = $addPath
                pathFrom     = $delPath
                content      = $destContent
                collapseKind = 'suffix-pair'
            })
        [void]$pairedDeletes.Add($delPath)
        [void]$pairedAdds.Add($addPath)
        [void]$collapsedPairs.Add([PSCustomObject]@{ from = $delPath; to = $addPath; kind = 'suffix-pair' })
    }

    foreach ($f in @($remaining)) {
        $p = Get-MetraInspectNormalizedRepoPath -Path ([string](Get-MetraProp -Object $f -Name 'path' -Default ''))
        if ($pairedDeletes.Contains($p) -or $pairedAdds.Contains($p)) { continue }
        $pathFromRaw = [string](Get-MetraProp -Object $f -Name 'pathFrom' -Default '')
        $pathFromNorm = if ([string]::IsNullOrWhiteSpace($pathFromRaw)) { $null } else { Get-MetraInspectNormalizedRepoPath -Path $pathFromRaw }
        [void]$result.Add([PSCustomObject]@{
                path         = $p
                pathFrom     = $pathFromNorm
                content      = [string](Get-MetraProp -Object $f -Name 'content' -Default '')
                collapseKind = (Get-MetraProp -Object $f -Name 'collapseKind' -Default $null)
            })
    }

    return [PSCustomObject]@{
        Files              = @($result.ToArray())
        CollapsedPairCount = $collapsedPairs.Count
        CollapsedPairs     = @($collapsedPairs.ToArray())
    }
}

function Get-MetraInspectPayloadBand {
    [CmdletBinding()]
    param([Parameter(Mandatory)][int]$EstimatedTotalChars)

    if ($EstimatedTotalChars -lt 30000) { return 'GREEN' }
    if ($EstimatedTotalChars -le 60000) { return 'WARN' }
    return 'PRUNE'
}

function Get-MetraInspectAssessTimeoutSec {
    <#
    .SYNOPSIS
        Client TimeoutSec for Inspect assess by payload band (GREEN 300s; WARN/PRUNE 900s).
        Optional override: METRA_INSPECT_ASSESS_TIMEOUT_SEC (30-900).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][int]$EstimatedPromptChars)

    $overrideRaw = [string]$env:METRA_INSPECT_ASSESS_TIMEOUT_SEC
    if ($overrideRaw -match '^\d+$') {
        $override = [int]$overrideRaw
        return [Math]::Min(900, [Math]::Max(30, $override))
    }

    $band = Get-MetraInspectPayloadBand -EstimatedTotalChars $EstimatedPromptChars
    if ($band -eq 'GREEN') { return 300 }
    return 900
}

function Test-MetraInspectPathInKeepSet {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$File,
        [AllowEmptyCollection()][string[]]$KeepPaths
    )

    if (@($KeepPaths).Count -eq 0) { return $true }
    $keep = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($k in @($KeepPaths)) {
        $nk = Get-MetraInspectNormalizedRepoPath -Path ([string]$k)
        if (-not [string]::IsNullOrWhiteSpace($nk)) { [void]$keep.Add($nk) }
    }
    $path = Get-MetraInspectNormalizedRepoPath -Path ([string](Get-MetraProp -Object $File -Name 'path' -Default ''))
    $pathFrom = Get-MetraInspectNormalizedRepoPath -Path ([string](Get-MetraProp -Object $File -Name 'pathFrom' -Default ''))
    if ($keep.Contains($path)) { return $true }
    if (-not [string]::IsNullOrWhiteSpace($pathFrom) -and $keep.Contains($pathFrom)) { return $true }
    return $false
}

function Measure-MetraInspectDiffPayloadParts {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Reduced,
        [int]$AgentsChars = 0,
        [int]$RubricChars = 2200
    )

    $bodyChars = 0
    $sidecarChars = 0
    $withBodies = 0
    foreach ($rf in @($(Get-MetraProp -Object $Reduced -Name 'Files' -Default @()))) {
        $path = [string]$rf.path
        $content = [string]$rf.content
        if ($path -match '^\(') {
            $sidecarChars += $content.Length
            continue
        }
        $withBodies++
        $bodyChars += ("### $path [$($rf.class)]`n$content").Length + 2
    }

    $manifestChars = $RubricChars + [int]$AgentsChars
    $estimatedPayloadChars = $bodyChars + $sidecarChars
    $estimatedTotalChars = $manifestChars + $estimatedPayloadChars

    return [PSCustomObject]@{
        bodyChars             = $bodyChars
        manifestChars         = $manifestChars
        sidecarChars          = $sidecarChars
        estimatedPayloadChars = $estimatedPayloadChars
        estimatedTotalChars   = $estimatedTotalChars
        reducedFilesWithBodies = $withBodies
        band                  = (Get-MetraInspectPayloadBand -EstimatedTotalChars $estimatedTotalChars)
    }
}

function Measure-MetraInspectDiffPayload {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [string]$Base,
        [AllowEmptyCollection()][string[]]$KeepPaths = @(),
        [int]$MaxFiles = 24,
        [int]$MaxBytesPerFile = 24000,
        [switch]$IncludeAgentsEstimate,
        [string]$SlotKey
    )

    $diff = Get-MetraInspectGitDiffFiles -Root $Root -Base $Base
    if ($diff.Empty) {
        throw 'Nothing to inspect (no tracked diffs and no includable untracked files).'
    }

    $rawCount = @($diff.Files).Count
    $merged = Merge-MetraInspectRenamePairs -Files @($diff.Files)
    $afterCollapse = @($merged.Files).Count

    $uncollapsedParams = @{
        Files           = @($diff.Files)
        MaxFiles        = $MaxFiles
        MaxBytesPerFile = $MaxBytesPerFile
        SkipCollapse    = $true
    }
    if (@($KeepPaths).Count -gt 0) { $uncollapsedParams.KeepPaths = @($KeepPaths) }
    $uncollapsedReduced = Reduce-MetraInspectDiffFiles @uncollapsedParams
    $uncollapsedParts = Measure-MetraInspectDiffPayloadParts -Reduced $uncollapsedReduced

    $reduceParams = @{
        Files            = @($merged.Files)
        MaxFiles         = $MaxFiles
        MaxBytesPerFile  = $MaxBytesPerFile
        SkipCollapse     = $true
    }
    if (@($KeepPaths).Count -gt 0) { $reduceParams.KeepPaths = @($KeepPaths) }
    $reduced = Reduce-MetraInspectDiffFiles @reduceParams

    $agentsChars = 0
    if ($IncludeAgentsEstimate) {
        try {
            $agents = Get-MetraInspectAgentsText -Root $Root
            if ($agents) { $agentsChars = $agents.Length }
        }
        catch { $agentsChars = 0 }
    }

    $parts = Measure-MetraInspectDiffPayloadParts -Reduced $reduced -AgentsChars $agentsChars

    $priorPackBytes = $null
    $sk = if ([string]::IsNullOrWhiteSpace($SlotKey)) { 'default' } else { $SlotKey }
    $packPath = Resolve-MetraInspectPackPathForRead -SlotKey $sk -Mode 'diff'
    if (Test-Path -LiteralPath $packPath) {
        try { $priorPackBytes = (Get-Item -LiteralPath $packPath).Length } catch { $priorPackBytes = $null }
    }

    return [PSCustomObject]@{
        rawFileCount           = $rawCount
        collapsedPairCount     = [int]$merged.CollapsedPairCount
        filesAfterCollapse     = $afterCollapse
        reducedFilesWithBodies = [int]$parts.reducedFilesWithBodies
        bodyChars              = [int]$parts.bodyChars
        manifestChars          = [int]$parts.manifestChars
        sidecarChars           = [int]$parts.sidecarChars
        estimatedTotalChars    = [int]$parts.estimatedTotalChars
        uncollapsedPayloadChars = [int]$uncollapsedParts.estimatedPayloadChars
        estimatedPayloadChars  = [int]$parts.estimatedPayloadChars
        collapseSavingsChars   = [int]$uncollapsedParts.estimatedPayloadChars - [int]$parts.estimatedPayloadChars
        band                   = [string]$parts.band
        priorPackBytes         = $priorPackBytes
        priorPackPath          = $(if ($priorPackBytes) { $packPath } else { $null })
        reduced                = $reduced
        merged                 = $merged
        diff                   = $diff
    }
}

function Show-MetraInspectBudgetConsole {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Budget
    )

    Write-Host ("Raw files:                 {0}" -f [int]$Budget.rawFileCount)
    Write-Host ("Collapsed pairs:           {0}" -f [int]$Budget.collapsedPairCount)
    Write-Host ("Files after collapse:      {0}" -f [int]$Budget.filesAfterCollapse)
    Write-Host ("Reduced files with bodies: {0}" -f [int]$Budget.reducedFilesWithBodies)
    Write-Host ("Uncollapsed payload:       {0} chars" -f [int]$Budget.uncollapsedPayloadChars)
    Write-Host ("Estimated payload:         {0} chars" -f [int]$Budget.estimatedPayloadChars)
    Write-Host ("Body / manifest / sidecar: {0} / {1} / {2} chars" -f [int]$Budget.bodyChars, [int]$Budget.manifestChars, [int]$Budget.sidecarChars)
    Write-Host ("Estimated total:           {0} chars" -f [int]$Budget.estimatedTotalChars)
    Write-Host ("Savings from collapse:     {0} chars" -f [int]$Budget.collapseSavingsChars)
    Write-Host ("Band:                      {0}" -f [string]$Budget.band)
    if ($null -ne $Budget.priorPackBytes) {
        $kb = [math]::Round([double]$Budget.priorPackBytes / 1024, 1)
        Write-Host ("Prior pack:                {0} KB (artifact size, not this prompt)" -f $kb)
    }
    else {
        Write-Host 'Prior pack:                (none)'
    }
}

function Invoke-MetraInspectBudget {
    [CmdletBinding()]
    param(
        [string]$Name,
        [string]$Base
    )

    $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode diff
    if (-not $ctx.Ok) { throw $ctx.Error }

    $budget = Measure-MetraInspectDiffPayload -Root $ctx.Root -Base $Base -IncludeAgentsEstimate -SlotKey ([string]$ctx.Project)
    Show-MetraInspectBudgetConsole -Budget $budget
    $budget | Add-Member -NotePropertyName project -NotePropertyValue ([string]$ctx.Project) -Force
    $budget | Add-Member -NotePropertyName root -NotePropertyValue ([string]$ctx.Root) -Force
    return $budget
}

function Get-MetraInspectOmittedTailSymbols {
    <#
    .SYNOPSIS
        Cheap unverified symbol names from omitted text after a truncate point.
    .NOTES
        Annotation only - never feed fidelity counts.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$OmittedTail,
        [int]$MaxNames = 12
    )

    if ([string]::IsNullOrWhiteSpace($OmittedTail) -or $MaxNames -le 0) {
        return @()
    }

    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $names = New-Object System.Collections.Generic.List[string]
    $patterns = @(
        '(?m)^\s*(?:async\s+)?def\s+([A-Za-z_][\w]*)',
        '(?m)^\s*(?:function|filter|Filter)\s+([A-Za-z_][\w-]*)',
        '(?m)^\s*(?:export\s+)?(?:async\s+)?function\s+([A-Za-z_][\w]*)'
    )
    foreach ($pat in $patterns) {
        foreach ($m in [regex]::Matches($OmittedTail, $pat)) {
            $n = [string]$m.Groups[1].Value
            if ([string]::IsNullOrWhiteSpace($n)) { continue }
            if ($seen.Add($n)) {
                [void]$names.Add($n)
                if ($names.Count -ge $MaxNames) {
                    return @($names.ToArray())
                }
            }
        }
    }
    return @($names.ToArray())
}

function New-MetraInspectTruncateMarker {
    <#
    .SYNOPSIS
        Visibility marker for per-file truncation (chars, omitted lines, optional unverified symbols).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$OriginalContent,
        [Parameter(Mandatory)][int]$VisibleChars
    )

    if ($VisibleChars -lt 0) { $VisibleChars = 0 }
    if ($VisibleChars -gt $OriginalContent.Length) { $VisibleChars = $OriginalContent.Length }

    $omitted = ''
    if ($VisibleChars -lt $OriginalContent.Length) {
        $omitted = $OriginalContent.Substring($VisibleChars)
    }
    $omittedLines = 0
    if ($omitted.Length -gt 0) {
        $omittedLines = @($omitted -split "`r?`n").Count
    }

    $lines = New-Object System.Collections.Generic.List[string]
    [void]$lines.Add(("[truncated: visible {0}/{1} chars; ~{2} lines omitted]" -f $VisibleChars, $OriginalContent.Length, $omittedLines))
    [void]$lines.Add('[do not assume remaining implementation]')

    $symbols = @(Get-MetraInspectOmittedTailSymbols -OmittedTail $omitted -MaxNames 12)
    if ($symbols.Count -gt 0) {
        [void]$lines.Add(('[symbols after truncate (unverified): {0}]' -f ($symbols -join ', ')))
    }

    return ($lines -join "`n")
}

function Reduce-MetraInspectDiffFiles {
    <#
    .SYNOPSIS
        Classifies and caps changed files for the inspect prompt.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Files,
        [int]$MaxFiles = 24,
        [int]$MaxBytesPerFile = 24000,
        [switch]$IncludeDocs,
        [switch]$SkipCollapse,
        [AllowEmptyCollection()][string[]]$KeepPaths = @(),
        # Paths that must win the MaxFiles contest (pin before class/path order). Scar: Wayside
        # permission-outreach code pack (2026-11-06) - 93 catalog JSON entries filled config slots
        # before plan bites and outreach-settings (docs/config control plane).
        [AllowEmptyCollection()][string[]]$ForceInclude = @()
    )

    $sourceFiles = @($Files)
    $collapsedPairCount = 0
    if (-not $SkipCollapse) {
        $merge = Merge-MetraInspectRenamePairs -Files @($Files)
        $sourceFiles = @($merge.Files)
        $collapsedPairCount = [int]$merge.CollapsedPairCount
    }

    $useKeepFilter = @($KeepPaths).Count -gt 0
    $outsideTouch = New-Object System.Collections.Generic.List[string]

    $forceSet = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $forceOrder = New-Object System.Collections.Generic.List[string]
    foreach ($fp in @($ForceInclude)) {
        $nk = Get-MetraInspectNormalizedRepoPath -Path ([string]$fp)
        if ([string]::IsNullOrWhiteSpace($nk)) { continue }
        if ($forceSet.Add($nk)) { [void]$forceOrder.Add($nk) }
    }

    $ordered = @(
        $sourceFiles |
            ForEach-Object {
                $cls = Get-MetraInspectFileClass -RelativePath ([string](Get-MetraProp -Object $_ -Name 'path' -Default ''))
                $normPath = Get-MetraInspectNormalizedRepoPath -Path ([string](Get-MetraProp -Object $_ -Name 'path' -Default ''))
                $normFrom = Get-MetraInspectNormalizedRepoPath -Path ([string](Get-MetraProp -Object $_ -Name 'pathFrom' -Default ''))
                if ($useKeepFilter -and -not (Test-MetraInspectPathInKeepSet -File $_ -KeepPaths $KeepPaths)) {
                    $line = $normPath
                    if (-not [string]::IsNullOrWhiteSpace($normFrom)) { $line = "$line (from $normFrom)" }
                    [void]$outsideTouch.Add($line)
                    return $null
                }
                [PSCustomObject]@{
                    path         = $normPath
                    pathFrom     = $(if ($normFrom) { $normFrom } else { $null })
                    content      = [string](Get-MetraProp -Object $_ -Name 'content' -Default '')
                    class        = $cls
                    collapseKind = (Get-MetraProp -Object $_ -Name 'collapseKind' -Default $null)
                }
            } |
            Where-Object { $null -ne $_ }
    )

    $skipped = @($ordered | Where-Object { $_.class -eq 'skip' })
    $nonSkip = @($ordered | Where-Object { $_.class -ne 'skip' })
    $kept = New-Object System.Collections.Generic.List[object]
    # ForceInclude pins first (operator / external-review control-plane), then code / config / docs;
    # generated corpora fill leftover MaxFiles slots only (sampled by path).
    if ($forceOrder.Count -gt 0) {
        $byPath = @{}
        foreach ($item in $nonSkip) {
            $byPath[[string]$item.path] = $item
        }
        foreach ($fp in $forceOrder) {
            if ($byPath.ContainsKey($fp)) {
                [void]$kept.Add($byPath[$fp])
            }
        }
    }
    foreach ($cls in @('code', 'config', 'docs', 'generated')) {
        foreach ($item in @($nonSkip | Where-Object { $_.class -eq $cls } | Sort-Object path)) {
            if ($forceSet.Contains([string]$item.path)) { continue }
            [void]$kept.Add($item)
        }
    }
    foreach ($item in @($nonSkip | Where-Object { $_.class -notin @('code', 'config', 'docs', 'generated') } | Sort-Object path)) {
        if ($forceSet.Contains([string]$item.path)) { continue }
        [void]$kept.Add($item)
    }

    $reduced = New-Object System.Collections.Generic.List[object]
    $docsCollapsed = New-Object System.Collections.Generic.List[string]
    $omittedByFileCap = New-Object System.Collections.Generic.List[string]
    $atFileCap = $false
    foreach ($f in $kept) {
        if ($f.class -eq 'docs' -and -not $IncludeDocs) {
            [void]$docsCollapsed.Add([string]$f.path)
            continue
        }
        if ($reduced.Count -ge $MaxFiles) {
            $atFileCap = $true
        }
        if ($atFileCap) {
            [void]$omittedByFileCap.Add([string]$f.path)
            continue
        }
        $content = [string]$f.content
        $originalChars = $content.Length
        $fileTruncated = $false
        $visibleChars = $originalChars
        if ($content.Length -gt $MaxBytesPerFile) {
            $visibleChars = $MaxBytesPerFile
            $marker = New-MetraInspectTruncateMarker -OriginalContent $content -VisibleChars $MaxBytesPerFile
            $content = $content.Substring(0, $MaxBytesPerFile) + "`n" + $marker
            $fileTruncated = $true
        }
        [void]$reduced.Add([PSCustomObject]@{
                path          = [string]$f.path
                pathFrom      = $(if ($f.pathFrom) { [string]$f.pathFrom } else { $null })
                content       = $content
                class         = [string]$f.class
                truncated     = $fileTruncated
                originalChars = $originalChars
                visibleChars  = $visibleChars
            })
    }

    # If only docs changed, include one collapsed summary entry.
    if ($reduced.Count -eq 0 -and $docsCollapsed.Count -gt 0) {
        [void]$reduced.Add([PSCustomObject]@{
                path          = '(docs)'
                content       = "Documentation-only changes:`n- " + ($docsCollapsed -join "`n- ")
                class         = 'docs'
                truncated     = $false
                originalChars = 0
                visibleChars  = 0
            })
    }
    # docs-collapsed is an intentional sidecar; MaxFiles applies to primary files only.
    elseif ($docsCollapsed.Count -gt 0) {
        [void]$reduced.Add([PSCustomObject]@{
                path          = '(docs-collapsed)'
                content       = "Collapsed docs paths:`n- " + ($docsCollapsed -join "`n- ")
                class         = 'docs'
                truncated     = $false
                originalChars = 0
                visibleChars  = 0
            })
    }

    if ($outsideTouch.Count -gt 0) {
        [void]$reduced.Add([PSCustomObject]@{
                path          = '(outside-touch-set)'
                content       = ("Outside touch set (names only; no bodies attached):`n- " + ($outsideTouch -join "`n- "))
                class         = 'docs'
                truncated     = $false
                originalChars = 0
                visibleChars  = 0
            })
    }

    $truncatedAny = $false
    foreach ($rf in $reduced) {
        if ([bool](Get-MetraProp -Object $rf -Name 'truncated' -Default $false)) { $truncatedAny = $true; break }
    }

    return [PSCustomObject]@{
        Files              = @($reduced.ToArray())
        FileCount          = @($Files).Count
        ReducedFileCount   = $reduced.Count
        SkippedFileCount   = @($skipped).Count
        SkippedPaths       = @(@($skipped) | ForEach-Object { [string]$_.path })
        DocsCollapsed      = @($docsCollapsed.ToArray())
        Truncated          = $truncatedAny
        OmittedByFileCap   = @($omittedByFileCap.ToArray())
        CollapsedPairCount = $collapsedPairCount
    }
}

function Get-MetraInspectGitDiffFiles {
    <#
    .SYNOPSIS
        Collects inspectable file contents from git. Working-tree mode includes untracked text;
        -Base mode is three-dot Base...HEAD only (local dirty tree excluded, with warning).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [string]$Base
    )

    if (-not (Test-Path -LiteralPath (Join-Path $Root '.git'))) {
        throw "Not a git repository: $Root"
    }

    $hasBase = -not [string]::IsNullOrWhiteSpace($Base)
    $resolvedBase = $null
    if ($hasBase) {
        $resolvedBase = Resolve-MetraInspectGitBase -Root $Root -Base $Base
    }

    Push-Location -LiteralPath $Root
    try {
        $workingTreeDirty = $false
        $warning = $null
        $untrackedCount = 0
        $baseMode = if ($hasBase) { 'range' } else { 'working-tree' }

        if ($hasBase) {
            $workingTreeDirty = Test-MetraInspectWorkingTreeDirty
            if ($workingTreeDirty) {
                $warning = '-Base inspects committed range Base...HEAD only; local staged/unstaged/untracked edits are excluded.'
            }
            $rawDiff = & git --no-pager diff -M "$resolvedBase...HEAD" -- 2>&1
            if ($LASTEXITCODE -ne 0) {
                throw "git diff failed: $($rawDiff | Out-String)"
            }
            $diffText = (@($rawDiff) | ForEach-Object { [string]$_ }) -join "`n"
        }
        else {
            $unstaged = & git --no-pager diff -M -- 2>&1
            if ($LASTEXITCODE -ne 0) { throw "git diff failed: $($unstaged | Out-String)" }
            $staged = & git --no-pager diff --cached -M -- 2>&1
            if ($LASTEXITCODE -ne 0) { throw "git diff --cached failed: $($staged | Out-String)" }
            $parts = New-Object System.Collections.Generic.List[string]
            foreach ($x in @($unstaged)) { [void]$parts.Add([string]$x) }
            foreach ($x in @($staged)) { [void]$parts.Add([string]$x) }
            $diffText = ($parts.ToArray() -join "`n").Trim()
        }

        $files = New-Object System.Collections.Generic.List[object]
        $seen = @{}
        if (-not [string]::IsNullOrWhiteSpace($diffText)) {
            $currentPath = $null
            $currentPathFrom = $null
            $buf = New-Object System.Text.StringBuilder
            foreach ($line in ($diffText -split "`r?`n")) {
                if ($line -match '^diff --git a/(.+?) b/(.+)$') {
                    if ($currentPath) {
                        [void]$files.Add([PSCustomObject]@{
                                path     = $currentPath
                                pathFrom = $currentPathFrom
                                content  = $buf.ToString()
                            })
                        $seen[$currentPath] = $true
                    }
                    $currentPathFrom = [string]$Matches[1]
                    $currentPath = [string]$Matches[2]
                    if ([string]::Equals($currentPathFrom, $currentPath, [StringComparison]::OrdinalIgnoreCase)) {
                        $currentPathFrom = $null
                    }
                    $buf = New-Object System.Text.StringBuilder
                }
                if ($null -ne $currentPath) {
                    [void]$buf.AppendLine($line)
                }
            }
            if ($currentPath) {
                [void]$files.Add([PSCustomObject]@{
                        path     = $currentPath
                        pathFrom = $currentPathFrom
                        content  = $buf.ToString()
                    })
                $seen[$currentPath] = $true
            }
        }

        if (-not $hasBase) {
            $untracked = @(Get-MetraInspectUntrackedFiles)
            $untrackedCount = $untracked.Count
            foreach ($uf in $untracked) {
                $p = [string]$uf.path
                if ($seen.ContainsKey($p)) { continue }
                [void]$files.Add($uf)
                $seen[$p] = $true
            }
        }

        $head = [string](& git rev-parse HEAD 2>$null)
        return [PSCustomObject]@{
            Empty            = ($files.Count -eq 0)
            Files            = @($files.ToArray())
            GitHead          = $head
            RawDiff          = [string]$diffText
            UntrackedCount   = [int]$untrackedCount
            WorkingTreeDirty = [bool]$workingTreeDirty
            Warning          = $warning
            BaseMode         = $baseMode
            Base             = $(if ($resolvedBase) { $resolvedBase } else { '' })
        }
    }
    finally {
        Pop-Location
    }
}

function Resolve-MetraInspectAgentsPlaybookIndexRelativePath {
    <#
    .SYNOPSIS
        Canonicalize and contain a stub-table playbook link under docs/playbooks (fail closed on .. or escape).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RawPath
    )

    if ([string]::IsNullOrWhiteSpace($RawPath)) { return $null }
    $rel = ($RawPath -replace '\\', '/').Trim().TrimStart('/')
    if ($rel -match '^[A-Za-z]:') { return $null }

    $stack = New-Object System.Collections.Generic.List[string]
    foreach ($part in @($rel.Split('/'))) {
        if ([string]::IsNullOrWhiteSpace($part) -or $part -eq '.') { continue }
        if ($part -eq '..') { return $null }
        [void]$stack.Add($part)
    }

    $normalized = ($stack -join '/')
    if ($normalized -notlike 'docs/playbooks/*') { return $null }
    if ($normalized -notlike '*.md') { return $null }
    return $normalized
}

function Get-MetraInspectAgentsPlaybookIndexPathsFromStub {
    <#
    .SYNOPSIS
        Parses ## On-demand playbooks table links from a stub AGENTS.md (A2 Phase 4 consumer).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$StubText
    )

    if ([string]::IsNullOrWhiteSpace($StubText)) { return @() }

    $lines = $StubText -split "`r?`n"
    $inSection = $false
    $paths = New-Object System.Collections.Generic.List[string]

    foreach ($line in @($lines)) {
        if ($line -match '^\s*##\s+On-demand playbooks\s*$') {
            $inSection = $true
            continue
        }
        if ($inSection -and $line -match '^\s*##\s+') { break }
        if (-not $inSection) { continue }

        foreach ($m in [regex]::Matches($line, '\[[^\]]*\]\(([^)]+)\)')) {
            $normalized = Resolve-MetraInspectAgentsPlaybookIndexRelativePath -RawPath $m.Groups[1].Value
            if ([string]::IsNullOrWhiteSpace($normalized)) { continue }
            if (-not $paths.Contains($normalized)) {
                [void]$paths.Add($normalized)
            }
        }
    }

    return @($paths | Sort-Object)
}

function Get-MetraInspectAgentsText {
    <#
    .SYNOPSIS
        Stub AGENTS.md for Inspect prompts (README fallback when AGENTS missing). A2 Phase 4: playbook cabinet bodies are never attached; index paths are listed when present.
    #>
    [CmdletBinding()]
    param(
        [string]$Root
    )

    if ([string]::IsNullOrWhiteSpace($Root)) { return $null }
    $raw = $null
    $source = $null
    $maxLen = 12000
    $agents = Join-Path $Root 'AGENTS.md'
    if (Test-Path -LiteralPath $agents) {
        $raw = Get-Content -LiteralPath $agents -Raw -ErrorAction Stop
        $source = 'AGENTS.md'
    }
    else {
        $readme = Join-Path $Root 'README.md'
        if (Test-Path -LiteralPath $readme) {
            $raw = Get-Content -LiteralPath $readme -Raw -ErrorAction Stop
            $source = 'README.md'
            $maxLen = 8000
        }
    }
    if ($null -eq $raw) { return $null }

    $scrub = Invoke-MetraAskSecretsScrubText -Text $raw
    if ($scrub.Refuse) {
        throw ("$source refused by secrets scrub: {0}" -f $scrub.Reason)
    }
    $text = [string]$scrub.Text

    if ($source -eq 'AGENTS.md') {
        $playbookPaths = @(Get-MetraInspectAgentsPlaybookIndexPathsFromStub -StubText $text)
        if ($playbookPaths.Count -gt 0) {
            $indexLines = New-Object System.Collections.Generic.List[string]
            [void]$indexLines.Add('')
            [void]$indexLines.Add('---')
            [void]$indexLines.Add('A2 on-demand playbook paths (index only; cabinet bodies not attached to Inspect):')
            foreach ($rel in $playbookPaths) {
                [void]$indexLines.Add("- $rel")
            }
            $text = $text + ($indexLines -join "`n")
        }
    }

    if ($text.Length -gt $maxLen) {
        return $text.Substring(0, $maxLen) + "`n...[truncated]..."
    }
    return $text
}

function ConvertTo-MetraInspectScrubbedDiffParts {
    <#
    .SYNOPSIS
        Scrubs reduced diff file contents. Fail closed on Refuse.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Files
    )

    $scrubbed = New-Object System.Collections.Generic.List[object]
    foreach ($rf in @($Files)) {
        $scrub = Invoke-MetraAskSecretsScrubText -Text ([string](Get-MetraProp -Object $rf -Name 'content' -Default ''))
        $path = [string](Get-MetraProp -Object $rf -Name 'path' -Default '')
        if ($scrub.Refuse) {
            throw ("Diff content refused by secrets scrub ($path): {0}" -f $scrub.Reason)
        }
        [void]$scrubbed.Add([PSCustomObject]@{
                path          = $path
                pathFrom      = [string](Get-MetraProp -Object $rf -Name 'pathFrom' -Default '')
                content       = [string]$scrub.Text
                class         = [string](Get-MetraProp -Object $rf -Name 'class' -Default '')
                truncated     = [bool](Get-MetraProp -Object $rf -Name 'truncated' -Default $false)
                originalChars = [int](Get-MetraProp -Object $rf -Name 'originalChars' -Default 0)
                visibleChars  = [int](Get-MetraProp -Object $rf -Name 'visibleChars' -Default 0)
            })
    }
    return @($scrubbed.ToArray())
}

function Get-MetraInspectScrubbedPlanText {
    <#
    .SYNOPSIS
        Reads a plan file, scrubs secrets, optionally truncates. Fail closed on Refuse.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Path,
        [int]$MaxBytes = 60000
    )

    $raw = Get-Content -LiteralPath $Path -Raw -Encoding utf8 -ErrorAction Stop
    $scrub = Invoke-MetraAskSecretsScrubText -Text $raw
    if ($scrub.Refuse) {
        throw ("Plan content refused by secrets scrub: {0}" -f $scrub.Reason)
    }
    $text = [string]$scrub.Text
    $truncated = $false
    if ($text.Length -gt $MaxBytes) {
        $text = $text.Substring(0, $MaxBytes) + "`n...[truncated]..."
        $truncated = $true
    }
    return [PSCustomObject]@{
        Text      = $text
        Truncated = $truncated
    }
}

function Get-MetraInspectJsonTextCandidate {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Message
    )

    $text = $Message.Trim()
    if ([string]::IsNullOrWhiteSpace($text)) { return $text }

    if ($text -match '(?s)```(?:json)?\s*\r?\n(.+?)\r?\n```') {
        return $Matches[1].Trim()
    }

    if ($text.StartsWith('```')) {
        $lines = @($text -split "`r?`n")
        if ($lines.Count -ge 3) {
            $end = $lines.Count - 1
            while ($end -gt 0 -and $lines[$end].Trim() -ne '```') { $end-- }
            if ($end -gt 1) {
                return ($lines[1..($end - 1)] -join "`n").Trim()
            }
        }
    }

    if ($text -notmatch '^\s*[\[\{]') {
        $startObj = $text.IndexOf('{')
        $startArr = $text.IndexOf('[')
        $start = -1
        if ($startObj -ge 0 -and $startArr -ge 0) { $start = [Math]::Min($startObj, $startArr) }
        elseif ($startObj -ge 0) { $start = $startObj }
        elseif ($startArr -ge 0) { $start = $startArr }
        if ($start -gt 0) {
            $text = $text.Substring($start).Trim()
            $lastObj = $text.LastIndexOf('}')
            $lastArr = $text.LastIndexOf(']')
            $last = [Math]::Max($lastObj, $lastArr)
            if ($last -ge 0 -and $last -lt ($text.Length - 1)) {
                $text = $text.Substring(0, $last + 1)
            }
        }
    }

    return $text
}

function Get-MetraInspectJsonPropertyNames {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]$Parsed
    )

    if ($null -eq $Parsed) { return @() }
    if ($Parsed -is [hashtable] -or $Parsed -is [System.Collections.IDictionary]) {
        return @($Parsed.Keys | ForEach-Object { [string]$_ })
    }
    if ($null -ne $Parsed.PSObject) {
        return @($Parsed.PSObject.Properties.Name | ForEach-Object { [string]$_ })
    }
    return @()
}

function Test-MetraInspectWrongFindingsShape {
    <#
    .SYNOPSIS
        True when JSON parsed but looks like a plan summary or other non-findings object.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]$Parsed
    )

    $names = @(Get-MetraInspectJsonPropertyNames -Parsed $Parsed)
    if ($names.Count -eq 0) { return $false }
    if ($names -contains 'findings') { return $false }

    $wrongKeys = @(
        'overview', 'implementation_steps', 'implementationSteps', 'steps', 'plan', 'summary',
        'title', 'description', 'sections', 'tasks', 'recommendations', 'phases', 'milestones'
    )
    foreach ($n in $names) {
        if ($wrongKeys -contains $n) { return $true }
    }

    $severity = [string](Get-MetraProp -Object $Parsed -Name 'severity' -Default '')
    if ($names.Count -ge 2 -and [string]::IsNullOrWhiteSpace($severity)) {
        return $true
    }

    return $false
}

function ConvertTo-MetraInspectFindings {
    <#
    .SYNOPSIS
        Parses model message into a findings array. Fail closed on non-JSON.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Message
    )

    $text = Get-MetraInspectJsonTextCandidate -Message $Message

    # Prefer array; also accept { "findings": [...] }
    try {
        $parsed = $text | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        return [PSCustomObject]@{
            Ok       = $false
            Findings = @()
            Error    = 'Model output was not valid JSON.'
            ShapeMismatch = $false
            Excerpt  = if ($Message.Length -gt 500) { $Message.Substring(0, 500) + '...' } else { $Message }
        }
    }

    $arr = $null
    if ($null -eq $parsed) {
        $arr = @()
    }
    elseif ($parsed -is [System.Array]) {
        $arr = @($parsed)
    }
    else {
        $hasFindings = $false
        if ($parsed -is [hashtable] -or $parsed -is [System.Collections.IDictionary]) {
            $hasFindings = $parsed.Contains('findings') -or $parsed.ContainsKey('findings')
            if ($hasFindings) { $arr = @($parsed['findings']) }
        }
        elseif ($null -ne $parsed.PSObject -and $parsed.PSObject.Properties.Name -contains 'findings') {
            $hasFindings = $true
            $arr = @($parsed.findings)
        }

        if (-not $hasFindings -and -not [string]::IsNullOrWhiteSpace([string](Get-MetraProp -Object $parsed -Name 'severity' -Default ''))) {
            $arr = @($parsed)
        }
    }
    if ($null -eq $arr) {
        $shapeMismatch = Test-MetraInspectWrongFindingsShape -Parsed $parsed
        $propHint = (@(Get-MetraInspectJsonPropertyNames -Parsed $parsed) -join ', ')
        $err = if ($shapeMismatch) {
            @(
                'Engine returned wrong JSON shape (expected {"findings":[...]}).'
                if ($propHint) { "Got top-level keys: $propHint." }
                'This often happens with Ollama on plan inspect.'
                'Inspect retried once automatically; if this persists, try .\metra.ps1 ask engine set cursor or a stronger Ollama model.'
            ) -join ' '
        }
        else {
            'JSON did not contain a findings array.'
        }
        return [PSCustomObject]@{
            Ok            = $false
            Findings      = @()
            Error         = $err
            ShapeMismatch = [bool]$shapeMismatch
            Excerpt       = if ($Message.Length -gt 500) { $Message.Substring(0, 500) + '...' } else { $Message }
        }
    }

    $allowedSeverity = @('Critical', 'High', 'Medium', 'Low', 'Info')
    $allowedConfidence = @('High', 'Medium', 'Low')
    $allowedCategory = @('Security', 'Reliability', 'Performance', 'Maintainability', 'Standards', 'Scope')

    $norm = @(
        foreach ($f in $arr) {
            if ($null -eq $f) { continue }
            $severity = [string](Get-MetraProp -Object $f -Name 'severity' -Default 'Info')
            if ($allowedSeverity -notcontains $severity) { $severity = 'Info' }
            $confidence = [string](Get-MetraProp -Object $f -Name 'confidence' -Default 'Medium')
            if ($allowedConfidence -notcontains $confidence) { $confidence = 'Medium' }
            $category = [string](Get-MetraProp -Object $f -Name 'category' -Default 'Standards')
            if ($allowedCategory -notcontains $category) { $category = 'Standards' }
            [PSCustomObject]@{
                severity       = $severity
                confidence     = $confidence
                category       = $category
                file           = [string](Get-MetraProp -Object $f -Name 'file' -Default '')
                line           = $(
                    $ln = Get-MetraProp -Object $f -Name 'line' -Default $null
                    if ($null -eq $ln -or [string]::IsNullOrWhiteSpace([string]$ln)) {
                        $null
                    }
                    else {
                        $parsedLine = 0
                        if ([int]::TryParse([string]$ln, [ref]$parsedLine)) { $parsedLine } else { $null }
                    }
                )
                finding        = [string](Get-MetraProp -Object $f -Name 'finding' -Default '')
                recommendation = [string](Get-MetraProp -Object $f -Name 'recommendation' -Default '')
                evidence       = [string](Get-MetraProp -Object $f -Name 'evidence' -Default '')
            }
        }
    )

    return [PSCustomObject]@{
        Ok            = $true
        Findings      = $norm
        Error         = $null
        ShapeMismatch = $false
        Excerpt       = $null
    }
}

function New-MetraInspectReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('diff', 'plan')][string]$Mode,
        [Parameter(Mandatory)][object]$Provenance,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Findings
    )

    return [PSCustomObject]@{
        schemaVersion = 1
        mode          = $Mode
        provenance    = $Provenance
        findings      = @($Findings)
    }
}

function Save-MetraInspectReport {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][object]$Report,
        [string]$SlotKey
    )

    $stateRoot = Get-MetraInspectStateRoot
    if ([string]::IsNullOrWhiteSpace($SlotKey)) { $SlotKey = 'default' }
    $slot = Resolve-MetraInspectReviewSlotRoot -SlotKey $SlotKey
    $dir = $slot.SlotRoot
    $latestPath = Join-Path $dir 'latest.json'
    $pointerName = if ($Report.mode -eq 'plan') { 'last-plan.json' } else { 'last-diff.json' }
    $pointerPath = Join-Path $dir $pointerName

    if (-not $PSCmdlet.ShouldProcess($latestPath, 'Persist inspect report and last pointer')) {
        return [PSCustomObject]@{
            LatestPath  = $latestPath
            PointerPath = $pointerPath
            Skipped     = $true
        }
    }

    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $json = $Report | ConvertTo-Json -Depth 10
    Write-MetraAtomicUtf8Text -Path $latestPath -Text $json

    $pointer = [ordered]@{
        mode             = [string]$Report.mode
        latestReportPath = $latestPath
        project          = [string](Get-MetraProp -Object $Report.provenance -Name 'project' -Default '')
        root             = [string](Get-MetraProp -Object $Report.provenance -Name 'root' -Default '')
        inputHash        = [string](Get-MetraProp -Object $Report.provenance -Name 'inputHash' -Default '')
        createdAtUtc     = [datetime]::UtcNow.ToString('o')
    }
    if ($Report.mode -eq 'plan') {
        $pointer.planPath = [string](Get-MetraProp -Object $Report.provenance -Name 'planPath' -Default '')
    }
    Write-MetraAtomicUtf8Text -Path $pointerPath -Text (($pointer | ConvertTo-Json -Depth 6))

    return [PSCustomObject]@{
        LatestPath  = $latestPath
        PointerPath = $pointerPath
        Skipped     = $false
    }
}

function Get-MetraInspectLastPointer {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('diff', 'plan')][string]$Mode,
        [string]$SlotKey
    )

    $readPointer = {
        param($Path)
        if (-not (Test-Path -LiteralPath $Path)) { return $null }
        try {
            return Get-Content -LiteralPath $Path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
        }
        catch {
            return $null
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($SlotKey)) {
        $slotPath = Get-MetraInspectLastPointerPath -SlotKey $SlotKey -Mode $Mode
        $ptr = & $readPointer $slotPath
        if ($ptr) { return $ptr }
        return $null
    }

    $legacyName = if ($Mode -eq 'plan') { 'last-plan.json' } else { 'last-diff.json' }
    $stateRoot = Get-MetraInspectStateRoot
    $newestAt = [datetime]::MinValue
    $newestPtr = $null
    if (Test-Path -LiteralPath $stateRoot) {
        foreach ($dir in @(Get-ChildItem -LiteralPath $stateRoot -Directory -ErrorAction SilentlyContinue)) {
            $slotPath = Join-Path $dir.FullName $legacyName
            $ptr = & $readPointer $slotPath
            if (-not $ptr) { continue }
            $at = [datetime]::MinValue
            $atRaw = [string](Get-MetraProp -Object $ptr -Name 'createdAtUtc' -Default '')
            if (-not [string]::IsNullOrWhiteSpace($atRaw)) {
                try { $at = [datetime]::Parse($atRaw) } catch { $at = [datetime]::MinValue }
            }
            if ($null -eq $newestPtr -or $at -ge $newestAt) {
                $newestAt = $at
                $newestPtr = $ptr
            }
        }
    }
    if ($newestPtr) { return $newestPtr }

    $legacyName = if ($Mode -eq 'plan') { 'last-plan.json' } else { 'last-diff.json' }
    $legacyPath = Join-Path (Get-MetraInspectStateRoot) $legacyName
    $legacyPtr = & $readPointer $legacyPath
    if ($legacyPtr) {
        $proj = [string](Get-MetraProp -Object $legacyPtr -Name 'project' -Default '')
        if (-not [string]::IsNullOrWhiteSpace($proj)) {
            $slotPath = Get-MetraInspectLastPointerPath -SlotKey $proj -Mode $Mode
            $slotPtr = & $readPointer $slotPath
            if ($slotPtr) { return $slotPtr }
        }
        Write-Host ("WARNING: Using legacy inspect pointer (per-slot pointers preferred): {0}" -f $legacyPath) -ForegroundColor Yellow
        return $legacyPtr
    }

    return $null
}

function Build-MetraInspectPrompt {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('diff', 'plan')][string]$Mode,
        [string]$AgentsText,
        [string]$Payload,
        [switch]$ContextLimited,
        [switch]$VerifyPass
    )

    if ($Mode -eq 'plan') {
        $rubric = @'
Evaluate this implementation plan for Metra portfolio work. Review the plan for risks - do NOT summarize or rewrite the plan in your output.

Focus on:
- Scope discipline and phase boundaries
- Root isolation / blast radius
- Recommend-only / no auto-act violations
- Naming collisions with existing CLI (verify, audit, watch, decisions review)
- Fail-closed edges and missing acceptance criteria

Return ONLY a JSON object: {"findings":[...]}. Each finding object must include:
severity (Critical|High|Medium|Low|Info), confidence (High|Medium|Low), category (prefer Scope when relevant, else Security|Reliability|Performance|Maintainability|Standards),
file (plan path or section), line (number or null), finding, recommendation, evidence.
If no issues, return {"findings":[]}. No markdown or prose outside the JSON object.
'@
    }
    else {
        $rubric = @'
Review these git changes for Metra/portfolio hardening.

Focus on:
- Validation and parameter contracts
- ShouldProcess honesty
- Path safety
- Fail-closed edges
- Credential exposure
- Error handling / reliability

Review loop regression revert (Inspect.ps1 loop/baseline code):
- Restore-MetraInspectReviewGitBaseline is intentional **manifest-only** restore: copies baseline manifest paths back; warns on diff extras; does **not** delete new/unlisted files (operator may keep useful work from a failed fix batch).
- Do **not** report manifest-only restore or "extras left unchanged" warnings as High/Medium defects. Use Info at most if noting operator follow-up.
- Do report missing path containment, untrusted baselinePath, or resume root mismatch.
- Save-MetraInspectReviewGitBaseline may omit non-leaf or missing-on-disk diff paths; it warns with captured/total counts and stores baselineCoverage on pendingBaseline. Warn-not-fail is intentional; do not flag loud omission warnings as High/Medium.
- Verify regression is fingerprint- and touch-set-based (not whole-tree High/Medium count increases). Count-only global High/Medium regression is retired by design.

Outside-touch-set paths (when present) are context indicators only.
- Do not issue a High or Medium finding without an attached body.
- A suspicious names-only path may produce a Critical review-block request for a focused re-assessment, not a confirmed code finding.

Return ONLY a JSON object: {"findings":[...]}. Each finding object must include:
severity (Critical|High|Medium|Low|Info), confidence (High|Medium|Low), category (Security|Reliability|Performance|Maintainability|Standards|Scope),
file, line (number or null), finding, recommendation, evidence.
If no issues, return {"findings":[]}. No markdown or prose outside the JSON object.
'@
    }

    $ctxNote = if ($ContextLimited) {
        "NOTE: Project context was not resolved. AGENTS.md / Decisions were not attached.`n"
    }
    else { '' }

    $agentsBlock = if ([string]::IsNullOrWhiteSpace($AgentsText)) { '(none)' } else { $AgentsText }

    return @"
$rubric

$ctxNote
AGENTS / project guidance:
$agentsBlock

--- INPUT ---
$Payload
"@
}

function Get-MetraInspectModelFamily {
    [CmdletBinding()]
    param([string]$Model)

    $m = [string]$Model
    if ([string]::IsNullOrWhiteSpace($m)) { return 'unknown' }
    $lower = $m.Trim().ToLowerInvariant()
    if ($lower -like 'auto-smart*' -or $lower -eq 'auto') { return 'unknown' }
    if ($lower -like 'gemini*') { return 'gemini' }
    if ($lower -like 'composer*') { return 'composer' }
    if ($lower -like 'qwen*') { return 'qwen' }
    if ($lower -like 'gpt*' -or $lower -like 'o1*' -or $lower -like 'o3*' -or $lower -like 'o4*') { return 'openai' }
    if ($lower -like 'claude*') { return 'anthropic' }
    if ($lower -like 'grok*') { return 'grok' }
    return 'unknown'
}

function Resolve-MetraInspectIndependenceStatus {
    <#
    .SYNOPSIS
        Conservative independence: independent | shared-family | unknown.
    #>
    [CmdletBinding()]
    param(
        [string]$ReviewModel,
        [string]$CodingModel
    )

    $reviewFamily = Get-MetraInspectModelFamily -Model $ReviewModel
    $codingFamily = Get-MetraInspectModelFamily -Model $CodingModel
    if ($reviewFamily -eq 'unknown' -or $codingFamily -eq 'unknown') { return 'unknown' }
    if ($reviewFamily -eq $codingFamily) {
        # Same known family - also require exact model match when family is ambiguous-other was removed
        return 'shared-family'
    }
    return 'independent'
}

function Resolve-MetraInspectEngineSelection {
    <#
    .SYNOPSIS
        Resolves Inspect engine/model with inspect.* first, then ask.* fallback (no cross-provider leak).
    #>
    [CmdletBinding()]
    param([string]$MetraRoot = (Get-MetraRoot))

    $ask = Get-MetraAskSettings -MetraRoot $MetraRoot
    $cfg = $null
    try { $cfg = Get-MetraConfig } catch { $cfg = $null }
    if ($null -eq $cfg) {
        $configPath = Get-MetraAskConfigPath -MetraRoot $MetraRoot
        if (Test-Path -LiteralPath $configPath) {
            try { $cfg = Get-Content -Raw -LiteralPath $configPath | ConvertFrom-Json } catch { $cfg = $null }
        }
    }
    $insp = Get-MetraProp -Object $cfg -Name 'inspect' -Default $null

    $allowed = @('cursor', 'ollama', 'enterprise', 'llamacpp', 'none')
    $engineSource = 'default'
    $engine = [string](Get-MetraProp -Object $ask -Name 'engine' -Default 'ollama')
    if ([string]::IsNullOrWhiteSpace($engine)) { $engine = 'ollama' }
    $engine = $engine.Trim().ToLowerInvariant()

    $rawInspEngine = [string](Get-MetraProp -Object $insp -Name 'engine' -Default '').Trim()
    if (-not [string]::IsNullOrWhiteSpace($rawInspEngine)) {
        $engNorm = $rawInspEngine.ToLowerInvariant()
        if ($engNorm -notin $allowed) {
            throw ("Unknown inspect.engine '{0}'. Use cursor|ollama|enterprise|llamacpp|none." -f $rawInspEngine)
        }
        $engine = $engNorm
        $engineSource = 'inspect'
    }
    elseif ($null -ne $ask) {
        $engineSource = 'ask-fallback'
    }

    $modelSource = 'default'
    $requestedModel = ''
    $cursorOptimizeFor = [string](Get-MetraProp -Object $ask -Name 'cursorOptimizeFor' -Default 'cost')

    switch ($engine) {
        'cursor' {
            $inspCursor = Get-MetraProp -Object $insp -Name 'cursor' -Default $null
            $rawModel = [string](Get-MetraProp -Object $inspCursor -Name 'model' -Default '').Trim()
            if ([string]::IsNullOrWhiteSpace($rawModel)) {
                $rawModel = [string](Get-MetraProp -Object $ask -Name 'cursorModel' -Default '').Trim()
                if ([string]::IsNullOrWhiteSpace($rawModel)) { $rawModel = 'composer-2.5' }
                $modelSource = 'ask-fallback'
            }
            else {
                $modelSource = 'inspect'
            }
            $sel = Resolve-MetraAskCursorModelSelection -Model $rawModel -OptimizeFor $cursorOptimizeFor
            $requestedModel = [string]$sel.model
            $cursorOptimizeFor = [string]$sel.cursorOptimizeFor
        }
        'ollama' {
            $inspOllama = Get-MetraProp -Object $insp -Name 'ollama' -Default $null
            $rawModel = [string](Get-MetraProp -Object $inspOllama -Name 'model' -Default '').Trim()
            if ([string]::IsNullOrWhiteSpace($rawModel)) {
                $rawModel = [string](Get-MetraProp -Object $ask -Name 'ollamaModel' -Default '').Trim()
                $modelSource = 'ask-fallback'
            }
            else {
                $modelSource = 'inspect'
            }
            $requestedModel = $rawModel
        }
        'enterprise' {
            $inspEnt = Get-MetraProp -Object $insp -Name 'enterprise' -Default $null
            $rawModel = [string](Get-MetraProp -Object $inspEnt -Name 'model' -Default '').Trim()
            if ([string]::IsNullOrWhiteSpace($rawModel)) {
                $rawModel = [string](Get-MetraProp -Object $ask -Name 'enterpriseModel' -Default '').Trim()
                $modelSource = 'ask-fallback'
            }
            else {
                $modelSource = 'inspect'
            }
            $requestedModel = $rawModel
        }
        'llamacpp' {
            $inspLlama = Get-MetraProp -Object $insp -Name 'llamacpp' -Default $null
            $rawModel = [string](Get-MetraProp -Object $inspLlama -Name 'model' -Default '').Trim()
            if ([string]::IsNullOrWhiteSpace($rawModel)) {
                $rawModel = [string](Get-MetraProp -Object $ask -Name 'llamacppModel' -Default '').Trim()
                $modelSource = 'ask-fallback'
            }
            else {
                $modelSource = 'inspect'
            }
            $requestedModel = $rawModel
        }
        default {
            $requestedModel = ''
            $modelSource = $engineSource
        }
    }

    $configurationSource = if ($engineSource -eq 'inspect' -or $modelSource -eq 'inspect') {
        'inspect'
    }
    elseif ($engineSource -eq 'ask-fallback' -or $modelSource -eq 'ask-fallback') {
        'ask-fallback'
    }
    else {
        'default'
    }

    $fellBack = ($engineSource -ne 'inspect') -or ($modelSource -ne 'inspect')

    return [PSCustomObject]@{
        Engine              = $engine
        RequestedModel      = $requestedModel
        ConfigurationSource = $configurationSource
        FellBackToAsk       = [bool]$fellBack
        EngineSource        = $engineSource
        ModelSource         = $modelSource
        CursorOptimizeFor   = $cursorOptimizeFor
    }
}

function New-MetraInspectEngineProvenance {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Selection,
        [string]$ResolvedModel,
        [string]$CodingModel
    )

    $requested = [string](Get-MetraProp -Object $Selection -Name 'RequestedModel' -Default '')
    $engine = [string](Get-MetraProp -Object $Selection -Name 'Engine' -Default '')
    $independence = Resolve-MetraInspectIndependenceStatus -ReviewModel $requested -CodingModel $CodingModel
    $block = [ordered]@{
        purpose             = 'inspect'
        engine              = $engine
        requestedModel      = $requested
        configurationSource = [string](Get-MetraProp -Object $Selection -Name 'ConfigurationSource' -Default 'ask-fallback')
        independence        = $independence
        engineSource        = [string](Get-MetraProp -Object $Selection -Name 'EngineSource' -Default '')
        modelSource         = [string](Get-MetraProp -Object $Selection -Name 'ModelSource' -Default '')
    }
    if (-not [string]::IsNullOrWhiteSpace($ResolvedModel)) {
        $block['resolvedModel'] = $ResolvedModel
        $block['resolvedModelSource'] = 'transport'
    }
    return [PSCustomObject]$block
}

function Write-MetraInspectReviewerBanner {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Selection)

    $src = [string]$Selection.ConfigurationSource
    $tag = switch ($src) {
        'inspect' { 'inspect pin' }
        'ask-fallback' { 'ask fallback' }
        default { 'default' }
    }
    Write-Host ("Inspect reviewer: {0} / {1} [{2}]" -f $Selection.Engine, $Selection.RequestedModel, $tag) -ForegroundColor DarkGray
}

function Invoke-MetraInspectEngine {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Prompt,
        [Parameter(Mandatory)][string]$Cwd,
        [string]$MetraRoot = (Get-MetraRoot),
        # Optional pre-prompt payload estimate (Measure estimatedTotalChars). Timeout band uses
        # Max(prompt.Length, this) so Scope PRUNE/WARN cannot silently fall to GREEN 300s.
        [int]$EstimatedPayloadChars = -1
    )

    $retrySuffix = @'

RETRY - WRONG SHAPE: Your previous response was not inspect findings JSON. Do NOT summarize the plan. Do NOT use overview, implementation_steps, steps, plan, title, or summary keys.
Return ONLY one object: {"findings":[...]} where each item has severity, confidence, category, file, line, finding, recommendation, evidence.
If no issues: {"findings":[]}. No markdown. No prose outside JSON.
'@

    $selection = Resolve-MetraInspectEngineSelection -MetraRoot $MetraRoot
    Write-MetraInspectReviewerBanner -Selection $selection

    $currentPrompt = $Prompt
    $lastParse = $null
    $engine = ''
    $model = ''
    $resolvedModel = $null
    $engineProvenance = $null
    $softRetryUsed = $false
    $sidecarRecycleUsed = $false
    $shapeRetryUsed = $false
    $lastTimeoutSec = 0
    $askCalls = 0
    # initial + soft-retry + SidecarOnly retry (+ optional shape retry) - Decision 2026-11-20
    $maxAskCalls = 4

    while ($askCalls -lt $maxAskCalls) {
        $askCalls++
        # Band-dependent client budget (Decision 2026-11-17): GREEN 300s; WARN/PRUNE 900s.
        # Sidecar timeoutSec = client - 15 (AskEngine); GREEN 300 -> message "~285s".
        $charsForBand = [int]$currentPrompt.Length
        if ($EstimatedPayloadChars -gt $charsForBand) { $charsForBand = $EstimatedPayloadChars }
        $timeoutSec = Get-MetraInspectAssessTimeoutSec -EstimatedPromptChars $charsForBand
        $lastTimeoutSec = $timeoutSec
        $band = Get-MetraInspectPayloadBand -EstimatedTotalChars $charsForBand
        if ($askCalls -eq 1) {
            Write-Host ("Inspect assess budget: band={0} timeoutSec={1} promptChars={2}" -f `
                    $band, $timeoutSec, $charsForBand) -ForegroundColor DarkGray
        }

        $engineResult = Invoke-MetraAskEngine -Prompt $currentPrompt -Cwd $Cwd -MetraRoot $MetraRoot `
            -Context @{ purpose = 'metra-inspect' } -TimeoutSec $timeoutSec `
            -Engine $selection.Engine -Model $selection.RequestedModel

        if (-not $engineResult.ok) {
            $failCode = [string](Get-MetraProp -Object $engineResult -Name 'errorCode' -Default '')
            $failClass = [string](Get-MetraProp -Object $engineResult -Name 'retryClass' -Default '')
            $cancelSucceeded = [bool](Get-MetraProp -Object $engineResult -Name 'cancelSucceeded' -Default $false)
            $isTimeout = ($failCode -eq 'ask_timeout' -or $failClass -eq 'transport_timeout')
            $cancelCleared = Test-MetraAskTimeoutCancelCleared -EngineResult $engineResult
            $credentialFail = Test-MetraAskCredentialFailure -EngineResult $engineResult
            $restartable = Test-MetraAskSidecarRestartableFailure -EngineResult $engineResult

            # Soft-retry once when Run.cancel() cleared the wait (no desk/sidecar recycle).
            if ($isTimeout -and $cancelCleared -and -not $softRetryUsed -and -not $credentialFail) {
                $softRetryUsed = $true
                Write-Host 'Inspect: Ask timed out; run.cancel() cleared wait - retrying once without sidecar recycle...' -ForegroundColor Yellow
                continue
            }

            # SidecarOnly once: uncleared timeout, opaque transport, OR second timeout after soft-retry.
            # Never Restart-MetraOpsDesk from Inspect - desk recycle races MetraHost.
            $escalateSidecar = (-not $sidecarRecycleUsed) -and (-not $credentialFail) -and (
                $restartable -or
                ($isTimeout -and $softRetryUsed)
            )
            if ($escalateSidecar) {
                $sidecarRecycleUsed = $true
                Write-Host ("Inspect: Ask engine failed ({0}/{1}; cancelSucceeded={2}) - restarting sidecar (sidecar-only) and retrying once..." -f `
                        $(if ($failCode) { $failCode } else { 'error' }), `
                        $(if ($failClass) { $failClass } else { 'restartable' }), `
                        $cancelSucceeded) -ForegroundColor Yellow
                $null = Restart-MetraAskEngine -MetraRoot $MetraRoot -SidecarOnly -Confirm:$false
                continue
            }

            $msg = [string](Get-MetraProp -Object $engineResult -Name 'message' -Default 'Ask engine failed.')
            $err = [string](Get-MetraProp -Object $engineResult -Name 'error' -Default 'engine_error')
            if ([string]::IsNullOrWhiteSpace($err) -or $err -eq 'engine_request_failed') {
                if ($failCode) { $err = $failCode }
            }
            $resolvedModel = Get-MetraProp -Object $engineResult -Name 'resolvedModel' -Default $null
            if ($null -ne $resolvedModel -and [string]::IsNullOrWhiteSpace([string]$resolvedModel)) { $resolvedModel = $null }
            $engineProvenance = New-MetraInspectEngineProvenance -Selection $selection -ResolvedModel $resolvedModel -CodingModel ''
            $structured = ("errorCode={0}; retryClass={1}; cancelSucceeded={2}; timeoutSec={3}; attempts={4}; softRetry={5}; sidecarRecycle={6}" -f `
                    $(if ($failCode) { $failCode } else { 'none' }), `
                    $(if ($failClass) { $failClass } else { 'none' }), `
                    $cancelSucceeded, $lastTimeoutSec, $askCalls, $softRetryUsed, $sidecarRecycleUsed)
            return [PSCustomObject]@{
                Ok                  = $false
                Message             = ("{0} ({1})" -f $msg, $structured)
                Error               = $err
                ErrorCode           = $failCode
                RetryClass          = $failClass
                CancelSucceeded     = $cancelSucceeded
                TimeoutSec          = $lastTimeoutSec
                Attempts            = $askCalls
                SoftRetryUsed       = $softRetryUsed
                SidecarRecycleUsed  = $sidecarRecycleUsed
                Excerpt             = $null
                Engine              = [string](Get-MetraProp -Object $engineResult -Name 'engine' -Default $selection.Engine)
                Model               = [string](Get-MetraProp -Object $engineResult -Name 'model' -Default $selection.RequestedModel)
                ResolvedModel       = $resolvedModel
                EngineProvenance    = $engineProvenance
                Selection           = $selection
                Findings            = @()
                ShapeMismatch       = $false
                RetryAttempt        = [Math]::Max(0, $askCalls - 1)
            }
        }

        $engine = [string](Get-MetraProp -Object $engineResult -Name 'engine' -Default $selection.Engine)
        $model = [string](Get-MetraProp -Object $engineResult -Name 'model' -Default $selection.RequestedModel)
        $resolvedModel = Get-MetraProp -Object $engineResult -Name 'resolvedModel' -Default $null
        if ($null -ne $resolvedModel -and [string]::IsNullOrWhiteSpace([string]$resolvedModel)) { $resolvedModel = $null }
        $engineProvenance = New-MetraInspectEngineProvenance -Selection $selection -ResolvedModel $resolvedModel -CodingModel ''
        $parsed = ConvertTo-MetraInspectFindings -Message ([string]$engineResult.message)
        if ($parsed.Ok) {
            return [PSCustomObject]@{
                Ok                 = $true
                Message            = [string]$engineResult.message
                Error              = $null
                ErrorCode          = $null
                RetryClass         = $null
                CancelSucceeded    = $false
                TimeoutSec         = $lastTimeoutSec
                Attempts           = $askCalls
                SoftRetryUsed      = $softRetryUsed
                SidecarRecycleUsed = $sidecarRecycleUsed
                Excerpt            = $null
                Engine             = $engine
                Model              = $model
                ResolvedModel      = $resolvedModel
                EngineProvenance   = $engineProvenance
                Selection          = $selection
                Findings           = @($parsed.Findings)
                ShapeMismatch      = $false
                RetryAttempt       = [Math]::Max(0, $askCalls - 1)
            }
        }

        $lastParse = $parsed
        if ($parsed.ShapeMismatch -and -not $shapeRetryUsed) {
            Write-Verbose 'Inspect engine returned wrong JSON shape; retrying with findings-only prompt.'
            $shapeRetryUsed = $true
            $currentPrompt = $Prompt + "`n`n" + $retrySuffix
            continue
        }
        break
    }

    return [PSCustomObject]@{
        Ok                 = $false
        Message            = [string]$lastParse.Error
        Error              = 'parse_failed'
        ErrorCode          = 'parse_failed'
        RetryClass         = $null
        CancelSucceeded    = $false
        TimeoutSec         = $lastTimeoutSec
        Attempts           = $askCalls
        SoftRetryUsed      = $softRetryUsed
        SidecarRecycleUsed = $sidecarRecycleUsed
        Excerpt            = [string]$lastParse.Excerpt
        Engine             = $engine
        Model              = $model
        ResolvedModel      = $resolvedModel
        EngineProvenance   = $engineProvenance
        Selection          = $selection
        Findings           = @()
        ShapeMismatch      = [bool]$lastParse.ShapeMismatch
        RetryAttempt       = [Math]::Max(0, $askCalls - 1)
    }
}

function Show-MetraInspectFindingsConsole {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Report
    )

    $findings = @($Report.findings)
    Write-Host ("Inspect mode={0} model={1} findings={2}" -f $Report.mode, $Report.provenance.model, $findings.Count)
    if ($Report.provenance.contextLimited) {
        Write-Host 'WARNING: Project context not resolved; inspecting without AGENTS.md / Decisions context.' -ForegroundColor Yellow
    }
    if ($Report.mode -eq 'plan' -and $Report.provenance.planPath) {
        Write-Host ("Plan: {0}" -f $Report.provenance.planPath)
    }
    if ($Report.provenance.project) {
        Write-Host ("Project: {0} ({1})" -f $Report.provenance.project, $Report.provenance.root)
    }
    Write-Host ("Report: {0}" -f $Report.provenance.reportPath)

    if ($findings.Count -eq 0) {
        Write-Host 'No findings.'
        return
    }

    $order = @{ Critical = 0; High = 1; Medium = 2; Low = 3; Info = 4 }
    $sorted = @(
        $findings | Sort-Object @{ Expression = {
                $s = [string]$_.severity
                if ($order.ContainsKey($s)) { $order[$s] } else { 9 }
            }
        }, category, file
    )
    foreach ($f in $sorted) {
        $lineBit = if ($null -ne $f.line) { ":$($f.line)" } else { '' }
        Write-Host ("[{0}/{1}] {2} {3}{4}" -f $f.severity, $f.confidence, $f.category, $f.file, $lineBit)
        Write-Host ("  {0}" -f $f.finding)
        if ($f.recommendation) { Write-Host ("  -> {0}" -f $f.recommendation) }
    }
    Write-Host ''
    Write-Host 'Coding loop: summarize findings in chat; fix only operator-affirmed items; re-run the same inspect mode before pack/external review/ship.'
}

function Invoke-MetraInspectDiff {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string]$Name,
        [string]$Base,
        [AllowEmptyCollection()][string[]]$KeepPaths = @(),
        [switch]$VerifyPass
    )

    $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode diff
    if (-not $ctx.Ok) { throw $ctx.Error }

    $diff = Get-MetraInspectGitDiffFiles -Root $ctx.Root -Base $Base
    if ($diff.Empty) {
        throw 'Nothing to inspect (no tracked diffs and no includable untracked files).'
    }

    if ($diff.WorkingTreeDirty -and $diff.Warning) {
        Write-Host ("WARNING: {0}" -f $diff.Warning) -ForegroundColor Yellow
    }

    $reduceParams = @{ Files = @($diff.Files) }
    if (@($KeepPaths).Count -gt 0) { $reduceParams.KeepPaths = @($KeepPaths) }
    $reduced = Reduce-MetraInspectDiffFiles @reduceParams

    $agentsPreview = $null
    try { $agentsPreview = Get-MetraInspectAgentsText -Root $ctx.Root } catch { $agentsPreview = $null }
    $agentsLen = if ($agentsPreview) { $agentsPreview.Length } else { 0 }
    $budgetParts = Measure-MetraInspectDiffPayloadParts -Reduced $reduced -AgentsChars $agentsLen
    if ($WhatIfPreference) {
        Write-Host ("WhatIf: would inspect diff project={0} root={1} files={2} reduced={3} skipped={4} collapsedPairs={5} band={6} estPayload={7} chars" -f `
                $ctx.Project, $ctx.Root, $reduced.FileCount, $reduced.ReducedFileCount, $reduced.SkippedFileCount, `
                (Get-MetraProp -Object $reduced -Name 'CollapsedPairCount' -Default 0), $budgetParts.band, $budgetParts.estimatedPayloadChars)
        return [PSCustomObject]@{
            WhatIf           = $true
            Mode             = 'diff'
            Project          = [string]$ctx.Project
            Root             = [string]$ctx.Root
            FileCount        = [int]$reduced.FileCount
            ReducedFileCount = [int]$reduced.ReducedFileCount
            SkippedFileCount = [int]$reduced.SkippedFileCount
            Band             = [string]$budgetParts.band
        }
    }

    if (-not $PSCmdlet.ShouldProcess($ctx.Root, 'Inspect diff via Ask engine')) {
        return [PSCustomObject]@{
            Skipped = $true
            Mode    = 'diff'
            Project = [string]$ctx.Project
            Root    = [string]$ctx.Root
        }
    }

    $scrubbedFiles = @(ConvertTo-MetraInspectScrubbedDiffParts -Files $reduced.Files)
    $agents = Get-MetraInspectAgentsText -Root $ctx.Root
    $payload = (
        $scrubbedFiles | ForEach-Object {
            "### $($_.path) [$($_.class)]`n$($_.content)"
        }
    ) -join "`n`n"

    $prompt = Build-MetraInspectPrompt -Mode diff -AgentsText $agents -Payload $payload -VerifyPass:$VerifyPass
    $engine = Invoke-MetraInspectEngine -Prompt $prompt -Cwd $ctx.Root `
        -EstimatedPayloadChars ([int]$budgetParts.estimatedTotalChars)
    if (-not $engine.Ok) {
        if ($engine.Excerpt) {
            throw ("Inspect failed: {0}`nExcerpt:`n{1}" -f $engine.Message, $engine.Excerpt)
        }
        throw ("Inspect engine unavailable: {0}" -f $engine.Message)
    }

    $parsed = [PSCustomObject]@{ Ok = $true; Findings = @($engine.Findings) }

    # Hash the same live reduced scrub pack uses (Get-MetraInspectReviewWorkingTreeInputHash).
    # Pre-engine scrub can drift while Ask runs (long WARN/PRUNE budgets); packing against
    # the pre-Ask hash then false-alarms "inputHash differs" and blocks external-review L1 (CDM E4a).
    $promptInputHash = Get-MetraInspectInputHash -Parts @(
        $scrubbedFiles | ForEach-Object { [PSCustomObject]@{ path = $_.path; content = $_.content } }
    )
    $baseForHash = $(if ($diff.Base) { [string]$diff.Base } elseif ($Base) { $Base } else { '' })
    $inputHash = Get-MetraInspectReviewWorkingTreeInputHash -Root $ctx.Root -Base $baseForHash
    if ($inputHash -ne $promptInputHash) {
        Write-Host 'WARNING: Working tree inputHash changed during Ask assess; report hash uses post-Ask disk (pack-aligned). Findings were produced from the pre-Ask scrub.' -ForegroundColor Yellow
    }

    # Refresh reduce/scrub metadata from post-Ask disk using the same reduce as the pack hash
    # path (no KeepPaths). Verify KeepPaths only narrows the Ask prompt, not the stored hash.
    $diffAfter = Get-MetraInspectGitDiffFiles -Root $ctx.Root -Base $Base
    $reducedAfter = Reduce-MetraInspectDiffFiles -Files @($diffAfter.Files)
    $scrubbedAfter = @(ConvertTo-MetraInspectScrubbedDiffParts -Files $reducedAfter.Files)

    $stateRoot = Get-MetraInspectStateRoot
    $safeSlot = (($ctx.Project -replace '[^\w\.-]', '_').Trim('_'))
    if ([string]::IsNullOrWhiteSpace($safeSlot)) { $safeSlot = 'default' }
    $reportPath = Join-Path (Join-Path $stateRoot $safeSlot) 'latest.json'

    $provenance = [ordered]@{
        engine              = $engine.Engine
        model               = $engine.Model
        engineProvenance    = $(if ($null -ne $engine.EngineProvenance) { $engine.EngineProvenance } else { $null })
        inspectedAtUtc      = [datetime]::UtcNow.ToString('o')
        project             = $ctx.Project
        root                = $ctx.Root
        gitHead             = [string]$diffAfter.GitHead
        fileCount           = [int]$reducedAfter.FileCount
        reducedFileCount    = [int]$reducedAfter.ReducedFileCount
        skippedFileCount    = [int]$reducedAfter.SkippedFileCount
        truncated           = [bool]$reducedAfter.Truncated
        inputHash           = $inputHash
        contextLimited      = $false
        base                = $baseForHash
        baseMode            = [string](Get-MetraProp -Object $diffAfter -Name 'BaseMode' -Default 'working-tree')
        untrackedFileCount  = [int](Get-MetraProp -Object $diffAfter -Name 'UntrackedCount' -Default 0)
        workingTreeDirty    = [bool](Get-MetraProp -Object $diffAfter -Name 'WorkingTreeDirty' -Default $false)
        assessedFiles       = @($scrubbedAfter | ForEach-Object { $_.path })
        reportPath          = $reportPath
    }

    $report = New-MetraInspectReport -Mode diff -Provenance $provenance -Findings $parsed.Findings
    $null = Save-MetraInspectReport -Report $report -SlotKey $ctx.Project

    Write-Host ("Scope: files={0} reduced={1} skipped={2} untracked={3} collapsedPairs={4} band={5} estPayload={6} chars" -f `
            $reduced.FileCount, $reduced.ReducedFileCount, $reduced.SkippedFileCount, $provenance.untrackedFileCount, `
            (Get-MetraProp -Object $reduced -Name 'CollapsedPairCount' -Default 0), $budgetParts.band, $budgetParts.estimatedPayloadChars)
    Show-MetraInspectFindingsConsole -Report $report
    return $report
}

function Invoke-MetraInspectPlan {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string]$Name,
        [switch]$Latest,
        [string]$Path,
        [string]$Fragment
    )

    $resolved = Resolve-MetraInspectPlanPath -Latest:$Latest -Path $Path -Fragment $Fragment
    if ($resolved.ListOnly) {
        Write-Host 'Recent plans (use -Latest, a filename fragment, or -Path; -Name required for non-list):'
        if (@($resolved.Matches).Count -eq 0) {
            Write-Host '  (none found)'
            return [PSCustomObject]@{ Listed = $true; Matches = @() }
        }
        foreach ($m in @($resolved.Matches)) {
            Write-Host ("  {0:u}  {1}" -f $m.LastWriteTimeUtc, $m.Path)
        }
        return [PSCustomObject]@{ Listed = $true; Matches = @($resolved.Matches) }
    }
    if (-not $resolved.Ok) {
        if (@($resolved.Matches).Count -gt 0) {
            Write-Host $resolved.Error -ForegroundColor Yellow
            foreach ($m in @($resolved.Matches)) {
                Write-Host ("  {0}" -f $m.Path)
            }
        }
        throw $resolved.Error
    }

    Write-Host ("Resolved plan: {0}" -f $resolved.Path)

    if ([string]::IsNullOrWhiteSpace($Name)) {
        throw 'Plan inspect requires -Name <Project> so AGENTS.md matches the intended project (avoids attaching the wrong project from cwd).'
    }

    $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode plan
    if (-not $ctx.Ok) { throw $ctx.Error }
    if ($ctx.Warning) { Write-Host $ctx.Warning -ForegroundColor Yellow }

    if ($WhatIfPreference) {
        Write-Host ("WhatIf: would inspect plan project={0} path={1}" -f $ctx.Project, $resolved.Path)
        return [PSCustomObject]@{
            WhatIf   = $true
            Mode     = 'plan'
            Project  = [string]$ctx.Project
            Root     = [string]$ctx.Root
            PlanPath = [string]$resolved.Path
        }
    }

    if (-not $PSCmdlet.ShouldProcess($(if ($ctx.Root) { $ctx.Root } else { $resolved.Path }), 'Inspect plan via Ask engine')) {
        return [PSCustomObject]@{
            Skipped  = $true
            Mode     = 'plan'
            Project  = [string]$ctx.Project
            Root     = [string]$ctx.Root
            PlanPath = [string]$resolved.Path
        }
    }

    $planText = Get-MetraInspectScrubbedPlanText -Path $resolved.Path
    $text = [string]$planText.Text
    $truncated = [bool]$planText.Truncated

    $agents = $null
    if (-not $ctx.ContextLimited -and $ctx.Root) {
        $agents = Get-MetraInspectAgentsText -Root $ctx.Root
    }

    $prompt = Build-MetraInspectPrompt -Mode plan -AgentsText $agents -Payload $text -ContextLimited:$ctx.ContextLimited
    $cwd = if ($ctx.Root) { $ctx.Root } else { (Get-MetraRoot) }
    $engine = Invoke-MetraInspectEngine -Prompt $prompt -Cwd $cwd -EstimatedPayloadChars $prompt.Length
    if (-not $engine.Ok) {
        if ($engine.Excerpt) {
            throw ("Inspect failed: {0}`nExcerpt:`n{1}" -f $engine.Message, $engine.Excerpt)
        }
        throw ("Inspect engine unavailable: {0}" -f $engine.Message)
    }

    $parsed = [PSCustomObject]@{ Ok = $true; Findings = @($engine.Findings) }

    $inputHash = Get-MetraInspectInputHash -Parts @(
        [PSCustomObject]@{ path = $resolved.Path; content = $text }
        [PSCustomObject]@{ path = 'project'; content = [string]$ctx.Project }
    )

    $provenance = [ordered]@{
        engine         = $engine.Engine
        model          = $engine.Model
        engineProvenance = $(if ($null -ne $engine.EngineProvenance) { $engine.EngineProvenance } else { $null })
        inspectedAtUtc = [datetime]::UtcNow.ToString('o')
        project        = $ctx.Project
        root           = $ctx.Root
        planPath       = $resolved.Path
        truncated      = $truncated
        inputHash      = $inputHash
        contextLimited = [bool]$ctx.ContextLimited
    }

    $slot = if ($ctx.Project) { "plan-$($ctx.Project)" } else { 'plan' }
    $stateRoot = Get-MetraInspectStateRoot
    $safeSlot = (($slot -replace '[^\w\.-]', '_').Trim('_'))
    $provenance['reportPath'] = Join-Path (Join-Path $stateRoot $safeSlot) 'latest.json'
    $report = New-MetraInspectReport -Mode plan -Provenance $provenance -Findings $parsed.Findings
    $null = Save-MetraInspectReport -Report $report -SlotKey $slot

    Show-MetraInspectFindingsConsole -Report $report
    return $report
}

function Get-MetraInspectCodePackProfile {
    <#
    .SYNOPSIS
        Larger caps for inspect pack / external review lane (full doc bodies, more files).
    #>
    [CmdletBinding()]
    param()
    return [PSCustomObject]@{
        MaxFiles         = 64
        MaxBytesPerFile  = 96000
        MaxPackBodyChars = 750000
        MaxPlanBytes     = 750000
        IncludeDocs      = $true
    }
}

function Get-MetraInspectPesterTestCatalogText {
    <#
    .SYNOPSIS
        Extracts Describe/It names from *.Tests.ps1 on disk for review acceptance review.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string[]]$RelativePaths
    )

    $paths = @(
        $RelativePaths |
            Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
            ForEach-Object { ([string]$_).Replace('\', '/') } |
            Where-Object { $_ -match '(?i)\.Tests\.ps1$' } |
            Sort-Object -Unique
    )

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('## Test catalog (Describe / It names)')
    [void]$sb.AppendLine('Full test names from disk; use for acceptance review when the diff appendix is truncated.')
    [void]$sb.AppendLine('')

    if ($paths.Count -eq 0) {
        [void]$sb.AppendLine('(no *.Tests.ps1 in pack scope)')
        return $sb.ToString().TrimEnd()
    }

    foreach ($rel in $paths) {
        $full = Join-Path $Root ($rel -replace '/', [System.IO.Path]::DirectorySeparatorChar)
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }

        $raw = $null
        try {
            $raw = Get-Content -LiteralPath $full -Raw -Encoding utf8 -ErrorAction Stop
        }
        catch {
            continue
        }
        if ($null -eq $raw) { $raw = '' }

        [void]$sb.AppendLine("### $rel")
        foreach ($line in @($raw -split "`r?`n")) {
            if ($line -match "Describe\s+['`"]([^'`"]+)['`"]") {
                [void]$sb.AppendLine("- Describe '$($Matches[1])'")
            }
            foreach ($m in [regex]::Matches($line, "\bIt\s+['`"]([^'`"]+)['`"]")) {
                [void]$sb.AppendLine("  - It '$($m.Groups[1].Value)'")
            }
        }
        [void]$sb.AppendLine('')
    }

    return $sb.ToString().TrimEnd()
}

function Format-MetraInspectEvidenceFidelityBlock {
    <#
    .SYNOPSIS
        Markdown Evidence fidelity section for code packs (grades A/B/C + coverage).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('full', 'partial')][string]$Fidelity,
        [int]$FilesIncluded = 0,
        [int]$BodyChars = 0,
        [int]$VisibleChars = 0,
        [int]$SourceChars = 0,
        [double]$BodyCoveragePercent = -1,
        [int]$TruncatedFiles = 0,
        [int]$OmittedByFileCap = 0,
        [string[]]$FileFidelityLines = @()
    )

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('## Evidence fidelity')
    [void]$sb.AppendLine("fidelity: $Fidelity")
    [void]$sb.AppendLine("filesIncluded: $FilesIncluded")
    [void]$sb.AppendLine("bodyChars: $BodyChars")
    [void]$sb.AppendLine("visibleChars: $VisibleChars")
    [void]$sb.AppendLine("sourceChars: $SourceChars")
    if ($BodyCoveragePercent -ge 0) {
        [void]$sb.AppendLine(('bodyCoverage: {0:N1}%' -f $BodyCoveragePercent))
    }
    [void]$sb.AppendLine("truncatedFiles: $TruncatedFiles")
    [void]$sb.AppendLine("omittedByFileCap: $OmittedByFileCap")
    [void]$sb.AppendLine('Warning: source bodies may be truncated or scrubbed. Do not infer missing protections from Grade B/C files.')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('File fidelity:')
    if (@($FileFidelityLines).Count -eq 0) {
        [void]$sb.AppendLine('- (none)')
    }
    else {
        foreach ($line in @($FileFidelityLines)) {
            [void]$sb.AppendLine("- $line")
        }
    }
    return $sb.ToString().TrimEnd()
}

function Get-MetraInspectPackFileSpans {
    <#
    .SYNOPSIS
        Computes start/end char offsets for each scrubbed file segment in a joined pack body.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$ScrubbedFiles
    )

    $spans = New-Object System.Collections.Generic.List[object]
    $cursor = 0
    $i = 0
    foreach ($sf in @($ScrubbedFiles)) {
        if ($i -gt 0) { $cursor += 2 } # join "`n`n"
        $chunk = "### $($sf.path) [$($sf.class)]`n$($sf.content)"
        $start = $cursor
        $end = $cursor + $chunk.Length
        [void]$spans.Add([PSCustomObject]@{
                path          = [string]$sf.path
                class         = [string]$sf.class
                truncated     = [bool](Get-MetraProp -Object $sf -Name 'truncated' -Default $false)
                originalChars = [int](Get-MetraProp -Object $sf -Name 'originalChars' -Default 0)
                visibleChars  = [int](Get-MetraProp -Object $sf -Name 'visibleChars' -Default 0)
                content       = [string]$sf.content
                start         = $start
                end           = $end
            })
        $cursor = $end
        $i++
    }
    return @($spans.ToArray())
}

function Format-MetraInspectPackManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Profile,
        [int]$MaxFiles,
        [int]$MaxBytesPerFile,
        [int]$MaxPackBodyChars,
        [string[]]$FilesIncluded = @(),
        [string[]]$PerFileTruncated = @(),
        [string[]]$OmittedByFileCap = @(),
        [string[]]$DocsCollapsed = @(),
        [switch]$PackBodyTruncated,
        [int]$PackBodyChars = 0,
        [string]$EvidenceFidelity = ''
    )

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("Pack profile: $Profile (MaxFiles=$MaxFiles, MaxBytesPerFile=$MaxBytesPerFile, MaxPackBodyChars=$MaxPackBodyChars)")
    [void]$sb.AppendLine("Appendix chars: $PackBodyChars$(if ($PackBodyTruncated) { ' (truncated at cap)' } else { '' })")
    if (@($PerFileTruncated).Count -gt 0) {
        [void]$sb.AppendLine(('Per-file truncated: ' + (($PerFileTruncated | ForEach-Object { $_ }) -join ', ')))
    }
    if (@($OmittedByFileCap).Count -gt 0) {
        [void]$sb.AppendLine(('Omitted by file cap: ' + (($OmittedByFileCap | ForEach-Object { $_ }) -join ', ')))
    }
    if (@($DocsCollapsed).Count -gt 0) {
        [void]$sb.AppendLine(('Docs collapsed (paths only): ' + (($DocsCollapsed | ForEach-Object { $_ }) -join ', ')))
    }
    if (@($FilesIncluded).Count -gt 0) {
        [void]$sb.AppendLine(('Files in appendix: ' + (($FilesIncluded | ForEach-Object { $_ }) -join ', ')))
    }
    if (-not [string]::IsNullOrWhiteSpace($EvidenceFidelity)) {
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine($EvidenceFidelity.TrimEnd())
    }
    return $sb.ToString().TrimEnd()
}

function Build-MetraInspectPackDiffAppendix {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][object[]]$Files,
        [ValidateSet('review', 'bing', 'default')][string]$Profile = 'review',
        [AllowEmptyCollection()][string[]]$ForceInclude = @()
    )

    $maxFiles = 24
    $maxBytesPerFile = 24000
    $maxPackBodyChars = 80000
    $includeDocs = $false
    # 'bing' kept as alias for the review pack profile (vendor-neutral rename 2026-12-16).
    if ($Profile -eq 'review' -or $Profile -eq 'bing') {
        $profileCfg = Get-MetraInspectCodePackProfile
        $maxFiles = [int]$profileCfg.MaxFiles
        $maxBytesPerFile = [int]$profileCfg.MaxBytesPerFile
        $maxPackBodyChars = [int]$profileCfg.MaxPackBodyChars
        $includeDocs = [bool](Get-MetraProp -Object $profileCfg -Name 'IncludeDocs' -Default $true)
    }

    $reduceParams = @{
        Files            = $Files
        MaxFiles         = $maxFiles
        MaxBytesPerFile  = $maxBytesPerFile
        IncludeDocs      = $includeDocs
    }
    if (@($ForceInclude).Count -gt 0) { $reduceParams.ForceInclude = @($ForceInclude) }
    $reduced = Reduce-MetraInspectDiffFiles @reduceParams
    $scrubbedFiles = @(ConvertTo-MetraInspectScrubbedDiffParts -Files $reduced.Files)
    $packFileList = @($scrubbedFiles | ForEach-Object { $_.path })

    $spans = @(Get-MetraInspectPackFileSpans -ScrubbedFiles $scrubbedFiles)
    $packBody = (
        $scrubbedFiles | ForEach-Object {
            "### $($_.path) [$($_.class)]`n$($_.content)"
        }
    ) -join "`n`n"

    $fullBodyChars = $packBody.Length
    $packBodyTruncated = $false
    $effectiveBodyLen = $fullBodyChars
    if ($maxPackBodyChars -gt 0 -and $packBody.Length -gt $maxPackBodyChars) {
        $cutoffMarker = "[truncated: pack body cutoff at $maxPackBodyChars chars]`n[do not assume remaining implementation]"
        $packBody = $packBody.Substring(0, $maxPackBodyChars) + "`n" + $cutoffMarker
        $packBodyTruncated = $true
        $effectiveBodyLen = $maxPackBodyChars
    }

    $perFileTruncated = @(
        $scrubbedFiles |
            Where-Object {
                [bool](Get-MetraProp -Object $_ -Name 'truncated' -Default $false)
            } |
            ForEach-Object { [string]$_.path }
    )

    $omittedByFileCap = @($(Get-MetraProp -Object $reduced -Name 'OmittedByFileCap' -Default @()) | ForEach-Object { $_ })
    $docsCollapsed = @($(Get-MetraProp -Object $reduced -Name 'DocsCollapsed' -Default @()) | ForEach-Object { $_ })

    $sidecarNames = @('(docs)', '(docs-collapsed)', '(outside-touch-set)')
    $fileFidelityLines = New-Object System.Collections.Generic.List[string]
    $truncatedFileCount = 0
    $anyNonA = $false

    foreach ($span in $spans) {
        $path = [string]$span.path
        $fileTrunc = [bool]$span.truncated
        if ($fileTrunc) { $truncatedFileCount++ }

        $packPartial = $false
        $packOmitted = $false
        if ($packBodyTruncated) {
            if ([int]$span.start -ge $effectiveBodyLen) {
                $packOmitted = $true
            }
            elseif ([int]$span.end -gt $effectiveBodyLen) {
                $packPartial = $true
            }
        }

        $gradeLine = $null
        if ($sidecarNames -contains $path) {
            $gradeLine = "${path}: Grade C (summary only)"
            $anyNonA = $true
        }
        elseif ($packOmitted) {
            $gradeLine = "${path}: Grade C (omitted by pack body cap)"
            $anyNonA = $true
        }
        elseif ($packPartial -and $fileTrunc) {
            $gradeLine = "${path}: Grade B (file truncated; pack cutoff)"
            $anyNonA = $true
        }
        elseif ($packPartial) {
            $gradeLine = "${path}: Grade B (pack cutoff)"
            $anyNonA = $true
        }
        elseif ($fileTrunc) {
            $gradeLine = "${path}: Grade B (file truncated)"
            $anyNonA = $true
        }
        else {
            $gradeLine = "${path}: Grade A"
        }
        [void]$fileFidelityLines.Add($gradeLine)
    }

    foreach ($omitPath in $omittedByFileCap) {
        [void]$fileFidelityLines.Add("${omitPath}: Grade C (omitted by file cap)")
        $anyNonA = $true
    }
    foreach ($docPath in $docsCollapsed) {
        # Paths already represented by (docs-collapsed) sidecar; still list Grade C for reviewer scan.
        if ($packFileList -contains $docPath) { continue }
        [void]$fileFidelityLines.Add("${docPath}: Grade C (docs collapsed)")
        $anyNonA = $true
    }

    if (@($omittedByFileCap).Count -gt 0) { $anyNonA = $true }

    $sourceChars = 0
    $visibleChars = 0
    foreach ($span in $spans) {
        if ($sidecarNames -contains [string]$span.path) { continue }

        $oc = [int]$span.originalChars
        if ($oc -le 0) {
            $oc = ([string]$span.content).Length
        }
        $sourceChars += $oc

        $vc = [int]$span.visibleChars
        if ($vc -le 0) {
            $vc = $oc
        }
        if ($vc -gt $oc) { $vc = $oc }

        $packPartial = $false
        $packOmitted = $false
        if ($packBodyTruncated) {
            if ([int]$span.start -ge $effectiveBodyLen) {
                $packOmitted = $true
            }
            elseif ([int]$span.end -gt $effectiveBodyLen) {
                $packPartial = $true
            }
        }

        if ($packOmitted) {
            continue
        }
        if ($packPartial) {
            # Approximate visible source chars from how much of this segment fit before pack cutoff.
            $headerLen = ("### $($span.path) [$($span.class)]`n").Length
            $fit = [math]::Max(0, $effectiveBodyLen - [int]$span.start - $headerLen)
            if ($fit -lt $vc) { $vc = $fit }
        }
        $visibleChars += $vc
    }
    # Include omitted-by-cap originals when present on input Files
    $inputByPath = @{}
    foreach ($f in @($Files)) {
        $p = ([string](Get-MetraProp -Object $f -Name 'path' -Default '')).Replace('\', '/')
        if (-not [string]::IsNullOrWhiteSpace($p)) {
            $inputByPath[$p] = [string](Get-MetraProp -Object $f -Name 'content' -Default '')
        }
    }
    foreach ($omitPath in $omittedByFileCap) {
        $norm = ([string]$omitPath).Replace('\', '/')
        if ($inputByPath.ContainsKey($norm)) {
            $sourceChars += $inputByPath[$norm].Length
        }
    }

    $coverage = -1.0
    if ($sourceChars -gt 0) {
        $pct = 100.0 * $visibleChars / $sourceChars
        if ($pct -gt 100.0) { $pct = 100.0 }
        $coverage = [math]::Round($pct, 1)
    }

    $fidelity = if ($anyNonA -or $packBodyTruncated) { 'partial' } else { 'full' }

    $evidenceBlock = Format-MetraInspectEvidenceFidelityBlock `
        -Fidelity $fidelity `
        -FilesIncluded $packFileList.Count `
        -BodyChars $packBody.Length `
        -VisibleChars $visibleChars `
        -SourceChars $sourceChars `
        -BodyCoveragePercent $coverage `
        -TruncatedFiles $truncatedFileCount `
        -OmittedByFileCap @($omittedByFileCap).Count `
        -FileFidelityLines @($fileFidelityLines.ToArray())

    $allPaths = @($Files | ForEach-Object { ([string]$_.path).Replace('\', '/') })
    $testCatalog = Get-MetraInspectPesterTestCatalogText -Root $Root -RelativePaths $allPaths
    $manifest = Format-MetraInspectPackManifest -Profile $Profile `
        -MaxFiles $maxFiles -MaxBytesPerFile $maxBytesPerFile -MaxPackBodyChars $maxPackBodyChars `
        -FilesIncluded $packFileList -PerFileTruncated $perFileTruncated `
        -OmittedByFileCap $omittedByFileCap `
        -DocsCollapsed $docsCollapsed `
        -PackBodyTruncated:$packBodyTruncated -PackBodyChars $packBody.Length `
        -EvidenceFidelity $evidenceBlock

    return [PSCustomObject]@{
        Body              = $packBody
        FileList          = $packFileList
        Manifest          = $manifest
        TestCatalog       = $testCatalog
        PackBodyTruncated = $packBodyTruncated
        Reduced           = $reduced
        ScrubbedFiles     = $scrubbedFiles
        EvidenceFidelity  = $evidenceBlock
        Fidelity          = $fidelity
    }
}

function Test-MetraInspectRelativePathInA2DeskScope {
    <#
    .SYNOPSIS
        True when a repo-relative path belongs to an A2 desk split pack (stub + playbooks).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RelativePath
    )

    $p = ([string]$RelativePath).Replace('\', '/').Trim()
    while ($p.StartsWith('./', [System.StringComparison]::Ordinal)) {
        $p = $p.Substring(2)
    }
    if ($p -ieq 'AGENTS.md') { return $true }
    if ($p -like 'docs/playbooks/*') { return $true }
    return $false
}

function Get-MetraInspectA2DeskRelativePaths {
    <#
    .SYNOPSIS
        Sorted AGENTS.md plus docs/playbooks/*.md paths under a project root.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root
    )

    $agentsPath = Join-Path $Root 'AGENTS.md'
    if (-not (Test-Path -LiteralPath $agentsPath -PathType Leaf)) {
        throw 'A2 desk pack requires AGENTS.md at project root.'
    }

    $paths = New-Object System.Collections.Generic.List[string]
    [void]$paths.Add('AGENTS.md')

    $playbookDir = Join-Path $Root 'docs/playbooks'
    if (Test-Path -LiteralPath $playbookDir -PathType Container) {
        $rootFull = [System.IO.Path]::GetFullPath($Root)
        if (-not $rootFull.EndsWith([System.IO.Path]::DirectorySeparatorChar)) {
            $rootFull = $rootFull + [System.IO.Path]::DirectorySeparatorChar
        }
        Get-ChildItem -LiteralPath $playbookDir -Filter '*.md' -File -Recurse -ErrorAction Stop |
            ForEach-Object {
                $rel = $_.FullName.Substring($rootFull.Length).Replace('\', '/')
                [void]$paths.Add($rel)
            }
    }

    return @($paths.ToArray() | Sort-Object -Unique)
}

function Get-MetraInspectA2DeskPackFiles {
    <#
    .SYNOPSIS
        Builds A2 desk pack file objects from disk, preferring git diff bodies when present.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [object[]]$DiffFiles = @()
    )

    $diffByPath = @{}
    foreach ($f in @($DiffFiles)) {
        $p = ([string](Get-MetraProp -Object $f -Name 'path' -Default '')).Replace('\', '/')
        if ([string]::IsNullOrWhiteSpace($p)) { continue }
        if (-not (Test-MetraInspectRelativePathInA2DeskScope -RelativePath $p)) { continue }
        $diffByPath[$p] = $f
    }

    $files = New-Object System.Collections.Generic.List[object]
    foreach ($rel in @(Get-MetraInspectA2DeskRelativePaths -Root $Root)) {
        if ($diffByPath.ContainsKey($rel)) {
            [void]$files.Add($diffByPath[$rel])
            continue
        }

        $full = Join-Path $Root ($rel -replace '/', [System.IO.Path]::DirectorySeparatorChar)
        if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { continue }

        $raw = Get-Content -LiteralPath $full -Raw -Encoding utf8 -ErrorAction Stop
        if ($null -eq $raw) { $raw = '' }
        $prefix = "A2 DESK FILE: $rel`nFull file from disk (not a git diff)."
        [void]$files.Add([PSCustomObject]@{
                path    = $rel
                content = "$prefix`n$raw"
            })
    }

    return @($files.ToArray())
}

function Format-MetraInspectA2DeskAuditSummary {
    <#
    .SYNOPSIS
        Stub line budget audit plus playbook counts for A2 desk packs.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [string[]]$DeskPaths = @()
    )

    $agentsPath = Join-Path $Root 'AGENTS.md'
    $audit = Get-MetraAgentsLineAuditForPath -AgentsPath $agentsPath

    $playbookPaths = @(
        @($DeskPaths) |
            Where-Object { (Test-MetraInspectRelativePathInA2DeskScope -RelativePath $_) -and ($_ -notlike 'AGENTS.md') }
    )
    $playbookLines = 0
    foreach ($rel in $playbookPaths) {
        $full = Join-Path $Root ($rel -replace '/', [System.IO.Path]::DirectorySeparatorChar)
        if (Test-Path -LiteralPath $full -PathType Leaf) {
            $playbookLines += Get-MetraFilePhysicalLineCount -Path $full
        }
    }

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('## A2 desk audit')
    [void]$sb.AppendLine([string]$audit.Message)
    [void]$sb.AppendLine("Playbooks: $($playbookPaths.Count) files, $playbookLines total lines under docs/playbooks/")
    [void]$sb.AppendLine('Scope: AGENTS.md stub + docs/playbooks/*.md only (other working-tree changes excluded).')
    return $sb.ToString().TrimEnd()
}

function Format-MetraInspectPackMarkdown {
    [CmdletBinding()]
    param(
        [ValidateSet('diff', 'plan', 'agents')][string]$Mode,
        [object[]]$Findings = @(),
        [string]$PackBody,
        [string[]]$PackFileList = @(),
        [string]$AssessedReportPath,
        [string]$InspectedAtUtc,
        [string]$Engine,
        [string]$Model,
        [switch]$ExternalOnly,
        [switch]$Stale,
        [string]$StaleDetail,
        [string]$PlanPath,
        [string]$Project,
        [string]$Root,
        [string[]]$AssessedFilesFallback = @(),
        [string]$PackManifest,
        [string]$TestCatalog,
        [string]$AgentsAuditSummary,
        [string]$ContentHash
    )

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('# Metra Inspect pack (external review lane)')
    [void]$sb.AppendLine('')
    if ($ExternalOnly) {
        [void]$sb.AppendLine('External-only: no Ask engine run.')
    }
    [void]$sb.AppendLine("Mode: $Mode")
    if ($ExternalOnly) {
        [void]$sb.AppendLine('Assessed report: (none - External-only pack)')
        [void]$sb.AppendLine("PackedAtUtc: $InspectedAtUtc")
        [void]$sb.AppendLine('Model: (none - External-only pack)')
    }
    else {
        [void]$sb.AppendLine("Assessed report: $AssessedReportPath")
        [void]$sb.AppendLine("InspectedAtUtc: $InspectedAtUtc")
        [void]$sb.AppendLine("Model: $Engine / $Model")
    }
    if (-not [string]::IsNullOrWhiteSpace($Project)) {
        $rootBit = if (-not [string]::IsNullOrWhiteSpace($Root)) { " ($Root)" } else { '' }
        [void]$sb.AppendLine("Project: $Project$rootBit")
    }
    if ($Mode -eq 'diff') {
        $hashOut = if (-not [string]::IsNullOrWhiteSpace($ContentHash)) { $ContentHash } else { '(none)' }
        [void]$sb.AppendLine("contentHash: $hashOut")
    }
    if (-not [string]::IsNullOrWhiteSpace($PackManifest)) {
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine($PackManifest)
    }
    if (-not [string]::IsNullOrWhiteSpace($AgentsAuditSummary)) {
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine($AgentsAuditSummary)
    }
    if ($Stale) {
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine('WARNING: Findings are from the assessed report; appendix body is rebuilt from current disk (not the assessed snapshot).')
        [void]$sb.AppendLine($StaleDetail)
        [void]$sb.AppendLine('Re-run inspect, then pack, if you need findings that match current disk.')
    }
    [void]$sb.AppendLine('')
    if ($Mode -eq 'diff') {
        [void]$sb.AppendLine('Reviewer preamble: classify every concern as exactly one of:')
        [void]$sb.AppendLine('1. Observed - cite visible pack text only; may be defects with severity.')
        [void]$sb.AppendLine('2. Missing visibility - Grade B/C or truncated/cutoff marker; state what cannot be determined. A finding classified as Missing visibility must not also be reported as a defect.')
        [void]$sb.AppendLine('3. Recommendation - optional; must not be reported as a defect when the implementation body is not visible.')
        [void]$sb.AppendLine('Do not report missing protections when the implementation body is not visible. Do not infer missing protections from Grade B/C files.')
        [void]$sb.AppendLine('Review topics (not a license to invent): validation, ShouldProcess honesty, path safety, fail-closed edges, credential exposure, error handling. Inspect loop regression revert is fingerprint/touch-set based (not whole-tree High/Medium counts) and manifest-only plus warn on extras (not auto-delete unlisted files) by design.')
    }
    elseif ($Mode -eq 'agents') {
        [void]$sb.AppendLine('Reviewer preamble: classify concerns as Observed, Missing visibility, or Recommendation. A finding classified as Missing visibility must not also be reported as a defect. Do not report missing protections when the implementation body is not visible.')
        [void]$sb.AppendLine('Review A2 desk split - stub under line budget, playbook index and safety ceilings in stub only, loadWhen/front matter on playbooks, provenance lines, content parity with pre-split AGENTS (done-when / On hard stop preserved), no procedure warehouse in stub, playbook bodies not always-on.')
    }
    else {
        [void]$sb.AppendLine('Reviewer preamble: classify concerns as Observed, Missing visibility, or Recommendation. A finding classified as Missing visibility must not also be reported as a defect. Do not report missing protections when plan text is truncated or not visible.')
        [void]$sb.AppendLine('Review plan for scope discipline, root isolation, recommend-only / no auto-act, naming collisions, phase boundaries, fail-closed edges, acceptance criteria.')
    }
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('## Findings')
    if ($ExternalOnly) {
        [void]$sb.AppendLine('(none - External-only pack; no Ask engine run)')
    }
    else {
        foreach ($f in @($Findings)) {
            $lineBit = if ($null -ne $f.line -and "$($f.line)" -ne '') { ":$($f.line)" } else { '' }
            [void]$sb.AppendLine(("- [{0}/{1}] {2} {3}{4}: {5}" -f $f.severity, $f.confidence, $f.category, $f.file, $lineBit, $f.finding))
            if ($f.recommendation) { [void]$sb.AppendLine("  Recommendation: $($f.recommendation)") }
            if ($f.evidence) { [void]$sb.AppendLine("  Evidence: $($f.evidence)") }
        }
        if (@($Findings).Count -eq 0) {
            [void]$sb.AppendLine('(none)')
        }
    }

    [void]$sb.AppendLine('')
    if ($Mode -eq 'plan') {
        [void]$sb.AppendLine('## Plan (current disk scrub)')
        [void]$sb.AppendLine("Path: $PlanPath")
        [void]$sb.AppendLine('')
        [void]$sb.AppendLine($(if ($null -eq $PackBody) { '' } else { $PackBody }))
    }
    else {
        $sectionTitle = if ($Mode -eq 'agents') { '## A2 desk split (current disk scrub)' } else { '## Diff (current disk scrub)' }
        [void]$sb.AppendLine($sectionTitle)
        $filesLine = @($PackFileList)
        if ($filesLine.Count -eq 0) {
            $filesLine = @($AssessedFilesFallback | ForEach-Object { $_ })
        }
        [void]$sb.AppendLine(('Files: ' + (($filesLine | ForEach-Object { $_ }) -join ', ')))
        [void]$sb.AppendLine('')
        if ([string]::IsNullOrWhiteSpace($PackBody)) {
            [void]$sb.AppendLine('(body unavailable - re-run inspect)')
        }
        else {
            [void]$sb.AppendLine($PackBody)
        }
        if (-not [string]::IsNullOrWhiteSpace($TestCatalog)) {
            [void]$sb.AppendLine('')
            [void]$sb.AppendLine($TestCatalog)
        }
    }

    return $sb.ToString()
}

function Move-MetraInspectStagedPartial {
    <#
    .SYNOPSIS
        Promote one staged .partial onto its final path (test seam for promote-failure inject).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PartialPath,
        [Parameter(Mandatory)][string]$FinalPath
    )

    Move-Item -LiteralPath $PartialPath -Destination $FinalPath -Force
}

function Copy-MetraInspectRollbackRestore {
    <#
    .SYNOPSIS
        Restore one prior-final from .rollback via Copy-Item (keeps backup until full set succeeds).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RollbackPath,
        [Parameter(Mandatory)][string]$FinalPath
    )

    Copy-Item -LiteralPath $RollbackPath -Destination $FinalPath -Force
}

function Publish-MetraInspectStagedFileSet {
    <#
    .SYNOPSIS
        Stage sibling texts as .partial, snapshot priors, promote as one generation, restore on failure.
    .NOTES
        Visible finals remain one prior generation when any promote step fails.
        Rollback files are deleted only after successful restore or when promotion never started.
        -ContainerRoot is required: every Final must stay under that root.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ContainerRoot,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Items
    )

    $rootFull = [System.IO.Path]::GetFullPath($ContainerRoot)
    if (-not (Test-Path -LiteralPath $rootFull -PathType Container)) {
        [void][System.IO.Directory]::CreateDirectory($rootFull)
        $rootFull = [System.IO.Path]::GetFullPath($rootFull)
    }

    $list = @($Items | Where-Object { $_ -and -not [string]::IsNullOrWhiteSpace([string]$_.Final) })
    if ($list.Count -eq 0) { return }

    foreach ($item in $list) {
        $finalCheck = [System.IO.Path]::GetFullPath([string]$item.Final)
        if (-not (Test-MetraPathWithinRoot -Path $finalCheck -Root $rootFull)) {
            throw ("Staged publish path escaped container root: {0}" -f $finalCheck)
        }
    }

    # Plain arrays - avoid Generic.List[object] "Argument types do not match" with PSCustomObject.
    $partials = @()
    $rollbacks = @()
    $promoteStarted = $false
    $preservedRollbacks = @()

    try {
        foreach ($item in $list) {
            $final = [System.IO.Path]::GetFullPath([string]$item.Final)
            $parent = Split-Path -Parent $final
            if ($parent -and -not (Test-Path -LiteralPath $parent)) {
                [void][System.IO.Directory]::CreateDirectory($parent)
            }
            $partial = "$final.partial"
            Write-MetraAtomicUtf8Text -Path $partial -Text ([string]$item.Text)
            $partials += $partial
        }

        foreach ($item in $list) {
            $final = [System.IO.Path]::GetFullPath([string]$item.Final)
            $rollback = "$final.rollback"
            $hadPrior = $false
            if (Test-Path -LiteralPath $final -PathType Leaf) {
                Copy-Item -LiteralPath $final -Destination $rollback -Force
                $hadPrior = $true
            }
            $rollbacks += [PSCustomObject]@{
                Final     = $final
                Rollback  = $rollback
                HadPrior  = $hadPrior
                Preserve  = $false
            }
        }

        $promoteStarted = $true
        foreach ($item in $list) {
            $final = [System.IO.Path]::GetFullPath([string]$item.Final)
            $partial = "$final.partial"
            Move-MetraInspectStagedPartial -PartialPath $partial -FinalPath $final
            $partials = @($partials | Where-Object { $_ -ne $partial })
        }

        foreach ($rb in $rollbacks) {
            if ($rb.Rollback -and (Test-Path -LiteralPath $rb.Rollback -PathType Leaf)) {
                Remove-Item -LiteralPath $rb.Rollback -Force -ErrorAction SilentlyContinue
            }
        }
        $rollbacks = @()
    }
    catch {
        $restoreFailed = $false
        if ($promoteStarted) {
            foreach ($rb in $rollbacks) {
                try {
                    if ($rb.HadPrior -and (Test-Path -LiteralPath $rb.Rollback -PathType Leaf)) {
                        # Copy keeps .rollback until every prior member is restored.
                        Copy-MetraInspectRollbackRestore -RollbackPath $rb.Rollback -FinalPath $rb.Final
                    }
                    elseif (-not $rb.HadPrior) {
                        if (Test-Path -LiteralPath $rb.Final -PathType Leaf) {
                            Remove-Item -LiteralPath $rb.Final -Force -ErrorAction Stop
                        }
                    }
                    else {
                        $restoreFailed = $true
                    }
                }
                catch {
                    $restoreFailed = $true
                }
            }
            if ($restoreFailed) {
                foreach ($rb in $rollbacks) {
                    if ($rb.HadPrior -and (Test-Path -LiteralPath $rb.Rollback -PathType Leaf)) {
                        $rb.Preserve = $true
                        $preservedRollbacks += [string]$rb.Rollback
                    }
                }
            }
            else {
                foreach ($rb in $rollbacks) {
                    if ($rb.Rollback -and (Test-Path -LiteralPath $rb.Rollback -PathType Leaf)) {
                        Remove-Item -LiteralPath $rb.Rollback -Force -ErrorAction SilentlyContinue
                    }
                }
                $rollbacks = @()
            }
        }
        $extra = ''
        if ($preservedRollbacks.Count -gt 0) {
            $extra = (' Preserved rollback(s) for operator recovery: {0}.' -f ($preservedRollbacks -join '; '))
        }
        throw ("{0}{1}" -f $_.Exception.Message, $extra)
    }
    finally {
        foreach ($p in $partials) {
            if ($p -and (Test-Path -LiteralPath $p -PathType Leaf)) {
                Remove-Item -LiteralPath $p -Force -ErrorAction SilentlyContinue
            }
        }
        foreach ($rb in $rollbacks) {
            if ($rb.Preserve) { continue }
            if ($rb.Rollback -and (Test-Path -LiteralPath $rb.Rollback -PathType Leaf)) {
                Remove-Item -LiteralPath $rb.Rollback -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

function Get-MetraInspectDiagnosticPackPath {
    <#
    .SYNOPSIS
        Path of the diagnostic-only (stale, not importable) diff pack for a slot.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SlotKey)

    $packPath = Get-MetraInspectPackPath -SlotKey $SlotKey -Mode 'diff'
    return (Join-Path ([System.IO.Path]::GetDirectoryName($packPath)) 'pack-diff.diagnostic.md')
}

function Write-MetraInspectDiagnosticPack {
    <#
    .SYNOPSIS
        Writes a stale diff pack as DIAGNOSTIC / NOT IMPORTABLE output: pack text only, no
        contentHash, no handoff / review-manifest / review-state. Retires any
        existing contract set for the slot so nothing can send or import against it.
    .NOTES
        -PackPath must be the slot's own pack-diff.md; anything else throws before any write or delete.
        Order: the diagnostic file is written first; only then are the contract files removed.
        If a delete fails partway, the function throws and the contract is left partly retired.
        That state is safe: the diagnostic file is present and at least handoff.md is gone or some
        file is missing, so Assert-MetraInspectReviewContractComplete makes both review import and
        gate affirm refuse until a fresh pack rebuilds the full contract.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PackText,
        [Parameter(Mandatory)][string]$SlotKey,
        [Parameter(Mandatory)][string]$PackPath,
        [switch]$NoClipboard
    )

    $expectedPack = [System.IO.Path]::GetFullPath((Get-MetraInspectPackPath -SlotKey $SlotKey -Mode 'diff'))
    $givenPack = [System.IO.Path]::GetFullPath($PackPath)
    if (-not [string]::Equals($expectedPack, $givenPack, [System.StringComparison]::OrdinalIgnoreCase)) {
        throw ("Refusing to write a diagnostic pack for {0}: -PackPath '{1}' is not the slot's pack-diff.md ('{2}'). Nothing was written or deleted." -f $SlotKey, $PackPath, $expectedPack)
    }

    $diagPath = Get-MetraInspectDiagnosticPackPath -SlotKey $SlotKey
    $body = [regex]::Replace($PackText, '(?m)^\s*contentHash\s*:.*(\r?\n)?', '')
    $banner = "> DIAGNOSTIC ONLY - NOT IMPORTABLE. This stale pack has no contentHash and no review contract (handoff, review-manifest, review-state). No review can be sent to BoodleBox/Copilot or imported against it. Re-run .\metra.ps1 inspect -Name $SlotKey and pack again for a reviewable pack.`n`n"
    $text = $banner + $body

    # Write the diagnostic file first (atomic temp + move). Only once it is safely on disk is the
    # earlier contract retired; a failed write leaves the contract exactly as it was.
    try {
        Write-MetraAtomicUtf8Text -Path $diagPath -Text $text -ErrorAction Stop
        if (-not (Test-Path -LiteralPath $diagPath -PathType Leaf)) {
            throw "the file is not on disk after the write"
        }
    }
    catch {
        Remove-Item -LiteralPath "$diagPath.tmp" -Force -ErrorAction SilentlyContinue
        throw ("Could not write the diagnostic pack {0}: {1}. The earlier review contract for {2} was left unchanged." -f $diagPath, $_.Exception.Message, $SlotKey)
    }

    $contract = Get-MetraInspectReviewContractPaths -SlotKey $SlotKey
    $retired = @()
    foreach ($f in @($contract.HandoffPath, $contract.ManifestPath, $contract.ReviewStatePath, $PackPath)) {
        if ($f -and (Test-Path -LiteralPath $f -PathType Leaf)) {
            Remove-Item -LiteralPath $f -Force -ErrorAction Stop
            $retired += [System.IO.Path]::GetFileName($f)
        }
    }
    Write-Host ("Diagnostic pack (not importable): {0}" -f $diagPath)
    if ($retired.Count -gt 0) {
        Write-Host ("Retired the earlier review contract for {0}: {1}" -f $SlotKey, ($retired -join ', '))
    }
    $clipped = $false
    if (-not $NoClipboard) {
        try { Set-Clipboard -Value $text -ErrorAction Stop; $clipped = $true } catch { }
    }
    return [PSCustomObject]@{
        Path             = $diagPath
        Stale            = $true
        Diagnostic       = $true
        Mode             = 'diff'
        SlotKey          = $SlotKey
        Text             = $text
        Skipped          = $false
        Clipboard        = $clipped
        LocalHandoff     = $null
        LocalManifest    = $null
        LocalReviewState = $null
        Retired          = @($retired)
    }
}

function Get-MetraInspectPackShouldProcessTarget {
    <#
    .SYNOPSIS
        ShouldProcess / -WhatIf target for Write-MetraInspectPackArtifact: the file actually written.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey,
        [Parameter(Mandatory)][string]$PackPath,
        [switch]$DiagnosticOnly
    )
    if ($DiagnosticOnly) { return (Get-MetraInspectDiagnosticPackPath -SlotKey $SlotKey) }
    return $PackPath
}

function Get-MetraInspectPackShouldProcessMessage {
    <#
    .SYNOPSIS
        ShouldProcess / -WhatIf text for Write-MetraInspectPackArtifact; must say what the write does.
    #>
    [CmdletBinding()]
    param(
        [string]$Mode = 'diff',
        [switch]$DiagnosticOnly,
        [switch]$NoClipboard
    )
    if ($DiagnosticOnly) {
        $d = 'Retire the review contract (handoff/review-manifest/review-state/pack-diff.md) and write DIAGNOSTIC ONLY pack-diff.diagnostic.md (stale, no contentHash, not importable)'
        if ($NoClipboard) { return $d }
        return "$d and copy it to clipboard"
    }
    if ($Mode -eq 'diff') {
        if ($NoClipboard) { return 'Write inspect pack plus handoff/review-manifest/review-state' }
        return 'Write inspect pack plus handoff/review-manifest/review-state and copy pack to clipboard'
    }
    if ($NoClipboard) { return 'Write inspect pack' }
    return 'Write inspect pack and copy to clipboard'
}

function Write-MetraInspectPackArtifact {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$PackText,
        [Parameter(Mandatory)][string]$SlotKey,
        [ValidateSet('diff', 'plan', 'agents')][string]$Mode,
        [switch]$Stale,
        [switch]$NoClipboard,
        [string]$ContentHash
    )

    if ([string]::IsNullOrWhiteSpace($SlotKey)) { $SlotKey = 'default' }
    $packPath = Get-MetraInspectPackPath -SlotKey $SlotKey -Mode $Mode
    $diagnosticOnly = ($Mode -eq 'diff' -and $Stale -and [string]::IsNullOrWhiteSpace($ContentHash))
    $shouldMsg = Get-MetraInspectPackShouldProcessMessage -Mode $Mode -DiagnosticOnly:$diagnosticOnly -NoClipboard:$NoClipboard
    $shouldTarget = Get-MetraInspectPackShouldProcessTarget -SlotKey $SlotKey -PackPath $packPath -DiagnosticOnly:$diagnosticOnly
    if (-not $PSCmdlet.ShouldProcess($shouldTarget, $shouldMsg)) {
        return [PSCustomObject]@{
            Path             = $packPath
            Stale            = $Stale
            Mode             = $Mode
            SlotKey          = $SlotKey
            Text             = $PackText
            Skipped          = $true
            Clipboard        = $false
            LocalHandoff     = $null
            LocalManifest    = $null
            LocalReviewState = $null
        }
    }

    [void](Ensure-MetraInspectSlotDirectory -SlotKey $SlotKey)

    # A stale diff pack with no contentHash is diagnostic output, not a review contract: write only
    # pack-diff.diagnostic.md, retire any contract set (handoff / manifest / review-state /
    # pack-diff.md) so neither BoodleBox, Copilot nor a review import can pick up a stale identity,
    # and never fall back to the current hash for it.
    if ($diagnosticOnly) {
        return (Write-MetraInspectDiagnosticPack -PackText $PackText -SlotKey $SlotKey -PackPath $packPath -NoClipboard:$NoClipboard)
    }

    if ($PackText.Length -gt 500000) {
        Write-Host 'Pack is large; prefer opening the pack file in the configured reviewer instead of clipboard paste.' -ForegroundColor Yellow
    }

    $localHandoff = $null
    $localManifest = $null
    $localReviewState = $null
    $clipped = $false

    if ($Mode -eq 'diff') {
        try {
            $hashForContract = $ContentHash
            if ([string]::IsNullOrWhiteSpace($hashForContract)) {
                $hashForContract = Get-MetraInspectDiffContentHash -SlotKey $SlotKey
            }
            if ([string]::IsNullOrWhiteSpace($hashForContract)) {
                throw 'Cannot publish review contract pack: contentHash is empty.'
            }
            $contractPaths = Get-MetraInspectReviewContractPaths -SlotKey $SlotKey
            $prior = Resolve-MetraInspectPackPriorContentHash -SlotKey $SlotKey -NewContentHash $hashForContract
            $files = @(Get-MetraInspectPackFileListFromText -PackText $PackText)
            $excl = Get-MetraInspectPackExclusionsFromText -PackText $PackText
            $handoffText = Format-MetraInspectShareHandoff -Project $SlotKey -ContentHash $hashForContract
            $manifestText = Format-MetraInspectReviewManifest -Product $SlotKey -ContentHash $hashForContract `
                -PriorReviewedContentHash $prior -ChangedPaths $files `
                -OmittedByFileCap @($excl.OmittedByFileCap) -DocsCollapsed @($excl.DocsCollapsed) `
                -GradeBC @($excl.GradeBC)
            $stateText = New-MetraInspectReviewStateForPack -SlotKey $SlotKey -ContentHash $hashForContract -PriorContentHash $prior

            # Contracts before pack-diff; rollback restores prior generation if any promote fails.
            Publish-MetraInspectStagedFileSet -ContainerRoot $contractPaths.SlotRoot -Items @(
                [PSCustomObject]@{ Final = $contractPaths.HandoffPath; Text = $handoffText }
                [PSCustomObject]@{ Final = $contractPaths.ManifestPath; Text = $manifestText }
                [PSCustomObject]@{ Final = $contractPaths.ReviewStatePath; Text = $stateText }
                [PSCustomObject]@{ Final = $packPath; Text = $PackText }
            )
            # A reviewable pack replaces any earlier diagnostic-only pack for this slot.
            Remove-Item -LiteralPath (Get-MetraInspectDiagnosticPackPath -SlotKey $SlotKey) -Force -ErrorAction SilentlyContinue

            $localHandoff = $contractPaths.HandoffPath
            $localManifest = $contractPaths.ManifestPath
            $localReviewState = $contractPaths.ReviewStatePath
            Write-Host ("Pack file: {0}" -f $packPath)
            Write-Host ("Review handoff: {0}" -f $localHandoff)
            Write-Host ("review manifest: {0}" -f $localManifest)
            Write-Host ("review-state: {0}" -f $localReviewState)

            if (-not $NoClipboard) {
                try {
                    Set-Clipboard -Value $PackText -ErrorAction Stop
                    Write-Host 'code review pack copied to clipboard.'
                    $clipped = $true
                }
                catch {
                    Write-Host 'Clipboard unavailable; pack written to file only.'
                }
            }

        }
        catch {
            $publishDetail = $_.Exception.Message
            if ([string]::IsNullOrWhiteSpace($publishDetail)) {
                $publishDetail = [string]$_
            }
            if ([string]::IsNullOrWhiteSpace($publishDetail) -and $null -ne $_.Exception.InnerException) {
                $publishDetail = [string]$_.Exception.InnerException.Message
            }
            if ([string]::IsNullOrWhiteSpace($publishDetail)) {
                $publishDetail = 'unknown publish failure'
            }
            throw ("IncompleteContract: diff pack was not published without a matching handoff/manifest/review-state set. {0}" -f $publishDetail)
        }
    }
    else {
        Write-MetraAtomicUtf8Text -Path $packPath -Text $PackText
        Write-Host ("Pack file: {0}" -f $packPath)
        if (-not $NoClipboard) {
            try {
                Set-Clipboard -Value $PackText -ErrorAction Stop
                Write-Host 'code review pack copied to clipboard.'
                $clipped = $true
            }
            catch {
                Write-Host 'Clipboard unavailable; pack written to file only.'
            }
        }
    }

    return [PSCustomObject]@{
        Path              = $packPath
        Stale             = $Stale
        Mode              = $Mode
        SlotKey           = $SlotKey
        Text              = $PackText
        Skipped           = $false
        Clipboard         = $clipped
        LocalHandoff      = $localHandoff
        LocalManifest     = $localManifest
        LocalReviewState  = $localReviewState
    }
}

function Publish-MetraInspectCodePackFromText {
    <#
    .SYNOPSIS
        Publish an already-built pack body as the review contract set (pack-diff + handoff +
        manifest + review-state) bound to an explicit contentHash.
        Used by Loom ship-cycle so composite multi-repo evidence is what external reviews.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$PackText,
        [Parameter(Mandatory)][string]$ContentHash,
        [switch]$NoClipboard
    )

    if ([string]::IsNullOrWhiteSpace($Name)) { throw 'Publish-MetraInspectCodePackFromText requires -Name.' }
    if ([string]::IsNullOrWhiteSpace($PackText)) { throw 'Publish-MetraInspectCodePackFromText requires non-empty -PackText.' }
    if ([string]::IsNullOrWhiteSpace($ContentHash)) { throw 'Publish-MetraInspectCodePackFromText requires -ContentHash.' }

    return Write-MetraInspectPackArtifact `
        -PackText $PackText `
        -SlotKey $Name.Trim() `
        -Mode diff `
        -ContentHash $ContentHash.Trim() `
        -NoClipboard:$NoClipboard
}

function Invoke-MetraInspectPackOnly {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [ValidateSet('diff', 'plan', 'agents')][string]$Mode = 'diff',
        [string]$Name,
        [switch]$Latest,
        [string]$Path,
        [string]$Fragment,
        [string]$Base,
        [AllowEmptyCollection()][string[]]$ForceInclude = @(),
        [switch]$NoClipboard,
        # Write a DIAGNOSTIC ONLY diff pack even though the last assess no longer matches the
        # tree: it goes to pack-diff.diagnostic.md with no contentHash, the review contract
        # files (handoff, review-manifest, review-state, pack-diff.md) are retired, and no
        # review can be imported against it.
        [switch]$AllowStale
    )

    $packBody = $null
    $packFileList = @()
    $planPathOut = $null
    $project = $null
    $root = $null
    $appendix = $null
    $packManifest = $null
    $agentsAuditSummary = $null
    $packedAtUtc = [datetime]::UtcNow.ToString('o')
    $bingProfile = Get-MetraInspectCodePackProfile

    if ($Mode -eq 'agents') {
        if ([string]::IsNullOrWhiteSpace($Name)) {
            throw 'A2 desk pack-only requires -Name <Project>.'
        }

        $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode diff
        if (-not $ctx.Ok) { throw $ctx.Error }
        $project = [string]$ctx.Project
        $root = [string]$ctx.Root

        $diff = Get-MetraInspectGitDiffFiles -Root $ctx.Root -Base $Base
        if ($diff.Warning) {
            Write-Host ("WARNING: {0}" -f $diff.Warning) -ForegroundColor Yellow
        }

        $deskFiles = @(Get-MetraInspectA2DeskPackFiles -Root $ctx.Root -DiffFiles $diff.Files)
        if ($deskFiles.Count -eq 0) {
            throw 'Nothing to pack (no AGENTS.md or docs/playbooks/*.md found).'
        }

        $deskPaths = @($deskFiles | ForEach-Object { [string]$_.path })
        $agentsAuditSummary = Format-MetraInspectA2DeskAuditSummary -Root $ctx.Root -DeskPaths $deskPaths

        $appendix = Build-MetraInspectPackDiffAppendix -Root $ctx.Root -Files $deskFiles -Profile review
        $packFileList = @($appendix.FileList)
        $packBody = [string]$appendix.Body
        $packManifest = [string]$appendix.Manifest
        if ($appendix.PackBodyTruncated) {
            Write-Host 'WARNING: A2 desk appendix truncated at code pack body cap.' -ForegroundColor Yellow
        }
    }
    elseif ($Mode -eq 'diff') {
        $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode diff
        if (-not $ctx.Ok) { throw $ctx.Error }
        $project = [string]$ctx.Project
        $root = [string]$ctx.Root

        $diff = Get-MetraInspectGitDiffFiles -Root $ctx.Root -Base $Base
        if ($diff.Empty) {
            throw 'Nothing to pack (no tracked diffs and no includable untracked files).'
        }
        if ($diff.WorkingTreeDirty -and $diff.Warning) {
            Write-Host ("WARNING: {0}" -f $diff.Warning) -ForegroundColor Yellow
        }

        $appendix = Build-MetraInspectPackDiffAppendix -Root $ctx.Root -Files $diff.Files -Profile review -ForceInclude $ForceInclude
        $packFileList = @($appendix.FileList)
        $packBody = [string]$appendix.Body
        $packManifest = [string]$appendix.Manifest
        if ($appendix.PackBodyTruncated) {
            Write-Host 'WARNING: Diff appendix truncated at code pack body cap; see Test catalog section for full Describe/It names.' -ForegroundColor Yellow
        }
    }
    else {
        if ([string]::IsNullOrWhiteSpace($Name)) {
            throw 'Plan pack-only requires -Name <Project>.'
        }

        $resolved = Resolve-MetraInspectPlanPath -Latest:$Latest -Path $Path -Fragment $Fragment
        if ($resolved.ListOnly) {
            Write-Host 'Recent plans (use -Latest, a filename fragment, or -Path; -Name required for non-list):'
            if (@($resolved.Matches).Count -eq 0) {
                Write-Host '  (none found)'
                return [PSCustomObject]@{ Listed = $true; Matches = @() }
            }
            foreach ($m in @($resolved.Matches)) {
                Write-Host ("  {0:u}  {1}" -f $m.LastWriteTimeUtc, $m.Path)
            }
            return [PSCustomObject]@{ Listed = $true; Matches = @($resolved.Matches) }
        }
        if (-not $resolved.Ok) {
            if (@($resolved.Matches).Count -gt 0) {
                Write-Host $resolved.Error -ForegroundColor Yellow
                foreach ($m in @($resolved.Matches)) {
                    Write-Host ("  {0}" -f $m.Path)
                }
            }
            throw $resolved.Error
        }

        Write-Host ("Resolved plan: {0}" -f $resolved.Path)

        $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode plan
        if (-not $ctx.Ok) { throw $ctx.Error }
        if ($ctx.Warning) { Write-Host $ctx.Warning -ForegroundColor Yellow }
        $project = [string]$ctx.Project
        $root = [string]$ctx.Root
        $planPathOut = [string]$resolved.Path

        $planFull = [System.IO.Path]::GetFullPath($planPathOut)
        if (-not (Test-MetraInspectPlanPathAllowed -Path $planFull -ProjectRoot $root)) {
            throw "Pack planPath must be under a known plan root: $planFull"
        }
        if (-not (Test-Path -LiteralPath $planFull -PathType Leaf)) {
            throw "Pack planPath missing on disk: $planFull"
        }

        $planText = Get-MetraInspectScrubbedPlanText -Path $planFull -MaxBytes ([int]$bingProfile.MaxPlanBytes)
        $packBody = [string]$planText.Text
        $packManifest = Format-MetraInspectPackManifest -Profile review `
            -MaxFiles 0 -MaxBytesPerFile 0 -MaxPackBodyChars ([int]$bingProfile.MaxPlanBytes) `
            -FilesIncluded @([string]$planPathOut) -PackBodyTruncated:([bool]$planText.Truncated) -PackBodyChars $packBody.Length
    }

    if ($WhatIfPreference) {
        Write-Host ("WhatIf: would write External-only pack mode={0} project={1}" -f $Mode, $project)
        return [PSCustomObject]@{
            WhatIf  = $true
            Mode    = $Mode
            Project = $project
            Root    = $root
            Skipped = $true
        }
    }

    $contentHash = ''
    $packStale = $false
    $missingIdentity = $false
    if ($Mode -eq 'diff' -and -not [string]::IsNullOrWhiteSpace($project)) {
        $contentHash = Get-MetraInspectDiffContentHash -SlotKey $project
        # pack-only packs today's tree but stamps the last assess hash. Only do that when the
        # assess still describes this tree (same base, same inputHash); otherwise a review of
        # today's code would be imported as a review of the old assess.
        $staleDetail = $null
        if (-not [string]::IsNullOrWhiteSpace($contentHash)) {
            $fresh = Get-MetraInspectDiffAssessFreshness -SlotKey $project
            if ($fresh.Source -eq 'assess') {
                $assess = Get-MetraInspectSlotDiffAssess -SlotKey $project
                $assessBase = [string](Get-MetraProp -Object $assess.report.provenance -Name 'base' -Default '')
                $askedBase = [string]$Base
                if (-not $askedBase.Trim().Equals($assessBase.Trim(), [StringComparison]::OrdinalIgnoreCase)) {
                    $staleDetail = ("The last assess used base '{0}', not '{1}'. Re-run .\metra.ps1 inspect -Name {2}{3}, then pack again." -f `
                            $(if ($assessBase) { $assessBase } else { '(working tree)' }), $(if ($askedBase) { $askedBase } else { '(working tree)' }),
                            $project, $(if ($askedBase) { " -Base $askedBase" } else { '' }))
                }
                elseif (-not $fresh.Fresh) {
                    $staleDetail = [string]$fresh.Detail
                }
            }
            elseif ($fresh.Source -eq 'unbound') {
                $staleDetail = [string]$fresh.Detail
            }
        }
        else {
            # No assess hash and no bound ship hash: nothing a review could be filed against.
            $missingIdentity = $true
            $staleDetail = ("There is no diff assess hash and no bound ship hash for {0}, so the pack would have no review identity. Run .\metra.ps1 inspect -Name {0}{1} first (or bite pack for a ship), then pack again." -f `
                    $project, $(if (-not [string]::IsNullOrWhiteSpace($Base)) { " -Base $Base" } else { '' }))
        }
        if ($staleDetail) {
            if (-not $AllowStale) {
                $keyHint = 'If the Ask engine cannot run, fix it first (for a key error: .\metra.ps1 keys set -Root work -Force, or .\metra.ps1 keys set -Root personal -Force).'
                $allowHint = '-AllowStale writes a DIAGNOSTIC ONLY pack (pack-diff.diagnostic.md) with no contentHash; it is not importable, and the review contract files (handoff, review-manifest, review-state, pack-diff.md) are removed.'
                if ($missingIdentity) {
                    throw ("Refusing to pack {0}: no review identity. {1} {2} {3}" -f $project, $staleDetail, $keyHint, $allowHint)
                }
                throw ("Refusing to pack {0}: the last diff assess is stale. {1} {2} {3}" -f $project, $staleDetail, $keyHint, $allowHint)
            }
            $packStale = $true
            $contentHash = ''
            Write-Host ''
            Write-Host '==================================================================' -ForegroundColor Red
            Write-Host (" STALE PACK for {0}: {1}" -f $project, $staleDetail) -ForegroundColor Red
            Write-Host ' DIAGNOSTIC ONLY: written to pack-diff.diagnostic.md with NO contentHash. The review contract' -ForegroundColor Red
            Write-Host ' (handoff, review-manifest, review-state, pack-diff.md) is retired; no review can be imported or affirmed.' -ForegroundColor Red
            Write-Host '==================================================================' -ForegroundColor Red
        }
    }
    $packText = Format-MetraInspectPackMarkdown -Mode $Mode -Findings @() -PackBody $packBody -PackFileList $packFileList `
        -ExternalOnly -Project $project -Root $root -PlanPath $planPathOut -InspectedAtUtc $packedAtUtc `
        -PackManifest $packManifest `
        -TestCatalog $(if (($Mode -eq 'diff' -or $Mode -eq 'agents') -and $appendix) { [string]$appendix.TestCatalog } else { $null }) `
        -AgentsAuditSummary $agentsAuditSummary `
        -Stale:$packStale -StaleDetail $(if ($packStale) { $staleDetail } else { $null }) `
        -ContentHash $contentHash

    return Write-MetraInspectPackArtifact -PackText $packText -Mode $Mode -SlotKey $project -Stale:$packStale -ContentHash $contentHash -NoClipboard:$NoClipboard
}

function Invoke-MetraInspectPack {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [ValidateSet('diff', 'plan')][string]$Mode = 'diff',
        [string]$Name,
        [switch]$NoClipboard
    )

    $pointerSlot = $null
    if (-not [string]::IsNullOrWhiteSpace($Name)) {
        $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode $Mode
        if (-not $ctx.Ok) { throw $ctx.Error }
        $pointerSlot = [string]$ctx.Project
        if ([string]::IsNullOrWhiteSpace($pointerSlot)) { $pointerSlot = 'default' }
    }

    $pointer = if ($pointerSlot) {
        Get-MetraInspectLastPointer -Mode $Mode -SlotKey $pointerSlot
    }
    else {
        Get-MetraInspectLastPointer -Mode $Mode
    }
    if (-not $pointer -or [string]::IsNullOrWhiteSpace([string]$pointer.latestReportPath)) {
        $hint = if ($pointerSlot) { " -Name $pointerSlot" } else { '' }
        throw "No last $Mode inspect report. Run .\metra.ps1 inspect$(if ($Mode -eq 'plan') { ' plan' })$hint first."
    }

    $slotKey = if ($pointerSlot) {
        $pointerSlot
    }
    else {
        [string](Get-MetraProp -Object $pointer -Name 'project' -Default '')
    }
    if ([string]::IsNullOrWhiteSpace($slotKey)) { $slotKey = 'default' }

    $stateRoot = Get-MetraInspectStateRoot
    $reportPathRaw = [string]$pointer.latestReportPath
    $reportFull = [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($reportPathRaw))
    if (-not (Test-MetraPathWithinRoot -Path $reportFull -Root $stateRoot)) {
        throw "Last $Mode report path must be under the inspect state root ($stateRoot): $reportFull"
    }
    if (-not (Test-Path -LiteralPath $reportFull -PathType Leaf)) {
        throw "Last $Mode report missing: $reportFull"
    }

    $report = Get-Content -LiteralPath $reportFull -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    $stale = $false
    $staleDetail = $null
    $packBody = $null
    $packFileList = @()
    $appendix = $null
    $packManifest = $null
    $testCatalog = $null
    $bingProfile = Get-MetraInspectCodePackProfile

    try {
        if ($Mode -eq 'diff' -and $report.provenance.root) {
            $diff = Get-MetraInspectGitDiffFiles -Root ([string]$report.provenance.root) -Base ([string](Get-MetraProp -Object $report.provenance -Name 'base' -Default ''))
            if ($diff.Empty) {
                $stale = $true
                $staleDetail = 'Working tree is now empty; assessed report is stale.'
                $packFileList = @(@(Get-MetraProp -Object $report.provenance -Name 'assessedFiles' -Default @()) | ForEach-Object { $_ })
                $packBody = '(current tree empty - body omitted)'
            }
            else {
                $appendix = Build-MetraInspectPackDiffAppendix -Root ([string]$report.provenance.root) -Files $diff.Files -Profile review
                $packFileList = @($appendix.FileList)
                $packBody = [string]$appendix.Body
                $packManifest = [string]$appendix.Manifest
                $testCatalog = [string]$appendix.TestCatalog
                if ($appendix.PackBodyTruncated) {
                    Write-Host 'WARNING: Diff appendix truncated at code pack body cap; see Test catalog section for full Describe/It names.' -ForegroundColor Yellow
                }
                # Same hash path as assess (Reduce without external IncludeDocs). Do not hash the
                # review appendix - that set can include expanded docs while assess collapses them.
                $hash = Get-MetraInspectReviewWorkingTreeInputHash -Root ([string]$report.provenance.root) -Base ([string](Get-MetraProp -Object $report.provenance -Name 'base' -Default ''))
                if ($hash -ne [string]$pointer.inputHash) {
                    $stale = $true
                    $staleDetail = 'Current working tree inputHash differs from the assessed report.'
                }
            }
        }
        elseif ($Mode -eq 'plan' -and $report.provenance.planPath) {
            $planPathRaw = [string]$report.provenance.planPath
            $planFull = [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($planPathRaw))
            if (-not (Test-MetraInspectPlanPathAllowed -Path $planFull)) {
                throw "Pack planPath must be under a known plan root: $planFull"
            }
            if (Test-Path -LiteralPath $planFull -PathType Leaf) {
                $planText = Get-MetraInspectScrubbedPlanText -Path $planFull -MaxBytes ([int]$bingProfile.MaxPlanBytes)
                $text = [string]$planText.Text
                $packBody = $text
                $packManifest = Format-MetraInspectPackManifest -Profile review `
                    -MaxFiles 0 -MaxBytesPerFile 0 -MaxPackBodyChars ([int]$bingProfile.MaxPlanBytes) `
                    -FilesIncluded @($planFull) -PackBodyTruncated:([bool]$planText.Truncated) -PackBodyChars $text.Length
                $hash = Get-MetraInspectInputHash -Parts @(
                    [PSCustomObject]@{ path = $planFull; content = $text }
                    [PSCustomObject]@{ path = 'project'; content = [string]$report.provenance.project }
                )
                if ($hash -ne [string]$pointer.inputHash) {
                    $stale = $true
                    $staleDetail = 'Current plan file inputHash differs from the assessed report.'
                }
            }
            else {
                throw "Pack planPath missing on disk: $planFull"
            }
        }
    }
    catch {
        $stale = $true
        $staleDetail = "Could not re-hash current input: $($_.Exception.Message)"
        if ($Mode -eq 'plan' -and $_.Exception.Message -match 'refused by secrets scrub') {
            throw
        }
        if ($Mode -eq 'plan' -and $_.Exception.Message -match 'known plan root') {
            throw
        }
        if ($Mode -eq 'plan' -and $_.Exception.Message -match 'missing on disk') {
            throw
        }
    }

    if ($stale -and $Mode -eq 'diff') {
        # The pack still shows the assessed findings over today's disk, but it must not lend
        # the stale assess hash to a review import (Decisions 2026-12-25).
        $assessedAt = [string](Get-MetraProp -Object $report.provenance -Name 'inspectedAtUtc' -Default '')
        Write-Host ''
        Write-Host '==================================================================' -ForegroundColor Red
        Write-Host (" STALE PACK for {0}: {1}" -f $slotKey, $staleDetail) -ForegroundColor Red
        Write-Host (" Findings come from the assess of {0}." -f $(if ($assessedAt) { $assessedAt } else { 'an unknown time' })) -ForegroundColor Red
        Write-Host ' DIAGNOSTIC ONLY: written to pack-diff.diagnostic.md with no contentHash. The review contract' -ForegroundColor Red
        Write-Host ' (handoff, review-manifest, review-state, pack-diff.md) is retired; no review can be imported against it.' -ForegroundColor Red
        Write-Host (" Re-run .\metra.ps1 inspect -Name {0} and pack again for a reviewable pack." -f $slotKey) -ForegroundColor Red
        Write-Host '==================================================================' -ForegroundColor Red
    }
    elseif ($stale) {
        Write-Host "WARNING: $staleDetail" -ForegroundColor Yellow
        Write-Host 'Findings are assessed; appendix body is current disk scrub.' -ForegroundColor Yellow
    }

    if ($Mode -eq 'plan' -and [string]::IsNullOrWhiteSpace($packBody)) {
        $planPathProv = [string](Get-MetraProp -Object $report.provenance -Name 'planPath' -Default '')
        if (-not [string]::IsNullOrWhiteSpace($planPathProv)) {
        # Rebuild failed earlier without throw - try once more under confine.
        $fbRaw = $planPathProv
        $fbFull = [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($fbRaw))
        if (-not (Test-MetraInspectPlanPathAllowed -Path $fbFull)) {
            throw "Pack planPath must be under a known plan root: $fbFull"
        }
        if (Test-Path -LiteralPath $fbFull -PathType Leaf) {
            $planText = Get-MetraInspectScrubbedPlanText -Path $fbFull -MaxBytes ([int]$bingProfile.MaxPlanBytes)
            $packBody = [string]$planText.Text
            if (-not $packManifest) {
                $packManifest = Format-MetraInspectPackManifest -Profile review `
                    -MaxFiles 0 -MaxBytesPerFile 0 -MaxPackBodyChars ([int]$bingProfile.MaxPlanBytes) `
                    -FilesIncluded @($fbFull) -PackBodyTruncated:([bool]$planText.Truncated) -PackBodyChars $packBody.Length
            }
        }
        }
    }

    $assessedFilesFallback = @(@(Get-MetraProp -Object $report.provenance -Name 'assessedFiles' -Default @()) | ForEach-Object { $_ })
    $contentHash = ''
    if ($Mode -eq 'diff') {
        $contentHash = Get-MetraInspectDiffContentHash -SlotKey $slotKey
        # A bound Loom ship hash is checked by branch/HEAD binding; a stale assess hash is dropped.
        if ($stale -and $contentHash -eq [string](Get-MetraProp -Object $report.provenance -Name 'inputHash' -Default '')) {
            $contentHash = ''
        }
    }
    $packText = Format-MetraInspectPackMarkdown -Mode $Mode -Findings @($report.findings) -PackBody $packBody -PackFileList $packFileList `
        -AssessedReportPath $reportFull -InspectedAtUtc ([string]$report.provenance.inspectedAtUtc) `
        -Engine ([string]$report.provenance.engine) -Model ([string]$report.provenance.model) `
        -Stale:$stale -StaleDetail $staleDetail `
        -PlanPath ([string](Get-MetraProp -Object $report.provenance -Name 'planPath' -Default '')) `
        -Project ([string](Get-MetraProp -Object $report.provenance -Name 'project' -Default '')) `
        -Root ([string](Get-MetraProp -Object $report.provenance -Name 'root' -Default '')) `
        -AssessedFilesFallback $assessedFilesFallback -PackManifest $packManifest -TestCatalog $testCatalog `
        -ContentHash $contentHash

    return Write-MetraInspectPackArtifact -PackText $packText -Mode $Mode -SlotKey $slotKey -Stale:$stale -NoClipboard:$NoClipboard -ContentHash $contentHash
}

function Get-MetraInspectReviewLoopMaxLoops {
    [CmdletBinding()]
    param()

    return 5
}

function Get-MetraInspectReviewSeverityTier {
    <#
    .SYNOPSIS
        Maps inspect finding severity to review-loop tiers Critical|High|Medium|Low.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Severity
    )

    switch -Regex ($Severity) {
        '^Critical$' { return 'Critical' }
        '^High$' { return 'High' }
        '^Medium$' { return 'Medium' }
        default { return 'Low' } # Low, Info, empty
    }
}

function Get-MetraInspectReviewSeverityCounts {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Findings
    )

    $counts = [ordered]@{
        Critical = 0
        High     = 0
        Medium   = 0
        Low      = 0
    }
    foreach ($f in @($Findings)) {
        if ($null -eq $f) { continue }
        $tier = Get-MetraInspectReviewSeverityTier -Severity ([string](Get-MetraProp -Object $f -Name 'severity' -Default ''))
        $counts[$tier]++
    }
    return [PSCustomObject]$counts
}

function Test-MetraInspectReviewSeverityCountsEqual {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Left,
        [Parameter(Mandatory)][object]$Right
    )

    foreach ($tier in @('Critical', 'High', 'Medium', 'Low')) {
        if ([int]$Left.$tier -ne [int]$Right.$tier) { return $false }
    }
    return $true
}

function Test-MetraInspectReviewGoalMet {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Counts
    )

    return ([int]$Counts.Critical -eq 0 -and [int]$Counts.High -eq 0 -and [int]$Counts.Medium -le 2)
}

function Get-MetraInspectFindingFingerprintVersion {
    <#
    .SYNOPSIS
        Supported finding fingerprint contract version (bump when normalization changes).
    #>
    [CmdletBinding()]
    param()

    return 1
}

function Get-MetraInspectFindingNormalizedPath {
    <#
    .SYNOPSIS
        Project-relative, slash-normalized, trimmed, invariant-lowercase path for fingerprints.
    #>
    [CmdletBinding()]
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$File,
        [string]$ProjectRoot = ''
    )

    if ($null -eq $File) { return '' }
    $path = [string]$File
    if ([string]::IsNullOrWhiteSpace($path)) { return '' }

    $path = $path.Trim()
    if (-not [string]::IsNullOrWhiteSpace($ProjectRoot)) {
        try {
            $rootFull = [System.IO.Path]::GetFullPath($ProjectRoot).TrimEnd('\', '/')
            if ([System.IO.Path]::IsPathRooted($path)) {
                $candFull = [System.IO.Path]::GetFullPath($path)
                if (Test-MetraPathWithinRoot -Path $candFull -Root $rootFull) {
                    $prefix = $rootFull + [System.IO.Path]::DirectorySeparatorChar
                    if ($candFull.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
                        $path = $candFull.Substring($prefix.Length)
                    }
                    elseif ([string]::Equals($candFull, $rootFull, [StringComparison]::OrdinalIgnoreCase)) {
                        $path = ''
                    }
                }
            }
        }
        catch {
            # keep original path text for hashing when root resolution fails
        }
    }

    $path = ($path -replace '\\', '/').Trim()
    while ($path.StartsWith('./')) {
        $path = $path.Substring(2)
    }
    return $path.ToLowerInvariant()
}

function Get-MetraInspectFindingNormalizedMessage {
    <#
    .SYNOPSIS
        Null-safe finding text: trim, collapse whitespace, lowercase, first 240 Unicode chars.
    #>
    [CmdletBinding()]
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Message
    )

    if ($null -eq $Message) { $Message = '' }
    $text = [string]$Message
    $text = $text.Trim()
    if ($text.Length -eq 0) { return '' }
    $text = [regex]::Replace($text, '\s+', ' ')
    $text = $text.ToLowerInvariant()

    $enum = [System.Globalization.StringInfo]::GetTextElementEnumerator($text)
    $sb = New-Object System.Text.StringBuilder
    $n = 0
    while ($enum.MoveNext() -and $n -lt 240) {
        [void]$sb.Append([string]$enum.Current)
        $n++
    }
    return $sb.ToString()
}

function Get-MetraInspectFindingNormalizedToken {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Token
    )

    if ($null -eq $Token) { return '' }
    return ([string]$Token).Trim().ToLowerInvariant()
}

function Get-MetraInspectSha256HexUtf8 {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Text
    )

    $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
    $algo = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $algo.ComputeHash($bytes)
    }
    finally {
        $algo.Dispose()
    }
    return ([System.BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
}

function Get-MetraInspectFindingIssueKey {
    <#
    .SYNOPSIS
        Severity-independent issue identity: sha256(file|category|normalizedMessage).
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyString()][string]$File,
        [AllowNull()][AllowEmptyString()][string]$Category,
        [AllowNull()][AllowEmptyString()][string]$Finding,
        [string]$ProjectRoot = ''
    )

    $path = Get-MetraInspectFindingNormalizedPath -File $File -ProjectRoot $ProjectRoot
    $cat = Get-MetraInspectFindingNormalizedToken -Token $Category
    $msg = Get-MetraInspectFindingNormalizedMessage -Message $Finding
    return Get-MetraInspectSha256HexUtf8 -Text ("{0}|{1}|{2}" -f $path, $cat, $msg)
}

function Get-MetraInspectFindingFingerprint {
    <#
    .SYNOPSIS
        Exact finding identity: sha256(file|severity|category|normalizedMessage).
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyString()][string]$File,
        [AllowNull()][AllowEmptyString()][string]$Severity,
        [AllowNull()][AllowEmptyString()][string]$Category,
        [AllowNull()][AllowEmptyString()][string]$Finding,
        [string]$ProjectRoot = ''
    )

    $path = Get-MetraInspectFindingNormalizedPath -File $File -ProjectRoot $ProjectRoot
    $sev = Get-MetraInspectFindingNormalizedToken -Token $Severity
    $cat = Get-MetraInspectFindingNormalizedToken -Token $Category
    $msg = Get-MetraInspectFindingNormalizedMessage -Message $Finding
    return Get-MetraInspectSha256HexUtf8 -Text ("{0}|{1}|{2}|{3}" -f $path, $sev, $cat, $msg)
}

function New-MetraInspectFindingIdentityRecord {
    <#
    .SYNOPSIS
        Builds a versioned fingerprint/issueKey record from a finding-like object.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Finding,
        [string]$ProjectRoot = ''
    )

    $file = [string](Get-MetraProp -Object $Finding -Name 'file' -Default '')
    $severity = [string](Get-MetraProp -Object $Finding -Name 'severity' -Default '')
    $category = [string](Get-MetraProp -Object $Finding -Name 'category' -Default '')
    $text = [string](Get-MetraProp -Object $Finding -Name 'finding' -Default '')
    $normPath = Get-MetraInspectFindingNormalizedPath -File $file -ProjectRoot $ProjectRoot
    return [PSCustomObject]@{
        fingerprint = Get-MetraInspectFindingFingerprint -File $file -Severity $severity -Category $category -Finding $text -ProjectRoot $ProjectRoot
        issueKey    = Get-MetraInspectFindingIssueKey -File $file -Category $category -Finding $text -ProjectRoot $ProjectRoot
        file        = $normPath
        severity    = $severity
        category    = $category
    }
}

function Get-MetraInspectReviewFindingIdentityList {
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][object[]]$Findings,
        [string]$ProjectRoot = ''
    )

    $list = New-Object System.Collections.Generic.List[object]
    foreach ($f in @($Findings)) {
        if ($null -eq $f) { continue }
        [void]$list.Add((New-MetraInspectFindingIdentityRecord -Finding $f -ProjectRoot $ProjectRoot))
    }
    # Return the List (not Object[]) so an empty result stays a real object under the caller
    # instead of collapsing to $null. Callers should wrap with @(...).
    return $list
}

function Test-MetraInspectReviewBaselineFingerprintsCompatible {
    <#
    .SYNOPSIS
        True when pendingBaseline uses the supported fingerprint contract (version 1 + collection property).
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][object]$PendingBaseline
    )

    if ($null -eq $PendingBaseline) { return $false }
    $ver = Get-MetraProp -Object $PendingBaseline -Name 'findingFingerprintVersion' -Default $null
    if ($null -eq $ver) { return $false }
    try {
        if ([int]$ver -ne (Get-MetraInspectFindingFingerprintVersion)) { return $false }
    }
    catch {
        return $false
    }
    # Property must exist (empty array may deserialize as $null - still compatible).
    $prop = $PendingBaseline.PSObject.Properties['findingFingerprints']
    if ($null -eq $prop) { return $false }
    return $true
}

function Get-MetraInspectReviewTouchSet {
    <#
    .SYNOPSIS
        Confined touch set: package targetFiles UNION paths whose content changed vs the baseline snapshot.
        Does not treat the full dirty/untracked tree as touched (greenfield-safe).
    #>
    [CmdletBinding()]
    param(
        [string]$ProjectRoot = '',
        [string]$BaselinePath = '',
        [AllowEmptyCollection()][string[]]$PackageTargetFiles = @(),
        [AllowEmptyCollection()][string[]]$BaselineManifest = @(),
        [AllowEmptyCollection()][object[]]$CurrentDiffFiles = @(),
        [AllowEmptyCollection()][object[]]$BaselineFindingFingerprints = @()
    )

    $set = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $manifestSet = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($bm in @($BaselineManifest)) {
        $n = Get-MetraInspectFindingNormalizedPath -File ([string]$bm) -ProjectRoot $ProjectRoot
        if (-not [string]::IsNullOrWhiteSpace($n)) { [void]$manifestSet.Add($n) }
    }

    $addPath = {
        param([string]$Raw)
        if ([string]::IsNullOrWhiteSpace($Raw)) { return }
        if (-not [string]::IsNullOrWhiteSpace($ProjectRoot)) {
            if (-not (Test-MetraInspectPathWithinProjectRoot -Root $ProjectRoot -RelativeOrAbsolute $Raw)) {
                Write-Warning ("Inspect touch set skipped path outside project root: {0}" -f $Raw)
                return
            }
        }
        elseif (-not (Test-MetraInspectReviewManifestRelativePath -RelativePath $Raw)) {
            if ([System.IO.Path]::IsPathRooted($Raw) -or $Raw -match '(^|[/\\])\.\.(/|\\|$)') {
                Write-Warning ("Inspect touch set skipped unsafe path: {0}" -f $Raw)
                return
            }
        }
        $norm = Get-MetraInspectFindingNormalizedPath -File $Raw -ProjectRoot $ProjectRoot
        if (-not [string]::IsNullOrWhiteSpace($norm)) {
            [void]$set.Add($norm)
        }
    }

    foreach ($tf in @($PackageTargetFiles)) {
        & $addPath -Raw ([string]$tf)
    }

    $candidates = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($bm in @($BaselineManifest)) {
        $n = Get-MetraInspectFindingNormalizedPath -File ([string]$bm) -ProjectRoot $ProjectRoot
        if (-not [string]::IsNullOrWhiteSpace($n)) { [void]$candidates.Add($n) }
    }
    foreach ($df in @($CurrentDiffFiles)) {
        if ($null -eq $df) { continue }
        $p = [string](Get-MetraProp -Object $df -Name 'path' -Default '')
        $from = [string](Get-MetraProp -Object $df -Name 'pathFrom' -Default '')
        if ([string]::IsNullOrWhiteSpace($from)) {
            $from = [string](Get-MetraProp -Object $df -Name 'oldPath' -Default '')
        }
        $np = Get-MetraInspectFindingNormalizedPath -File $p -ProjectRoot $ProjectRoot
        if (-not [string]::IsNullOrWhiteSpace($np)) { [void]$candidates.Add($np) }
        if (-not [string]::IsNullOrWhiteSpace($from)) {
            $nf = Get-MetraInspectFindingNormalizedPath -File $from -ProjectRoot $ProjectRoot
            if (-not [string]::IsNullOrWhiteSpace($nf)) { [void]$candidates.Add($nf) }
        }
    }

    $hasBaselineSnap = -not [string]::IsNullOrWhiteSpace($BaselinePath) -and (Test-Path -LiteralPath $BaselinePath)
    foreach ($rel in @($candidates)) {
        if ([string]::IsNullOrWhiteSpace($rel)) { continue }
        if (-not [string]::IsNullOrWhiteSpace($ProjectRoot)) {
            if (-not (Test-MetraInspectPathWithinProjectRoot -Root $ProjectRoot -RelativeOrAbsolute $rel)) { continue }
        }

        $inManifest = $manifestSet.Contains($rel)
        if (-not $inManifest) {
            # New since assess baseline (not in snapshot manifest).
            & $addPath -Raw $rel
            continue
        }

        if (-not $hasBaselineSnap) {
            # Cannot content-compare; do not expand to full dirty tree - package targets already added.
            continue
        }

        $snapFull = $null
        $curFull = $null
        try {
            if (-not (Test-MetraInspectReviewManifestRelativePath -RelativePath $rel)) { continue }
            $snapFull = [System.IO.Path]::GetFullPath((Join-Path $BaselinePath ($rel -replace '/', [System.IO.Path]::DirectorySeparatorChar)))
            if (-not [string]::IsNullOrWhiteSpace($ProjectRoot)) {
                $curFull = [System.IO.Path]::GetFullPath((Join-Path $ProjectRoot ($rel -replace '/', [System.IO.Path]::DirectorySeparatorChar)))
            }
        }
        catch { continue }

        $snapExists = (Test-Path -LiteralPath $snapFull -PathType Leaf)
        $curExists = (-not [string]::IsNullOrWhiteSpace($curFull)) -and (Test-Path -LiteralPath $curFull -PathType Leaf)

        if (-not $snapExists -and -not $curExists) { continue }
        if ($snapExists -xor $curExists) {
            & $addPath -Raw $rel
            continue
        }
        if ($snapExists -and $curExists) {
            try {
                $h1 = (Get-FileHash -LiteralPath $snapFull -Algorithm SHA256).Hash
                $h2 = (Get-FileHash -LiteralPath $curFull -Algorithm SHA256).Hash
                if (-not [string]::Equals($h1, $h2, [StringComparison]::OrdinalIgnoreCase)) {
                    & $addPath -Raw $rel
                }
            }
            catch {
                & $addPath -Raw $rel
            }
        }
    }

    if ($set.Count -eq 0) {
        foreach ($bf in @($BaselineFindingFingerprints)) {
            if ($null -eq $bf) { continue }
            $bfFile = [string](Get-MetraProp -Object $bf -Name 'file' -Default '')
            $norm = Get-MetraInspectFindingNormalizedPath -File $bfFile -ProjectRoot $ProjectRoot
            if (-not [string]::IsNullOrWhiteSpace($norm)) {
                [void]$set.Add($norm)
            }
        }
    }

    return @(@($set) | Sort-Object)
}

function Compare-MetraInspectReviewFindings {
    <#
    .SYNOPSIS
        Classifies baseline vs current findings (diagnostic metadata; not regression predicates).
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][object[]]$BaselineFingerprints = @(),
        [AllowEmptyCollection()][object[]]$CurrentFindings = @(),
        [string]$ProjectRoot = '',
        [AllowEmptyCollection()][string[]]$TouchSet = @()
    )

    $currentIds = @(Get-MetraInspectReviewFindingIdentityList -Findings $CurrentFindings -ProjectRoot $ProjectRoot)
    $baseByFp = @{}
    $baseByKey = @{}
    foreach ($b in @($BaselineFingerprints)) {
        if ($null -eq $b) { continue }
        $fp = [string](Get-MetraProp -Object $b -Name 'fingerprint' -Default '')
        $ik = [string](Get-MetraProp -Object $b -Name 'issueKey' -Default '')
        if (-not [string]::IsNullOrWhiteSpace($fp)) { $baseByFp[$fp] = $b }
        if (-not [string]::IsNullOrWhiteSpace($ik)) {
            if (-not $baseByKey.ContainsKey($ik)) { $baseByKey[$ik] = New-Object System.Collections.Generic.List[object] }
            [void]$baseByKey[$ik].Add($b)
        }
    }

    $touch = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($t in @($TouchSet)) {
        if (-not [string]::IsNullOrWhiteSpace($t)) { [void]$touch.Add([string]$t) }
    }

    $severityRank = @{
        critical = 4
        high     = 3
        medium   = 2
        low      = 1
        info     = 0
    }

    $classifications = New-Object System.Collections.Generic.List[object]
    $matchedBaseFp = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $newCount = 0
    $persistentCount = 0
    $worsenedCount = 0
    $resolvedCount = 0

    foreach ($c in $currentIds) {
        if ($null -eq $c) { continue }
        $fp = [string](Get-MetraProp -Object $c -Name 'fingerprint' -Default '')
        $ik = [string](Get-MetraProp -Object $c -Name 'issueKey' -Default '')
        $sev = [string](Get-MetraProp -Object $c -Name 'severity' -Default '')
        $file = [string](Get-MetraProp -Object $c -Name 'file' -Default '')
        $inTouch = $touch.Count -eq 0 -or $touch.Contains($file)
        if ($baseByFp.ContainsKey($fp)) {
            [void]$matchedBaseFp.Add($fp)
            $persistentCount++
            [void]$classifications.Add([PSCustomObject]@{
                    Kind        = 'Persistent'
                    Fingerprint = $fp
                    IssueKey    = $ik
                    File        = $file
                    Severity    = $sev
                    InTouchSet  = [bool]$inTouch
                })
            continue
        }

        $related = $null
        if ($baseByKey.ContainsKey($ik)) {
            $relatedBucket = $baseByKey[$ik]
            if ($null -ne $relatedBucket -and $relatedBucket.Count -gt 0) {
                $related = $relatedBucket[0]
            }
        }
        if ($null -ne $related) {
            $relFp = [string](Get-MetraProp -Object $related -Name 'fingerprint' -Default '')
            if (-not [string]::IsNullOrWhiteSpace($relFp)) { [void]$matchedBaseFp.Add($relFp) }
            $oldSev = Get-MetraInspectFindingNormalizedToken -Token ([string](Get-MetraProp -Object $related -Name 'severity' -Default ''))
            $newSev = Get-MetraInspectFindingNormalizedToken -Token $sev
            $oldRank = if ($severityRank.ContainsKey($oldSev)) { [int]$severityRank[$oldSev] } else { 0 }
            $newRank = if ($severityRank.ContainsKey($newSev)) { [int]$severityRank[$newSev] } else { 0 }
            if ($newRank -gt $oldRank) {
                $worsenedCount++
                [void]$classifications.Add([PSCustomObject]@{
                        Kind        = 'Worsened'
                        Fingerprint = $fp
                        IssueKey    = $ik
                        File        = $file
                        Severity    = $sev
                        InTouchSet  = [bool]$inTouch
                    })
            }
            else {
                $persistentCount++
                [void]$classifications.Add([PSCustomObject]@{
                        Kind        = 'Persistent'
                        Fingerprint = $fp
                        IssueKey    = $ik
                        File        = $file
                        Severity    = $sev
                        InTouchSet  = [bool]$inTouch
                    })
            }
            continue
        }

        $newCount++
        [void]$classifications.Add([PSCustomObject]@{
                Kind        = 'New'
                Fingerprint = $fp
                IssueKey    = $ik
                File        = $file
                Severity    = $sev
                InTouchSet  = [bool]$inTouch
            })
    }

    foreach ($b in @($BaselineFingerprints)) {
        if ($null -eq $b) { continue }
        $fp = [string](Get-MetraProp -Object $b -Name 'fingerprint' -Default '')
        if ([string]::IsNullOrWhiteSpace($fp) -or $matchedBaseFp.Contains($fp)) { continue }
        $ik = [string](Get-MetraProp -Object $b -Name 'issueKey' -Default '')
        # issueKey still present under a new fingerprint counts as not resolved
        $still = $false
        foreach ($c in $currentIds) {
            if ($null -eq $c) { continue }
            if ([string]::Equals([string](Get-MetraProp -Object $c -Name 'issueKey' -Default ''), $ik, [StringComparison]::OrdinalIgnoreCase)) {
                $still = $true
                break
            }
        }
        if ($still) { continue }
        $resolvedCount++
        [void]$classifications.Add([PSCustomObject]@{
                Kind        = 'Resolved'
                Fingerprint = $fp
                IssueKey    = $ik
                File        = [string](Get-MetraProp -Object $b -Name 'file' -Default '')
                Severity    = [string](Get-MetraProp -Object $b -Name 'severity' -Default '')
                InTouchSet  = $false
            })
    }

    $countInTouch = {
        param([object[]]$Ids, [string]$Tier, [hashtable]$BaselineKeyMaxRank)
        $n = 0
        $tierRank = @{
            Critical = 4
            High     = 3
            Medium   = 2
            Low      = 1
        }
        $wantRank = [int]$tierRank[$Tier]
        foreach ($x in @($Ids)) {
            if ($null -eq $x) { continue }
            $sevTier = Get-MetraInspectReviewSeverityTier -Severity ([string](Get-MetraProp -Object $x -Name 'severity' -Default ''))
            if ($sevTier -ne $Tier) { continue }
            if ($touch.Count -gt 0 -and -not $touch.Contains([string](Get-MetraProp -Object $x -Name 'file' -Default ''))) { continue }
            # Demotion of the same issueKey from a higher baseline severity is not a population increase.
            $ik = [string](Get-MetraProp -Object $x -Name 'issueKey' -Default '')
            if ($BaselineKeyMaxRank -and -not [string]::IsNullOrWhiteSpace($ik) -and $BaselineKeyMaxRank.ContainsKey($ik)) {
                if ([int]$BaselineKeyMaxRank[$ik] -gt $wantRank) { continue }
            }
            $n++
        }
        return $n
    }

    $baselineKeyMaxRank = @{}
    foreach ($b in @($BaselineFingerprints)) {
        if ($null -eq $b) { continue }
        $ik = [string](Get-MetraProp -Object $b -Name 'issueKey' -Default '')
        if ([string]::IsNullOrWhiteSpace($ik)) { continue }
        $tier = Get-MetraInspectReviewSeverityTier -Severity ([string](Get-MetraProp -Object $b -Name 'severity' -Default ''))
        $rank = switch ($tier) {
            'Critical' { 4 }
            'High' { 3 }
            'Medium' { 2 }
            default { 1 }
        }
        if (-not $baselineKeyMaxRank.ContainsKey($ik) -or [int]$baselineKeyMaxRank[$ik] -lt $rank) {
            $baselineKeyMaxRank[$ik] = $rank
        }
    }

    $baseTouchHigh = 0
    $baseTouchMedium = 0
    foreach ($b in @($BaselineFingerprints)) {
        if ($null -eq $b) { continue }
        $bf = [string](Get-MetraProp -Object $b -Name 'file' -Default '')
        if ($touch.Count -gt 0 -and -not $touch.Contains($bf)) { continue }
        $tier = Get-MetraInspectReviewSeverityTier -Severity ([string](Get-MetraProp -Object $b -Name 'severity' -Default ''))
        if ($tier -eq 'High') { $baseTouchHigh++ }
        elseif ($tier -eq 'Medium') { $baseTouchMedium++ }
    }

    return [PSCustomObject]@{
        Classifications        = @($classifications.ToArray())
        NewFindingCount        = [int]$newCount
        PersistentFindingCount = [int]$persistentCount
        WorsenedFindingCount   = [int]$worsenedCount
        ResolvedFindingCount   = [int]$resolvedCount
        CurrentIdentities      = $currentIds
        TouchHighBaseline      = [int]$baseTouchHigh
        TouchMediumBaseline    = [int]$baseTouchMedium
        TouchHighCurrent       = [int](& $countInTouch -Ids $currentIds -Tier 'High' -BaselineKeyMaxRank $baselineKeyMaxRank)
        TouchMediumCurrent     = [int](& $countInTouch -Ids $currentIds -Tier 'Medium' -BaselineKeyMaxRank $baselineKeyMaxRank)
    }
}

function Test-MetraInspectReviewRegressed {
    <#
    .SYNOPSIS
        Fingerprint + touch-set regression policy. Returns a structured result (use .Regressed).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$PendingBaseline,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$CurrentFindings,
        [AllowEmptyCollection()][string[]]$TouchSet = @(),
        [AllowEmptyCollection()][object[]]$AffirmedPackageFindings = @(),
        [string]$ProjectRoot = ''
    )

    $empty = {
        param([bool]$Incompatible)
        return [PSCustomObject]@{
            Regressed               = $false
            Reasons                 = @()
            CriticalBaseline        = 0
            CriticalCurrent         = 0
            TouchHighBaseline       = 0
            TouchHighCurrent        = 0
            TouchMediumBaseline     = 0
            TouchMediumCurrent      = 0
            AffirmedReappearedCount = 0
            NewFindingCount         = 0
            PersistentFindingCount  = 0
            ResolvedFindingCount    = 0
            TouchSet                = @($TouchSet)
            IncompatibleBaseline    = [bool]$Incompatible
        }
    }

    if (-not (Test-MetraInspectReviewBaselineFingerprintsCompatible -PendingBaseline $PendingBaseline)) {
        $r = & $empty -Incompatible $true
        return $r
    }

    $baselineFps = @()
    $fpProp = $PendingBaseline.PSObject.Properties['findingFingerprints']
    if ($null -ne $fpProp -and $null -ne $fpProp.Value) {
        $baselineFps = @($fpProp.Value)
    }
    $critBase = [int](Get-MetraProp -Object $PendingBaseline -Name 'critical' -Default 0)
    $currentCounts = Get-MetraInspectReviewSeverityCounts -Findings $CurrentFindings
    $critNow = [int]$currentCounts.Critical

    $effectiveTouch = @($TouchSet)
    if ($effectiveTouch.Count -eq 0) {
        $effectiveTouch = @(Get-MetraInspectReviewTouchSet -ProjectRoot $ProjectRoot -BaselineFindingFingerprints $baselineFps)
    }

    $compare = Compare-MetraInspectReviewFindings -BaselineFingerprints $baselineFps -CurrentFindings $CurrentFindings -ProjectRoot $ProjectRoot -TouchSet $effectiveTouch

    $reasons = New-Object System.Collections.Generic.List[string]
    if ($critNow -gt $critBase) {
        [void]$reasons.Add('CriticalIncrease')
    }

    $affirmedReappeared = 0
    $currentIds = @($compare.CurrentIdentities)
    foreach ($af in @($AffirmedPackageFindings)) {
        if ($null -eq $af) { continue }
        $afFp = [string](Get-MetraProp -Object $af -Name 'fingerprint' -Default '')
        $afKey = [string](Get-MetraProp -Object $af -Name 'issueKey' -Default '')
        if ([string]::IsNullOrWhiteSpace($afFp) -and [string]::IsNullOrWhiteSpace($afKey)) {
            # compute if package finding still has raw fields
            $id = New-MetraInspectFindingIdentityRecord -Finding $af -ProjectRoot $ProjectRoot
            $afFp = [string]$id.fingerprint
            $afKey = [string]$id.issueKey
        }
        foreach ($c in $currentIds) {
            if ($null -eq $c) { continue }
            $tier = Get-MetraInspectReviewSeverityTier -Severity ([string](Get-MetraProp -Object $c -Name 'severity' -Default ''))
            if ($tier -ne 'High' -and $tier -ne 'Critical') { continue }
            $fpMatch = (-not [string]::IsNullOrWhiteSpace($afFp)) -and [string]::Equals([string](Get-MetraProp -Object $c -Name 'fingerprint' -Default ''), $afFp, [StringComparison]::OrdinalIgnoreCase)
            $keyMatch = (-not [string]::IsNullOrWhiteSpace($afKey)) -and [string]::Equals([string](Get-MetraProp -Object $c -Name 'issueKey' -Default ''), $afKey, [StringComparison]::OrdinalIgnoreCase)
            if ($fpMatch -or $keyMatch) {
                $affirmedReappeared++
                break
            }
        }
    }
    if ($affirmedReappeared -gt 0) {
        [void]$reasons.Add('AffirmedFindingReappeared')
    }

    # Touch-set High/Medium population increases only when a non-empty touch set scopes comparison.
    # Empty touch set: never use whole-tree High/Medium totals (Critical + affirmed only).
    if ($effectiveTouch.Count -gt 0) {
        if ([int]$compare.TouchHighCurrent -gt [int]$compare.TouchHighBaseline) {
            [void]$reasons.Add('TouchSetHighIncrease')
        }
        # Medium: ignore brand-new Medium findings in the touch set (LLM reviewer churn on edited
        # files). High still counts New. Affirmed High/Critical reappear and CriticalIncrease remain.
        $newMediumInTouch = @($compare.Classifications | Where-Object {
                $_.Kind -eq 'New' -and
                (Get-MetraInspectReviewSeverityTier -Severity ([string]$_.Severity)) -eq 'Medium' -and
                [bool]$_.InTouchSet
            }).Count
        $mediumForRegress = [Math]::Max(0, [int]$compare.TouchMediumCurrent - [int]$newMediumInTouch)
        if ($mediumForRegress -gt [int]$compare.TouchMediumBaseline) {
            [void]$reasons.Add('TouchSetMediumIncrease')
        }
    }

    return [PSCustomObject]@{
        Regressed               = ($reasons.Count -gt 0)
        Reasons                 = @($reasons.ToArray())
        CriticalBaseline        = $critBase
        CriticalCurrent         = $critNow
        TouchHighBaseline       = [int]$compare.TouchHighBaseline
        TouchHighCurrent        = [int]$compare.TouchHighCurrent
        TouchMediumBaseline     = [int]$compare.TouchMediumBaseline
        TouchMediumCurrent      = [int]$compare.TouchMediumCurrent
        AffirmedReappearedCount = [int]$affirmedReappeared
        NewFindingCount         = [int]$compare.NewFindingCount
        PersistentFindingCount  = [int]$compare.PersistentFindingCount
        ResolvedFindingCount    = [int]$compare.ResolvedFindingCount
        TouchSet                = @($effectiveTouch)
        IncompatibleBaseline    = $false
    }
}

function Get-MetraInspectReviewWorkingTreeInputHash {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [string]$Base
    )

    $diff = Get-MetraInspectGitDiffFiles -Root $Root -Base $Base
    if ($diff.Empty) { return 'empty' }
    $reduced = Reduce-MetraInspectDiffFiles -Files $diff.Files
    $scrubbedFiles = @(ConvertTo-MetraInspectScrubbedDiffParts -Files $reduced.Files)
    return Get-MetraInspectInputHash -Parts @(
        $scrubbedFiles | ForEach-Object { [PSCustomObject]@{ path = $_.path; content = $_.content } }
    )
}

function Get-MetraInspectCurrentDiffInput {
    <#
    .SYNOPSIS
        Canonical live working-tree diff input for inspect gate and pre-commit (same path as assess).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$ProjectContext,
        [string]$Base
    )

    if (-not [bool](Get-MetraProp -Object $ProjectContext -Name 'Ok' -Default $false)) {
        throw [string](Get-MetraProp -Object $ProjectContext -Name 'Error' -Default 'Project context is not resolved.')
    }

    $root = [string](Get-MetraProp -Object $ProjectContext -Name 'Root' -Default '')
    $project = [string](Get-MetraProp -Object $ProjectContext -Name 'Project' -Default '')
    if ([string]::IsNullOrWhiteSpace($root)) {
        throw 'Project context has no Root for live diff input.'
    }

    $inputHash = Get-MetraInspectReviewWorkingTreeInputHash -Root $root -Base $Base
    return [PSCustomObject]@{
        project   = $project
        root      = $root
        inputHash = $inputHash
        empty     = ($inputHash -eq 'empty')
    }
}

function Get-MetraInspectReviewBaselineDirectory {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey,
        [Parameter(Mandatory)][int]$RoundNum
    )

    $slot = Resolve-MetraInspectReviewSlotRoot -SlotKey $SlotKey
    return Join-Path $slot.SlotRoot ("baselines/r{0}" -f $RoundNum)
}

function Test-MetraInspectReviewManifestRelativePath {
    <#
    .SYNOPSIS
        True when a manifest/git-relative path is safe to join (no .., not rooted).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$RelativePath
    )

    if ([string]::IsNullOrWhiteSpace($RelativePath)) { return $false }
    if ([System.IO.Path]::IsPathRooted($RelativePath)) { return $false }
    $normalized = ($RelativePath -replace '\\', '/').Trim()
    if ($normalized -match '(^|/)\.\.(/|$)') { return $false }
    return $true
}

function Resolve-MetraInspectReviewManifestPathPair {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RelativePath,
        [Parameter(Mandatory)][string]$ProjectRoot,
        [Parameter(Mandatory)][string]$ContainerRoot
    )

    if (-not (Test-MetraInspectReviewManifestRelativePath -RelativePath $RelativePath)) {
        throw "Inspect review baseline rejected unsafe manifest path: $RelativePath"
    }

    $destFull = [System.IO.Path]::GetFullPath((Join-Path $ProjectRoot $RelativePath))
    $srcFull = [System.IO.Path]::GetFullPath((Join-Path $ContainerRoot $RelativePath))
    if (-not (Test-MetraPathWithinRoot -Path $destFull -Root $ProjectRoot)) {
        throw "Inspect review baseline manifest path escapes project root: $RelativePath"
    }
    if (-not (Test-MetraPathWithinRoot -Path $srcFull -Root $ContainerRoot)) {
        throw "Inspect review baseline manifest path escapes baseline directory: $RelativePath"
    }

    return [PSCustomObject]@{
        Relative = [string]$RelativePath
        Src      = $srcFull
        Dest     = $destFull
    }
}

function Assert-MetraInspectReviewBaselinePath {
    <#
    .SYNOPSIS
        Fail closed when persisted baselinePath is outside the expected inspect state slot directory.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BaselinePath,
        [Parameter(Mandatory)][string]$SlotKey,
        [Parameter(Mandatory)][int]$RoundNum
    )

    if ([string]::IsNullOrWhiteSpace($BaselinePath)) {
        throw 'Inspect review baselinePath is empty.'
    }

    $stateRoot = Get-MetraInspectStateRoot
    $baselineFull = [System.IO.Path]::GetFullPath($BaselinePath)
    if (-not (Test-MetraPathWithinRoot -Path $baselineFull -Root $stateRoot)) {
        throw "Inspect review baselinePath is outside inspect state root: $BaselinePath"
    }

    $expected = Get-MetraInspectReviewBaselineDirectory -SlotKey $SlotKey -RoundNum $RoundNum
    $expectedFull = [System.IO.Path]::GetFullPath($expected)
    if (-not [string]::Equals($expectedFull, $baselineFull, [StringComparison]::OrdinalIgnoreCase)) {
        throw ("Inspect review baselinePath does not match expected round directory. Expected: {0} Actual: {1}" -f $expectedFull, $baselineFull)
    }
}

function Save-MetraInspectReviewGitBaseline {
    <#
    .SYNOPSIS
        Snapshots inspect-scope working tree files for regression revert.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$SlotKey,
        [Parameter(Mandatory)][int]$RoundNum,
        [string]$Base
    )

    $dir = Get-MetraInspectReviewBaselineDirectory -SlotKey $SlotKey -RoundNum $RoundNum
    if (-not $PSCmdlet.ShouldProcess($dir, 'Save inspect review baseline snapshot')) {
        return [PSCustomObject]@{
            Path              = $dir
            GitHead           = ''
            InputHash         = Get-MetraInspectReviewWorkingTreeInputHash -Root $Root -Base $Base
            Manifest          = @()
            DiffPathCount     = 0
            ManifestPathCount = 0
            OmittedPaths      = @()
        }
    }

    if (Test-Path -LiteralPath $dir) {
        Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction Stop
    }
    New-Item -ItemType Directory -Path $dir -Force | Out-Null

    $diff = Get-MetraInspectGitDiffFiles -Root $Root -Base $Base
    $manifest = New-Object System.Collections.Generic.List[string]
    $rejected = New-Object System.Collections.Generic.List[string]
    $eligible = New-Object System.Collections.Generic.List[string]
    $omitted = New-Object System.Collections.Generic.List[string]
    foreach ($f in @($diff.Files)) {
        $rel = [string]$f.path
        if ([string]::IsNullOrWhiteSpace($rel)) { continue }
        if (-not (Test-MetraInspectReviewManifestRelativePath -RelativePath $rel)) {
            [void]$rejected.Add($rel)
            continue
        }
        [void]$eligible.Add($rel)
        $src = Join-Path $Root $rel
        if (-not (Test-Path -LiteralPath $src -PathType Leaf)) {
            [void]$omitted.Add($rel)
            continue
        }
        $pair = Resolve-MetraInspectReviewManifestPathPair -RelativePath $rel -ProjectRoot $Root -ContainerRoot $dir
        $baselineParent = Split-Path -Parent $pair.Src
        if (-not (Test-Path -LiteralPath $baselineParent)) {
            New-Item -ItemType Directory -Path $baselineParent -Force | Out-Null
        }
        Copy-Item -LiteralPath $pair.Dest -Destination $pair.Src -Force
        [void]$manifest.Add($rel)
    }
    if ($rejected.Count -gt 0) {
        $preview = if ($rejected.Count -le 5) { ($rejected -join ', ') } else { (($rejected | Select-Object -First 5) -join ', ') + '...' }
        throw ("Inspect review baseline rejected {0} inspect-scope path(s): {1}" -f $rejected.Count, $preview)
    }
    if ($omitted.Count -gt 0) {
        $preview = if ($omitted.Count -le 5) { ($omitted -join ', ') } else { (($omitted | Select-Object -First 5) -join ', ') + '...' }
        Write-Warning ("Inspect review baseline captured {0}/{1} inspect-scope diff path(s); {2} omitted (non-leaf or missing on disk): {3}" -f $manifest.Count, $eligible.Count, $omitted.Count, $preview)
    }
    Write-MetraAtomicUtf8Text -Path (Join-Path $dir 'manifest.json') -Text ($manifest | ConvertTo-Json -Compress)

    return [PSCustomObject]@{
        Path              = $dir
        GitHead           = [string]$diff.GitHead
        InputHash         = Get-MetraInspectReviewWorkingTreeInputHash -Root $Root -Base $Base
        Manifest          = @($manifest.ToArray())
        DiffPathCount     = [int]$eligible.Count
        ManifestPathCount = [int]$manifest.Count
        OmittedPaths      = @($omitted.ToArray())
    }
}

function Restore-MetraInspectReviewGitBaseline {
    <#
    .SYNOPSIS
        Restores manifest-listed inspect-scope files from a saved baseline directory.
        Does not delete diff files outside the manifest; warns when extras remain.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$BaselinePath,
        [Parameter(Mandatory)][string]$SlotKey,
        [Parameter(Mandatory)][int]$RoundNum,
        [string]$Base
    )

    Assert-MetraInspectReviewBaselinePath -BaselinePath $BaselinePath -SlotKey $SlotKey -RoundNum $RoundNum

    if (-not $PSCmdlet.ShouldProcess($Root, 'Restore inspect review baseline (regression revert)')) {
        return
    }

    $manifestPath = Join-Path $BaselinePath 'manifest.json'
    if (-not (Test-Path -LiteralPath $manifestPath)) {
        throw "Inspect review baseline manifest missing: $manifestPath"
    }
    $manifest = @((Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json) | ForEach-Object { [string]$_ })

    foreach ($rel in $manifest) {
        $pair = Resolve-MetraInspectReviewManifestPathPair -RelativePath $rel -ProjectRoot $Root -ContainerRoot $BaselinePath
        if (Test-Path -LiteralPath $pair.Src -PathType Leaf) {
            $destParent = Split-Path -Parent $pair.Dest
            if (-not (Test-Path -LiteralPath $destParent)) {
                New-Item -ItemType Directory -Path $destParent -Force | Out-Null
            }
            Copy-Item -LiteralPath $pair.Src -Destination $pair.Dest -Force
        }
        else {
            # Missing baseline snapshot: never delete the project file. That path was
            # omitted at save time (untracked/copy failure) and must stay intact.
            Write-Warning ("Inspect regression restore skipped '{0}' - baseline snapshot missing." -f $rel)
        }
    }

    $currentDiff = Get-MetraInspectGitDiffFiles -Root $Root -Base $Base
    $extras = @(@($currentDiff.Files) | ForEach-Object { [string]$_.path } | Where-Object {
            -not [string]::IsNullOrWhiteSpace($_) -and ($manifest -notcontains $_)
        })
    if ($extras.Count -gt 0) {
        $preview = if ($extras.Count -le 5) { ($extras -join ', ') } else { (($extras | Select-Object -First 5) -join ', ') + '...' }
        Write-Warning ("Regression revert restored manifest files only; {0} diff file(s) were left unchanged: {1}" -f $extras.Count, $preview)
    }
}

function Export-MetraInspectReviewFixQueue {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey,
        [Parameter(Mandatory)][object]$Report,
        [int]$RoundNum
    )

    $path = Get-MetraInspectReviewFixQueuePath -SlotKey $SlotKey
    $idx = 0
    $items = @(@($Report.findings) | ForEach-Object {
            if ($null -eq $_) { return }
            $idx++
            $sev = [string](Get-MetraProp -Object $_ -Name 'severity' -Default '')
            [ordered]@{
                id                         = (Get-MetraInspectReviewFindingId -RoundNum $RoundNum -Index1Based $idx)
                status                     = 'Pending'
                dispatchEligibleBySeverity = [bool](Test-MetraInspectReviewDispatchEligibleBySeverity -Severity $sev)
                severity                   = $sev
                confidence                 = [string](Get-MetraProp -Object $_ -Name 'confidence' -Default '')
                category                   = [string](Get-MetraProp -Object $_ -Name 'category' -Default '')
                file                       = [string](Get-MetraProp -Object $_ -Name 'file' -Default '')
                line                       = [int](Get-MetraProp -Object $_ -Name 'line' -Default 0)
                finding                    = [string](Get-MetraProp -Object $_ -Name 'finding' -Default '')
                recommendation             = [string](Get-MetraProp -Object $_ -Name 'recommendation' -Default '')
            }
        })
    $payload = [ordered]@{
        exportedAtUtc = [datetime]::UtcNow.ToString('o')
        round         = $RoundNum
        reportPath    = [string](Get-MetraProp -Object $Report.provenance -Name 'reportPath' -Default '')
        findings      = $items
    }
    $payload['sourceQueueHash'] = Get-MetraInspectReviewFixQueueContentHash -Queue ([PSCustomObject]$payload)
    Write-MetraAtomicUtf8Text -Path $path -Text ($payload | ConvertTo-Json -Depth 8)
    return $path
}

function Write-MetraInspectReviewFixGuidance {
    [CmdletBinding()]
    param(
        [string]$FixQueuePath,
        [switch]$RunUntilGoal
    )

    Write-Host ''
    Write-Host 'Coding loop rhythm:' -ForegroundColor Cyan
    Write-Host '1. Summarize Critical/High (then actionable Medium) in chat.'
    Write-Host '2. Persist gates: inspect loop decide -Affirm/-Defer/-Reject (parent chat only).'
    Write-Host '3. Package: inspect loop package -FindingId ... [-PassThru]. If dispatchRecommended, at most one Task inspect-fixer; else inline.'
    Write-Host '4. After fixes: inspect loop record-fix -Mode Dispatch or -Mode Inline.'
    Write-Host '   Use -Mode Abandoned only to clear a stuck dispatch lock.'
    Write-Host '5. Run inspect loop again - verifies after fixes; reverts only on fingerprint/touch-set regression (not whole-tree High/Medium count rise).'
    Write-Host '6. Repeat until goal, convergence, or MaxLoops. code pack is after the loop, not between rounds.'
    Write-Host 'Hard: one fix Task at a time; no cloud/worktree isolation; fixer must not run decide/record-fix/reset/ship (prompt discipline).'
    if ($FixQueuePath) {
        Write-Host ("Fix queue: {0}" -f $FixQueuePath) -ForegroundColor DarkGray
    }
    if ($RunUntilGoal) {
        Write-Host 'Full loop (-RunAll): re-invoke inspect loop -RunAll after each fix batch until the session completes.' -ForegroundColor Yellow
    }
    else {
        Write-Host 'Next: decide -> package -> fix -> record-fix -> inspect loop again (same session).' -ForegroundColor Yellow
    }
}

function Get-MetraInspectReviewGrade {
    <#
    .SYNOPSIS
        Informational grade from review severity counts (never overrides severity reporting).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Counts
    )

    if ([int]$Counts.Critical -gt 0) { return 'D' }
    if ([int]$Counts.High -gt 0) { return 'C' }
    if ([int]$Counts.Medium -le 2) { return 'A' }
    if ([int]$Counts.Medium -le 5) { return 'B' }
    return 'B'
}

function Get-MetraInspectReviewLoopStatePath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey
    )

    $slot = Resolve-MetraInspectReviewSlotRoot -SlotKey $SlotKey
    return Join-Path $slot.SlotRoot 'review-loop.json'
}

function Get-MetraInspectReviewLoopHistoryPath {
    [CmdletBinding()]
    param()

    return Join-Path (Get-MetraInspectStateRoot) 'review-loop-history.jsonl'
}

function Get-MetraInspectReviewLoopState {
    <#
    .SYNOPSIS
        Loads persisted review-loop session state. Missing file returns $null; corrupt file fails closed.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey
    )

    $path = Get-MetraInspectReviewLoopStatePath -SlotKey $SlotKey
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try {
        return Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        throw "Could not read inspect review loop state ($path): $($_.Exception.Message). Run inspect loop -Reset to start a new session."
    }
}

function Assert-MetraInspectReviewLoopRootMatch {
    <#
    .SYNOPSIS
        Fail closed when persisted review-loop root does not match the currently resolved project root.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$PersistedRoot,
        [Parameter(Mandatory)][AllowEmptyString()][string]$CurrentRoot
    )

    if ([string]::IsNullOrWhiteSpace($PersistedRoot)) {
        throw 'Inspect review loop state is missing root. Run inspect loop -Reset to start a new session.'
    }
    if ([string]::IsNullOrWhiteSpace($CurrentRoot)) {
        throw 'Inspect review loop could not resolve project root. Run inspect loop -Reset to start a new session.'
    }

    $persistedFull = [System.IO.Path]::GetFullPath($PersistedRoot)
    $currentFull = [System.IO.Path]::GetFullPath($CurrentRoot)
    if (-not [string]::Equals($persistedFull, $currentFull, [StringComparison]::OrdinalIgnoreCase)) {
        throw ("Inspect review loop root mismatch (persisted: {0}; current: {1}). Run inspect loop -Reset." -f $persistedFull, $currentFull)
    }
}

function Save-MetraInspectReviewLoopState {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$SlotKey,
        [Parameter(Mandatory)][object]$State
    )

    $path = Get-MetraInspectReviewLoopStatePath -SlotKey $SlotKey
    if (-not $PSCmdlet.ShouldProcess($path, 'Persist inspect review loop state')) {
        return [PSCustomObject]@{ Path = $path; Skipped = $true }
    }

    $dir = Split-Path -Parent $path
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    Write-MetraAtomicUtf8Text -Path $path -Text ($State | ConvertTo-Json -Depth 12)
    return [PSCustomObject]@{ Path = $path; Skipped = $false }
}

function Add-MetraInspectReviewLoopHistoryEntry {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][object]$State
    )

    $path = Get-MetraInspectReviewLoopHistoryPath
    if (-not $PSCmdlet.ShouldProcess($path, 'Append review loop metrics history')) {
        return
    }

    $entry = [ordered]@{
        completedAtUtc     = [datetime]::UtcNow.ToString('o')
        project            = [string]$State.project
        root               = [string]$State.root
        inspectMode        = [string]$State.inspectMode
        LoopsUsed          = [int]$State.LoopsUsed
        FinalGrade         = [string]$State.FinalGrade
        CriticalCount      = [int]$State.CriticalCount
        HighCount          = [int]$State.HighCount
        MediumCount        = [int]$State.MediumCount
        LowCount           = [int]$State.LowCount
        TerminationReason  = [string]$State.TerminationReason
        maxLoops           = [int]$State.maxLoops
        dispatchFixCount   = [int](Get-MetraProp -Object $State -Name 'dispatchFixCount' -Default 0)
        inlineFixCount     = [int](Get-MetraProp -Object $State -Name 'inlineFixCount' -Default 0)
    }
    $line = ($entry | ConvertTo-Json -Compress -Depth 6)
    Add-Content -LiteralPath $path -Value $line -Encoding UTF8
}

function Write-MetraInspectReviewRoundSummary {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][int]$Round,
        [Parameter(Mandatory)][object]$Counts
    )

    Write-Host ''
    Write-Host ("Review round {0}" -f $Round) -ForegroundColor Cyan
    Write-Host ("Critical: {0}" -f $Counts.Critical)
    Write-Host ("High: {0}" -f $Counts.High)
    Write-Host ("Medium: {0}" -f $Counts.Medium)
    Write-Host ("Low: {0}" -f $Counts.Low)
}

function Write-MetraInspectReviewLoopFinalSummary {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$State
    )

    Write-Host ''
    Write-Host ("Review Grade: {0}" -f $State.FinalGrade) -ForegroundColor $(if ($State.FinalGrade -eq 'A') { 'Green' } else { 'Yellow' })
    Write-Host ("Loops Used: {0}/{1}" -f $State.LoopsUsed, $State.maxLoops)
    Write-Host 'Round Trend:'
    foreach ($round in @($State.rounds)) {
        $parts = @()
        if ([int]$round.critical -gt 0) { $parts += ("Critical {0}" -f $round.critical) }
        if ([int]$round.high -gt 0) { $parts += ("High {0}" -f $round.high) }
        if ([int]$round.medium -gt 0) { $parts += ("Medium {0}" -f $round.medium) }
        if ([int]$round.low -gt 0) { $parts += ("Low {0}" -f $round.low) }
        if ($parts.Count -eq 0) { $parts = @('none') }
        Write-Host ("R{0} -> {1}" -f $round.round, ($parts -join ' '))
    }
    Write-Host ("Termination Reason: {0}" -f $State.TerminationReason)
    if ($State.TerminationReason -eq 'Convergence detected') {
        Write-Host 'Review convergence reached. Additional passes are not producing meaningful reduction.' -ForegroundColor Yellow
    }
    if ($State.TerminationReason -eq 'Maximum loop count reached') {
        Write-Host 'MaxLoops is a protection fence, not success. Review the auto-built pack (or re-run inspect pack) before external review.' -ForegroundColor Yellow
    }
    Write-Host ''
    Write-Host 'Loop session complete. code review pack is auto-built on completion (file only; not between rounds).'
}

function Resolve-MetraInspectReviewTermination {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$LatestCounts,
        [int]$CompletedCycles = 0,
        [object]$PreviousVerifyCounts = $null,
        [int]$MaxLoops = 5
    )

    if (Test-MetraInspectReviewGoalMet -Counts $LatestCounts) {
        return [PSCustomObject]@{
            Complete          = $true
            TerminationReason = 'Goal achieved'
            LoopsUsed         = $CompletedCycles
        }
    }
    if ($null -ne $PreviousVerifyCounts -and $CompletedCycles -ge 2) {
        if (Test-MetraInspectReviewSeverityCountsEqual -Left $LatestCounts -Right $PreviousVerifyCounts) {
            return [PSCustomObject]@{
                Complete          = $true
                TerminationReason = 'Convergence detected'
                LoopsUsed         = $CompletedCycles
            }
        }
    }
    if ($CompletedCycles -ge $MaxLoops) {
        return [PSCustomObject]@{
            Complete          = $true
            TerminationReason = 'Maximum loop count reached'
            LoopsUsed         = $CompletedCycles
        }
    }
    return [PSCustomObject]@{
        Complete          = $false
        TerminationReason = $null
        LoopsUsed         = $CompletedCycles
    }
}

function Invoke-MetraInspectReviewLoop {
    <#
    .SYNOPSIS
        Goal-based inspect review loop: assess, fix (agent), verify with regression revert, repeat until goal or fence.
        One step per invocation. -RunAll marks a full-loop session (re-invoke after each fix batch until complete).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string]$Name,
        [string]$Base,
        [switch]$Reset,
        [switch]$RunAll,
        [ValidateRange(0, 20)]
        [int]$MaxLoops = 0
    )

    $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode diff
    if (-not $ctx.Ok) { throw $ctx.Error }

    $slotKey = [string]$ctx.Project
    if ([string]::IsNullOrWhiteSpace($slotKey)) { $slotKey = 'default' }

    $loaded = if ($Reset) { $null } else { Get-MetraInspectReviewLoopState -SlotKey $slotKey }
    if (-not $Reset -and $null -ne $loaded) {
        Assert-MetraInspectReviewLoopRootMatch -PersistedRoot ([string]$loaded.root) -CurrentRoot ([string]$ctx.Root)
    }
    if (-not $Reset -and $null -ne $loaded -and $loaded.active -eq $false -and -not [string]::IsNullOrWhiteSpace([string]$loaded.TerminationReason)) {
        Write-Host 'Review loop session already complete. Use -Reset to start a new session.' -ForegroundColor Yellow
        Write-MetraInspectReviewLoopFinalSummary -State $loaded
        return $loaded
    }

    if ($PSBoundParameters.ContainsKey('MaxLoops') -and [int]$MaxLoops -gt 0) {
        # explicit CLI wins over persisted session
    }
    elseif ($null -ne $loaded -and [int]$loaded.maxLoops -ge 1 -and [int]$loaded.maxLoops -le 20) {
        $MaxLoops = [int]$loaded.maxLoops
    }
    else {
        $MaxLoops = Get-MetraInspectReviewLoopMaxLoops
    }

    if ($Reset -or $null -eq $loaded) {
        $state = New-MetraInspectReviewLoopStateObject -Project ([string]$ctx.Project) -Root ([string]$ctx.Root) -MaxLoops $MaxLoops -RunUntilGoal:([bool]$RunAll)
    }
    else {
        $state = $loaded
        $migrated = Initialize-MetraInspectReviewLoopStateV2Fields -State $state
        if ($RunAll) {
            $state.runUntilGoal = $true
        }
        $state.maxLoops = $MaxLoops
        if ($migrated) {
            $state.updatedAtUtc = [datetime]::UtcNow.ToString('o')
        }
    }

    if ($MaxLoops -lt 1 -or $MaxLoops -gt 20) {
        throw "inspect loop MaxLoops must be 1-20 after resolution; got $MaxLoops."
    }

    if ($WhatIfPreference) {
        $next = if ([string]$state.phase -eq 'AwaitingFix') { 'verify-after-fix' } else { 'assess' }
        Write-Host ("WhatIf: would run inspect review loop ({0}) for {1}" -f $next, $ctx.Project)
        return [PSCustomObject]@{ WhatIf = $true; Project = $ctx.Project; MaxLoops = $MaxLoops; Phase = $state.phase }
    }

    $loopShouldProcess = @{ Confirm = $false }

    $pending = $state.pendingBaseline
    $isVerify = ($state.phase -eq 'AwaitingFix') -and ($null -ne $pending)
    if ($isVerify) {
        $currentHash = Get-MetraInspectReviewWorkingTreeInputHash -Root $ctx.Root -Base $Base
        $baselineHash = [string](Get-MetraProp -Object $pending -Name 'inputHash' -Default '')
        if ($currentHash -eq $baselineHash) {
            Write-Host 'No working-tree changes since the last assess. Apply fixes, then run inspect loop again.' -ForegroundColor Yellow
            if ($state.runUntilGoal) {
                Write-Host 'Full loop (-RunAll): waiting for a fix batch before the next verify pass.' -ForegroundColor DarkGray
            }
            $null = Save-MetraInspectReviewLoopState @loopShouldProcess -SlotKey $slotKey -State $state
            return $state
        }

        Write-Host 'Verify pass: inspecting after fix batch (regression revert enabled).' -ForegroundColor Cyan
    }
    else {
        Write-Host 'Assess pass: baseline inspect before fixes.' -ForegroundColor Cyan
    }

    $touchSet = @()
    $inspectParams = @{
        Name = $Name
        Base = $Base
    }
    if ($isVerify) {
        if (-not (Test-MetraInspectReviewBaselineFingerprintsCompatible -PendingBaseline $pending)) {
            Write-Host ''
            Write-Host 'Pending baseline predates fingerprint-based regression analysis. No restore was performed. Run Inspect again to establish a compatible baseline.' -ForegroundColor Yellow
            $state.pendingBaseline = $null
            $state.phase = $null
            $state | Add-Member -NotePropertyName fixDispatchInFlight -NotePropertyValue $false -Force
            $state | Add-Member -NotePropertyName lastIncompatibleBaselineAtUtc -NotePropertyValue ([datetime]::UtcNow.ToString('o')) -Force
            $state.updatedAtUtc = [datetime]::UtcNow.ToString('o')
            $null = Save-MetraInspectReviewLoopState @loopShouldProcess -SlotKey $slotKey -State $state
            return $state
        }

        $pkgTargets = @()
        $lastPkgId = [string](Get-MetraProp -Object $state -Name 'lastFixPackageId' -Default '')
        if (-not [string]::IsNullOrWhiteSpace($lastPkgId)) {
            try {
                $pkg = Read-MetraInspectReviewFixPackage -SlotKey $slotKey -PackageId $lastPkgId
                $pkgTargets = @((Get-MetraProp -Object $pkg -Name 'targetFiles' -Default @()) | ForEach-Object { [string]$_ })
            }
            catch {
                Write-Warning ("Inspect verify could not load last fix package '{0}': {1}" -f $lastPkgId, $_.Exception.Message)
            }
        }

        $baselinePath = [string](Get-MetraProp -Object $pending -Name 'baselinePath' -Default '')
        $baselineManifest = @()
        if (-not [string]::IsNullOrWhiteSpace($baselinePath)) {
            $manifestPath = Join-Path $baselinePath 'manifest.json'
            if (Test-Path -LiteralPath $manifestPath) {
                try {
                    $baselineManifest = @((Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json) | ForEach-Object { [string]$_ })
                }
                catch {
                    Write-Warning ("Inspect verify could not read baseline manifest: {0}" -f $_.Exception.Message)
                }
            }
        }

        $currentDiff = Get-MetraInspectGitDiffFiles -Root $ctx.Root -Base $Base
        $touchSet = @(Get-MetraInspectReviewTouchSet `
                -ProjectRoot ([string]$ctx.Root) `
                -BaselinePath $baselinePath `
                -PackageTargetFiles $pkgTargets `
                -BaselineManifest $baselineManifest `
                -CurrentDiffFiles @($currentDiff.Files) `
                -BaselineFindingFingerprints @((Get-MetraProp -Object $pending -Name 'findingFingerprints' -Default @())))

        $fixQueuePath = Join-Path (Resolve-MetraInspectReviewSlotRoot -SlotKey $slotKey).SlotRoot 'fix-queue.json'
        if (Test-Path -LiteralPath $fixQueuePath) {
            try {
                $fq = Get-Content -LiteralPath $fixQueuePath -Raw | ConvertFrom-Json
                foreach ($ff in @((Get-MetraProp -Object $fq -Name 'findings' -Default @()))) {
                    $fp = [string](Get-MetraProp -Object $ff -Name 'file' -Default '')
                    if (-not [string]::IsNullOrWhiteSpace($fp)) {
                        $touchSet += @($fp)
                    }
                }
            }
            catch {
                Write-Warning ("Inspect verify could not read fix queue: {0}" -f $_.Exception.Message)
            }
        }

        $touchSet = @($touchSet | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } | Select-Object -Unique)
        if (@($touchSet).Count -gt 0) {
            $inspectParams.KeepPaths = @($touchSet)
            $inspectParams.VerifyPass = $true
            Write-Host ("Verify touch-set: {0} path(s) with bodies; remainder names-only." -f @($touchSet).Count) -ForegroundColor DarkGray
        }
        else {
            Write-Host 'Verify touch-set empty - falling back to full reduced prompt.' -ForegroundColor Yellow
            $inspectParams.VerifyPass = $true
        }
    }

    $report = Invoke-MetraInspectDiff @inspectParams
    $reportSkipped = [bool](Get-MetraProp -Object $report -Name 'Skipped' -Default $false)
    if ($null -eq $report) {
        Write-Warning 'Inspect review loop stopped: inspect diff returned no report.'
        return $state
    }
    if ($reportSkipped) {
        Write-Host 'Inspect review loop stopped: inspect diff was skipped (confirm denied or dry-run).' -ForegroundColor Yellow
        return $state
    }

    $counts = Get-MetraInspectReviewSeverityCounts -Findings @($report.findings)
    $verifyLoggedOutsideTouchHighRise = $false

    if ($isVerify) {
        $pkgFindings = @()
        $pkgTargets = @()
        $lastPkgId = [string](Get-MetraProp -Object $state -Name 'lastFixPackageId' -Default '')
        if (-not [string]::IsNullOrWhiteSpace($lastPkgId)) {
            try {
                $pkg = Read-MetraInspectReviewFixPackage -SlotKey $slotKey -PackageId $lastPkgId
                $pkgFindings = @((Get-MetraProp -Object $pkg -Name 'findings' -Default @()))
                $pkgTargets = @((Get-MetraProp -Object $pkg -Name 'targetFiles' -Default @()) | ForEach-Object { [string]$_ })
            }
            catch {
                Write-Warning ("Inspect verify could not load last fix package '{0}': {1}" -f $lastPkgId, $_.Exception.Message)
            }
        }

        $baselinePath = [string](Get-MetraProp -Object $pending -Name 'baselinePath' -Default '')
        if (@($touchSet).Count -eq 0) {
            $baselineManifest = @()
            if (-not [string]::IsNullOrWhiteSpace($baselinePath)) {
                $manifestPath = Join-Path $baselinePath 'manifest.json'
                if (Test-Path -LiteralPath $manifestPath) {
                    try {
                        $baselineManifest = @((Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json) | ForEach-Object { [string]$_ })
                    }
                    catch { }
                }
            }
            $currentDiff = Get-MetraInspectGitDiffFiles -Root $ctx.Root -Base $Base
            $touchSet = @(Get-MetraInspectReviewTouchSet `
                    -ProjectRoot ([string]$ctx.Root) `
                    -BaselinePath $baselinePath `
                    -PackageTargetFiles $pkgTargets `
                    -BaselineManifest $baselineManifest `
                    -CurrentDiffFiles @($currentDiff.Files) `
                    -BaselineFindingFingerprints @((Get-MetraProp -Object $pending -Name 'findingFingerprints' -Default @())))
        }

        $regress = Test-MetraInspectReviewRegressed `
            -PendingBaseline $pending `
            -CurrentFindings @($report.findings) `
            -TouchSet $touchSet `
            -AffirmedPackageFindings $pkgFindings `
            -ProjectRoot ([string]$ctx.Root)

        if ($regress.IncompatibleBaseline) {
            Write-Host ''
            Write-Host 'Pending baseline predates fingerprint-based regression analysis. No restore was performed. Run Inspect again to establish a compatible baseline.' -ForegroundColor Yellow
            $state.pendingBaseline = $null
            $state.phase = $null
            $state | Add-Member -NotePropertyName fixDispatchInFlight -NotePropertyValue $false -Force
            $state.updatedAtUtc = [datetime]::UtcNow.ToString('o')
            $null = Save-MetraInspectReviewLoopState @loopShouldProcess -SlotKey $slotKey -State $state
            return $state
        }

        if ($regress.Regressed) {
            if ([string]::IsNullOrWhiteSpace($baselinePath)) {
                throw 'Inspect review regression detected but baselinePath is missing from session state.'
            }
            Write-Host ''
            Write-Host ('Regression detected ({0}). Reverting working tree to pre-fix baseline (manifest-only).' -f (($regress.Reasons) -join ', ')) -ForegroundColor Red
            Write-Host ("Critical {0}->{1} | Touch High {2}->{3} | Touch Medium {4}->{5} | AffirmedReappeared={6}" -f `
                    $regress.CriticalBaseline, $regress.CriticalCurrent, `
                    $regress.TouchHighBaseline, $regress.TouchHighCurrent, `
                    $regress.TouchMediumBaseline, $regress.TouchMediumCurrent, `
                    $regress.AffirmedReappearedCount)
            Restore-MetraInspectReviewGitBaseline @loopShouldProcess -Root $ctx.Root -BaselinePath $baselinePath -SlotKey $slotKey -RoundNum ([int]$state.LoopsUsed) -Base $Base
            $state | Add-Member -NotePropertyName lastRegressionAtUtc -NotePropertyValue ([datetime]::UtcNow.ToString('o')) -Force
            $state | Add-Member -NotePropertyName lastRegressionReverted -NotePropertyValue $true -Force
            $state | Add-Member -NotePropertyName lastRegressionReasons -NotePropertyValue @($regress.Reasons) -Force
            # Same round queue is re-exported; allow another record-fix for this round after the next fix batch.
            $state | Add-Member -NotePropertyName lastRecordedFixRound -NotePropertyValue ([Math]::Max(0, [int]$state.LoopsUsed - 1)) -Force
            $state | Add-Member -NotePropertyName fixDispatchInFlight -NotePropertyValue $false -Force
            $state.updatedAtUtc = [datetime]::UtcNow.ToString('o')
            $null = Save-MetraInspectReviewLoopState @loopShouldProcess -SlotKey $slotKey -State $state
            $fixQueuePath = Export-MetraInspectReviewFixQueue -SlotKey $slotKey -Report $report -RoundNum ([int]$state.LoopsUsed)
            Write-MetraInspectReviewFixGuidance -FixQueuePath $fixQueuePath -RunUntilGoal:([bool]$state.runUntilGoal)
            return $state
        }

        $baselineHigh = [int](Get-MetraProp -Object $pending -Name 'high' -Default 0)
        if ([int]$counts.High -gt $baselineHigh) {
            $verifyLoggedOutsideTouchHighRise = $true
            Write-Host ("Global High findings increased from {0} to {1}." -f $baselineHigh, [int]$counts.High) -ForegroundColor DarkYellow
            Write-Host 'Increase occurred outside the touch set.' -ForegroundColor DarkYellow
            Write-Host 'Verify accepted.' -ForegroundColor Green
            Write-Host 'New findings exported to the next fix queue.' -ForegroundColor DarkGray
        }
    }

    $roundNum = if ($isVerify) { [int]$state.LoopsUsed } else { @($state.rounds).Count + 1 }
    if (-not $isVerify) {
        $round = [PSCustomObject]@{
            round      = $roundNum
            atUtc      = [datetime]::UtcNow.ToString('o')
            critical   = [int]$counts.Critical
            high       = [int]$counts.High
            medium     = [int]$counts.Medium
            low        = [int]$counts.Low
            reportPath = [string](Get-MetraProp -Object $report.provenance -Name 'reportPath' -Default '')
            pass       = 'assess'
        }
        $state.rounds = @(@($state.rounds) + @($round))
        $state.LoopsUsed = $roundNum
    }
    else {
        $rounds = @($state.rounds)
        if ($rounds.Count -gt 0) {
            $last = $rounds[$rounds.Count - 1]
            $last | Add-Member -NotePropertyName verifiedAtUtc -NotePropertyValue ([datetime]::UtcNow.ToString('o')) -Force
            $last | Add-Member -NotePropertyName critical -NotePropertyValue ([int]$counts.Critical) -Force
            $last | Add-Member -NotePropertyName high -NotePropertyValue ([int]$counts.High) -Force
            $last | Add-Member -NotePropertyName medium -NotePropertyValue ([int]$counts.Medium) -Force
            $last | Add-Member -NotePropertyName low -NotePropertyValue ([int]$counts.Low) -Force
            $last | Add-Member -NotePropertyName pass -NotePropertyValue 'verify' -Force
            $state.rounds = $rounds
        }
    }

    $state.CriticalCount = [int]$counts.Critical
    $state.HighCount = [int]$counts.High
    $state.MediumCount = [int]$counts.Medium
    $state.LowCount = [int]$counts.Low
    $state.updatedAtUtc = [datetime]::UtcNow.ToString('o')
    $state.FinalGrade = Get-MetraInspectReviewGrade -Counts $counts

    Write-MetraInspectReviewRoundSummary -Round $roundNum -Counts $counts
    if ($isVerify) {
        if (-not $verifyLoggedOutsideTouchHighRise) {
            Write-Host 'Verify pass accepted (no regression).' -ForegroundColor Green
        }
        $state.completedCycles = [int]$state.completedCycles + 1
    }

    $previousVerify = $state.lastVerifyCounts
    $term = Resolve-MetraInspectReviewTermination -LatestCounts $counts -CompletedCycles ([int]$state.completedCycles) -PreviousVerifyCounts $previousVerify -MaxLoops $MaxLoops
    if ($isVerify) {
        $state.lastVerifyCounts = [PSCustomObject]@{
            Critical = [int]$counts.Critical
            High     = [int]$counts.High
            Medium   = [int]$counts.Medium
            Low      = [int]$counts.Low
        }
    }
    if ($term.Complete) {
        $state.active = $false
        $state.phase = $null
        $state.pendingBaseline = $null
        $state.TerminationReason = [string]$term.TerminationReason
        $null = Save-MetraInspectReviewLoopState @loopShouldProcess -SlotKey $slotKey -State $state
        Add-MetraInspectReviewLoopHistoryEntry @loopShouldProcess -State $state
        Write-MetraInspectReviewLoopFinalSummary -State $state
        try {
            Write-Host 'Auto-building code review pack (file only, no clipboard)...' -ForegroundColor Cyan
            $null = Invoke-MetraInspectPack -Mode diff -NoClipboard @loopShouldProcess
        }
        catch {
            Write-Warning ("Auto inspect pack failed: {0}. Run .\metra.ps1 inspect pack manually when ready." -f $_.Exception.Message)
        }
        return $state
    }

    # Accepted verify that continues: advance LoopsUsed so the next fix queue/record-fix
    # use a new round (finding IDs, package ids, lastRecordedFixRound). Regression path above
    # does not reach here, so it does not create a fresh accepted round.
    if ($isVerify) {
        $state.LoopsUsed = [int]$state.LoopsUsed + 1
        $roundNum = [int]$state.LoopsUsed
        $state | Add-Member -NotePropertyName fixDispatchInFlight -NotePropertyValue $false -Force
        $contRound = [PSCustomObject]@{
            round      = $roundNum
            atUtc      = [datetime]::UtcNow.ToString('o')
            critical   = [int]$counts.Critical
            high       = [int]$counts.High
            medium     = [int]$counts.Medium
            low        = [int]$counts.Low
            reportPath = [string](Get-MetraProp -Object $report.provenance -Name 'reportPath' -Default '')
            pass       = 'fix-cycle'
        }
        $state.rounds = @(@($state.rounds) + @($contRound))
        Write-Host ("Next fix cycle: round {0} (new finding IDs / record-fix gate)." -f $roundNum) -ForegroundColor DarkGray
    }

    # Baseline + queue use the actionable round (assess round, or advanced fix-cycle round after verify).
    $baselineSnap = Save-MetraInspectReviewGitBaseline @loopShouldProcess -Root $ctx.Root -SlotKey $slotKey -RoundNum $roundNum -Base $Base
    $findingFingerprints = @(Get-MetraInspectReviewFindingIdentityList -Findings @($report.findings) -ProjectRoot ([string]$ctx.Root))
    $state.pendingBaseline = [PSCustomObject]@{
        inputHash                   = [string]$baselineSnap.InputHash
        gitHead                     = [string]$baselineSnap.GitHead
        baselinePath                = [string]$baselineSnap.Path
        critical                    = [int]$counts.Critical
        high                        = [int]$counts.High
        medium                      = [int]$counts.Medium
        low                         = [int]$counts.Low
        findingFingerprintVersion   = [int](Get-MetraInspectFindingFingerprintVersion)
        findingFingerprints         = $null
        baselineCoverage            = [PSCustomObject]@{
            diffPathCount     = [int](Get-MetraProp -Object $baselineSnap -Name 'DiffPathCount' -Default 0)
            manifestPathCount = [int](Get-MetraProp -Object $baselineSnap -Name 'ManifestPathCount' -Default 0)
            omittedPaths      = @((Get-MetraProp -Object $baselineSnap -Name 'OmittedPaths' -Default @()))
        }
    }
    # Keep the property even when the list is empty (PSCustomObject drops bare @()).
    $state.pendingBaseline | Add-Member -NotePropertyName findingFingerprints -NotePropertyValue $findingFingerprints -Force
    $state.phase = 'AwaitingFix'

    $fixQueuePath = Export-MetraInspectReviewFixQueue -SlotKey $slotKey -Report $report -RoundNum $roundNum
    $null = Save-MetraInspectReviewLoopState @loopShouldProcess -SlotKey $slotKey -State $state
    Write-MetraInspectReviewFixGuidance -FixQueuePath $fixQueuePath -RunUntilGoal:([bool]$state.runUntilGoal)
    return $state
}

function Get-MetraGitConfiguredMetraRoot {
    <#
    .SYNOPSIS
        Read metra.root from git config (first value, trimmed). Used by hook install tests and docs.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$RepoRoot
    )

    $raw = @(& git -C $RepoRoot config --get-all metra.root 2>$null) | Select-Object -First 1
    $trimmed = ([string]$raw).Trim()
    if ([string]::IsNullOrWhiteSpace($trimmed)) { return $null }
    return $trimmed
}

function Install-MetraGitHooks {
    <#
    .SYNOPSIS
        Point this repo at Metra git hooks (auto inspect loop + inspect gate).
        Sets metra.root and, when -ProjectName is supplied, metra.project (nested bite repos).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string]$RepoRoot,
        [string]$MetraRoot,
        [string]$ProjectName
    )

    if ([string]::IsNullOrWhiteSpace($MetraRoot)) {
        $MetraRoot = Get-MetraRoot
    }
    $MetraRoot = [System.IO.Path]::GetFullPath($MetraRoot)

    if ([string]::IsNullOrWhiteSpace($RepoRoot)) {
        $top = & git rev-parse --show-toplevel 2>$null
        if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($top)) {
            $RepoRoot = [string]$top
        }
        else {
            $RepoRoot = (Get-Location).Path
        }
    }
    $RepoRoot = [System.IO.Path]::GetFullPath($RepoRoot)

    $localHooksRel = 'scripts/githooks'
    $localHooksDir = Join-Path $RepoRoot ($localHooksRel -replace '/', [System.IO.Path]::DirectorySeparatorChar)
    $metraHooksDir = Join-Path $MetraRoot ($localHooksRel -replace '/', [System.IO.Path]::DirectorySeparatorChar)

    if (Test-Path -LiteralPath $localHooksDir) {
        $hooksDir = $localHooksDir
        $hooksPathValue = $localHooksRel
    }
    elseif (Test-Path -LiteralPath $metraHooksDir) {
        $hooksDir = $metraHooksDir
        $hooksPathValue = $metraHooksDir
    }
    else {
        throw "Git hooks directory not found under $RepoRoot or Metra root $MetraRoot."
    }

    $preCommit = Join-Path $hooksDir 'pre-commit'
    $preCommitPs1 = Join-Path $hooksDir 'pre-commit.ps1'
    $prePush = Join-Path $hooksDir 'pre-push'
    $prePushPs1 = Join-Path $hooksDir 'pre-push.ps1'
    if (-not (Test-Path -LiteralPath $preCommitPs1)) {
        throw "Missing pre-commit hook: $preCommitPs1"
    }
    if (-not (Test-Path -LiteralPath $preCommit)) {
        throw "Missing pre-commit shim: $preCommit"
    }
    if (-not (Test-Path -LiteralPath $prePushPs1)) {
        throw "Missing pre-push hook: $prePushPs1"
    }
    if (-not (Test-Path -LiteralPath $prePush)) {
        throw "Missing pre-push shim: $prePush"
    }
    $hooksPathValue = ($hooksPathValue -replace '\\', '/')
    $projLabel = if ([string]::IsNullOrWhiteSpace($ProjectName)) { '(none)' } else { $ProjectName }
    if (-not $PSCmdlet.ShouldProcess($RepoRoot, ("Set core.hooksPath={0}; metra.root={1}; metra.project={2}" -f $hooksPathValue, $MetraRoot, $projLabel))) {
        return [PSCustomObject]@{
            ok          = $false
            skipped     = $true
            repoRoot    = $RepoRoot
            hooksPath   = $hooksPathValue
            metraRoot   = $MetraRoot
            projectName = $ProjectName
        }
    }
    Push-Location $RepoRoot
    try {
        & git config core.hooksPath $hooksPathValue
        if ($LASTEXITCODE -ne 0) {
            throw 'git config core.hooksPath failed.'
        }
        & git config metra.root $MetraRoot
        if ($LASTEXITCODE -ne 0) {
            throw 'git config metra.root failed.'
        }
        if (-not [string]::IsNullOrWhiteSpace($ProjectName)) {
            & git config metra.project $ProjectName
            if ($LASTEXITCODE -ne 0) {
                throw 'git config metra.project failed.'
            }
        }
    }
    finally {
        Pop-Location
    }
    return [PSCustomObject]@{
        ok          = $true
        repoRoot    = $RepoRoot
        hooksPath   = $hooksPathValue
        metraRoot   = $MetraRoot
        projectName = $ProjectName
        preCommit   = $preCommit
        prePush     = $prePush
    }
}

function Install-MetraGitHooksForBiteRepos {
    <#
    .SYNOPSIS
        Install Metra hooks on portfolio root and nested biteRepos git worktrees.
        Always sets metra.project to the registry project name (CDM chef scar).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$ProjectName,
        [Parameter(Mandatory)][string]$ProjectRoot,
        [string]$MetraRoot
    )

    if ([string]::IsNullOrWhiteSpace($MetraRoot)) {
        $MetraRoot = Get-MetraRoot
    }
    $repos = @('root')
    if (Get-Command Get-LoomShipProjectPolicy -ErrorAction SilentlyContinue) {
        try {
            $policy = Get-LoomShipProjectPolicy -RegistryName $ProjectName
            if ($null -ne $policy -and @($policy.biteRepos).Count -gt 0) {
                $repos = @($policy.biteRepos)
            }
        }
        catch { }
    }
    $results = New-Object System.Collections.Generic.List[object]
    $resolved = @()
    if (Get-Command Resolve-LoomShipRepoRoots -ErrorAction SilentlyContinue) {
        $resolved = @(Resolve-LoomShipRepoRoots -ProjectRoot $ProjectRoot -Repos $repos)
    }
    else {
        $resolved = @([PSCustomObject]@{ Key = 'root'; Path = $ProjectRoot })
        foreach ($key in $repos) {
            if ($key -eq 'root') { continue }
            $nested = Join-Path $ProjectRoot $key
            if (Test-Path -LiteralPath (Join-Path $nested '.git')) {
                $resolved += [PSCustomObject]@{ Key = $key; Path = $nested }
            }
        }
    }
    foreach ($repo in $resolved) {
        $installParams = @{
            RepoRoot    = [string]$repo.Path
            MetraRoot   = $MetraRoot
            ProjectName = $ProjectName
        }
        if ($PSBoundParameters.ContainsKey('WhatIf')) {
            $installParams.WhatIf = [bool]$PSBoundParameters['WhatIf']
        }
        if ($PSBoundParameters.ContainsKey('Confirm')) {
            $installParams.Confirm = [bool]$PSBoundParameters['Confirm']
        }
        $one = Install-MetraGitHooks @installParams
        $results.Add([PSCustomObject]@{
                key         = [string]$repo.Key
                ok          = [bool]$one.ok
                skipped     = [bool](Get-MetraProp -Object $one -Name 'skipped' -Default $false)
                repoRoot    = [string]$one.repoRoot
                projectName = [string](Get-MetraProp -Object $one -Name 'projectName' -Default $ProjectName)
                hooksPath   = [string](Get-MetraProp -Object $one -Name 'hooksPath' -Default '')
            }) | Out-Null
    }
    return [PSCustomObject]@{
        ok          = -not (@($results | Where-Object { -not $_.ok -and -not $_.skipped }).Count -gt 0)
        projectName = $ProjectName
        installs    = @($results)
    }
}

function Get-MetraInspectDiffContentHash {
    <#
    .SYNOPSIS
        Central contentHash for pack publish, review import, and inspect gate affirm.
        Prefer an active Loom bite pack identity (composite Base...HEAD) when review evidence
        was bound to that hash; otherwise the root assess inputHash (quality appendix).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey
    )

    # Multi-repo bite packs publish a composite ship hash that differs from the root-only
    # assess inputHash. Review import / affirm must bind to the same identity external reviewed.
    if (Get-Command Get-LoomShipState -ErrorAction SilentlyContinue) {
        try {
            $ship = Get-LoomShipState -Project $SlotKey
            if ($ship) {
                $shipHash = [string](Get-MetraProp -Object $ship -Name 'contentHash' -Default '')
                $phase = [string](Get-MetraProp -Object $ship -Name 'shipPhase' -Default '')
                $packId = Get-MetraProp -Object $ship -Name 'packIdentity' -Default $null
                # Dual-read: reviewEvidenceBound is canonical; bingEvidenceBound remains for in-flight ship JSON.
                # Bound ship hash is authoritative even when packIdentity.readyForReview is false (quality
                # appendix not yet goal-ready) - that flag is not a ship-identity gate.
                $bound = [bool](Get-MetraProp -Object $packId -Name 'reviewEvidenceBound' -Default $false) `
                    -or [bool](Get-MetraProp -Object $packId -Name 'bingEvidenceBound' -Default $false)
                if ($phase -eq 'active' -and $bound -and -not [string]::IsNullOrWhiteSpace($shipHash)) {
                    return $shipHash
                }
            }
        }
        catch {
            # Fall through to assess hash when Loom ship state is unavailable.
        }
    }

    $assess = Get-MetraInspectSlotDiffAssess -SlotKey $SlotKey
    if (-not $assess) { return '' }
    $hash = [string]$assess.inputHash
    if ([string]::IsNullOrWhiteSpace($hash) -or $hash -eq 'empty') { return '' }
    return $hash
}

function Test-MetraInspectBoundShipHash {
    <#
    .SYNOPSIS
        Whether ContentHash is the reviewed hash of an active, review-bound Loom ship for SlotKey.
    .OUTPUTS
        PSCustomObject: Ok (bool), Problem (why not, or '').
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey,
        [AllowEmptyString()][string]$ContentHash
    )

    $no = { param([string]$why) [PSCustomObject]@{ Ok = $false; Problem = $why } }
    if ([string]::IsNullOrWhiteSpace($ContentHash)) { return (& $no 'no hash given') }
    if (-not (Get-Command Get-LoomShipState -ErrorAction SilentlyContinue)) { return (& $no 'Loom ship state is not available') }
    try { $ship = Get-LoomShipState -Project $SlotKey } catch { return (& $no "ship state unreadable: $($_.Exception.Message)") }
    if (-not $ship) { return (& $no 'no ship state') }
    if ([string](Get-MetraProp -Object $ship -Name 'shipPhase' -Default '') -ne 'active') { return (& $no 'ship is not active') }
    $packId = Get-MetraProp -Object $ship -Name 'packIdentity' -Default $null
    $isBound = [bool](Get-MetraProp -Object $packId -Name 'reviewEvidenceBound' -Default $false) `
        -or [bool](Get-MetraProp -Object $packId -Name 'bingEvidenceBound' -Default $false)
    if (-not $isBound) { return (& $no 'ship review evidence is not bound') }
    $stateHash = [string](Get-MetraProp -Object $ship -Name 'contentHash' -Default '')
    $packHash = [string](Get-MetraProp -Object $packId -Name 'shipContentHash' -Default '')
    if ($stateHash -ne $ContentHash) { return (& $no 'ship reviewed contentHash differs') }
    if ($packHash -and $packHash -ne $ContentHash) { return (& $no 'ship pack contentHash differs') }
    foreach ($f in @('headSha', 'baseSha', 'workBranch')) {
        if ([string]::IsNullOrWhiteSpace([string](Get-MetraProp -Object $ship -Name $f -Default ''))) { return (& $no "ship tuple has no $f") }
    }
    return [PSCustomObject]@{ Ok = $true; Problem = '' }
}

function Get-MetraInspectDiffAssessFreshness {
    <#
    .SYNOPSIS
        Whether the slot's diff contentHash still describes the working tree on disk.
    .DESCRIPTION
        Get-MetraInspectDiffContentHash returns the last assess inputHash (or a bound Loom ship
        hash). When the assess failed or is old, that hash outlives the code it described. This
        re-hashes the live tree the same way assess does (root and base from latest.json) and
        compares.

        A bound Loom ship hash reports Fresh with Source 'ship' and no live-tree rehash. Why that
        is safe:
        - contentHash differs from the assess inputHash only when Get-MetraInspectDiffContentHash
          found an active ship whose review evidence is bound (reviewEvidenceBound); otherwise it
          returns the assess inputHash itself. So 'differs' means 'bound ship', nothing else.
        - That hash covers the committed Base...HEAD range pinned in ship state (baseSha,
          headSha, workBranch), not the working tree, so uncommitted edits are not what was
          reviewed and are not what ships.
        - Test-LoomShipReady refuses the merge on a dirty worktree, the wrong work branch, or a
          HEAD that moved off the pinned headSha (dirty-worktree, wrong-work-branch,
          head-sha-mismatch), and the ship merges that pinned head. BoodleBox import also
          refuses when HEAD or the branch moved while the review ran (gate.head / gate.branch).
        Rehashing the working tree here would test the wrong identity; the tuple is the guard.
        The shortcut is taken only after Test-MetraInspectBoundShipHash confirms an active ship,
        bound review evidence, and the same reviewed contentHash with a full tuple; any other
        hash returns Fresh=false with Source 'unbound'.
        Covered by Loom.ShipCycle.Tests 'pinned tuple'.
    .OUTPUTS
        PSCustomObject: Fresh, Source ('assess'|'ship'|'unbound'|'none'), ContentHash, AssessHash,
        LiveHash, Detail.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$SlotKey)

    $contentHash = Get-MetraInspectDiffContentHash -SlotKey $SlotKey
    $out = [PSCustomObject]@{ Fresh = $false; Source = 'none'; ContentHash = $contentHash; AssessHash = ''; LiveHash = ''; Detail = '' }
    $assess = Get-MetraInspectSlotDiffAssess -SlotKey $SlotKey
    if ([string]::IsNullOrWhiteSpace($contentHash)) {
        $out.Detail = 'No diff assess on record.'
        return $out
    }
    if ($assess) { $out.AssessHash = [string]$assess.inputHash }
    if (-not $assess -or $contentHash -ne $out.AssessHash) {
        # Take the ship shortcut only for a hash proven bound right here, not inferred from
        # "differs from the assess hash".
        $bound = Test-MetraInspectBoundShipHash -SlotKey $SlotKey -ContentHash $contentHash
        if ($bound.Ok) {
            $out.Fresh = $true
            $out.Source = 'ship'
            return $out
        }
        $out.Source = 'unbound'
        $out.Detail = ("contentHash {0} is neither the last assess hash nor a bound ship hash ({1}). Re-run .\metra.ps1 inspect -Name {2} or bite pack -Name {2}, then pack again." -f `
                $contentHash.Substring(0, [Math]::Min(12, $contentHash.Length)), $bound.Problem, $SlotKey)
        return $out
    }
    $out.Source = 'assess'
    $root = [string]$assess.root
    $base = [string](Get-MetraProp -Object $assess.report.provenance -Name 'base' -Default '')
    if ([string]::IsNullOrWhiteSpace($root)) {
        $out.Detail = 'The assess on record has no project root, so the live tree cannot be checked.'
        return $out
    }
    try {
        $out.LiveHash = Get-MetraInspectReviewWorkingTreeInputHash -Root $root -Base $base
    }
    catch {
        $out.Detail = "Could not hash the live tree: $($_.Exception.Message)"
        return $out
    }
    if ($out.LiveHash -ne $out.AssessHash) {
        $at = [string](Get-MetraProp -Object $assess.report.provenance -Name 'inspectedAtUtc' -Default '')
        $out.Detail = ("The code changed since the last assess{0} (assessed {1}, tree now {2}). Re-run .\metra.ps1 inspect -Name {3}{4}, then pack again." -f `
                $(if ($at) { " at $at" } else { '' }),
                $out.AssessHash.Substring(0, [Math]::Min(12, $out.AssessHash.Length)),
                $out.LiveHash.Substring(0, [Math]::Min(12, $out.LiveHash.Length)),
                $SlotKey, $(if ($base) { " -Base $base" } else { '' }))
        return $out
    }
    $out.Fresh = $true
    return $out
}

function Get-MetraInspectReviewContractPaths {
    <#
    .SYNOPSIS
        Local slot paths for external reviewer-contract artifacts (handoff / manifest / review-state).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey
    )

    $slot = Resolve-MetraInspectReviewSlotRoot -SlotKey $SlotKey
    return [PSCustomObject]@{
        SlotRoot         = $slot.SlotRoot
        HandoffPath      = Join-Path $slot.SlotRoot 'handoff.md'
        ManifestPath     = Join-Path $slot.SlotRoot 'review-manifest.md'
        ReviewStatePath  = Join-Path $slot.SlotRoot 'review-state.md'
        PackDiffPath     = Get-MetraInspectPackPath -SlotKey $SlotKey -Mode 'diff'
    }
}

function Get-MetraInspectPackFileListFromText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$PackText
    )

    if ($PackText -match '(?m)^Files:\s*(.+)\s*$') {
        $raw = $Matches[1].Trim()
        if ([string]::IsNullOrWhiteSpace($raw) -or $raw -eq '(none)') { return @() }
        return @(
            $raw -split ',' |
                ForEach-Object { $_.Trim() } |
                Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
        )
    }
    return @()
}

function Get-MetraInspectPackExclusionsFromText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$PackText
    )

    $omitted = New-Object System.Collections.Generic.List[string]
    $gradeBC = New-Object System.Collections.Generic.List[string]
    $docsCollapsed = New-Object System.Collections.Generic.List[string]

    if ($PackText -match '(?m)^Omitted by file cap:\s*(.+)\s*$') {
        foreach ($p in @($Matches[1] -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
            [void]$omitted.Add($p)
        }
    }
    if ($PackText -match '(?m)^Docs collapsed \(paths only\):\s*(.+)\s*$') {
        foreach ($p in @($Matches[1] -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
            [void]$docsCollapsed.Add($p)
        }
    }
    foreach ($line in @($PackText -split "`r?`n")) {
        if ($line -match '^\s*-\s*(.+):\s*Grade\s*([BC])\b') {
            [void]$gradeBC.Add(('{0} (Grade {1})' -f $Matches[1].Trim(), $Matches[2]))
        }
    }

    return [PSCustomObject]@{
        OmittedByFileCap = @($omitted.ToArray())
        DocsCollapsed    = @($docsCollapsed.ToArray())
        GradeBC          = @($gradeBC.ToArray())
    }
}

function Resolve-MetraInspectPackPriorContentHash {
    <#
    .SYNOPSIS
        One prior hash for a pack generation (manifest + review-state must agree).
    .NOTES
        Prefer external-review Meta.contentHash when it differs from the new hash; else the
        existing review-state currentContentHash; else its priorContentHash. Never returns NewContentHash.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey,
        [string]$NewContentHash
    )

    $new = if (-not [string]::IsNullOrWhiteSpace($NewContentHash)) { $NewContentHash.Trim() } else { '' }

    $rec = Get-MetraInspectExternalReviewRecord -SlotKey $SlotKey
    if ($rec -and $rec.Meta) {
        $h = [string](Get-MetraProp -Object $rec.Meta -Name 'contentHash' -Default '')
        if (-not [string]::IsNullOrWhiteSpace($h) -and $h -ne $new) { return $h }
    }

    $paths = Get-MetraInspectReviewContractPaths -SlotKey $SlotKey
    if (Test-Path -LiteralPath $paths.ReviewStatePath -PathType Leaf) {
        $parsed = ConvertFrom-MetraInspectReviewStateMarkdown -Text ([System.IO.File]::ReadAllText($paths.ReviewStatePath, (Get-MetraUtf8NoBomEncoding)))
        $current = [string]$parsed.CurrentContentHash
        if ($current -eq '(none)') { $current = '' }
        if ($current -and $current -ne $new) { return $current }
        $prior = [string]$parsed.PriorContentHash
        if ($prior -eq '(none)') { $prior = '' }
        if ($prior -and $prior -ne $new) { return $prior }
    }
    return ''
}

function Get-MetraInspectPriorReviewedContentHash {
    <#
    .SYNOPSIS
        Import-oriented prior hint (Meta.contentHash, else review-state priorContentHash only).
    .NOTES
        Diff pack generation must use Resolve-MetraInspectPackPriorContentHash -NewContentHash so
        manifest and review-state share one prior (previous current when Meta is absent).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey
    )

    $rec = Get-MetraInspectExternalReviewRecord -SlotKey $SlotKey
    if ($rec -and $rec.Meta) {
        $h = [string](Get-MetraProp -Object $rec.Meta -Name 'contentHash' -Default '')
        if (-not [string]::IsNullOrWhiteSpace($h)) { return $h }
    }
    $paths = Get-MetraInspectReviewContractPaths -SlotKey $SlotKey
    if (Test-Path -LiteralPath $paths.ReviewStatePath -PathType Leaf) {
        $raw = [System.IO.File]::ReadAllText($paths.ReviewStatePath, (Get-MetraUtf8NoBomEncoding))
        if ($raw -match '(?m)^priorContentHash:\s*(.+)\s*$') {
            $h2 = $Matches[1].Trim()
            if ($h2 -and $h2 -ne '(none)') { return $h2 }
        }
    }
    return ''
}

function ConvertFrom-MetraInspectReviewStateMarkdown {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text
    )

    $normalized = [regex]::Replace([string]$Text, '\r\n?', "`n")
    $field = {
        param([string]$Name)
        if ($normalized -match "(?im)^\s*$Name\s*:\s*(.+?)\s*$") {
            return $Matches[1].Trim()
        }
        return ''
    }

    $findings = New-Object System.Collections.Generic.List[object]
    $lines = @($normalized -split "`n")
    $inFindings = $false
    $current = $null
    foreach ($line in $lines) {
        if ($line -match '(?i)^prior_findings:\s*$') {
            $inFindings = $true
            continue
        }
        if ($inFindings -and $line -match '^\S' -and $line -notmatch '^\s*-') {
            if ($current) { [void]$findings.Add($current); $current = $null }
            $inFindings = $false
        }
        if (-not $inFindings) { continue }
        if ($line -match '^\s*-\s*id:\s*(.+)\s*$') {
            if ($current) { [void]$findings.Add($current) }
            $current = [ordered]@{
                id        = $Matches[1].Trim()
                severity  = ''
                status    = 'open'
                evidence  = ''
                rationale = ''
            }
            continue
        }
        if ($null -eq $current) { continue }
        if ($line -match '^\s+severity:\s*(.+)\s*$') { $current.severity = $Matches[1].Trim(); continue }
        if ($line -match '^\s+status:\s*(.+)\s*$') { $current.status = $Matches[1].Trim(); continue }
        if ($line -match '^\s+evidence:\s*(.+)\s*$') { $current.evidence = $Matches[1].Trim(); continue }
        if ($line -match '^\s+rationale:\s*(.+)\s*$') { $current.rationale = $Matches[1].Trim(); continue }
    }
    if ($current) { [void]$findings.Add($current) }

    return [PSCustomObject]@{
        SchemaVersion      = (& $field 'schemaVersion')
        Product            = (& $field 'product')
        PriorContentHash   = (& $field 'priorContentHash')
        CurrentContentHash = (& $field 'currentContentHash')
        PriorReviewDepth   = (& $field 'priorReviewDepth')
        Findings           = @($findings.ToArray())
    }
}

function ConvertTo-MetraInspectContractScalar {
    <#
    .SYNOPSIS
        One-line contract field value: strip CR/LF and other controls (independent of path SafeKey).
    #>
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyString()][string]$Value
    )

    if ($null -eq $Value) { return '' }
    # C0 controls + DEL, plus Unicode NEL / line / paragraph separators that still break one-line fields.
    return ([regex]::Replace([string]$Value, '[\u0000-\u001F\u007F\u0085\u2028\u2029]', '')).Trim()
}

function Format-MetraInspectReviewState {
    <#
    .SYNOPSIS
        review-state.md for review delta reviews. Authority statuses only; never invent verified-fixed from prose.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Product,
        [string]$PriorContentHash,
        [string]$CurrentContentHash,
        [string]$PriorReviewDepth = '',
        [AllowEmptyCollection()][object[]]$Findings = @()
    )

    $productOut = ConvertTo-MetraInspectContractScalar -Value $Product
    $priorOut = ConvertTo-MetraInspectContractScalar -Value $PriorContentHash
    $currentOut = ConvertTo-MetraInspectContractScalar -Value $CurrentContentHash
    $depthOut = ConvertTo-MetraInspectContractScalar -Value $PriorReviewDepth
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('# Metra Inspect review-state')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('schemaVersion: 1')
    [void]$sb.AppendLine("product: $productOut")
    [void]$sb.AppendLine(('priorContentHash: {0}' -f $(if ($priorOut) { $priorOut } else { '(none)' })))
    [void]$sb.AppendLine(('currentContentHash: {0}' -f $(if ($currentOut) { $currentOut } else { '(none)' })))
    [void]$sb.AppendLine(('priorReviewDepth: {0}' -f $(if ($depthOut) { $depthOut } else { '(none)' })))
    [void]$sb.AppendLine('Authority: open and claimed-fixed may come from import; verified-fixed requires later evidence against the current contentHash or operator edit; accepted-risk and wontfix are operator-only.')
    [void]$sb.AppendLine('priorReviewDepth is declared depth only - L1 approve never means L2/L3 package audit.')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('prior_findings:')
    $rows = @($Findings)
    if ($rows.Count -eq 0) {
        [void]$sb.AppendLine('  (none)')
    }
    else {
        foreach ($f in $rows) {
            $id = ConvertTo-MetraInspectContractScalar -Value ([string](Get-MetraProp -Object $f -Name 'id' -Default ''))
            if ([string]::IsNullOrWhiteSpace($id)) { continue }
            $sev = ConvertTo-MetraInspectContractScalar -Value ([string](Get-MetraProp -Object $f -Name 'severity' -Default 'nonblocking'))
            $st = ConvertTo-MetraInspectContractScalar -Value ([string](Get-MetraProp -Object $f -Name 'status' -Default 'open'))
            $ev = ConvertTo-MetraInspectContractScalar -Value ([string](Get-MetraProp -Object $f -Name 'evidence' -Default ''))
            $rat = ConvertTo-MetraInspectContractScalar -Value ([string](Get-MetraProp -Object $f -Name 'rationale' -Default ''))
            [void]$sb.AppendLine("  - id: $id")
            [void]$sb.AppendLine("    severity: $sev")
            [void]$sb.AppendLine("    status: $st")
            [void]$sb.AppendLine(('    evidence: {0}' -f $(if ($ev) { $ev } else { '(none)' })))
            [void]$sb.AppendLine(('    rationale: {0}' -f $(if ($rat) { $rat } else { '(none)' })))
        }
    }
    return ($sb.ToString().TrimEnd() + "`n")
}

function New-MetraInspectReviewStateForPack {
    <#
    .SYNOPSIS
        Seed review-state for a new pack. Same contentHash preserves dispositions; new hash reopens.
    .NOTES
        Pass -PriorContentHash from Resolve-MetraInspectPackPriorContentHash so manifest and state agree.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey,
        [Parameter(Mandatory)][string]$ContentHash,
        [string]$PriorContentHash
    )

    $paths = Get-MetraInspectReviewContractPaths -SlotKey $SlotKey
    $priorDepth = ''
    $carried = @()
    $existingText = $null
    $parsed = $null

    if (Test-Path -LiteralPath $paths.ReviewStatePath -PathType Leaf) {
        $existingText = [System.IO.File]::ReadAllText($paths.ReviewStatePath, (Get-MetraUtf8NoBomEncoding))
        $parsed = ConvertFrom-MetraInspectReviewStateMarkdown -Text $existingText
        $existingCurrent = [string]$parsed.CurrentContentHash
        if ($existingCurrent -eq '(none)') { $existingCurrent = '' }
        # Same generation: keep import dispositions (claimed-fixed, etc.) and prior/current hashes.
        if ($existingCurrent -and [string]::Equals($existingCurrent, $ContentHash, [System.StringComparison]::OrdinalIgnoreCase)) {
            return ($existingText.TrimEnd() + "`n")
        }
        $priorDepth = [string]$parsed.PriorReviewDepth
        if ($priorDepth -eq '(none)') { $priorDepth = '' }
        foreach ($f in @($parsed.Findings)) {
            $st = ([string]$f.status).ToLowerInvariant()
            if ($st -in @('accepted-risk', 'wontfix')) {
                $carried += [ordered]@{
                    id        = [string]$f.id
                    severity  = [string]$f.severity
                    status    = $st
                    evidence  = [string]$f.evidence
                    rationale = [string]$f.rationale
                }
                continue
            }
            # New package hash: unresolved and claimed-fixed return to open for re-check.
            if ($st -in @('open', 'claimed-fixed', 'verified-fixed', '')) {
                $carried += [ordered]@{
                    id        = [string]$f.id
                    severity  = [string]$f.severity
                    status    = 'open'
                    evidence  = [string]$f.evidence
                    rationale = 'Carried forward on new pack seed; re-verify against current contentHash.'
                }
            }
        }
    }

    $priorHash = ''
    if (-not [string]::IsNullOrWhiteSpace($PriorContentHash) -and $PriorContentHash -ne $ContentHash) {
        $priorHash = $PriorContentHash.Trim()
    }
    else {
        $priorHash = Resolve-MetraInspectPackPriorContentHash -SlotKey $SlotKey -NewContentHash $ContentHash
    }

    $rec = Get-MetraInspectExternalReviewRecord -SlotKey $SlotKey
    if ($rec -and $rec.Meta) {
        $metaDepth = [string](Get-MetraProp -Object $rec.Meta -Name 'reviewDepth' -Default '')
        # A review marked as not counting has no depth to carry into the next pack.
        if ((Get-MetraProp -Object $rec.Meta -Name 'countsForGate' -Default $true) -eq $false) { $metaDepth = ''; $priorDepth = '' }
        if (-not [string]::IsNullOrWhiteSpace($metaDepth)) { $priorDepth = $metaDepth }
    }

    return Format-MetraInspectReviewState -Product $SlotKey `
        -PriorContentHash $priorHash `
        -CurrentContentHash $ContentHash `
        -PriorReviewDepth $priorDepth `
        -Findings @($carried)
}

function Update-MetraInspectReviewStateFromImport {
    <#
    .SYNOPSIS
        Apply imported External Review to review-state. Never auto-sets verified-fixed.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey,
        [Parameter(Mandatory)][string]$ContentHash,
        [Parameter(Mandatory)][AllowEmptyString()][string]$ReviewBody,
        [string]$ReviewDepth,
        [string]$Verdict,
        [string]$PriorContentHash
    )

    $paths = Get-MetraInspectReviewContractPaths -SlotKey $SlotKey
    $existing = @()
    $prevDepth = ''
    if (Test-Path -LiteralPath $paths.ReviewStatePath -PathType Leaf) {
        $parsed = ConvertFrom-MetraInspectReviewStateMarkdown -Text ([System.IO.File]::ReadAllText($paths.ReviewStatePath, (Get-MetraUtf8NoBomEncoding)))
        $existing = @($parsed.Findings)
        $prevDepth = [string]$parsed.PriorReviewDepth
        if ($prevDepth -eq '(none)') { $prevDepth = '' }
    }

    $byId = @{}
    foreach ($f in $existing) {
        $id = [string]$f.id
        if ([string]::IsNullOrWhiteSpace($id)) { continue }
        $byId[$id] = [ordered]@{
            id        = $id
            severity  = [string]$f.severity
            status    = ([string]$f.status).ToLowerInvariant()
            evidence  = [string]$f.evidence
            rationale = [string]$f.rationale
        }
    }

    $body = [regex]::Replace([string]$ReviewBody, '\r\n?', "`n")
    # Only mint finding rows from Blocking / Nonblocking sections (not template leftovers elsewhere).
    $findingSections = New-Object System.Collections.Generic.List[string]
    if ($body -match '(?is)(#{1,3}\s*Blocking findings?\s*\n)(.*?)(?=\n#{1,3}\s|\z)') {
        [void]$findingSections.Add($Matches[2])
    }
    if ($body -match '(?is)(#{1,3}\s*Nonblocking findings?\s*\n)(.*?)(?=\n#{1,3}\s|\z)') {
        [void]$findingSections.Add($Matches[2])
    }
    if ($body -match '(?is)(#{1,3}\s*Blocking\s*\n)(.*?)(?=\n#{1,3}\s|\z)') {
        [void]$findingSections.Add($Matches[2])
    }
    $sectionText = if ($findingSections.Count -gt 0) { ($findingSections -join "`n") } else { '' }
    if (-not [string]::IsNullOrWhiteSpace($sectionText)) {
        # Mint ids only from finding line starts (not mid-prose "see B1" tokens).
        # Allow indent, markdown bullets/headers, and one layer of **emphasis** around the id.
        $idMatches = [regex]::Matches(
            $sectionText,
            '(?m)^[ \t]*(?:#{1,6}[ \t]*|[-*][ \t]*)?(?:\*{1,2})?(?<id>[BN]\d+)(?:\*{1,2})?(?=\b)'
        )
        foreach ($m in $idMatches) {
            $id = $m.Groups['id'].Value
            $sev = if ($id.StartsWith('B')) { 'blocker' } else { 'nonblocking' }
            if (-not $byId.ContainsKey($id)) {
                $byId[$id] = [ordered]@{
                    id        = $id
                    severity  = $sev
                    status    = 'open'
                    evidence  = ''
                    rationale = 'Imported from External Review finding id.'
                }
            }
            else {
                $cur = $byId[$id]
                if ($cur.status -in @('accepted-risk', 'wontfix')) { continue }
                # Preserve operator dispositions; never promote to verified-fixed here.
                if ($cur.status -eq 'verified-fixed') { continue }
            }
        }
    }

    foreach ($key in @($byId.Keys)) {
        $row = $byId[$key]
        if ($row.status -in @('accepted-risk', 'wontfix', 'verified-fixed')) { continue }
        $idEsc = [regex]::Escape([string]$row.id)
        # Affirmative fix claim only inside extracted Blocking/Nonblocking sections (no full-body fallback).
        # Digit-safe id boundary so B1 does not match inside B10.
        $claimFixed = $false
        if (-not [string]::IsNullOrWhiteSpace($sectionText)) {
            $idTok = "(?<![A-Za-z0-9])${idEsc}(?![A-Za-z0-9])"
            $pat = "(?is)$idTok(?:\s*[:.\-]\s*|\s+)(?:was|is|has been|have been)\s+(?:fixed|resolved|addressed|corrected)\b"
            foreach ($m in [regex]::Matches($sectionText, $pat)) {
                $end = [Math]::Min($sectionText.Length, $m.Index + $m.Length + 48)
                $window = $sectionText.Substring($m.Index, $end - $m.Index)
                if ($window -match '(?i)\b(not|never|still\s+not|unfixed|unresolved|nothing|incorrectly|wrongly)\b') { continue }
                if ($window -match '(?i)\?\s*No\b|(?<=\W)No\.(?:\s|$)') { continue }
                $claimFixed = $true
                break
            }
        }
        if ($claimFixed) {
            $row.status = 'claimed-fixed'
            $row.rationale = 'Reviewer observed apparent correction; not verified-fixed.'
            $byId[$key] = $row
        }
        elseif ($Verdict -in @('changes-requested', 'blocked') -and $row.status -ne 'claimed-fixed') {
            $row.status = 'open'
            $byId[$key] = $row
        }
    }

    $priorHash = $PriorContentHash
    if ([string]::IsNullOrWhiteSpace($priorHash)) {
        $priorHash = ''
    }
    # Persist declared depth exactly; never infer or promote from verdict.
    $depthOut = $ReviewDepth
    if ([string]::IsNullOrWhiteSpace($depthOut)) {
        $depthOut = $prevDepth
    }

    $ordered = @(
        $byId.Values | Sort-Object { [string]$_.id }
    )
    return Format-MetraInspectReviewState -Product $SlotKey `
        -PriorContentHash $priorHash `
        -CurrentContentHash $ContentHash `
        -PriorReviewDepth $depthOut `
        -Findings $ordered
}

function Format-MetraInspectReviewManifest {
    <#
    .SYNOPSIS
        Navigation-layer review-manifest.md for review selective readability (not a second lossy summary).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Product,
        [string]$ContentHash,
        [string]$PriorReviewedContentHash,
        [ValidateSet('implementation', 'regression', 'final')][string]$ReviewType = 'implementation',
        [ValidateSet('L1', 'L2', 'L3')][string]$IntendedDepth = 'L1',
        [AllowEmptyCollection()][string[]]$ChangedPaths = @(),
        [AllowEmptyCollection()][string[]]$OmittedByFileCap = @(),
        [AllowEmptyCollection()][string[]]$DocsCollapsed = @(),
        [AllowEmptyCollection()][string[]]$GradeBC = @()
    )

    $code = New-Object System.Collections.Generic.List[string]
    $tests = New-Object System.Collections.Generic.List[string]
    $docs = New-Object System.Collections.Generic.List[string]
    $other = New-Object System.Collections.Generic.List[string]
    foreach ($p in @($ChangedPaths)) {
        $scrubbed = ConvertTo-MetraInspectContractScalar -Value $p
        if ([string]::IsNullOrWhiteSpace($scrubbed)) { continue }
        $cls = Get-MetraInspectFileClass -RelativePath $scrubbed
        $norm = $scrubbed.Replace('\', '/')
        if ($norm -match '(?i)(\.Tests\.ps1$|/tests/|^tests/)') {
            [void]$tests.Add($norm)
        }
        elseif ($cls -eq 'docs' -or $norm -match '(?i)(^|/)docs/') {
            [void]$docs.Add($norm)
        }
        elseif ($cls -eq 'code') {
            [void]$code.Add($norm)
        }
        else {
            [void]$other.Add($norm)
        }
    }

    $productOut = ConvertTo-MetraInspectContractScalar -Value $Product
    $hashOut = ConvertTo-MetraInspectContractScalar -Value $ContentHash
    $priorOut = ConvertTo-MetraInspectContractScalar -Value $PriorReviewedContentHash
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('# Metra Inspect review manifest')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine("Product: $productOut")
    [void]$sb.AppendLine(('contentHash: {0}' -f $(if ($hashOut) { $hashOut } else { '(none)' })))
    [void]$sb.AppendLine(('Prior reviewed commit / contentHash: {0}' -f $(if ($priorOut) { $priorOut } else { '(none)' })))
    [void]$sb.AppendLine("Review type: $ReviewType")
    [void]$sb.AppendLine('Expected verdict machine values: approve | changes-requested | blocked')
    [void]$sb.AppendLine('Expected verdict display aliases: PASS | CONDITIONAL | BLOCK')
    [void]$sb.AppendLine("Intended depth: $IntendedDepth")
    [void]$sb.AppendLine('Escalation: L1 delta (changed code + affected contracts + relevant tests); L2 boundary (+ callers, interfaces, persistence, regression surface); L3 package audit (re-establish from source evidence). Escalate yourself when a finding invalidates L1 assumptions.')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('## Changed')
    [void]$sb.AppendLine(('code: {0}' -f $(if ($code.Count) { ($code -join ', ') } else { '(none)' })))
    [void]$sb.AppendLine(('tests: {0}' -f $(if ($tests.Count) { ($tests -join ', ') } else { '(none)' })))
    [void]$sb.AppendLine(('docs: {0}' -f $(if ($docs.Count) { ($docs -join ', ') } else { '(none)' })))
    [void]$sb.AppendLine(('other: {0}' -f $(if ($other.Count) { ($other -join ', ') } else { '(none)' })))
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('## Required evidence')
    [void]$sb.AppendLine('- implementation (pack-diff Diff bodies)')
    [void]$sb.AppendLine('- tests (changed test files + Test catalog)')
    [void]$sb.AppendLine('- documentation alignment when docs changed')
    [void]$sb.AppendLine('- Evidence fidelity grades (A/B/C)')
    [void]$sb.AppendLine('')
    $omitScrub = @(@($OmittedByFileCap) | ForEach-Object { ConvertTo-MetraInspectContractScalar -Value $_ } | Where-Object { $_ })
    $docsScrub = @(@($DocsCollapsed) | ForEach-Object { ConvertTo-MetraInspectContractScalar -Value $_ } | Where-Object { $_ })
    $gradeScrub = @(@($GradeBC) | ForEach-Object { ConvertTo-MetraInspectContractScalar -Value $_ } | Where-Object { $_ })
    [void]$sb.AppendLine('## Known exclusions')
    [void]$sb.AppendLine(('omittedByFileCap: {0}' -f $(if ($omitScrub.Count) { ($omitScrub -join ', ') } else { '(none)' })))
    [void]$sb.AppendLine(('docsCollapsed: {0}' -f $(if ($docsScrub.Count) { ($docsScrub -join ', ') } else { '(none)' })))
    [void]$sb.AppendLine(('gradeBOrC: {0}' -f $(if ($gradeScrub.Count) { ($gradeScrub -join '; ') } else { '(none)' })))
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('## Evidence map (into pack-diff.md)')
    [void]$sb.AppendLine('- Findings')
    [void]$sb.AppendLine('- Evidence fidelity')
    [void]$sb.AppendLine('- Diff (current disk scrub)')
    [void]$sb.AppendLine('- Test catalog (Describe / It names)')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('This manifest is navigation only. Full source evidence remains in pack-diff.md - pull bodies on demand rather than trusting summaries.')
    return ($sb.ToString().TrimEnd() + "`n")
}

function Get-MetraInspectReviewArtifactNames {
    <#
    .SYNOPSIS
        Canonical four-artifact set for an external code review (attached from the local slot).
    #>
    [CmdletBinding()]
    param()

    return @('handoff.md', 'review-manifest.md', 'review-state.md', 'pack-diff.md')
}

function Test-MetraInspectReviewerRetrievalGate {
    <#
    .SYNOPSIS
        Pure gate: authoritative current generation + readable exact artifacts + matching contentHash.
    .NOTES
        Transport-agnostic. Models currentGenerationResolved vs contentReadable separately.
        ReasonCode values: folder-not-found | artifact-missing | generation-mismatch |
        stale-index-only | content-reader-unavailable | (empty when Allowed).
        Metadata-only observations never satisfy contentReadable / evidenceInspected.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ExpectedProduct,
        [Parameter(Mandatory)][string]$ExpectedContentHash,
        [Parameter(Mandatory)]$Observation
    )

    $productExpected = ConvertTo-MetraInspectContractScalar -Value $ExpectedProduct
    $hashExpected = ConvertTo-MetraInspectContractScalar -Value $ExpectedContentHash
    $required = @(Get-MetraInspectReviewArtifactNames)

    $folderFound = [bool](Get-MetraProp -Object $Observation -Name 'FolderFound' -Default $false)
    $obsProduct = ConvertTo-MetraInspectContractScalar -Value ([string](Get-MetraProp -Object $Observation -Name 'Product' -Default ''))
    $genHash = ConvertTo-MetraInspectContractScalar -Value ([string](Get-MetraProp -Object $Observation -Name 'GenerationContentHash' -Default ''))
    $contentReaderAvailable = [bool](Get-MetraProp -Object $Observation -Name 'ContentReaderAvailable' -Default $false)
    $metadataOnly = [bool](Get-MetraProp -Object $Observation -Name 'MetadataOnly' -Default $false)

    $resolvedNames = @()
    $rawNames = Get-MetraProp -Object $Observation -Name 'ResolvedArtifactNames' -Default @()
    if ($null -ne $rawNames) {
        $resolvedNames = @($rawNames | ForEach-Object { ConvertTo-MetraInspectContractScalar -Value ([string]$_) } | Where-Object { $_ })
    }

    $readableRows = @()
    $rawReadable = Get-MetraProp -Object $Observation -Name 'ReadableArtifacts' -Default @()
    if ($null -ne $rawReadable) {
        foreach ($row in @($rawReadable)) {
            if ($null -eq $row) { continue }
            $readableRows += [PSCustomObject]@{
                Name        = ConvertTo-MetraInspectContractScalar -Value ([string](Get-MetraProp -Object $row -Name 'Name' -Default ''))
                ContentHash = ConvertTo-MetraInspectContractScalar -Value ([string](Get-MetraProp -Object $row -Name 'ContentHash' -Default ''))
                Product     = ConvertTo-MetraInspectContractScalar -Value ([string](Get-MetraProp -Object $row -Name 'Product' -Default ''))
                Source      = ConvertTo-MetraInspectContractScalar -Value ([string](Get-MetraProp -Object $row -Name 'Source' -Default ''))
            }
        }
    }

    $mk = {
        param(
            [bool]$Allowed,
            [string]$ReasonCode,
            [bool]$CurrentGenerationResolved,
            [bool]$ContentReadable,
            [string]$Detail = ''
        )
        return [PSCustomObject]@{
            Allowed                    = [bool]$Allowed
            ReasonCode                 = [string]$ReasonCode
            CurrentGenerationResolved  = [bool]$CurrentGenerationResolved
            ContentReadable            = [bool]$ContentReadable
            Detail                     = [string]$Detail
            EvidenceInspectedEligible  = [bool]($Allowed -and $ContentReadable -and -not $metadataOnly)
        }
    }

    if (-not $folderFound) {
        return & $mk $false 'folder-not-found' $false $false 'Pack artifact set not found.'
    }
    if ([string]::IsNullOrWhiteSpace($obsProduct) -or
        -not [string]::Equals($obsProduct, $productExpected, [System.StringComparison]::OrdinalIgnoreCase)) {
        return & $mk $false 'folder-not-found' $false $false 'Resolved artifact set product does not match ExpectedProduct.'
    }

    $missing = @($required | Where-Object { $resolvedNames -notcontains $_ })
    if ($missing.Count -gt 0) {
        return & $mk $false 'artifact-missing' $false $false ("Missing artifacts: {0}" -f ($missing -join ', '))
    }

    if ([string]::IsNullOrWhiteSpace($hashExpected)) {
        return & $mk $false 'generation-mismatch' $false $false 'ExpectedContentHash is empty.'
    }

    $generationResolved = (-not [string]::IsNullOrWhiteSpace($genHash))
    if ($generationResolved -and -not [string]::Equals($genHash, $hashExpected, [System.StringComparison]::Ordinal)) {
        return & $mk $false 'generation-mismatch' $false $false 'Pack generation contentHash differs from ExpectedContentHash.'
    }

    # Readable bodies (never treat metadata-only as readable content).
    $readableByName = @{}
    $indexedMismatch = $false
    $anyIndexed = $false
    foreach ($row in $readableRows) {
        if ([string]::IsNullOrWhiteSpace($row.Name)) { continue }
        if (-not [string]::IsNullOrWhiteSpace($row.Product) -and
            -not [string]::Equals($row.Product, $productExpected, [System.StringComparison]::OrdinalIgnoreCase)) {
            return & $mk $false 'folder-not-found' $generationResolved $false 'Readable artifact belongs to another product.'
        }
        $src = $row.Source.ToLowerInvariant()
        if ($src -eq 'indexed' -or $src -eq 'search') {
            $anyIndexed = $true
        }
        if (-not [string]::IsNullOrWhiteSpace($row.ContentHash) -and
            -not [string]::Equals($row.ContentHash, $hashExpected, [System.StringComparison]::Ordinal)) {
            if ($src -eq 'indexed' -or $src -eq 'search') {
                $indexedMismatch = $true
            }
            else {
                return & $mk $false 'generation-mismatch' $generationResolved $false ("Readable {0} contentHash does not match expected generation." -f $row.Name)
            }
        }
        $readableByName[$row.Name] = $row
    }

    if ($indexedMismatch) {
        return & $mk $false 'stale-index-only' $generationResolved $false 'Readable indexed/search bodies do not match the current pack generation; do not review them.'
    }

    if ($metadataOnly) {
        if ($generationResolved) {
            return & $mk $false 'content-reader-unavailable' $true $false 'DriveItem/metadata resolved current generation but no file contents were read; metadata alone is not evidenceInspected.'
        }
        return & $mk $false 'content-reader-unavailable' $false $false 'Metadata-only retrieval; no substantive contents read.'
    }

    $allReadableMatching = $true
    foreach ($name in $required) {
        if (-not $readableByName.ContainsKey($name)) {
            $allReadableMatching = $false
            break
        }
        $r = $readableByName[$name]
        if ([string]::IsNullOrWhiteSpace($r.ContentHash) -or
            -not [string]::Equals($r.ContentHash, $hashExpected, [System.StringComparison]::Ordinal)) {
            $allReadableMatching = $false
            break
        }
    }

    if (-not $generationResolved) {
        if ($anyIndexed -and -not $allReadableMatching) {
            return & $mk $false 'stale-index-only' $false $false 'Only indexed/search content is available and it is not verified against the current pack generation.'
        }
        if ($allReadableMatching -and $contentReaderAvailable) {
            # Readable match without an explicit pack generation stamp is still unsafe.
            return & $mk $false 'stale-index-only' $false $false 'Readable bodies exist but the current pack generation was not resolved.'
        }
        return & $mk $false 'content-reader-unavailable' $false $false 'Current pack generation was not resolved.'
    }

    if (-not $allReadableMatching) {
        if (-not $contentReaderAvailable) {
            return & $mk $false 'content-reader-unavailable' $true $false 'Current generation resolved; content reader unavailable and no verified readable fallback.'
        }
        return & $mk $false 'content-reader-unavailable' $true $false 'Current generation resolved; not all four artifacts have readable matching contentHash bodies.'
    }

    return & $mk $true '' $true $true 'Review allowed: current generation resolved and four matching artifacts readable.'
}

function Format-MetraInspectShareHandoff {
    <#
    .SYNOPSIS
        external reviewer contract (open order, artifact identity, required return shape, depth).
    .NOTES
        Name kept for compatibility. Since 2026-12-26 there is no OneDrive Share copy: the four
        artifacts come from the local Metra inspect slot and are attached by the review lane.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Project,
        [string]$ContentHash,
        [ValidateSet('L1', 'L2', 'L3')][string]$IntendedDepth = 'L1'
    )

    $projectOut = ConvertTo-MetraInspectContractScalar -Value $Project
    $hashRaw = ConvertTo-MetraInspectContractScalar -Value $ContentHash
    $hashOut = if (-not [string]::IsNullOrWhiteSpace($hashRaw)) { $hashRaw } else { '(none)' }
    $utc = [datetime]::UtcNow.ToString('o')
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine('# Metra Inspect Review handoff')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine("Project: $projectOut")
    [void]$sb.AppendLine("PackedAtUtc: $utc")
    [void]$sb.AppendLine("contentHash: $hashOut")
    [void]$sb.AppendLine("Intended depth: $IntendedDepth")
    [void]$sb.AppendLine('v1 pack constants: Review type defaults to implementation and Intended depth to L1 unless a later CLI threads overrides.')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('## Review artifacts')
    [void]$sb.AppendLine('The four artifacts below come from the operator''s local Metra inspect slot and are attached to this review (or pasted). There is no shared-folder copy to look up.')
    [void]$sb.AppendLine('Invariant: the exact attached artifacts, readable, all declaring the expected contentHash = review allowed.')
    [void]$sb.AppendLine('Never review an older copy because it is readable. Never mix artifacts from different generations or projects. Never review metadata or search hits as though they were file contents.')
    [void]$sb.AppendLine('If an artifact is missing, unreadable, or declares another contentHash, stop with retrieval-blocked and one ReasonCode: artifact-missing | generation-mismatch | content-reader-unavailable.')
    [void]$sb.AppendLine('')
    $artifactNames = @(Get-MetraInspectReviewArtifactNames)
    [void]$sb.AppendLine('## Retrieval contract checklist')
    [void]$sb.AppendLine("Product: $projectOut")
    [void]$sb.AppendLine('Expected artifacts:')
    foreach ($artifactName in $artifactNames) {
        [void]$sb.AppendLine("  $artifactName")
    }
    [void]$sb.AppendLine("Expected contentHash: $hashOut")
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('Before review:')
    [void]$sb.AppendLine('  [ ] handoff readable')
    [void]$sb.AppendLine('  [ ] manifest readable')
    [void]$sb.AppendLine('  [ ] state readable')
    [void]$sb.AppendLine('  [ ] pack readable')
    [void]$sb.AppendLine('  [ ] all contentHashes equal expected contentHash')
    [void]$sb.AppendLine('If any check fails, do not review.')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine(('Open order: {0} -> selective pulls from pack-diff.md.' -f ($artifactNames[0..2] -join ' -> ')))
    [void]$sb.AppendLine('Do not treat the manifest as the evidence. Prefer selective readability over compressed summaries.')
    [void]$sb.AppendLine('A previously imported review is never evidence for this generation.')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('Classify concerns as Observed, Missing visibility, or Recommendation.')
    [void]$sb.AppendLine('A finding classified as Missing visibility must not also be reported as a defect.')
    [void]$sb.AppendLine('No finding without pack evidence. No PASS / approve for claims that were not actually inspected.')
    [void]$sb.AppendLine('evidenceInspected identifies evidence whose substantive contents the reviewer actually examined, not paths merely listed by the manifest or evidence map, and not metadata or search hits without opened bodies.')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('Machine verdicts: approve | changes-requested | blocked')
    [void]$sb.AppendLine('Display aliases: PASS | CONDITIONAL | BLOCK')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine("Preferred return: reply in chat with ## $projectOut External Review (recommendation only - does not affirm the inspect gate).")
    [void]$sb.AppendLine('Do not modify pack-diff.md, handoff.md, review-manifest.md, or review-state.md.')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('Required return template:')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine("## $projectOut External Review")
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('reviewer: Microsoft Copilot')
    [void]$sb.AppendLine('reviewType: diff')
    [void]$sb.AppendLine("project: $projectOut")
    [void]$sb.AppendLine("contentHash: $hashOut")
    [void]$sb.AppendLine('verdict: approve | changes-requested | blocked')
    [void]$sb.AppendLine("reviewDepth: $IntendedDepth")
    [void]$sb.AppendLine('evidenceInspected:')
    [void]$sb.AppendLine('  - path/actually/examined.ps1')
    [void]$sb.AppendLine('suggestedNextAction: ...')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('### Blocking findings')
    [void]$sb.AppendLine('B1 ... (cite pack evidence)')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('### Nonblocking findings')
    [void]$sb.AppendLine('N1 ...')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('### Verified')
    [void]$sb.AppendLine('V1 ...')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('### Not verified')
    [void]$sb.AppendLine('U1 ...')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('Escalate to L2/L3 in reviewDepth when assumptions break. An L1 approve must not be read later as an L2/L3 package audit.')
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine("Operator next: copy the chat review, then .\metra.ps1 inspect review import -Name $projectOut -Clipboard")
    [void]$sb.AppendLine('(or -Path <saved review.md>)')
    [void]$sb.AppendLine("Then: .\metra.ps1 inspect gate affirm -Name $projectOut")
    [void]$sb.AppendLine('')
    [void]$sb.AppendLine('Local %LOCALAPPDATA%\Metra\inspect pack and assess hashes are authoritative.')
    return ($sb.ToString().TrimEnd() + "`n")
}

function Get-MetraInspectExternalReviewPaths {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey
    )

    $slot = Resolve-MetraInspectReviewSlotRoot -SlotKey $SlotKey
    return [PSCustomObject]@{
        MetaPath = Join-Path $slot.SlotRoot 'external-review.json'
        BodyPath = Join-Path $slot.SlotRoot 'external-review.body.md'
        SlotRoot = $slot.SlotRoot
    }
}

function ConvertFrom-MetraInspectExternalReviewMarkdown {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [string]$ExpectedProject
    )

    # Normalize CR/LF only (CRLF then lone CR -> LF). Use regex escapes so packs cannot be
    # misread as replacing the letters r/n when PowerShell backticks render poorly in markdown.
    $normalized = [regex]::Replace([string]$Text, '\r\n?', "`n")
    # Heading is ## <Project> External Review (project under review). Reviewers often omit ##.
    # Project token is tight (no lead-in junk): a letter, or one leading underscore then a letter
    # (Metra worktrees such as _meta-keys), then name characters; 64 characters at most.
    $prodTok = '(?:_[A-Za-z][A-Za-z0-9._-]{0,62}|[A-Za-z][A-Za-z0-9._-]{0,63})'
    # Strip one layer of */**/_ around the project name first.
    $normalized = [regex]::Replace(
        $normalized,
        ('(?m)^(?<pre>(?:##\s*)?)\*{1,2}(?<prod>' + $prodTok + ')\*{1,2}(?<post>\s+External Review\s*)$'),
        '${pre}${prod}${post}'
    )
    # _Name_ (single underscores on both sides) is ambiguous: italics, or a project literally
    # named _Name_. Rule, deterministic:
    #   - No ExpectedProject: it is italics; unwrap to Name.
    #   - ExpectedProject given: accept when either the literal _Name_ or the unwrapped Name
    #     equals it (case-insensitive); the literal is kept only when it is the exact match,
    #     else Name is checked. The canonical heading then names ExpectedProject.
    #   - A leading underscore with no closing one (_meta-keys) never matches here: literal.
    $expectedTrim = if ([string]::IsNullOrWhiteSpace($ExpectedProject)) { '' } else { $ExpectedProject.Trim() }
    $normalized = [regex]::Replace(
        $normalized,
        ('(?m)^(?<pre>(?:##\s*)?)_(?<prod>' + $prodTok + ')_(?<post>\s+External Review\s*)$'),
        [System.Text.RegularExpressions.MatchEvaluator]{
            param($m)
            $whole = '_' + $m.Groups['prod'].Value + '_'
            if ($expectedTrim -and [string]::Equals($whole, $expectedTrim, [System.StringComparison]::OrdinalIgnoreCase)) {
                return $m.Value
            }
            return $m.Groups['pre'].Value + $m.Groups['prod'].Value + $m.Groups['post'].Value
        }
    )
    $headingRe = '(?m)^(?:##\s*)?(?<prod>' + $prodTok + ')\s+External Review\s*$'
    $headingMatch = [regex]::Match($normalized, $headingRe)
    if (-not $headingMatch.Success) {
        throw 'External review must include heading ## <Project> External Review.'
    }
    $headingProject = $headingMatch.Groups['prod'].Value.Trim()
    if ([string]::IsNullOrWhiteSpace($headingProject)) {
        throw 'External review heading must name the project under review (## <Project> External Review).'
    }
    if (-not [string]::IsNullOrWhiteSpace($ExpectedProject) -and
        -not [string]::Equals($headingProject, $ExpectedProject.Trim(), [System.StringComparison]::OrdinalIgnoreCase)) {
        throw ("External review heading project '{0}' does not match import target '{1}'." -f $headingProject, $ExpectedProject.Trim())
    }
    $canonicalProject = if (-not [string]::IsNullOrWhiteSpace($ExpectedProject)) { $ExpectedProject.Trim() } else { $headingProject }
    $canonicalHeading = "## $canonicalProject External Review"
    $normalized = [regex]::Replace($normalized, $headingRe, $canonicalHeading, 1)

    $field = {
        param([string]$Name)
        if ($normalized -match "(?im)^\s*$Name\s*:\s*(.+?)\s*$") {
            return $Matches[1].Trim()
        }
        return ''
    }

    $contentHash = & $field 'contentHash'
    $verdictRaw = (& $field 'verdict').ToLowerInvariant()
    $verdictAlias = @{
        'pass'         = 'approve'
        'conditional'  = 'changes-requested'
        'block'        = 'blocked'
    }
    $verdict = $verdictRaw
    if ($verdictAlias.ContainsKey($verdictRaw)) {
        $verdict = $verdictAlias[$verdictRaw]
    }
    $reviewer = & $field 'reviewer'
    $reviewType = & $field 'reviewType'
    $project = & $field 'project'
    $reviewDepth = (& $field 'reviewDepth').ToUpperInvariant()
    if ($reviewDepth -and $reviewDepth -notmatch '^L[123]$') {
        $reviewDepth = ''
    }

    $evidenceInspected = New-Object System.Collections.Generic.List[string]
    if ($normalized -match '(?im)^\s*evidenceInspected\s*:\s*(.*?)\s*$') {
        $same = $Matches[1].Trim()
        if ($same -and $same -ne '|' -and $same -ne '') {
            foreach ($p in @($same -split ',' | ForEach-Object { $_.Trim().TrimStart('-').Trim() } | Where-Object { $_ })) {
                [void]$evidenceInspected.Add($p)
            }
        }
    }
    $lines = @($normalized -split "`n")
    $inEvidence = $false
    foreach ($line in $lines) {
        if ($line -match '(?i)^\s*evidenceInspected\s*:\s*$') {
            $inEvidence = $true
            continue
        }
        if ($inEvidence) {
            if ([string]::IsNullOrWhiteSpace($line)) { continue }
            # Field terminators look like key: value. Do not treat Windows drive paths (C:\...) as fields.
            $isFieldTerminator = ($line -match '^\s*#+\s') -or (
                $line -match '(?i)^\s*[A-Za-z][A-Za-z0-9]*\s*:' -and
                $line -notmatch '(?i)^\s*[A-Za-z]:[\\/]'
            )
            if ($isFieldTerminator) {
                $inEvidence = $false
            }
            elseif ($line -match '^\s*-\s*(.+)\s*$') {
                [void]$evidenceInspected.Add($Matches[1].Trim())
                continue
            }
            elseif ($line -match '^\s*(\S.+)\s*$') {
                # Plain path lines (no dash) from reviewer chat paste.
                [void]$evidenceInspected.Add($Matches[1].Trim())
                continue
            }
            else {
                $inEvidence = $false
            }
        }
    }

    if ([string]::IsNullOrWhiteSpace($contentHash)) {
        throw 'External review missing contentHash.'
    }
    $allowed = @('approve', 'changes-requested', 'blocked')
    if ($allowed -notcontains $verdict) {
        throw "External review verdict must be one of: $($allowed -join ', ')."
    }

    $body = $normalized.TrimEnd() + "`n"
    return [PSCustomObject]@{
        ContentHash         = $contentHash
        Verdict             = $verdict
        Reviewer            = $reviewer
        ReviewType          = $reviewType
        Project             = $project
        ReviewDepth         = $reviewDepth
        EvidenceInspected   = @($evidenceInspected.ToArray() | Select-Object -Unique)
        Body                = $body
    }
}

function Get-MetraInspectExternalReviewRecord {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey
    )

    $paths = Get-MetraInspectExternalReviewPaths -SlotKey $SlotKey
    if (-not (Test-Path -LiteralPath $paths.MetaPath)) { return $null }
    try {
        $meta = Get-Content -LiteralPath $paths.MetaPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        return $null
    }
    $body = ''
    if (Test-Path -LiteralPath $paths.BodyPath) {
        $body = [System.IO.File]::ReadAllText($paths.BodyPath, (Get-MetraUtf8NoBomEncoding))
    }
    return [PSCustomObject]@{
        Meta     = $meta
        Body     = $body
        MetaPath = $paths.MetaPath
        BodyPath = $paths.BodyPath
    }
}

function Test-MetraInspectExternalReviewIsContractual {
    <#
    .SYNOPSIS
        True when the review uses the external reviewer-contract shape (depth / evidenceInspected / Verified).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Parsed
    )

    if (-not [string]::IsNullOrWhiteSpace([string]$Parsed.ReviewDepth)) { return $true }
    if (@($Parsed.EvidenceInspected).Count -gt 0) { return $true }
    if ([string]$Parsed.Body -match '(?im)^\s*evidenceInspected\s*:') { return $true }
    if ([string]$Parsed.Body -match '(?im)^#{1,3}\s*Verified\b') { return $true }
    return $false
}

function Test-MetraInspectVerifiedSectionHasSubstantiveEvidence {
    <#
    .SYNOPSIS
        True when ### Verified contains at least one substantive line (not empty / None. / None).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Body
    )

    $normalized = [regex]::Replace([string]$Body, '\r\n?', "`n")
    $lines = @($normalized -split "`n")
    $inVerified = $false
    foreach ($line in $lines) {
        # Exact Verified heading only - do not treat "### Not verified" as Verified.
        if ($line -match '(?i)^#{1,3}\s*Verified\s*$') {
            $inVerified = $true
            continue
        }
        if ($inVerified) {
            if ($line -match '^#{1,3}\s+\S') {
                break
            }
            $t = $line.Trim()
            if ([string]::IsNullOrWhiteSpace($t)) { continue }
            $t = $t -replace '^[-*+]\s+', ''
            $t = $t -replace '^\d+\.\s+', ''
            if ($t -match '^(?i)none\.?$') { continue }
            if ($t.Length -ge 3) { return $true }
        }
    }
    return $false
}

function Test-MetraInspectWorkingTreeClean {
    <#
    .SYNOPSIS
        Working-tree cleanliness of Root, separate from reviewed-identity freshness.
    .DESCRIPTION
        Policy: tracked modifications, staged changes and untracked files that are not
        gitignored are dirty and block a bound-ship review import (Import-MetraInspectExternalReview, shared by Copilot, BoodleBox and manual import); gitignored files (caches,
        build output, local config) are not. This reads git status --porcelain directly (which
        lists exactly those and leaves ignored files out) rather than Loom's clean-tree baseline,
        which also treats a modified plans/index.yaml as clean.
    .OUTPUTS
        PSCustomObject: Clean (bool), Detail (short reason with up to 5 paths, no file contents).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)

    try {
        $lines = @(& git -C $Root status --porcelain -uall 2>$null)
        $code = $LASTEXITCODE
    }
    catch {
        return [PSCustomObject]@{ Clean = $false; Detail = "could not read git status: $($_.Exception.Message)" }
    }
    if ($code -ne 0) { return [PSCustomObject]@{ Clean = $false; Detail = "git status failed in $Root" } }
    $lines = @($lines | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($lines.Count -eq 0) { return [PSCustomObject]@{ Clean = $true; Detail = '' } }
    $paths = @($lines | ForEach-Object {
            $line = [string]$_
            $p = if ($line.Length -gt 3) { $line.Substring(3) } else { $line }
            if ($p -match ' -> ') { $p = ($p -split ' -> ')[-1] }
            $p.Trim().Trim('"')
        })
    $shown = @($paths | Select-Object -First 5)
    $more = if ($paths.Count -gt 5) { " and $($paths.Count - 5) more" } else { '' }
    return [PSCustomObject]@{ Clean = $false; Detail = "dirty: $($shown -join ', ')$more" }
}

function Assert-MetraInspectReviewContractComplete {
    <#
    .SYNOPSIS
        Throws unless the slot holds a complete review contract (handoff, review-manifest,
        review-state, pack-diff.md) and no diagnostic-only pack has replaced it.
    .NOTES
        Shared by review import and gate affirm, matching the BoodleBox / Copilot send gates.
        Because any missing file refuses, a contract that was only partly retired (a delete that
        failed partway through Write-MetraInspectDiagnosticPack) can be neither imported nor affirmed.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey,
        [string]$Action = 'import a review'
    )
    $diagPack = Get-MetraInspectDiagnosticPackPath -SlotKey $SlotKey
    $contract = Get-MetraInspectReviewContractPaths -SlotKey $SlotKey
    if ((Test-Path -LiteralPath $diagPack -PathType Leaf) -and -not (Test-Path -LiteralPath $contract.HandoffPath -PathType Leaf)) {
        throw ("Refusing to {1} for {0}: its last pack was DIAGNOSTIC ONLY (stale, no contentHash, no review contract). Re-run .\metra.ps1 inspect -Name {0}, pack again, and get a review of that pack." -f $SlotKey, $Action)
    }
    $missing = @(@($contract.HandoffPath, $contract.ManifestPath, $contract.ReviewStatePath, $contract.PackDiffPath) |
        Where-Object { -not (Test-Path -LiteralPath $_ -PathType Leaf) } |
        ForEach-Object { [System.IO.Path]::GetFileName($_) })
    if ($missing.Count -gt 0) {
        throw ("Refusing to {1} for {0}: the review contract is incomplete (missing: {2}). Re-run .\metra.ps1 inspect -Name {0}, pack again, and get a review of that pack." -f $SlotKey, $Action, ($missing -join ', '))
    }
}

function Import-MetraInspectExternalReview {
    <#
    .SYNOPSIS
        Import ## <Project> External Review against current assess contentHash. Never affirms the inspect gate.
    .NOTES
        Prefer chat paste via -Clipboard / -Text, or -Path to a saved review file. The review body
        and review-state land in the local slot only (no OneDrive Share copy since 2026-12-26).
        Heading must name the project under review (same as -Name / slot).
        -ReviewLabels adds fields to the import record (the BoodleBox fallback lane sets reviewer, reviewKind,
        fallbackTrigger and both chat URLs); labels never change the hash, verdict, or evidence checks.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string]$Name,
        [string]$Path,
        [string]$Text,
        [switch]$Clipboard,
        [System.Collections.IDictionary]$ReviewLabels
    )

    $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode diff
    if (-not $ctx.Ok) { throw $ctx.Error }
    $slotKey = [string]$ctx.Project
    if ([string]::IsNullOrWhiteSpace($slotKey)) { $slotKey = 'default' }

    $currentHash = Get-MetraInspectDiffContentHash -SlotKey $slotKey
    if ([string]::IsNullOrWhiteSpace($currentHash)) {
        throw "No current assess contentHash for '$slotKey'. Run .\metra.ps1 inspect prepare-code -Name $slotKey first."
    }

    $raw = $null
    $sourceLabel = $null
    $sourceFull = ''
    if (-not [string]::IsNullOrWhiteSpace($Text)) {
        $raw = [string]$Text
        $sourceLabel = '(text)'
    }
    elseif ($Clipboard) {
        try {
            $raw = [string](Get-Clipboard -Raw -ErrorAction Stop)
        }
        catch {
            throw "Clipboard unavailable: $($_.Exception.Message)"
        }
        if ([string]::IsNullOrWhiteSpace($raw)) {
            throw ("Clipboard is empty. Copy the ## {0} External Review chat block, then re-run with -Clipboard." -f $slotKey)
        }
        $sourceLabel = '(clipboard)'
    }
    else {
        $sourcePath = $Path
        if ([string]::IsNullOrWhiteSpace($sourcePath)) {
            throw "inspect review import requires -Clipboard (preferred for chat paste), -Text, or -Path <review.md>."
        }
        $sourceFull = [System.IO.Path]::GetFullPath($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($sourcePath))
        if (-not (Test-Path -LiteralPath $sourceFull -PathType Leaf)) {
            throw "Review file missing: $sourceFull"
        }
        $raw = [System.IO.File]::ReadAllText($sourceFull, (Get-MetraUtf8NoBomEncoding))
        $sourceLabel = $sourceFull
    }

    $parsed = ConvertFrom-MetraInspectExternalReviewMarkdown -Text $raw -ExpectedProject $slotKey
    if ($parsed.ContentHash -ne $currentHash) {
        throw ("External review contentHash is stale or mismatched (review={0}; assess={1})." -f $parsed.ContentHash, $currentHash)
    }
    Assert-MetraInspectReviewContractComplete -SlotKey $slotKey -Action 'import a review'
    # Two separate checks, shared by Copilot, BoodleBox and manual import:
    # (1) reviewed-identity freshness - the hash still names the reviewed code (lanes check it
    #     against the live tree before sending; a bound ship hash names committed Base...HEAD);
    # (2) working-tree cleanliness - a bound ship identity covers committed code only, so
    #     uncommitted edits in the project root are code the review never saw.
    $identityFresh = Get-MetraInspectDiffAssessFreshness -SlotKey $slotKey
    if ([string]$identityFresh.Source -eq 'ship') {
        $projectRoot = [string]$ctx.Root
        $workingTree = Test-MetraInspectWorkingTreeClean -Root $projectRoot
        if (-not $workingTree.Clean) {
            throw ("Refusing to import a review for {0}: the working tree in {1} has uncommitted changes the bound ship review does not cover ({2}). Commit or discard them, re-pack, and review again." -f $slotKey, $projectRoot, $workingTree.Detail)
        }
    }

    # Capture prior reviewed hash before overwriting external-review.json.
    $priorReviewedHash = Get-MetraInspectPriorReviewedContentHash -SlotKey $slotKey
    if ($priorReviewedHash -eq $parsed.ContentHash) {
        # Re-import of same hash: keep whatever priorContentHash review-state already had.
        $contractPaths = Get-MetraInspectReviewContractPaths -SlotKey $slotKey
        if (Test-Path -LiteralPath $contractPaths.ReviewStatePath -PathType Leaf) {
            $rs = ConvertFrom-MetraInspectReviewStateMarkdown -Text ([System.IO.File]::ReadAllText($contractPaths.ReviewStatePath, (Get-MetraUtf8NoBomEncoding)))
            $keep = [string]$rs.PriorContentHash
            if ($keep -and $keep -ne '(none)' -and $keep -ne $parsed.ContentHash) {
                $priorReviewedHash = $keep
            }
            else {
                $priorReviewedHash = ''
            }
        }
        else {
            $priorReviewedHash = ''
        }
    }

    # The BoodleBox driver's own checks (page marks read back, every case answered), from the record it saves
    # next to the review. The matching lines in the review text are for people; they are never trusted here.
    $driverChecks = if ($sourceFull) { Get-MetraBoodleReviewChecks -ReviewPath $sourceFull -ContentHash $parsed.ContentHash } else { $null }
    $boodleReview = ([string]$parsed.Reviewer -match '(?i)\bBoodleBox\b') -or
        ($null -ne $ReviewLabels -and [string]$ReviewLabels['reviewer'] -match '(?i)\bBoodleBox\b')
    if ($parsed.Verdict -eq 'approve') {
        if ($driverChecks -and -not $driverChecks.CountsForGate) {
            throw 'This approval does not count for the gate: Metra''s checks on the review did not pass (see readCheck and caseCheck in the file). Nothing filed.'
        }
        if ($boodleReview -and -not $driverChecks) {
            throw 'A BoodleBox approval needs a passed read check before it can be filed. Run the review with inspect boodle diff and import the file it saves, unedited, not the chat text.'
        }
        $contractual = Test-MetraInspectExternalReviewIsContractual -Parsed $parsed
        $hasEvidence = @($parsed.EvidenceInspected).Count -gt 0
        $hasSubstantiveVerified = Test-MetraInspectVerifiedSectionHasSubstantiveEvidence -Body $parsed.Body
        if ($contractual) {
            if (-not $hasEvidence -or -not $hasSubstantiveVerified) {
                throw 'Contractual approve requires non-empty evidenceInspected and at least one substantive ### Verified item (None. / empty Verified is not enough). Use a legacy minimal review (no reviewDepth / evidenceInspected / Verified) only for soft-warn compatibility.'
            }
        }
        else {
            $hasVerifiedHeading = $parsed.Body -match '(?im)^#{1,3}\s*Verified\b'
            if (-not $hasEvidence -or -not $hasVerifiedHeading) {
                Write-Warning 'Legacy external review approve is missing evidenceInspected and/or Verified section; importing anyway (explicit legacy soft-warn path).'
            }
        }
    }

    $paths = Get-MetraInspectExternalReviewPaths -SlotKey $slotKey
    $bodyScrub = Invoke-MetraAskSecretsScrubText -Text $parsed.Body
    if ($bodyScrub.Refuse) {
        throw ("External review refused by secrets scrub: {0}" -f $bodyScrub.Reason)
    }
    $bodyText = [string]$bodyScrub.Text
    $meta = [ordered]@{
        schemaVersion       = 1
        project             = $slotKey
        contentHash         = $parsed.ContentHash
        verdict             = $parsed.Verdict
        reviewer            = $parsed.Reviewer
        reviewType          = $parsed.ReviewType
        reviewDepth         = $parsed.ReviewDepth
        evidenceInspected   = @($parsed.EvidenceInspected)
        importedAtUtc       = [datetime]::UtcNow.ToString('o')
        sourcePath          = $sourceLabel
        bodyPath            = $paths.BodyPath
    }
    if ($driverChecks) {
        $meta['readCheck'] = $driverChecks.ReadCheck
        $meta['caseCheck'] = $driverChecks.CaseCheck
        $meta['countsForGate'] = $driverChecks.CountsForGate
        if (-not $driverChecks.CountsForGate) { $meta['notCountedReason'] = "Metra's checks did not pass ($($driverChecks.Status))." }
    }
    if ($null -ne $ReviewLabels) {
        foreach ($key in @($ReviewLabels.Keys)) {
            # Allowlist: labels describe who reviewed and why; they never touch hash, verdict, or gate fields.
            if (@('reviewer', 'reviewKind', 'fallbackTrigger', 'copilotChat', 'boodleChat', 'boodleAttempt', 'submission',
                    'gateBranch', 'gateHead') -notcontains [string]$key) { continue }
            $meta[[string]$key] = $ReviewLabels[$key]
        }
    }

    $slotRoot = (Get-MetraInspectReviewContractPaths -SlotKey $slotKey).SlotRoot
    if (-not $PSCmdlet.ShouldProcess($slotRoot, 'Import external review body + review-state under this slot; does not affirm gate')) {
        return [PSCustomObject]@{
            ok          = $false
            skipped     = $true
            contentHash = $parsed.ContentHash
            verdict     = $parsed.Verdict
        }
    }

    [void](Ensure-MetraInspectSlotDirectory -SlotKey $slotKey)
    $contractPaths = Get-MetraInspectReviewContractPaths -SlotKey $slotKey
    $stateText = Update-MetraInspectReviewStateFromImport -SlotKey $slotKey -ContentHash $parsed.ContentHash `
        -ReviewBody $bodyText -ReviewDepth $parsed.ReviewDepth -Verdict $parsed.Verdict `
        -PriorContentHash $priorReviewedHash
    $metaJson = (($meta | ConvertTo-Json -Depth 6) + "`n")
    Publish-MetraInspectStagedFileSet -ContainerRoot $slotRoot -Items @(
        [PSCustomObject]@{ Final = $paths.BodyPath; Text = $bodyText }
        [PSCustomObject]@{ Final = $paths.MetaPath; Text = $metaJson }
        [PSCustomObject]@{ Final = $contractPaths.ReviewStatePath; Text = $stateText }
    )

    # Mirror into Loom ship-cycle state when an active bite pack matches this contentHash
    # so bite ship / Test-LoomShipReady see reviewVerdict without a second review-set.
    $shipEvidenceSynced = $false
    if ((Get-Command Get-LoomShipState -ErrorAction SilentlyContinue) -and
        (Get-Command Set-LoomShipReviewEvidence -ErrorAction SilentlyContinue)) {
        try {
            $shipState = Get-LoomShipState -Project $slotKey
            $shipHash = if ($shipState) { [string](Get-MetraProp -Object $shipState -Name 'contentHash' -Default '') } else { '' }
            if ($shipState -and -not [string]::IsNullOrWhiteSpace($shipHash) -and $shipHash -eq $parsed.ContentHash) {
                $ev = @($parsed.EvidenceInspected | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
                if ($ev.Count -eq 0) { $ev = @('pack') }
                $depth = [string]$parsed.ReviewDepth
                if ([string]::IsNullOrWhiteSpace($depth)) { $depth = 'L1' }
                $null = Set-LoomShipReviewEvidence -Name $slotKey -Verdict $parsed.Verdict `
                    -ContentHash $parsed.ContentHash -ContractShape `
                    -ReviewDepth $depth -EvidenceInspected $ev
                $shipEvidenceSynced = $true
            }
        }
        catch {
            Write-Warning ("Loom ship-state review sync skipped: {0}" -f $_.Exception.Message)
        }
    }

    Write-Host ("External review imported for {0}: verdict={1}; contentHash={2}; reviewDepth={3} (gate not affirmed)." -f $slotKey, $parsed.Verdict, $parsed.ContentHash, $(if ($parsed.ReviewDepth) { $parsed.ReviewDepth } else { '(none)' }))

    return [PSCustomObject]@{
        ok                 = $true
        skipped            = $false
        project            = $slotKey
        contentHash        = $parsed.ContentHash
        verdict            = $parsed.Verdict
        reviewer           = [string]$meta['reviewer']
        reviewDepth        = $parsed.ReviewDepth
        evidenceInspected  = @($parsed.EvidenceInspected)
        metaPath           = $paths.MetaPath
        bodyPath           = $paths.BodyPath
        reviewStatePath    = $contractPaths.ReviewStatePath
        gateAffirmed       = $false
        shipEvidenceSynced = $shipEvidenceSynced
    }
}

function Show-MetraInspectExternalReviewStatus {
    [CmdletBinding()]
    param(
        [string]$Name
    )

    $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode diff
    if (-not $ctx.Ok) { throw $ctx.Error }
    $slotKey = [string]$ctx.Project
    if ([string]::IsNullOrWhiteSpace($slotKey)) { $slotKey = 'default' }

    $currentHash = Get-MetraInspectDiffContentHash -SlotKey $slotKey
    $rec = Get-MetraInspectExternalReviewRecord -SlotKey $slotKey
    $state = 'missing'
    $importedHash = ''
    $verdict = ''
    $reviewer = ''
    $importedAtUtc = ''
    if ($rec -and $rec.Meta) {
        $importedHash = [string](Get-MetraProp -Object $rec.Meta -Name 'contentHash' -Default '')
        $verdict = [string](Get-MetraProp -Object $rec.Meta -Name 'verdict' -Default '')
        $reviewer = [string](Get-MetraProp -Object $rec.Meta -Name 'reviewer' -Default '')
        $importedAtUtc = [string](Get-MetraProp -Object $rec.Meta -Name 'importedAtUtc' -Default '')
        if ([string]::IsNullOrWhiteSpace($currentHash)) {
            $state = 'stale'
        }
        elseif ($importedHash -eq $currentHash) {
            $state = 'current'
        }
        else {
            $state = 'stale'
        }
    }
    # A diagnostic-only pack (-AllowStale) retired the review contract: any imported review
    # belongs to a generation that no longer has a contract, whatever the hashes say.
    $stateDetail = ''
    $counts = -not ($rec -and $rec.Meta -and (Get-MetraProp -Object $rec.Meta -Name 'countsForGate' -Default $true) -eq $false)
    if (-not $counts) {
        $stateDetail = 'does not count for the gate'
        $why = [string](Get-MetraProp -Object $rec.Meta -Name 'notCountedReason' -Default '')
        if ($why) { $stateDetail += ": $why" }
    }
    $diagPath = Get-MetraInspectDiagnosticPackPath -SlotKey $slotKey
    $contractPaths = Get-MetraInspectReviewContractPaths -SlotKey $slotKey
    $diagnosticRetired = (Test-Path -LiteralPath $diagPath -PathType Leaf) -and
        -not (Test-Path -LiteralPath $contractPaths.HandoffPath -PathType Leaf)
    if ($diagnosticRetired -and $state -ne 'missing') {
        $state = 'stale'
        $stateDetail = 'diagnostic pack, contract retired'
    }

    return [PSCustomObject]@{
        project            = $slotKey
        state              = $state
        stateDetail        = $stateDetail
        assessContentHash  = $currentHash
        importedContentHash = $importedHash
        verdict            = $verdict
        countsForGate      = $counts
        reviewer           = $reviewer
        importedAtUtc      = $importedAtUtc
        metaPath           = if ($rec) { $rec.MetaPath } else { (Get-MetraInspectExternalReviewPaths -SlotKey $slotKey).MetaPath }
        bodyPath           = if ($rec) { $rec.BodyPath } else { (Get-MetraInspectExternalReviewPaths -SlotKey $slotKey).BodyPath }
        bodyLength         = if ($rec -and $rec.Body) { $rec.Body.Length } else { 0 }
    }
}

function Get-MetraInspectGatePath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey
    )
    $slot = Resolve-MetraInspectReviewSlotRoot -SlotKey $SlotKey
    return Join-Path $slot.SlotRoot 'inspect-gate.json'
}

function Resolve-MetraInspectGatePath {
    <#
    .SYNOPSIS
        Prefer inspect-gate.json; fall back to legacy bing-gate.json when present.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey
    )
    $preferred = Get-MetraInspectGatePath -SlotKey $SlotKey
    if (Test-Path -LiteralPath $preferred -PathType Leaf) { return $preferred }
    $legacy = Join-Path (Resolve-MetraInspectReviewSlotRoot -SlotKey $SlotKey).SlotRoot 'bing-gate.json'
    if (Test-Path -LiteralPath $legacy -PathType Leaf) { return $legacy }
    return $preferred
}

function Get-MetraInspectGateRecord {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey
    )
    $path = Resolve-MetraInspectGatePath -SlotKey $SlotKey
    if (-not (Test-Path -LiteralPath $path)) { return $null }
    try {
        return Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        return $null
    }
}

function Test-MetraInspectGateAffirmed {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey,
        [Parameter(Mandatory)][string]$InputHash
    )
    $record = Get-MetraInspectGateRecord -SlotKey $SlotKey
    if (-not $record) {
        return [PSCustomObject]@{ affirmed = $false; reason = 'no-record' }
    }
    $stored = [string](Get-MetraProp -Object $record -Name 'inputHash' -Default '')
    if ([string]::IsNullOrWhiteSpace($stored) -or $stored -ne $InputHash) {
        return [PSCustomObject]@{ affirmed = $false; reason = 'stale'; storedHash = $stored }
    }
    return [PSCustomObject]@{
        affirmed      = $true
        affirmedAtUtc = [string](Get-MetraProp -Object $record -Name 'affirmedAtUtc' -Default '')
        packPath      = [string](Get-MetraProp -Object $record -Name 'packPath' -Default '')
    }
}

function Get-MetraInspectSlotDiffAssess {
    <#
    .SYNOPSIS
        Load diff assess metadata from the project slot latest.json (not the global last-diff pointer).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey
    )

    $slot = Resolve-MetraInspectReviewSlotRoot -SlotKey $SlotKey
    $latestPath = Join-Path $slot.SlotRoot 'latest.json'
    if (-not (Test-Path -LiteralPath $latestPath)) { return $null }

    try {
        $report = Get-Content -LiteralPath $latestPath -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
    }
    catch {
        return $null
    }

    if ([string]$report.mode -ne 'diff') { return $null }

    $prov = $report.provenance
    $project = [string](Get-MetraProp -Object $prov -Name 'project' -Default '')
    if (-not [string]::IsNullOrWhiteSpace($project) -and -not $project.Equals($SlotKey, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Inspect slot report project '$project' does not match slot '$SlotKey'. Run inspect prepare-code -Name $SlotKey -Reset."
    }

    $inputHash = [string](Get-MetraProp -Object $prov -Name 'inputHash' -Default '')
    return [PSCustomObject]@{
        slotKey          = $SlotKey
        latestReportPath = $latestPath
        inputHash        = $inputHash
        project          = if (-not [string]::IsNullOrWhiteSpace($project)) { $project } else { $SlotKey }
        root             = [string](Get-MetraProp -Object $prov -Name 'root' -Default '')
        report           = $report
    }
}

function Test-MetraInspectGateCommitAllowed {
    <#
    .SYNOPSIS
        Inspect affirm gate: assessment must match affirmation. Live working-tree drift warns only.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$SlotKey,
        [Parameter(Mandatory)][string]$LiveInputHash
    )

    $assess = Get-MetraInspectSlotDiffAssess -SlotKey $SlotKey
    if (-not $assess) {
        return [PSCustomObject]@{
            allowed         = $false
            reason          = 'no-assessment'
            liveInputHash   = $LiveInputHash
            assessInputHash = ''
            gateInputHash   = ''
            liveDrift       = $false
        }
    }

    $assessHash = Get-MetraInspectDiffContentHash -SlotKey $SlotKey
    if ([string]::IsNullOrWhiteSpace($assessHash)) {
        return [PSCustomObject]@{
            allowed         = $false
            reason          = 'assessment-missing-hash'
            liveInputHash   = $LiveInputHash
            assessInputHash = $assessHash
            gateInputHash   = ''
            liveDrift       = $false
        }
    }

    $gateRecord = Get-MetraInspectGateRecord -SlotKey $SlotKey
    if (-not $gateRecord) {
        return [PSCustomObject]@{
            allowed         = $false
            reason          = 'no-gate-record'
            liveInputHash   = $LiveInputHash
            assessInputHash = $assessHash
            gateInputHash   = ''
            liveDrift       = $false
        }
    }

    $gateHash = [string](Get-MetraProp -Object $gateRecord -Name 'inputHash' -Default '')
    if ($assessHash -ne $gateHash) {
        return [PSCustomObject]@{
            allowed         = $false
            reason          = 'assess-gate-mismatch'
            liveInputHash   = $LiveInputHash
            assessInputHash = $assessHash
            gateInputHash   = $gateHash
            liveDrift       = $false
        }
    }

    $liveDrift = ($LiveInputHash -ne $assessHash) -or ($LiveInputHash -ne $gateHash)
    return [PSCustomObject]@{
        allowed         = $true
        reason          = if ($liveDrift) { 'live-drift' } else { 'ok' }
        liveInputHash   = $LiveInputHash
        assessInputHash = $assessHash
        gateInputHash   = $gateHash
        liveDrift       = [bool]$liveDrift
    }
}

function Set-MetraInspectGateAffirm {
    <#
    .SYNOPSIS
        Operator affirms external review for the current inspect report inputHash.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string]$Name
    )

    $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode diff
    if (-not $ctx.Ok) { throw $ctx.Error }
    $slotKey = [string]$ctx.Project
    if ([string]::IsNullOrWhiteSpace($slotKey)) { $slotKey = 'default' }
    Assert-MetraInspectReviewContractComplete -SlotKey $slotKey -Action 'affirm the inspect gate'

    $live = Get-MetraInspectCurrentDiffInput -ProjectContext $ctx
    $assess = Get-MetraInspectSlotDiffAssess -SlotKey $slotKey
    if (-not $assess) {
        throw "No diff inspect report for '$slotKey'. Run .\metra.ps1 inspect prepare-code -Name $slotKey first."
    }
    $assessHash = Get-MetraInspectDiffContentHash -SlotKey $slotKey
    if ([string]::IsNullOrWhiteSpace($assessHash)) {
        throw 'No inspectable diff to affirm.'
    }
    if ($live.inputHash -ne $assessHash) {
        Write-Warning "Live working tree hash differs from the assessed report; recording affirmation for the assessed diff that was externally reviewed. Re-run prepare-code before commit if you changed files after assessment."
    }
    $inputHash = $assessHash
    $filed = Get-MetraInspectExternalReviewRecord -SlotKey $slotKey
    if ($filed -and $filed.Meta -and (Get-MetraProp -Object $filed.Meta -Name 'countsForGate' -Default $true) -eq $false -and
        [string](Get-MetraProp -Object $filed.Meta -Name 'contentHash' -Default '') -eq $inputHash) {
        throw "The external review on file for '$slotKey' does not count for the gate. $([string](Get-MetraProp -Object $filed.Meta -Name 'notCountedReason' -Default 'Its checks did not pass.')) Run a new review first."
    }
    $cursorGate = Test-MetraCursorReviewGateReady -Project $slotKey -ExpectedContentHash $inputHash
    if ($cursorGate.HasRecord -and -not $cursorGate.Ok) {
        throw ("Cursor code review for '{0}' blocks the gate: {1}" -f $slotKey, ($cursorGate.Reasons -join '; '))
    }

    $packPath = Get-MetraInspectPackPath -SlotKey $slotKey -Mode 'diff'
    $gatePath = Get-MetraInspectGatePath -SlotKey $slotKey
    $record = [ordered]@{
        schemaVersion   = 1
        project         = $slotKey
        inputHash       = $inputHash
        affirmedAtUtc   = [datetime]::UtcNow.ToString('o')
        packPath        = $packPath
        reportPath      = [string]$assess.latestReportPath
    }

    if (-not $PSCmdlet.ShouldProcess($gatePath, 'Record inspect gate affirmation')) {
        return [PSCustomObject]@{ ok = $false; skipped = $true; inputHash = $inputHash }
    }

    $slotDir = Split-Path -Parent $gatePath
    if (-not (Test-Path -LiteralPath $slotDir)) {
        New-Item -ItemType Directory -Path $slotDir -Force | Out-Null
    }
    Write-MetraAtomicUtf8Text -Path $gatePath -Text (($record | ConvertTo-Json -Depth 6) + "`n")

    return [PSCustomObject]@{
        ok            = $true
        inputHash     = $inputHash
        gatePath      = $gatePath
        packPath      = $packPath
        affirmedAtUtc = [string]$record.affirmedAtUtc
    }
}

function Show-MetraInspectGateStatus {
    [CmdletBinding()]
    param(
        [string]$Name
    )

    $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode diff
    if (-not $ctx.Ok) { throw $ctx.Error }
    $slotKey = [string]$ctx.Project
    if ([string]::IsNullOrWhiteSpace($slotKey)) { $slotKey = 'default' }

    $live = Get-MetraInspectCurrentDiffInput -ProjectContext $ctx
    $assessHash = Get-MetraInspectDiffContentHash -SlotKey $slotKey
    $gateRecord = Get-MetraInspectGateRecord -SlotKey $slotKey
    $gateHash = [string](Get-MetraProp -Object $gateRecord -Name 'inputHash' -Default '')
    $triad = Test-MetraInspectGateCommitAllowed -SlotKey $slotKey -LiveInputHash $live.inputHash

    return [PSCustomObject]@{
        project          = $slotKey
        liveInputHash    = [string]$live.inputHash
        assessInputHash  = $assessHash
        gateInputHash    = $gateHash
        currentInputHash = $assessHash
        affirmed         = [bool]$triad.allowed
        reason           = [string]$triad.reason
        liveDrift        = [bool](Get-MetraProp -Object $triad -Name 'liveDrift' -Default $false)
        affirmedAtUtc    = [string](Get-MetraProp -Object $gateRecord -Name 'affirmedAtUtc' -Default '')
        storedInputHash  = $gateHash
        packPath         = Get-MetraInspectPackPath -SlotKey $slotKey -Mode 'diff'
        gatePath         = Get-MetraInspectGatePath -SlotKey $slotKey
    }
}

function Invoke-MetraInspectAutoPack {
    [CmdletBinding()]
    param(
        [string]$Name,
        # Retained for call-site compatibility; pack Base always comes from assess report provenance.
        [string]$Base,
        [switch]$NoClipboard
    )
    $fallbackSlot = if ([string]::IsNullOrWhiteSpace($Name)) { 'default' } else { $Name.Trim() }
    try {
        $packParams = @{
            Mode        = 'diff'
            NoClipboard = $NoClipboard
            Confirm     = $false
        }
        if (-not [string]::IsNullOrWhiteSpace($Name)) {
            $packParams.Name = $Name.Trim()
        }
        # Assess provenance owns pack Base; callers may still pass -Base but it is intentionally unused.
        if (-not [string]::IsNullOrWhiteSpace($Base)) {
            Write-Verbose ("Invoke-MetraInspectAutoPack: ignoring -Base '{0}' (pack uses assess provenance)." -f $Base)
        }
        $pack = Invoke-MetraInspectPack @packParams
        $resolvedSlot = [string](Get-MetraProp -Object $pack -Name 'SlotKey' -Default $fallbackSlot)
        if ([string]::IsNullOrWhiteSpace($resolvedSlot)) { $resolvedSlot = $fallbackSlot }
        return [PSCustomObject]@{
            ok       = $true
            packPath = [string](Get-MetraProp -Object $pack -Name 'Path' -Default (Get-MetraInspectPackPath -SlotKey $resolvedSlot -Mode 'diff'))
            skipped  = [bool](Get-MetraProp -Object $pack -Name 'Skipped' -Default $false)
            slotKey  = $resolvedSlot
        }
    }
    catch {
        Write-Warning ("Auto pack build failed: {0}" -f $_.Exception.Message)
        return [PSCustomObject]@{
            ok       = $false
            packPath = Get-MetraInspectPackPath -SlotKey $fallbackSlot -Mode 'diff'
            error    = $_.Exception.Message
            slotKey  = $fallbackSlot
        }
    }
}

function Invoke-MetraInspectPrepareCode {
    <#
    .SYNOPSIS
        Agent prepare-for-code: inspect loop (-RunAll session), always auto-build pack, agent fixes until goal.
        Provider-agnostic; external lane (Boodlebox / Bing / Copilot) is chosen after the pack is ready.
    #>
    [CmdletBinding()]
    param(
        [string]$Name,
        [string]$Base,
        [switch]$Reset
    )

    $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode diff
    if (-not $ctx.Ok) { throw $ctx.Error }
    $slotKey = [string]$ctx.Project
    if ([string]::IsNullOrWhiteSpace($slotKey)) { $slotKey = 'default' }

    $fixQueuePath = Join-Path (Resolve-MetraInspectReviewSlotRoot -SlotKey $slotKey).SlotRoot 'fix-queue.json'
    $baseForLive = $Base

    if (-not $Reset) {
        $existing = Get-MetraInspectReviewLoopState -SlotKey $slotKey
        if ($null -ne $existing -and $existing.active -eq $false -and -not [string]::IsNullOrWhiteSpace([string]$existing.TerminationReason)) {
            $live = Get-MetraInspectCurrentDiffInput -ProjectContext $ctx -Base $baseForLive
            $assess = Get-MetraInspectSlotDiffAssess -SlotKey $slotKey
            if ($null -ne $assess -and $live.inputHash -eq $assess.inputHash) {
                $term = [string]$existing.TerminationReason
                $c = [int]$existing.CriticalCount
                $h = [int]$existing.HighCount
                $m = [int]$existing.MediumCount
                $goalOk = ($term -eq 'Goal achieved') -or ($c -eq 0 -and $h -eq 0 -and $m -le 2)
                if ($goalOk) {
                    Write-Host 'Prepare-for-code: reusing completed loop session - refreshing pack...' -ForegroundColor Cyan
                    $packResult = Invoke-MetraInspectAutoPack -Name $slotKey -Base $baseForLive -NoClipboard
                    return [PSCustomObject]@{
                        readyForReview    = $true
                        readyForBing      = $true  # deprecated alias
                        project           = $slotKey
                        phase             = 'review'
                        critical          = $c
                        high              = $h
                        medium            = $m
                        low               = [int]$existing.LowCount
                        terminationReason = $term
                        packPath          = [string]$packResult.packPath
                        packBuilt         = [bool]$packResult.ok
                        reusedSession     = $true
                        base              = $baseForLive
                    }
                }
                Write-Host ("Prepare-for-code: prior session not goal-ready (term={0}; C={1} H={2} M={3}) - re-assessing..." -f $term, $c, $h, $m) -ForegroundColor Yellow
                $Reset = $true
            }
            else {
                Write-Host 'Prepare-for-code: working tree changed since completed session - re-assessing...' -ForegroundColor Yellow
                $Reset = $true
            }
        }
    }

    try {
        $loopParams = @{
            Name    = $ctx.Project
            RunAll  = $true
            MaxLoops = 5
        }
        if ($Reset) { $loopParams.Reset = $true }
        if (-not [string]::IsNullOrWhiteSpace($Base)) { $loopParams.Base = $Base }
        $state = Invoke-MetraInspectReviewLoop @loopParams
    }
    catch {
        if ($_.Exception.Message -match 'Nothing to inspect') {
            return [PSCustomObject]@{
                readyForReview = $true
                readyForBing   = $true  # deprecated alias
                skipped        = $true
                reason         = 'no-diff'
                project        = $slotKey
            }
        }
        throw
    }

    $critical = [int](Get-MetraProp -Object $state -Name 'CriticalCount' -Default 0)
    $high = [int](Get-MetraProp -Object $state -Name 'HighCount' -Default 0)
    $medium = [int](Get-MetraProp -Object $state -Name 'MediumCount' -Default 0)
    $low = [int](Get-MetraProp -Object $state -Name 'LowCount' -Default 0)
    $active = [bool](Get-MetraProp -Object $state -Name 'active' -Default $true)
    $phase = [string](Get-MetraProp -Object $state -Name 'phase' -Default '')
    $term = [string](Get-MetraProp -Object $state -Name 'TerminationReason' -Default '')
    $goalMet = ($critical -eq 0 -and $high -eq 0 -and $medium -le 2)

    Write-Host 'Prepare-for-code: auto-building code pack...' -ForegroundColor Cyan
    $packResult = Invoke-MetraInspectAutoPack -Name $slotKey -Base $baseForLive -NoClipboard
    $packPath = [string]$packResult.packPath

    if ($active -and $phase -eq 'AwaitingFix') {
        return [PSCustomObject]@{
            readyForReview     = $false
            readyForBing       = $false  # deprecated alias
            project            = $slotKey
            phase              = 'fix'
            critical           = $critical
            high               = $high
            medium             = $medium
            low                = $low
            fixQueuePath       = $fixQueuePath
            packPath           = $packPath
            packBuilt          = [bool]$packResult.ok
            grade              = [string](Get-MetraProp -Object $state -Name 'FinalGrade' -Default '')
            base               = $baseForLive
        }
    }

    if (-not $active) {
        if ($goalMet) {
            Write-Host ("Prepare-for-code: ready. code pack: {0}" -f $packPath) -ForegroundColor Green
            Write-Host ("  Agent queue (not pack body): {0}" -f $fixQueuePath) -ForegroundColor DarkGray
        }
        else {
            Write-Host ("Prepare-for-code: loop ended without goal (term={0}; C={1} H={2} M={3}). Pack built; not ready for review." -f $term, $critical, $high, $medium) -ForegroundColor Yellow
            Write-Host ("  Fix queue: {0}" -f $fixQueuePath) -ForegroundColor DarkGray
        }
        return [PSCustomObject]@{
            readyForReview     = [bool]$goalMet
            readyForBing       = [bool]$goalMet  # deprecated alias
            project            = $slotKey
            phase              = $(if ($goalMet) { 'review' } else { 'unresolved' })
            critical           = $critical
            high               = $high
            medium             = $medium
            low                = $low
            goalMet            = $goalMet
            terminationReason  = $term
            packPath           = $packPath
            packBuilt          = [bool]$packResult.ok
            fixQueuePath       = $fixQueuePath
            base               = $baseForLive
        }
    }

    return [PSCustomObject]@{
        readyForReview = $false
        readyForBing   = $false  # deprecated alias
        project        = $slotKey
        phase          = [string]$phase
        critical       = $critical
        high           = $high
        base           = $baseForLive
        medium         = $medium
        low            = $low
        fixQueuePath   = $fixQueuePath
        packPath       = $packPath
        packBuilt      = [bool]$packResult.ok
    }
}

function Test-MetraInspectFastSafetyStaged {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)

    # Exclude deletions: removing a restricted path is not a safety violation.
    $names = @(& git -C $Root diff --cached --diff-filter=d --name-only 2>$null)
    $hits = New-Object System.Collections.Generic.List[string]
    foreach ($n in @($names)) {
        $rel = ([string]$n -replace '\\', '/')
        if ([string]::IsNullOrWhiteSpace($rel)) { continue }
        if ($rel -match '(?i)(^|/)generated/restricted(/|$)') { [void]$hits.Add($rel) }
        if ($rel -match '(?i)(^|/)\.authoring(/|$)') { [void]$hits.Add($rel) }
        if ($rel -match '(?i)(^|/)\.runtime\.properties$') { [void]$hits.Add($rel) }
        $full = Join-Path $Root $rel
        if (Test-Path -LiteralPath $full -PathType Leaf) {
            $len = (Get-Item -LiteralPath $full).Length
            if ($len -gt 5MB) { [void]$hits.Add(("{0} (oversized {1} bytes)" -f $rel, $len)) }
        }
    }
    return @($hits | Select-Object -Unique)
}

function Invoke-MetraInspectPrePushHook {
    <#
    .SYNOPSIS
        Git pre-push: refuse protected destination refs unless valid ship lock is present.
        -RepoRoot is the active nested worktree (e.g. CDM chef/); -Name is the registry project.
        -HeadSha is parallel to -RemoteBranch (local SHA being pushed); required for protected tips.
    #>
    [CmdletBinding()]
    param(
        [string]$Name,
        [AllowEmptyCollection()][string[]]$RemoteBranch = @(),
        [AllowEmptyCollection()][string[]]$HeadSha = @(),
        [string]$RepoRoot
    )

    # METRA_SKIP_SECURITY_PUSH does not bypass ship-lock; only METRA_SKIP_INSPECT_HOOK does.
    if ($env:METRA_SKIP_INSPECT_HOOK -eq '1') {
        return [PSCustomObject]@{ ok = $true; skipped = $true; reason = 'env-skip' }
    }

    $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode diff
    if (-not $ctx.Ok) { throw $ctx.Error }
    $slotKey = [string]$ctx.Project
    if ([string]::IsNullOrWhiteSpace($RepoRoot)) {
        $topRaw = @(& git rev-parse --show-toplevel 2>$null) | Select-Object -First 1
        $top = if ($null -eq $topRaw) { '' } else { ([string]$topRaw).Trim() }
        if (-not [string]::IsNullOrWhiteSpace($top)) {
            $RepoRoot = $top
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($RepoRoot)) {
        $root = [System.IO.Path]::GetFullPath(([string]$RepoRoot).Trim())
    }
    else {
        $root = [string]$ctx.Root
    }

    $branchSha = @{}
    # Defaults keep .Count safe under Set-StrictMode when callers omit the arrays.
    $rbList = @($RemoteBranch)
    $hsList = @($HeadSha)
    for ($ti = 0; $ti -lt @($rbList).Count; $ti++) {
        $t = [string]$rbList[$ti]
        if ([string]::IsNullOrWhiteSpace($t)) { continue }
        $t = $t.Trim() -replace '^refs/heads/', ''
        if ([string]::IsNullOrWhiteSpace($t)) { continue }
        $sha = if ($ti -lt @($hsList).Count) { [string]$hsList[$ti] } else { '' }
        if (-not $branchSha.ContainsKey($t) -or (-not [string]::IsNullOrWhiteSpace($sha))) {
            $branchSha[$t] = $sha
        }
    }
    $targets = New-Object System.Collections.Generic.List[string]
    foreach ($k in @($branchSha.Keys)) { [void]$targets.Add([string]$k) }
    if ($targets.Count -eq 0) {
        $headRaw = @(& git -C $root rev-parse --abbrev-ref HEAD 2>$null) | Select-Object -First 1
        $headBranch = if ($null -eq $headRaw) { '' } else { ([string]$headRaw).Trim() }
        if (-not [string]::IsNullOrWhiteSpace($headBranch)) {
            [void]$targets.Add($headBranch)
            $shaRaw = @(& git -C $root rev-parse HEAD 2>$null) | Select-Object -First 1
            $branchSha[$headBranch] = if ($null -eq $shaRaw) { '' } else { ([string]$shaRaw).Trim() }
        }
    }

    $policyProtected = @()
    $policyResolved = $false
    if (Get-Command Get-LoomShipProjectPolicy -ErrorAction SilentlyContinue) {
        try {
            $policy = Get-LoomShipProjectPolicy -RegistryName $slotKey
            if ($null -ne $policy) {
                $policyProtected = @($policy.protectedBranches)
                $policyResolved = $true
            }
        }
        catch { $policyProtected = @() }
    }
    if (-not $policyResolved -and (Get-Command Get-MetraProjectRegistry -ErrorAction SilentlyContinue)) {
        try {
            $reg = Get-MetraProjectRegistry
            $entry = @($reg.projects | Where-Object { $_.name -eq $slotKey } | Select-Object -First 1)
            if ($entry) {
                $policyProtected = @($entry.protectedBranches)
                $policyResolved = $true
            }
        }
        catch { }
    }
    if (-not $policyResolved) {
        throw 'Pre-push blocked: protected-branch policy could not be resolved (Loom/registry unavailable). Fail closed.'
    }

    $protectedHits = New-Object System.Collections.Generic.List[string]
    foreach ($branch in @($targets)) {
        foreach ($p in @($policyProtected)) {
            if ([string]::Equals($branch, [string]$p, [StringComparison]::OrdinalIgnoreCase)) {
                [void]$protectedHits.Add($branch)
                break
            }
        }
    }
    if ($protectedHits.Count -eq 0) {
        return [PSCustomObject]@{ ok = $true; reason = 'not-protected'; branch = ($targets -join ',') }
    }

    $bypass = $false
    if (Get-Command Test-LoomShipHookBypassAllowed -ErrorAction SilentlyContinue) {
        $bypass = $true
        foreach ($hit in @($protectedHits)) {
            $hitSha = if ($branchSha.ContainsKey([string]$hit)) { [string]$branchSha[[string]$hit] } else { '' }
            if ($hitSha -eq '-') { $hitSha = '' }
            $okHit = if (-not [string]::IsNullOrWhiteSpace($hitSha)) {
                Test-LoomShipHookBypassAllowed -Project $slotKey -RepoRoot $root -TargetBranch ([string]$hit) -HeadSha $hitSha
            }
            else {
                # Fail closed on protected push without a local SHA (cannot bind merge tip).
                $false
            }
            if (-not $okHit) {
                $bypass = $false
                break
            }
        }
    }
    if (-not $bypass) {
        throw ('Pre-push blocked: protected branch ({0}) requires Invoke-LoomShip lock with authorized merge SHA (bare METRA_LOOM_SHIP=1 is not authorization).' -f ($protectedHits -join ','))
    }
    Write-Host ('Pre-push: protected branch ship lock OK ({0}).' -f ($protectedHits -join ',')) -ForegroundColor Green
    return [PSCustomObject]@{ ok = $true; reason = 'ship-lock'; branch = ($protectedHits -join ',') }
}

function Invoke-MetraInspectPreCommitHook {
    <#
    .SYNOPSIS
        Git pre-commit: branch-class aware (work safety / protected refuse / legacy inspect gate).
        -RepoRoot is the active nested worktree (e.g. CDM chef/); -Name is the registry project.
    #>
    [CmdletBinding()]
    param(
        [string]$Name,
        [string]$RepoRoot
    )

    if ($env:METRA_SKIP_INSPECT_HOOK -eq '1') {
        Write-Host 'Pre-commit hook skipped (METRA_SKIP_INSPECT_HOOK=1).' -ForegroundColor Yellow
        return [PSCustomObject]@{ ok = $true; skipped = $true; reason = 'env-skip' }
    }

    $ctx = Resolve-MetraInspectProjectContext -Name $Name -Mode diff
    if (-not $ctx.Ok) { throw $ctx.Error }
    $slotKey = [string]$ctx.Project
    if ([string]::IsNullOrWhiteSpace($slotKey)) { $slotKey = 'default' }
    if ([string]::IsNullOrWhiteSpace($RepoRoot)) {
        $top = [string](@(& git rev-parse --show-toplevel 2>$null) | Select-Object -First 1)
        if (-not [string]::IsNullOrWhiteSpace($top)) {
            $RepoRoot = $top.Trim()
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($RepoRoot)) {
        $root = [System.IO.Path]::GetFullPath($RepoRoot.Trim())
    }
    else {
        $root = [string]$ctx.Root
    }

    $branch = [string](@(& git -C $root rev-parse --abbrev-ref HEAD 2>$null) | Select-Object -First 1).Trim()
    $policyProtected = @()
    $policyResolved = $false
    if (Get-Command Get-LoomShipProjectPolicy -ErrorAction SilentlyContinue) {
        try {
            $policy = Get-LoomShipProjectPolicy -RegistryName $slotKey
            if ($null -ne $policy) {
                $policyProtected = @($policy.protectedBranches)
                $policyResolved = $true
            }
        }
        catch { $policyProtected = @() }
    }
    if (-not $policyResolved -and (Get-Command Get-MetraProjectRegistry -ErrorAction SilentlyContinue)) {
        try {
            $reg = Get-MetraProjectRegistry
            $entry = @($reg.projects | Where-Object { $_.name -eq $slotKey } | Select-Object -First 1)
            if ($entry) {
                $policyProtected = @($entry.protectedBranches)
                $policyResolved = $true
            }
        }
        catch { }
    }
    if (-not $policyResolved) {
        throw 'Pre-commit blocked: protected-branch policy could not be resolved (Loom/registry unavailable). Fail closed.'
    }

    $isWork = $false
    if (Get-Command Test-LoomWorkBranchName -ErrorAction SilentlyContinue) {
        $isWork = Test-LoomWorkBranchName -Branch $branch
    }
    else {
        $b = $branch.Replace('\', '/')
        $isWork = ($b -like 'bite/*' -or $b -like 'loom/*' -or $b -like 'autoprogram/*')
    }

    $isProtected = $false
    foreach ($p in @($policyProtected)) {
        if ([string]::Equals($branch, [string]$p, [StringComparison]::OrdinalIgnoreCase)) { $isProtected = $true; break }
    }

    if ($isWork) {
        $hits = @(Test-MetraInspectFastSafetyStaged -Root $root)
        if ($hits.Count -gt 0) {
            Write-Host 'COMMIT BLOCKED - work-branch fast safety failed:' -ForegroundColor Red
            $hits | ForEach-Object { Write-Host ("  - {0}" -f $_) }
            throw 'Pre-commit blocked: work-branch-safety.'
        }
        Write-Host 'Pre-commit: work branch - fast safety OK (no inspect gate).' -ForegroundColor Green
        return [PSCustomObject]@{ ok = $true; reason = 'work-branch-safety'; branch = $branch }
    }

    if ($isProtected) {
        # Ship lands via merge --no-ff (no pre-commit). Direct commits on protected are never allowed.
        Write-Host 'COMMIT BLOCKED - protected branch refuses direct commits.' -ForegroundColor Red
        Write-Host '  Use bite ship / Loom ship-cycle (Invoke-LoomShip). Bare METRA_LOOM_SHIP=1 is not enough.' -ForegroundColor DarkYellow
        throw 'Pre-commit blocked: protected-branch.'
    }

    # Legacy path: projects without protectedBranches keep the inspect affirm gate.
    # METRA_SKIP_INSPECT_GATE (alias METRA_SKIP_BING_GATE) only skips this legacy affirm check - not work/protected gates above.
    $skipInspectGate = ($env:METRA_SKIP_INSPECT_GATE -eq '1') -or ($env:METRA_SKIP_BING_GATE -eq '1')
    if ($skipInspectGate) {
        Write-Host 'Pre-commit: inspect gate skipped (METRA_SKIP_INSPECT_GATE=1); work/protected checks already ran.' -ForegroundColor Yellow
        return [PSCustomObject]@{ ok = $true; skipped = $true; reason = 'inspect-gate-skip'; branch = $branch; repoRoot = $root }
    }

    $live = Get-MetraInspectCurrentDiffInput -ProjectContext $ctx
    if ($live.empty) {
        Write-Host 'Pre-commit: no inspectable diff - OK.'
        return [PSCustomObject]@{ ok = $true; skipped = $true; reason = 'no-diff' }
    }

    $triad = Test-MetraInspectGateCommitAllowed -SlotKey $slotKey -LiveInputHash $live.inputHash
    if (-not $triad.allowed) {
        $packPath = Get-MetraInspectPackPath -SlotKey $slotKey -Mode 'diff'
        Write-Host ''
        switch ($triad.reason) {
            'no-assessment' {
                Write-Host 'COMMIT BLOCKED - no Inspect assessment for this diff.' -ForegroundColor Red
                Write-Host ("  Run: .\metra.ps1 inspect prepare-code -Name {0}" -f $ctx.Project)
            }
            'assess-gate-mismatch' {
                Write-Host 'COMMIT BLOCKED - assessment changed after gate affirmation.' -ForegroundColor Red
                Write-Host ("  Assess: {0}" -f $triad.assessInputHash)
                Write-Host ("  Gate:   {0}" -f $triad.gateInputHash)
                Write-Host ("  Re-run: .\metra.ps1 inspect prepare-code -Name {0} -Reset" -f $ctx.Project)
                Write-Host ("  Then:   .\metra.ps1 inspect gate affirm -Name {0} -Confirm" -f $ctx.Project)
            }
            default {
                Write-Host 'COMMIT BLOCKED - external review required (manual gate).' -ForegroundColor Red
                Write-Host ("  code pack (review only): {0}" -f $packPath)
                Write-Host ("  Agent action queue: {0}" -f (Join-Path (Resolve-MetraInspectReviewSlotRoot -SlotKey $slotKey).SlotRoot 'fix-queue.json'))
                Write-Host ("  After external review: .\metra.ps1 inspect gate affirm -Name {0}" -f $ctx.Project)
                Write-Host '  Emergency skip: METRA_SKIP_INSPECT_GATE=1'
            }
        }
        throw ("Pre-commit blocked: {0}." -f $triad.reason)
    }

    if ($triad.liveDrift) {
        Write-Warning ("Working tree hash differs from the affirmed assessment (live={0}; assess/gate={1}). Commit allowed; re-run prepare-code if the change should be re-reviewed." -f $triad.liveInputHash, $triad.assessInputHash)
    }

    $gate = Get-MetraInspectGateRecord -SlotKey $slotKey
    Write-Host ("Pre-commit: inspect gate affirmed ({0}) - commit allowed." -f [string]$gate.affirmedAtUtc) -ForegroundColor Green
    return [PSCustomObject]@{
        ok              = $true
        reason          = [string]$triad.reason
        liveDrift       = [bool]$triad.liveDrift
        inputHash       = [string]$live.inputHash
        liveInputHash   = [string]$triad.liveInputHash
        assessInputHash = [string]$triad.assessInputHash
        gateInputHash   = [string]$triad.gateInputHash
    }
}

function Show-MetraInspectCli {
    <#
    .SYNOPSIS
        CLI entry for metra.ps1 inspect.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [string[]]$Rest = @(),
        [string[]]$Name,
        [string]$Path,
        [string]$Base
    )

    $argsRest = @(
        @($Rest) |
            Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) } |
            ForEach-Object { [string]$_ }
    )
    if ($Name -and $Name.Count -gt 1) {
        throw 'inspect accepts a single -Name project.'
    }
    $projectName = if ($Name -and $Name.Count -gt 0) { [string]$Name[0] } else { $null }

    # Parse shared flags from Rest
    $latest = $false
    $fragment = $null
    $pathFromRest = $null
    $baseFromRest = $null
    $nameFromRest = $null
    $mode = 'diff'
    $packMode = $null
    $copilotSub = $null
    $copilotAction = ''
    $boodleSub = $null
    $boodleAction = ''
    $reset = $false
    $runAll = $false
    $maxLoops = 0
    $hookSub = $null
    $gateSub = $null
    $reviewSub = $null
    $reviewClipboard = $false
    $reviewText = $null
    $remoteBranches = [System.Collections.Generic.List[string]]::new()
    $headShas = [System.Collections.Generic.List[string]]::new()
    $repoRootFromRest = $null

    $i = 0
    if ($argsRest.Count -gt 0 -and $argsRest[0] -ieq 'budget') {
        $mode = 'budget'
        $i = 1
    }
    elseif ($argsRest.Count -gt 0 -and ($argsRest[0] -ieq 'prepare-code' -or $argsRest[0] -ieq 'prepare-bing')) {
        # prepare-bing is a deprecated alias (vendor-neutral rename 2026-12-16).
        $mode = 'prepare-code'
        $i = 1
    }
    elseif ($argsRest.Count -gt 0 -and $argsRest[0] -ieq 'pre-commit') {
        $mode = 'pre-commit'
        $i = 1
    }
    elseif ($argsRest.Count -gt 0 -and $argsRest[0] -ieq 'pre-push') {
        $mode = 'pre-push'
        $i = 1
    }
    elseif ($argsRest.Count -gt 0 -and $argsRest[0] -ieq 'review') {
        $mode = 'review'
        $i = 1
        if ($argsRest.Count -gt 1 -and @('import', 'status') -contains $argsRest[1].ToLowerInvariant()) {
            $reviewSub = $argsRest[1].ToLowerInvariant()
            $i = 2
        }
    }
    elseif ($argsRest.Count -gt 0 -and $argsRest[0] -ieq 'gate') {
        $mode = 'gate'
        $i = 1
        if ($argsRest.Count -gt 1 -and @('affirm', 'status') -contains $argsRest[1].ToLowerInvariant()) {
            $gateSub = $argsRest[1].ToLowerInvariant()
            $i = 2
        }
    }
    elseif ($argsRest.Count -gt 0 -and $argsRest[0] -ieq 'hooks') {
        $mode = 'hooks'
        $i = 1
        if ($argsRest.Count -gt 1 -and $argsRest[1] -ieq 'install') {
            $hookSub = 'install'
            $i = 2
        }
    }
    elseif ($argsRest.Count -gt 0 -and $argsRest[0] -ieq 'pack-only') {
        $mode = 'pack-only'
        $i = 1
        if ($argsRest.Count -gt 1 -and $argsRest[1] -ieq 'plan') {
            $packMode = 'plan'
            $i = 2
        }
        elseif ($argsRest.Count -gt 1 -and $argsRest[1] -ieq 'agents') {
            $packMode = 'agents'
            $i = 2
        }
        else {
            $packMode = 'diff'
        }
    }
    elseif ($argsRest.Count -gt 0 -and $argsRest[0] -ieq 'pack') {
        $mode = 'pack'
        $i = 1
        if ($argsRest.Count -gt 1 -and $argsRest[1] -ieq 'plan') {
            $packMode = 'plan'
            $i = 2
        }
        else {
            $packMode = 'diff'
        }
    }
    elseif ($argsRest.Count -gt 0 -and $argsRest[0] -ieq 'plan') {
        $mode = 'plan'
        $i = 1
    }
    elseif ($argsRest.Count -gt 0 -and @('copilot', 'submit') -contains $argsRest[0].ToLowerInvariant()) {
        # Plan/code reviewer adapter lane; 'submit' is an alias.
        $mode = 'copilot'
        $copilotSub = 'diff'
        $i = 1
        if ($argsRest.Count -gt 1 -and @('diff', 'plan', 'login', 'status', 'session', 'snapshot', 'step', 'cleanup') -contains $argsRest[1].ToLowerInvariant()) {
            $copilotSub = $argsRest[1].ToLowerInvariant()
            $i = 2
            # Attach mode: session start|stop|status; step <action>.
            if (@('session', 'step') -contains $copilotSub -and $argsRest.Count -gt 2 -and -not ([string]$argsRest[2]).StartsWith('-')) {
                $copilotAction = ([string]$argsRest[2]).ToLowerInvariant()
                $i = 3
            }
        }
    }
    elseif ($argsRest.Count -gt 0 -and $argsRest[0] -ieq 'cursor') {
        $mode = 'cursor'
        $i = 1
    }
    elseif ($argsRest.Count -gt 0 -and $argsRest[0] -ieq 'status') {
        $mode = 'status'
        $i = 1
    }
    elseif ($argsRest.Count -gt 0 -and $argsRest[0] -ieq 'boodle') {
        # BoodleBox review lane (Copilot fallback reviewer).
        $mode = 'boodle'
        $boodleSub = 'diff'
        $i = 1
        if ($argsRest.Count -gt 1 -and @('diff', 'plan', 'login', 'status', 'session', 'snapshot', 'step', 'abandon') -contains $argsRest[1].ToLowerInvariant()) {
            $boodleSub = $argsRest[1].ToLowerInvariant()
            $i = 2
            if (@('session', 'step') -contains $boodleSub -and $argsRest.Count -gt 2 -and -not ([string]$argsRest[2]).StartsWith('-')) {
                $boodleAction = ([string]$argsRest[2]).ToLowerInvariant()
                $i = 3
            }
        }
    }
    elseif ($argsRest.Count -gt 0 -and $argsRest[0] -ieq 'loop') {
        $mode = 'loop'
        $i = 1
        if ($argsRest.Count -gt 1 -and $argsRest[1] -match '^(decide|package|record-fix)$') {
            $mode = 'loop-' + $argsRest[1].ToLowerInvariant()
            $i = 2
        }
    }

    $loopAffirm = [System.Collections.Generic.List[string]]::new()
    $loopDefer = [System.Collections.Generic.List[string]]::new()
    $loopReject = [System.Collections.Generic.List[string]]::new()
    $loopFindingId = [System.Collections.Generic.List[string]]::new()
    $loopPassThru = $false
    $loopRecordMode = $null
    $loopSummary = $null
    $loopPackageId = $null
    $forceInclude = [System.Collections.Generic.List[string]]::new()
    $packAllowStale = $false
    $copilotHold = $false
    $copilotNoImport = $false
    $copilotCheckOnly = $false
    $copilotUseProject = $false
    $copilotNewChat = $false
    $copilotProject = $null
    $copilotMaxFiles = 5
    $copilotOlderThanHours = 1.0
    $copilotUrl = ''
    $copilotTextFile = ''
    $copilotFiles = [System.Collections.Generic.List[string]]::new()
    $copilotPlanReview = $false
    $copilotRound2 = $false
    $boodleBot = ''
    $boodleAttempt = ''
    $boodleNoImport = $false
    $boodleCheckOnly = $false
    $boodleMaxFiles = 5
    $cursorHead = 'HEAD'
    $cursorModel = ''
    $cursorBuilderModel = ''
    $cursorExplicitChoice = $false
    $cursorChoiceReason = ''
    $cursorCases = ''
    $cursorPlan = ''
    $cursorTimeout = 0
    $cursorIncludeWorkingTree = $false
    $cursorKeepExport = $false

    while ($i -lt $argsRest.Count) {
        $tok = [string]$argsRest[$i]
        if ($mode -eq 'cursor') {
            if ($tok -ieq '-IncludeWorkingTree') { $cursorIncludeWorkingTree = $true; $i++; continue }
            if ($tok -ieq '-KeepExport') { $cursorKeepExport = $true; $i++; continue }
            if ($tok -ieq '-ExplicitChoice') { $cursorExplicitChoice = $true; $i++; continue }
            if ($tok -ieq '-Head' -and ($i + 1) -lt $argsRest.Count) { $cursorHead = [string]$argsRest[$i + 1]; $i += 2; continue }
            if ($tok -ieq '-Model' -and ($i + 1) -lt $argsRest.Count) { $cursorModel = [string]$argsRest[$i + 1]; $i += 2; continue }
            if ($tok -ieq '-BuilderModel' -and ($i + 1) -lt $argsRest.Count) { $cursorBuilderModel = [string]$argsRest[$i + 1]; $i += 2; continue }
            if ($tok -ieq '-ChoiceReason' -and ($i + 1) -lt $argsRest.Count) { $cursorChoiceReason = [string]$argsRest[$i + 1]; $i += 2; continue }
            if ($tok -ieq '-Cases' -and ($i + 1) -lt $argsRest.Count) { $cursorCases = [string]$argsRest[$i + 1]; $i += 2; continue }
            if ($tok -ieq '-Plan' -and ($i + 1) -lt $argsRest.Count) { $cursorPlan = [string]$argsRest[$i + 1]; $i += 2; continue }
            if ($tok -ieq '-TimeoutSec' -and ($i + 1) -lt $argsRest.Count) {
                $parsedTimeout = 0
                if (-not [int]::TryParse([string]$argsRest[$i + 1], [ref]$parsedTimeout) -or $parsedTimeout -lt 0) {
                    throw 'inspect cursor -TimeoutSec must be a number >= 0.'
                }
                $cursorTimeout = $parsedTimeout; $i += 2; continue
            }
        }
        if ($mode -eq 'boodle') {
            if ($tok -ieq '-NoImport') { $boodleNoImport = $true; $i++; continue }
            if ($tok -ieq '-CheckOnly') { $boodleCheckOnly = $true; $i++; continue }
            if ($tok -ieq '-Bot' -and ($i + 1) -lt $argsRest.Count) { $boodleBot = [string]$argsRest[$i + 1]; $i += 2; continue }
            if ($tok -ieq '-Attempt' -and ($i + 1) -lt $argsRest.Count) { $boodleAttempt = [string]$argsRest[$i + 1]; $i += 2; continue }
            if ($tok -ieq '-MaxSourceFiles' -and ($i + 1) -lt $argsRest.Count) {
                $parsedMax = 0
                if (-not [int]::TryParse([string]$argsRest[$i + 1], [ref]$parsedMax) -or $parsedMax -lt 0 -or $parsedMax -gt 20) {
                    throw 'inspect boodle -MaxSourceFiles must be an integer from 0 to 20.'
                }
                $boodleMaxFiles = $parsedMax; $i += 2; continue
            }
        }
        if ($mode -eq 'copilot') {
            if ($tok -ieq '-Hold') { $copilotHold = $true; $i++; continue }
            if ($tok -ieq '-NoImport') { $copilotNoImport = $true; $i++; continue }
            if ($tok -ieq '-CheckOnly') { $copilotCheckOnly = $true; $i++; continue }
            if ($tok -ieq '-UseProject') { $copilotUseProject = $true; $i++; continue }
            if ($tok -ieq '-NewChat') { $copilotNewChat = $true; $i++; continue }
            if ($tok -ieq '-PlanReview') { $copilotPlanReview = $true; $i++; continue }
            if ($tok -ieq '-Round2') { $copilotRound2 = $true; $i++; continue }
            if ($tok -ieq '-Url' -and ($i + 1) -lt $argsRest.Count) { $copilotUrl = [string]$argsRest[$i + 1]; $i += 2; continue }
            if ($tok -ieq '-TextFile' -and ($i + 1) -lt $argsRest.Count) { $copilotTextFile = [string]$argsRest[$i + 1]; $i += 2; continue }
            if ($tok -ieq '-File' -and ($i + 1) -lt $argsRest.Count) { [void]$copilotFiles.Add([string]$argsRest[$i + 1]); $i += 2; continue }
            if ($tok -ieq '-CopilotProject' -and ($i + 1) -lt $argsRest.Count) {
                $copilotProject = [string]$argsRest[$i + 1]; $i += 2; continue
            }
            if ($tok -ieq '-OlderThanHours' -and ($i + 1) -lt $argsRest.Count) {
                $parsedAge = 0.0
                if (-not [double]::TryParse([string]$argsRest[$i + 1], [ref]$parsedAge) -or $parsedAge -lt 0) {
                    throw 'inspect copilot cleanup -OlderThanHours must be a number >= 0.'
                }
                $copilotOlderThanHours = $parsedAge; $i += 2; continue
            }
            if ($tok -ieq '-MaxSourceFiles' -and ($i + 1) -lt $argsRest.Count) {
                $parsedMax = 0
                if (-not [int]::TryParse([string]$argsRest[$i + 1], [ref]$parsedMax) -or $parsedMax -lt 0 -or $parsedMax -gt 20) {
                    throw 'inspect copilot -MaxSourceFiles must be an integer from 0 to 20.'
                }
                $copilotMaxFiles = $parsedMax; $i += 2; continue
            }
        }
        if ($mode -eq 'prepare-code' -and $tok -ieq '-Reset') {
            $reset = $true
            $i++
            continue
        }
        if ($mode -eq 'prepare-code' -and $tok -ieq '-Base' -and ($i + 1) -lt $argsRest.Count) {
            $baseFromRest = [string]$argsRest[$i + 1]
            $i += 2
            continue
        }
        if ($mode -eq 'pre-push' -and $tok -ieq '-RemoteBranch' -and ($i + 1) -lt $argsRest.Count) {
            [void]$remoteBranches.Add([string]$argsRest[$i + 1])
            $i += 2
            continue
        }
        if ($mode -eq 'pre-push' -and $tok -ieq '-HeadSha' -and ($i + 1) -lt $argsRest.Count) {
            [void]$headShas.Add([string]$argsRest[$i + 1])
            $i += 2
            continue
        }
        if (($mode -eq 'pre-commit' -or $mode -eq 'pre-push') -and $tok -ieq '-RepoRoot' -and ($i + 1) -lt $argsRest.Count) {
            $repoRootFromRest = [string]$argsRest[$i + 1]
            $i += 2
            continue
        }
        if ($mode -eq 'loop' -and $tok -ieq '-Reset') {
            $reset = $true
            $i++
            continue
        }
        if ($mode -eq 'loop' -and $tok -ieq '-RunAll') {
            $runAll = $true
            $i++
            continue
        }
        if ($mode -eq 'loop' -and $tok -ieq '-MaxLoops' -and ($i + 1) -lt $argsRest.Count) {
            $parsedMaxLoops = 0
            if (-not [int]::TryParse([string]$argsRest[$i + 1], [ref]$parsedMaxLoops) -or $parsedMaxLoops -lt 1 -or $parsedMaxLoops -gt 20) {
                throw 'inspect loop -MaxLoops must be an integer from 1 to 20.'
            }
            $maxLoops = $parsedMaxLoops
            $i += 2
            continue
        }
        if ($mode -like 'loop-*') {
            if ($tok -ieq '-Affirm' -and ($i + 1) -lt $argsRest.Count) {
                [void]$loopAffirm.Add([string]$argsRest[$i + 1]); $i += 2; continue
            }
            if ($tok -ieq '-Defer' -and ($i + 1) -lt $argsRest.Count) {
                [void]$loopDefer.Add([string]$argsRest[$i + 1]); $i += 2; continue
            }
            if ($tok -ieq '-Reject' -and ($i + 1) -lt $argsRest.Count) {
                [void]$loopReject.Add([string]$argsRest[$i + 1]); $i += 2; continue
            }
            if ($tok -ieq '-FindingId' -and ($i + 1) -lt $argsRest.Count) {
                [void]$loopFindingId.Add([string]$argsRest[$i + 1]); $i += 2; continue
            }
            if ($tok -ieq '-PassThru') {
                $loopPassThru = $true; $i++; continue
            }
            if ($tok -ieq '-Mode' -and ($i + 1) -lt $argsRest.Count) {
                $loopRecordMode = [string]$argsRest[$i + 1]; $i += 2; continue
            }
            if ($tok -ieq '-Summary' -and ($i + 1) -lt $argsRest.Count) {
                $loopSummary = [string]$argsRest[$i + 1]; $i += 2; continue
            }
            if ($tok -ieq '-PackageId' -and ($i + 1) -lt $argsRest.Count) {
                $loopPackageId = [string]$argsRest[$i + 1]; $i += 2; continue
            }
        }
        if ($tok -ieq '-Latest') {
            $latest = $true
            $i++
            continue
        }
        if ($tok -ieq '-Path' -and ($i + 1) -lt $argsRest.Count) {
            $pathFromRest = [string]$argsRest[$i + 1]
            $i += 2
            continue
        }
        if (($mode -eq 'review') -and $tok -ieq '-Clipboard') {
            $reviewClipboard = $true
            $i++
            continue
        }
        if (($mode -eq 'review') -and $tok -ieq '-Text' -and ($i + 1) -lt $argsRest.Count) {
            $reviewText = [string]$argsRest[$i + 1]
            $i += 2
            continue
        }
        if ($tok -ieq '-Name' -and ($i + 1) -lt $argsRest.Count) {
            $nameFromRest = [string]$argsRest[$i + 1]
            $i += 2
            continue
        }
        if ($tok -ieq '-Base' -and ($i + 1) -lt $argsRest.Count) {
            $baseFromRest = [string]$argsRest[$i + 1]
            $i += 2
            continue
        }
        if (($mode -eq 'pack-only') -and $tok -ieq '-AllowStale') {
            $packAllowStale = $true
            $i++
            continue
        }
        if (($mode -eq 'pack-only') -and $tok -ieq '-ForceInclude' -and ($i + 1) -lt $argsRest.Count) {
            # Comma-separated or repeated -ForceInclude path [path...] until next -flag.
            $i++
            while ($i -lt $argsRest.Count -and -not ([string]$argsRest[$i]).StartsWith('-')) {
                foreach ($piece in @(([string]$argsRest[$i]) -split ',')) {
                    $p = $piece.Trim()
                    if (-not [string]::IsNullOrWhiteSpace($p)) { [void]$forceInclude.Add($p) }
                }
                $i++
            }
            continue
        }
        if ($tok -like '-*') {
            throw "Unknown inspect argument: $tok"
        }
        if (($mode -eq 'plan' -or ($mode -eq 'pack-only' -and $packMode -eq 'plan') -or ($mode -eq 'copilot' -and $copilotSub -eq 'plan') -or ($mode -eq 'boodle' -and $boodleSub -eq 'plan')) -and [string]::IsNullOrWhiteSpace($fragment)) {
            $fragment = $tok
            $i++
            continue
        }
        throw "Unexpected inspect argument: $tok"
    }

    if ($nameFromRest) { $projectName = $nameFromRest }
    $planPath = if ($pathFromRest) { $pathFromRest } elseif ($Path) { $Path } else { $null }
    $baseRev = if ($baseFromRest) { $baseFromRest } elseif ($Base) { $Base } else { $null }

    $common = @{}
    if ($WhatIfPreference) { $common.WhatIf = $true }

    switch ($mode) {
        'pack-only' {
            $packOnlyParams = @{
                Mode     = $packMode
                Name     = $projectName
                Latest   = $latest
                Path     = $planPath
                Fragment = $fragment
                Base     = $baseRev
            }
            if ($forceInclude.Count -gt 0) { $packOnlyParams.ForceInclude = @($forceInclude.ToArray()) }
            if ($packAllowStale) { $packOnlyParams.AllowStale = $true }
            return Invoke-MetraInspectPackOnly @packOnlyParams @common
        }
        'pack' {
            return Invoke-MetraInspectPack -Mode $packMode -Name $projectName @common
        }
        'plan' {
            return Invoke-MetraInspectPlan -Name $projectName -Latest:$latest -Path $planPath -Fragment $fragment @common
        }
        'copilot' {
            $copilotParams = @{
                Mode           = $copilotSub
                Name           = $projectName
                Latest         = $latest
                Path           = $planPath
                Fragment       = $fragment
                MaxSourceFiles = $copilotMaxFiles
                Hold           = $copilotHold
                NoImport       = $copilotNoImport
                CheckOnly      = $copilotCheckOnly
                UseProject     = $copilotUseProject
                NewChat        = $copilotNewChat
                OlderThanHours = $copilotOlderThanHours
                Action         = $copilotAction
                Url            = $copilotUrl
                TextFile       = $copilotTextFile
                File           = @($copilotFiles.ToArray())
                PlanReview     = $copilotPlanReview
                Round2         = $copilotRound2
            }
            if (-not [string]::IsNullOrWhiteSpace($copilotProject)) { $copilotParams.CopilotProject = $copilotProject }
            return Invoke-MetraInspectCopilotReview @copilotParams @common
        }
        'cursor' {
            $cursorParams = @{
                Name         = $projectName
                Base         = if ($baseRev) { $baseRev } else { 'HEAD~1' }
                Head         = $cursorHead
                Model        = $cursorModel
                BuilderModel = $cursorBuilderModel
                ChoiceReason = $cursorChoiceReason
                Plan         = if ($cursorPlan) { $cursorPlan } elseif ($planPath) { $planPath } else { '' }
                Cases        = $cursorCases
                TimeoutSec   = $cursorTimeout
            }
            if ($cursorIncludeWorkingTree) { $cursorParams.IncludeWorkingTree = $true }
            if ($cursorExplicitChoice) { $cursorParams.ExplicitChoice = $true }
            if ($cursorKeepExport) { $cursorParams.KeepExport = $true }
            return Invoke-MetraInspectCursorReview @cursorParams @common
        }
        'status' {
            $rows = @(Get-MetraInspectPortfolioStatus)
            $table = $rows | Select-Object project, source, reviewer,
                @{ n = 'status'; e = { if ($_.ready) { 'ready' } elseif (-not $_.valid) { 'error' } else { 'blocked' } } },
                @{ n = 'reasonOrBlockers'; e = {
                    $parts = @()
                    if ($_.reason) { $parts += $_.reason }
                    if ($_.blockers -and $_.blockers.Count -gt 0) { $parts += ($_.blockers -join ', ') }
                    $parts -join '; '
                } } | Format-Table -AutoSize | Out-String -Width 220
            Write-Host ($table.TrimEnd())
            return $rows
        }
        'boodle' {
            $boodleParams = @{
                Mode           = $boodleSub
                Action         = $boodleAction
                Attempt        = $boodleAttempt
                Name           = $projectName
                Latest         = $latest
                Path           = $planPath
                Fragment       = $fragment
                Bot            = $boodleBot
                MaxSourceFiles = $boodleMaxFiles
                NoImport       = $boodleNoImport
                CheckOnly      = $boodleCheckOnly
            }
            return Invoke-MetraInspectBoodleReview @boodleParams @common
        }
        'loop' {
            $loopParams = @{
                Name = $projectName
                Base = $baseRev
                Reset = $reset
                RunAll = $runAll
            }
            if ($maxLoops -gt 0) { $loopParams.MaxLoops = $maxLoops }
            return Invoke-MetraInspectReviewLoop @loopParams @common
        }
        'loop-decide' {
            return Invoke-MetraInspectReviewLoopDecide -Name $projectName -Affirm @($loopAffirm) -Defer @($loopDefer) -Reject @($loopReject) @common
        }
        'loop-package' {
            $pkgParams = @{
                Name = $projectName
                FindingId = @($loopFindingId)
                PassThru = $loopPassThru
            }
            return Invoke-MetraInspectReviewLoopPackage @pkgParams @common
        }
        'loop-record-fix' {
            if ([string]::IsNullOrWhiteSpace($loopRecordMode)) {
                throw 'inspect loop record-fix requires -Mode Dispatch or -Mode Inline (or Abandoned).'
            }
            $recParams = @{
                Name = $projectName
                Mode = $loopRecordMode
            }
            if ($null -ne $loopSummary) { $recParams.Summary = $loopSummary }
            if ($null -ne $loopPackageId) { $recParams.PackageId = $loopPackageId }
            return Invoke-MetraInspectReviewLoopRecordFix @recParams @common
        }
        'prepare-code' {
            $prepParams = @{
                Name  = $projectName
                Reset = $reset
            }
            if (-not [string]::IsNullOrWhiteSpace($baseRev)) { $prepParams.Base = $baseRev }
            return Invoke-MetraInspectPrepareCode @prepParams
        }
        'budget' {
            return Invoke-MetraInspectBudget -Name $projectName -Base $baseRev @common
        }
        'pre-commit' {
            $preCommitParams = @{ Name = $projectName }
            if (-not [string]::IsNullOrWhiteSpace($repoRootFromRest)) {
                $preCommitParams.RepoRoot = $repoRootFromRest
            }
            return Invoke-MetraInspectPreCommitHook @preCommitParams
        }
        'pre-push' {
            $prePushParams = @{ Name = $projectName }
            if ($remoteBranches.Count -gt 0) { $prePushParams.RemoteBranch = @($remoteBranches.ToArray()) }
            if ($headShas.Count -gt 0) { $prePushParams.HeadSha = @($headShas.ToArray()) }
            if (-not [string]::IsNullOrWhiteSpace($repoRootFromRest)) {
                $prePushParams.RepoRoot = $repoRootFromRest
            }
            return Invoke-MetraInspectPrePushHook @prePushParams
        }
        'review' {
            if ($reviewSub -eq 'import') {
                $importParams = @{ Name = $projectName }
                if ($planPath) { $importParams.Path = $planPath }
                if ($reviewClipboard) { $importParams.Clipboard = $true }
                if (-not [string]::IsNullOrWhiteSpace($reviewText)) { $importParams.Text = $reviewText }
                return Import-MetraInspectExternalReview @importParams @common
            }
            if ($reviewSub -eq 'status') {
                return Show-MetraInspectExternalReviewStatus -Name $projectName
            }
            throw 'inspect review requires import or status. Example: .\metra.ps1 inspect review import -Name Metra -Clipboard'
        }
        'gate' {
            if ($gateSub -eq 'affirm') {
                return Set-MetraInspectGateAffirm -Name $projectName @common
            }
            if ($gateSub -eq 'status') {
                return Show-MetraInspectGateStatus -Name $projectName
            }
            throw 'inspect gate requires affirm or status. Example: .\metra.ps1 inspect gate affirm -Name Metra'
        }
        'hooks' {
            if ($hookSub -ne 'install') {
                throw 'inspect hooks requires install. Example: .\metra.ps1 inspect hooks install'
            }
            $hookParams = @{}
            if ($common.ContainsKey('WhatIf')) { $hookParams.WhatIf = $common.WhatIf }
            if (-not [string]::IsNullOrWhiteSpace($projectName)) {
                $hookCtx = Resolve-MetraInspectProjectContext -Name $projectName -Mode diff
                if (-not $hookCtx.Ok) { throw $hookCtx.Error }
                # Named install: portfolio root + nested biteRepos; always set metra.project.
                $nestedParams = @{
                    ProjectName = [string]$hookCtx.Project
                    ProjectRoot = [string]$hookCtx.Root
                    MetraRoot   = Get-MetraRoot
                }
                if ($common.ContainsKey('WhatIf')) { $nestedParams.WhatIf = $common.WhatIf }
                return Install-MetraGitHooksForBiteRepos @nestedParams
            }
            return Install-MetraGitHooks @hookParams
        }
        default {
            return Invoke-MetraInspectDiff -Name $projectName -Base $baseRev @common
        }
    }
}

# --- Deprecated Bing-named aliases (vendor-neutral rename 2026-12-16). Prefer the Code/Gate names. ---
# Copy scriptblocks (keeps param blocks). Bare `fn { Target @PSBoundParameters }` does not bind named args.
${function:Invoke-MetraInspectPrepareForBing} = ${function:Invoke-MetraInspectPrepareCode}
${function:Get-MetraInspectBingPackProfile} = ${function:Get-MetraInspectCodePackProfile}
${function:Get-MetraInspectBingReviewArtifactNames} = ${function:Get-MetraInspectReviewArtifactNames}
${function:Test-MetraInspectBingReviewerRetrievalGate} = ${function:Test-MetraInspectReviewerRetrievalGate}
${function:Format-MetraInspectBingShareHandoff} = ${function:Format-MetraInspectShareHandoff}
${function:Publish-MetraInspectBingPackFromText} = ${function:Publish-MetraInspectCodePackFromText}
${function:Get-MetraInspectBingGatePath} = ${function:Get-MetraInspectGatePath}
${function:Get-MetraInspectBingGateRecord} = ${function:Get-MetraInspectGateRecord}
${function:Test-MetraInspectBingGateCommitAllowed} = ${function:Test-MetraInspectGateCommitAllowed}
${function:Set-MetraInspectBingGateAffirm} = ${function:Set-MetraInspectGateAffirm}
${function:Test-MetraInspectBingGateAffirmed} = ${function:Test-MetraInspectGateAffirmed}
${function:Show-MetraInspectBingGateStatus} = ${function:Show-MetraInspectGateStatus}
