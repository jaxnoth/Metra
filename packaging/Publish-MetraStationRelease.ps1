<#
.SYNOPSIS
    Publish a packed Metra Station zip + .sha256 as an immutable Azure Artifacts Universal Package.
.DESCRIPTION
    Requires METRA_STATION_PUBLISH_PAT (Packaging Read and Write). Refuses when that token equals
    the consumer METRA_STATION_READ_PAT. Refuses when the package version already exists.
    Packs first when -StationRoot is set (or uses -ZipPath/-Sha256Path). Reads the package back
    through the consumer path and writes a release record (no token).
.EXAMPLE
    $env:METRA_STATION_PUBLISH_PAT = '...'
    .\packaging\Publish-MetraStationRelease.ps1 -StationRoot C:\Projects\TicketTracker
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$StationRoot,
    [string]$ZipPath,
    [string]$Sha256Path,
    [Parameter(Mandatory)][string]$Organization,
    [string]$Project = 'Sandbox',
    [string]$Feed = 'stations',
    [string]$MetraRoot,
    [string]$RecordPath,
    [switch]$SkipPack
)

$ErrorActionPreference = 'Stop'

if (-not $MetraRoot) {
    $here = $PSScriptRoot
    $candidate = Split-Path -Parent $here
    if (Test-Path -LiteralPath (Join-Path $candidate 'metra.ps1')) {
        $MetraRoot = $candidate
    }
    else {
        throw 'Set -MetraRoot to the Metra checkout (folder with metra.ps1).'
    }
}

# Load Metra module for shared helpers (Get-MetraProp, Get-MetraRoot, …).
$moduleCandidates = @(
    (Join-Path $MetraRoot 'scripts\Metra.psm1'),
    (Join-Path $MetraRoot 'Metra.psm1')
)
$module = $moduleCandidates | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $module) {
    throw "Metra.psm1 not found under $MetraRoot (expected scripts\Metra.psm1)."
}
Import-Module $module -Force
# Station publish helpers are private; surface them in this script scope for the publisher CLI.
. (Join-Path $MetraRoot 'scripts\private\StationUpdates.ps1')

$publishPat = Get-MetraStationPublishPat
if ([string]::IsNullOrWhiteSpace($publishPat)) {
    throw 'METRA_STATION_PUBLISH_PAT is required (process env, Packaging Read and Write).'
}
$readPat = Get-MetraStationReadPat
if (-not [string]::IsNullOrWhiteSpace($readPat) -and [string]::Equals($publishPat, $readPat, [StringComparison]::Ordinal)) {
    throw 'Publish refused: METRA_STATION_PUBLISH_PAT must not equal the station read PAT.'
}

if ($StationRoot -and -not $SkipPack) {
    $packer = Join-Path $MetraRoot 'packaging\Pack-MetraStationRelease.ps1'
    if (-not (Test-Path -LiteralPath $packer)) {
        throw "Packer missing: $packer"
    }
    $StationRoot = (Resolve-Path -LiteralPath $StationRoot).Path
    & $packer -StationRoot $StationRoot
    if ($LASTEXITCODE -and $LASTEXITCODE -ne 0) {
        throw "Pack-MetraStationRelease.ps1 failed with exit $LASTEXITCODE"
    }
}

$descriptor = $null
if ($StationRoot) {
    $StationRoot = (Resolve-Path -LiteralPath $StationRoot).Path
    $descriptor = Get-Content -LiteralPath (Join-Path $StationRoot 'station.package.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $id = [string]$descriptor.id
    $version = [string]$descriptor.version
    $label = if ($id -eq 'tickettracker') { 'TicketTracker' } elseif ($id -eq 'codex') { 'Codex' } else { $id }
    if ([string]::IsNullOrWhiteSpace($ZipPath)) {
        $ZipPath = Join-Path $StationRoot ("build\out\{0}-{1}.zip" -f $label, $version)
    }
    if ([string]::IsNullOrWhiteSpace($Sha256Path)) {
        $Sha256Path = "$ZipPath.sha256"
    }
}

if ([string]::IsNullOrWhiteSpace($ZipPath) -or -not (Test-Path -LiteralPath $ZipPath)) {
    throw "Station zip missing: $ZipPath"
}
if ([string]::IsNullOrWhiteSpace($Sha256Path) -or -not (Test-Path -LiteralPath $Sha256Path)) {
    throw "SHA-256 sidecar missing: $Sha256Path"
}

$ZipPath = (Resolve-Path -LiteralPath $ZipPath).Path
$Sha256Path = (Resolve-Path -LiteralPath $Sha256Path).Path
$zipName = [IO.Path]::GetFileName($ZipPath)

if (-not $descriptor) {
    # Infer from zip name TicketTracker-0.1.0.zip
    if ($zipName -notmatch '^(?<label>.+)-(?<ver>\d+\.\d+\.\d+)\.zip$') {
        throw "Cannot infer version from zip name '$zipName'"
    }
    $version = $Matches['ver']
    $label = $Matches['label']
    $id = $label.ToLowerInvariant()
}
else {
    $id = [string]$descriptor.id
    $version = [string]$descriptor.version
}

if (-not (Test-MetraStationStableVersion -Version $version)) {
    throw "Package version must be MAJOR.MINOR.PATCH (got '$version')."
}
if (-not $zipName.EndsWith("-$version.zip", [StringComparison]::OrdinalIgnoreCase)) {
    throw "Zip name '$zipName' does not embed version $version."
}

$expectedHash = ((Get-Content -LiteralPath $Sha256Path -Raw).Trim() -split '\s+')[0].Trim().ToLowerInvariant()
if ($expectedHash -notmatch '^[a-f0-9]{64}$') {
    throw 'Local SHA-256 sidecar is malformed.'
}
$actualHash = (Get-FileHash -LiteralPath $ZipPath -Algorithm SHA256).Hash.ToLowerInvariant()
if ($actualHash -ne $expectedHash) {
    throw "Local zip SHA-256 mismatch before upload (expected $expectedHash, got $actualHash)."
}

$packageName = $id
$orgEsc = [uri]::EscapeDataString($Organization)
$projEsc = [uri]::EscapeDataString($Project)
$feedEsc = [uri]::EscapeDataString($Feed)
$headers = Get-MetraStationAzdoAuthHeader -Pat $publishPat

# Refuse existing version (list via feed API).
$listUri = "https://feeds.dev.azure.com/$orgEsc/$projEsc/_apis/packaging/Feeds/$feedEsc/packages?packageNameQuery=$([uri]::EscapeDataString($packageName))&includeAllVersions=true&api-version=7.1"
try {
    $list = Invoke-MetraStationFeedRest -Uri $listUri -Headers $headers -TimeoutSec 60
}
catch {
    throw "Failed to query feed for existing versions: $($_.Exception.Message)"
}
$packages = @()
if ($list -and $list.value) { $packages = @($list.value) }
$exact = @($packages | Where-Object { [string]::Equals([string]$_.name, $packageName, [StringComparison]::OrdinalIgnoreCase) })
foreach ($pkg in $exact) {
    foreach ($ver in @($pkg.versions)) {
        $vn = [string](Get-MetraProp -Object $ver -Name 'version' -Default '')
        $deleted = [bool](Get-MetraProp -Object $ver -Name 'isDeleted' -Default $false)
        if (-not $deleted -and [string]::Equals($vn, $version, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Publish refused: package '$packageName' version '$version' already exists on feed '$Feed'."
        }
    }
}

$stageDir = Join-Path $env:TEMP ("metra-station-publish-{0}-{1}" -f $packageName, ([guid]::NewGuid().ToString('n').Substring(0, 8)))
[void][System.IO.Directory]::CreateDirectory($stageDir)
Copy-Item -LiteralPath $ZipPath -Destination (Join-Path $stageDir $zipName) -Force
Copy-Item -LiteralPath $Sha256Path -Destination (Join-Path $stageDir ([IO.Path]::GetFileName($Sha256Path))) -Force

$az = Get-Command az -ErrorAction SilentlyContinue
if (-not $az) {
    Remove-Item -LiteralPath $stageDir -Recurse -Force -ErrorAction SilentlyContinue
    throw 'Azure CLI (az) is required to publish Universal Packages. Install Azure CLI with the azure-devops extension.'
}

if (-not $PSCmdlet.ShouldProcess("$Organization/$Project/$Feed/$packageName@$version", 'Publish Universal Package')) {
    Remove-Item -LiteralPath $stageDir -Recurse -Force -ErrorAction SilentlyContinue
    return [PSCustomObject]@{ ok = $false; skipped = $true }
}

# az artifacts uses AZURE_DEVOPS_EXT_PAT when set.
$prevPat = [string]$env:AZURE_DEVOPS_EXT_PAT
$env:AZURE_DEVOPS_EXT_PAT = $publishPat
try {
    & $az.Source artifacts universal publish `
        --organization "https://dev.azure.com/$Organization" `
        --project $Project `
        --scope project `
        --feed $Feed `
        --name $packageName `
        --version $version `
        --description ("Metra Station {0} {1}" -f $packageName, $version) `
        --path $stageDir
    if ($LASTEXITCODE -ne 0) {
        throw "az artifacts universal publish failed with exit $LASTEXITCODE"
    }
}
finally {
    if ([string]::IsNullOrWhiteSpace($prevPat)) {
        Remove-Item Env:\AZURE_DEVOPS_EXT_PAT -ErrorAction SilentlyContinue
    }
    else {
        $env:AZURE_DEVOPS_EXT_PAT = $prevPat
    }
    Remove-Item -LiteralPath $stageDir -Recurse -Force -ErrorAction SilentlyContinue
}

# Read back through the consumer path (requires read PAT).
$stationProbe = [PSCustomObject]@{
    id                 = $id
    sourceType         = 'azdoUniversalPackage'
    azdoOrganization   = $Organization
    azdoProject        = $Project
    feed               = $Feed
    package            = $packageName
    includePrerelease  = $false
    assetNamePattern   = ("{0}-*.zip" -f $(if ($label) { $label } else { $packageName }))
}
$verify = Get-MetraStationAzdoUniversalRelease -Station $stationProbe
if (-not $verify.ok) {
    throw "Publish uploaded but consumer resolve failed: $($verify.status) $($verify.message)"
}
if ($verify.version -ne $version) {
    throw "Publish uploaded but consumer selected version '$($verify.version)' instead of '$version'."
}

$verifyDir = Join-Path $env:TEMP ("metra-station-verify-{0}-{1}" -f $packageName, ([guid]::NewGuid().ToString('n').Substring(0, 8)))
[void][System.IO.Directory]::CreateDirectory($verifyDir)
try {
    $assets = Save-MetraStationAzdoPackageAssets `
        -ContentUrl $verify.packageContentUrl `
        -AssetNamePattern $stationProbe.assetNamePattern `
        -Version $version `
        -WorkDir $verifyDir `
        -Organization $Organization `
        -Project $Project `
        -Feed $Feed `
        -Package $packageName
    $readHash = (Get-FileHash -LiteralPath $assets.ZipPath -Algorithm SHA256).Hash.ToLowerInvariant()
    if ($readHash -ne $actualHash) {
        throw "Consumer read-back SHA-256 mismatch (published $actualHash, read $readHash)."
    }
}
finally {
    Remove-Item -LiteralPath $verifyDir -Recurse -Force -ErrorAction SilentlyContinue
}

$record = [PSCustomObject]@{
    packageName   = $packageName
    version       = $version
    sha256        = $actualHash
    organization  = $Organization
    project       = $Project
    feed          = $Feed
    assetName     = $zipName
    publishedAtUtc = [datetime]::UtcNow.ToString('o')
}
if ([string]::IsNullOrWhiteSpace($RecordPath)) {
    $RecordPath = Join-Path (Split-Path -Parent $ZipPath) ("{0}-{1}.release.json" -f $packageName, $version)
}
$recordJson = ($record | ConvertTo-Json -Depth 6) + "`r`n"
[System.IO.File]::WriteAllText($RecordPath, $recordJson, [System.Text.UTF8Encoding]::new($false))
Write-Host ("Published {0}@{1} sha256={2}" -f $packageName, $version, $actualHash)
Write-Host ("Release record: {0}" -f $RecordPath)

return [PSCustomObject]@{
    ok         = $true
    record     = $record
    recordPath = $RecordPath
}
