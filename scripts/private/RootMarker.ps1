# Root markers - each project folder carries a .metra-root file that classifies it as
# work, personal, hybrid (Metra itself), or skip (not a project). The marker is the
# classification; where the folder sits on disk is informational.

$script:MetraRootMarkerFileName = '.metra-root'
$script:MetraRootMarkerValues = @('work', 'personal', 'hybrid', 'skip')

function Get-MetraRootMarkerPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ProjectPath
    )

    return (Join-Path $ProjectPath $script:MetraRootMarkerFileName)
}

function Read-MetraRootMarker {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ProjectPath
    )

    $markerPath = Get-MetraRootMarkerPath -ProjectPath $ProjectPath
    if (-not (Test-Path -LiteralPath $markerPath -PathType Leaf)) {
        return [PSCustomObject]@{ Value = $null; Status = 'unmarked'; Problem = 'no .metra-root marker' }
    }

    try {
        $raw = [System.IO.File]::ReadAllText($markerPath)
    }
    catch {
        return [PSCustomObject]@{ Value = $null; Status = 'invalid'; Problem = 'marker file is unreadable' }
    }

    $value = $raw.Trim().ToLowerInvariant()
    if ([string]::IsNullOrEmpty($value)) {
        return [PSCustomObject]@{ Value = $null; Status = 'invalid'; Problem = 'marker file is empty' }
    }
    if ($script:MetraRootMarkerValues -notcontains $value) {
        return [PSCustomObject]@{
            Value   = $value
            Status  = 'invalid'
            Problem = ("marker value '{0}' is not one of: {1}" -f $value, ($script:MetraRootMarkerValues -join ', '))
        }
    }

    return [PSCustomObject]@{ Value = $value; Status = 'ok'; Problem = $null }
}

function Get-MetraRootAuditRows {
    [CmdletBinding()]
    param(
        [object[]]$Roots
    )

    $rows = @()
    foreach ($root in @($Roots)) {
        if (-not $root -or -not $root.Exists) { continue }

        $dirs = @(Get-ChildItem -LiteralPath $root.Path -Directory -Force -ErrorAction SilentlyContinue | Sort-Object Name)
        foreach ($dir in $dirs) {
            $marker = Read-MetraRootMarker -ProjectPath $dir.FullName
            # work and personal markers are compared with the config root the folder sits under.
            # hybrid and skip are not compared. The marker decides the root (Get-MetraProjects),
            # so a mismatch means the folder sits under a root other than the one it belongs to.
            $comparable = $marker.Value -in @('work', 'personal')
            $mismatch = $comparable -and ($marker.Value -ne [string]$root.Name)
            $rows += [PSCustomObject]@{
                Name         = $dir.Name
                FolderRoot   = [string]$root.Name
                Marker       = $marker.Value
                Status       = $marker.Status
                RootMismatch = [bool]$mismatch
                Problem      = $marker.Problem
                Path         = $dir.FullName
            }
        }
    }

    return @($rows)
}
