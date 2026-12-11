# Workspace folder ordering: the most recently committed projects first, the rest alphabetical.

function Get-MetraProjectLastCommitTime {
    <#
    .SYNOPSIS
        Returns the local time of a project's most recent commit, or $null when it has none.
    .DESCRIPTION
        Reads `git log -1 --format=%ct`. Unlike Get-ProjectLastActivity, this ignores file and
        folder write times, which fetches, `git status`, and Metra's own markers keep bumping.
    #>
    [CmdletBinding()]
    [OutputType([datetime])]
    param(
        [AllowEmptyString()][string]$Path
    )

    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath (Join-Path $Path '.git'))) {
        return $null
    }
    $out = & git -C $Path log -1 --format=%ct 2>$null
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace([string]$out)) {
        return $null
    }
    $seconds = 0L
    if (-not [long]::TryParse(([string]$out).Trim(), [ref]$seconds)) {
        return $null
    }
    return [DateTimeOffset]::FromUnixTimeSeconds($seconds).LocalDateTime
}

function Test-MetraLinkedWorktree {
    <#
    .SYNOPSIS
        True when the folder is a linked git worktree (its .git entry is a file, not a folder).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowEmptyString()][string]$Path
    )

    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    return (Test-Path -LiteralPath (Join-Path $Path '.git') -PathType Leaf)
}

function Get-MetraWorkspaceProjectOrder {
    <#
    .SYNOPSIS
        Orders workspace projects: the N most recently committed first, then the rest A-Z.
    .DESCRIPTION
        Cursor starts Remote Control workers for the first workspace folders only, so the
        folders listed first are the ones reachable remotely. Metra itself always sits above
        this list. Only projects with at least one git commit can take a recent slot; a
        non-git folder has no reliable activity signal and stays in the alphabetical block.
        A linked git worktree (`.git` is a file) is a temporary branch checkout of another
        project, so it stays alphabetical too instead of spending a slot on a duplicate.
        RecentFirst 0 returns plain alphabetical order.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][object[]]$Projects = @(),
        [ValidateRange(0, 1000)][int]$RecentFirst = 9
    )

    $all = @($Projects | Where-Object { $null -ne $_ })
    $alpha = @($all | Sort-Object -Property Name)
    if ($RecentFirst -eq 0 -or $all.Count -eq 0) {
        return [PSCustomObject]@{
            Projects = $alpha
            Recent   = @()
        }
    }

    $ranked = @(
        foreach ($project in $all) {
            if (Test-MetraLinkedWorktree -Path ([string]$project.Path)) { continue }
            $commit = Get-MetraProjectLastCommitTime -Path ([string]$project.Path)
            if ($null -ne $commit) {
                [PSCustomObject]@{
                    Name       = [string]$project.Name
                    LastCommit = $commit
                    Project    = $project
                }
            }
        }
    )
    $top = @(
        $ranked |
            Sort-Object -Property @{ Expression = 'LastCommit'; Descending = $true }, @{ Expression = 'Name'; Descending = $false } |
            Select-Object -First $RecentFirst
    )

    # Key by full path, not name: two roots can hold projects with the same folder name, and
    # ranking one of them must not drop the other. Ranked projects always have a path.
    $keyOf = {
        param($p)
        $path = [string]$p.Path
        if ([string]::IsNullOrWhiteSpace($path)) { return $null }
        return [System.IO.Path]::GetFullPath($path).TrimEnd('\', '/')
    }
    $topPaths = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in $top) { [void]$topPaths.Add((& $keyOf $entry.Project)) }
    $rest = @($alpha | Where-Object {
            $key = & $keyOf $_
            $null -eq $key -or -not $topPaths.Contains($key)
        })

    return [PSCustomObject]@{
        Projects = @(@($top | ForEach-Object { $_.Project }) + $rest)
        Recent   = @($top | ForEach-Object { [PSCustomObject]@{ Name = $_.Name; LastCommit = $_.LastCommit } })
    }
}
