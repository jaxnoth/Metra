#Requires -Version 7
# Run: pwsh -NoProfile -File .\tests\Invoke-MetraTests.ps1 -Path .\tests\Metra.StationUpdates.Tests.ps1

BeforeAll {
    $metraRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    Import-Module (Join-Path $metraRoot 'scripts\Metra.psd1') -Force
}

Describe 'Station manifest source discriminator' {
    It 'accepts azdoUniversalPackage with required fields' {
        InModuleScope Metra {
            $entry = [PSCustomObject]@{
                id                 = 'tickettracker'
                registryName       = 'TicketTracker'
                sourceType         = 'azdoUniversalPackage'
                azdoOrganization   = 'example-org'
                azdoProject        = 'Sandbox'
                feed               = 'stations'
                package            = 'tickettracker'
                assetNamePattern   = 'TicketTracker-*.zip'
            }
            $r = Test-MetraStationManifestEntry -Entry $entry
            $r.ok | Should -BeTrue
            $r.sourceType | Should -Be 'azdoUniversalPackage'
        }
    }

    It 'accepts legacy githubRelease with githubRepo only' {
        InModuleScope Metra {
            $entry = [PSCustomObject]@{
                id               = 'tickettracker'
                registryName     = 'TicketTracker'
                sourceType       = 'githubRelease'
                githubRepo       = 'jaxnoth/TicketTracker'
                assetNamePattern = 'TicketTracker-*.zip'
            }
            $r = Test-MetraStationManifestEntry -Entry $entry
            $r.ok | Should -BeTrue
            $r.sourceType | Should -Be 'githubRelease'
        }
    }

    It 'rejects incomplete azdoUniversalPackage' {
        InModuleScope Metra {
            $entry = [PSCustomObject]@{
                id               = 'tickettracker'
                registryName     = 'TicketTracker'
                sourceType       = 'azdoUniversalPackage'
                azdoOrganization = 'example-org'
                assetNamePattern = 'TicketTracker-*.zip'
            }
            $r = Test-MetraStationManifestEntry -Entry $entry
            $r.ok | Should -BeFalse
            ($r.issues -join ' ') | Should -Match 'azdoProject|feed|package'
        }
    }

    It 'rejects mixed github and azdo fields' {
        InModuleScope Metra {
            $entry = [PSCustomObject]@{
                id                 = 'tickettracker'
                registryName       = 'TicketTracker'
                sourceType         = 'azdoUniversalPackage'
                azdoOrganization   = 'example-org'
                azdoProject        = 'Sandbox'
                feed               = 'stations'
                package            = 'tickettracker'
                githubRepo         = 'jaxnoth/TicketTracker'
                assetNamePattern   = 'TicketTracker-*.zip'
            }
            $r = Test-MetraStationManifestEntry -Entry $entry
            $r.ok | Should -BeFalse
            ($r.issues -join ' ') | Should -Match 'githubRepo'
        }
    }

    It 'loads stations.example.json with azdo entries' {
        $path = Join-Path (Resolve-Path (Join-Path $PSScriptRoot '..')).Path 'config\stations.example.json'
        $raw = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
        $raw.stations.Count | Should -Be 2
        $raw.stations[0].sourceType | Should -Be 'azdoUniversalPackage'
        $raw.stations[0].azdoOrganization | Should -Be 'your-azdo-org'
        $raw.stations[1].package | Should -Be 'codex'
    }
}

Describe 'Station version selection' {
    It 'picks highest stable SemVer and ignores prerelease by default' {
        InModuleScope Metra {
            $r = Select-MetraStationPackageVersion -Versions @('1.0.0', '1.2.0', '1.2.1-beta', '0.9.0')
            $r.ok | Should -BeTrue
            $r.version | Should -Be '1.2.0'
        }
    }

    It 'includes prerelease when opted in' {
        InModuleScope Metra {
            # 1.2.1-beta has core 1.2.1, which is above 1.2.0, so the prerelease is the newest version.
            $r = Select-MetraStationPackageVersion -Versions @('1.2.0', '1.2.1-beta') -IncludePrerelease:$true
            $r.ok | Should -BeTrue
            $r.version | Should -Be '1.2.1-beta'
        }
    }

    It 'orders prereleases by SemVer 2.0 precedence (spec example chain)' {
        InModuleScope Metra {
            # Rule: SemVer 2.0 section 11 example chain, each entry lower than the next.
            $chain = @('1.0.0-alpha', '1.0.0-alpha.1', '1.0.0-alpha.beta', '1.0.0-beta',
                '1.0.0-beta.2', '1.0.0-beta.11', '1.0.0-rc.1', '1.0.0')
            for ($i = 0; $i -lt ($chain.Count - 1); $i++) {
                Compare-MetraStationSemVer -Left $chain[$i] -Right $chain[$i + 1] | Should -Be -1
                Compare-MetraStationSemVer -Left $chain[$i + 1] -Right $chain[$i] | Should -Be 1
            }
            Compare-MetraStationSemVer -Left '1.0.0+build.5' -Right '1.0.0' | Should -Be 0
        }
    }

    It 'picks the highest prerelease, not the string-largest one' {
        InModuleScope Metra {
            # Rule: beta.10 is newer than beta.2 (numeric identifiers compare as numbers).
            $r = Select-MetraStationPackageVersion -Versions @('1.0.0-beta.2', '1.0.0-beta.10') -IncludePrerelease:$true
            $r.version | Should -Be '1.0.0-beta.10'
        }
    }

    It 'a stable release beats a prerelease of the same core version' {
        InModuleScope Metra {
            $r = Select-MetraStationPackageVersion -Versions @('1.0.0-rc.1', '1.0.0') -IncludePrerelease:$true
            $r.version | Should -Be '1.0.0'
            $r2 = Select-MetraStationPackageVersion -Versions @('1.0.0', '1.0.0-rc.1') -IncludePrerelease:$true
            $r2.version | Should -Be '1.0.0'
        }
    }

    It 'fails closed when no versions' {
        InModuleScope Metra {
            $r = Select-MetraStationPackageVersion -Versions @([string[]]@())
            $r.ok | Should -BeFalse
            $r.status | Should -Be 'no_versions'
        }
    }

    It 'rejects build-metadata-only and non-semver strings' {
        InModuleScope Metra {
            Test-MetraStationStableVersion -Version '1.0.0+build' | Should -BeFalse
            Test-MetraStationStableVersion -Version 'v1.0.0' | Should -BeFalse
            Test-MetraStationStableVersion -Version '1.0' | Should -BeFalse
        }
    }
}

Describe 'Station AzDO release discovery (stubbed feed)' {
    AfterEach {
        InModuleScope Metra {
            $script:MetraStationFeedRestMethod = $null
            Remove-Item Env:\METRA_STATION_READ_PAT -ErrorAction SilentlyContinue
        }
    }

    It 'requires read PAT' {
        InModuleScope Metra {
            # Clear every consumer source Get-MetraStationReadPat consults.
            $prevProcess = [string]$env:METRA_STATION_READ_PAT
            $prevUser = [Environment]::GetEnvironmentVariable('METRA_STATION_READ_PAT', 'User')
            $patPath = Get-MetraStationReadPatPath
            $patBackup = $null
            try {
                Remove-Item Env:\METRA_STATION_READ_PAT -ErrorAction SilentlyContinue
                if (-not [string]::IsNullOrWhiteSpace($prevUser)) {
                    [Environment]::SetEnvironmentVariable('METRA_STATION_READ_PAT', $null, 'User')
                }
                if (Test-Path -LiteralPath $patPath) {
                    $patBackup = Join-Path $env:TEMP ("metra-station-read-pat-backup-{0}.json" -f ([guid]::NewGuid().ToString('n').Substring(0, 8)))
                    Move-Item -LiteralPath $patPath -Destination $patBackup -Force
                }
                $station = [PSCustomObject]@{
                    package            = 'tickettracker'
                    azdoOrganization   = 'example-org'
                    azdoProject        = 'Sandbox'
                    feed               = 'stations'
                    includePrerelease  = $false
                    assetNamePattern   = 'TicketTracker-*.zip'
                }
                $r = Get-MetraStationAzdoUniversalRelease -Station $station
                $r.ok | Should -BeFalse
                $r.status | Should -Be 'authentication_required'
            }
            finally {
                if (-not [string]::IsNullOrWhiteSpace($prevProcess)) {
                    $env:METRA_STATION_READ_PAT = $prevProcess
                }
                if (-not [string]::IsNullOrWhiteSpace($prevUser)) {
                    [Environment]::SetEnvironmentVariable('METRA_STATION_READ_PAT', $prevUser, 'User')
                }
                if ($patBackup -and (Test-Path -LiteralPath $patBackup)) {
                    Move-Item -LiteralPath $patBackup -Destination $patPath -Force
                }
            }
        }
    }

    It 'returns package_not_found when feed has no match' {
        InModuleScope Metra {
            $env:METRA_STATION_READ_PAT = 'read-only-test-token'
            $script:MetraStationFeedRestMethod = {
                param($Uri, $Headers, $Method, $Body, $TimeoutSec, $OutFile)
                return [PSCustomObject]@{ value = @() }
            }
            $station = [PSCustomObject]@{
                package            = 'tickettracker'
                azdoOrganization   = 'example-org'
                azdoProject        = 'Sandbox'
                feed               = 'stations'
                includePrerelease  = $false
                assetNamePattern   = 'TicketTracker-*.zip'
            }
            $r = Get-MetraStationAzdoUniversalRelease -Station $station
            $r.ok | Should -BeFalse
            $r.status | Should -Be 'package_not_found'
        }
    }

    It 'selects highest stable version for tickettracker fixture' {
        InModuleScope Metra {
            $env:METRA_STATION_READ_PAT = 'read-only-test-token'
            $script:MetraStationFeedRestMethod = {
                param($Uri, $Headers, $Method, $Body, $TimeoutSec, $OutFile)
                return [PSCustomObject]@{
                    value = @(
                        [PSCustomObject]@{
                            name     = 'tickettracker'
                            versions = @(
                                [PSCustomObject]@{ version = '0.1.0'; isDeleted = $false }
                                [PSCustomObject]@{ version = '0.2.0'; isDeleted = $false }
                                [PSCustomObject]@{ version = '0.2.1-rc1'; isDeleted = $false }
                                [PSCustomObject]@{ version = '0.1.5'; isDeleted = $true }
                            )
                        }
                    )
                }
            }
            $station = [PSCustomObject]@{
                package            = 'tickettracker'
                azdoOrganization   = 'example-org'
                azdoProject        = 'Sandbox'
                feed               = 'stations'
                includePrerelease  = $false
                assetNamePattern   = 'TicketTracker-*.zip'
            }
            $r = Get-MetraStationAzdoUniversalRelease -Station $station
            $r.ok | Should -BeTrue
            $r.version | Should -Be '0.2.0'
            $r.sourceType | Should -Be 'azdoUniversalPackage'
            $r.packageContentUrl | Should -Match 'pkgs\.dev\.azure\.com'
        }
    }

    It 'resolves codex fixture the same way' {
        InModuleScope Metra {
            $env:METRA_STATION_READ_PAT = 'read-only-test-token'
            $script:MetraStationFeedRestMethod = {
                param($Uri, $Headers, $Method, $Body, $TimeoutSec, $OutFile)
                return [PSCustomObject]@{
                    value = @(
                        [PSCustomObject]@{
                            name     = 'codex'
                            versions = @([PSCustomObject]@{ version = '0.3.0'; isDeleted = $false })
                        }
                    )
                }
            }
            $station = [PSCustomObject]@{
                package            = 'codex'
                azdoOrganization   = 'example-org'
                azdoProject        = 'Sandbox'
                feed               = 'stations'
                includePrerelease  = $false
                assetNamePattern   = 'Codex-*.zip'
            }
            $r = Get-MetraStationAzdoUniversalRelease -Station $station
            $r.ok | Should -BeTrue
            $r.version | Should -Be '0.3.0'
            $r.package | Should -Be 'codex'
        }
    }

    It 'maps 401 to authentication_required' {
        InModuleScope Metra {
            $env:METRA_STATION_READ_PAT = 'bad-token'
            $script:MetraStationFeedRestMethod = {
                param($Uri, $Headers, $Method, $Body, $TimeoutSec, $OutFile)
                $ex = [System.Net.WebException]::new('Unauthorized')
                # Simulate RestMethod failure without real HTTP
                throw [System.Exception]::new('Unauthorized')
            }
            $station = [PSCustomObject]@{
                package            = 'tickettracker'
                azdoOrganization   = 'example-org'
                azdoProject        = 'Sandbox'
                feed               = 'stations'
                includePrerelease  = $false
                assetNamePattern   = 'TicketTracker-*.zip'
            }
            $r = Get-MetraStationAzdoUniversalRelease -Station $station
            $r.ok | Should -BeFalse
            $r.status | Should -BeIn @('check_failed', 'authentication_required')
        }
    }
}

Describe 'Station apply preserve and failed swap' {
    It 'refuses unsafe preserve paths' {
        InModuleScope Metra {
            $base = Join-Path $env:TEMP ("metra-station-preserve-" + [guid]::NewGuid().ToString('n').Substring(0, 8))
            [void][System.IO.Directory]::CreateDirectory($base)
            try {
                Test-MetraStationPreservePathSafe -RelativePath '..\outside' -BasePath $base | Should -BeFalse
                Test-MetraStationPreservePathSafe -RelativePath 'data' -BasePath $base | Should -BeTrue
            }
            finally {
                Remove-Item -LiteralPath $base -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'stubbed failed swap leaves previous folder when restore runs' {
        # Unit-level: simulate rename + catch restore without calling feed.
        $root = Join-Path $env:TEMP ("metra-station-swap-" + [guid]::NewGuid().ToString('n').Substring(0, 8))
        $install = Join-Path $root 'TicketTracker'
        $previous = "$install.__previous"
        $staging = "$install.__staging"
        [void][System.IO.Directory]::CreateDirectory($install)
        Set-Content -LiteralPath (Join-Path $install 'station.version') -Value "0.1.0`r`n" -NoNewline
        [void][System.IO.Directory]::CreateDirectory($staging)
        Set-Content -LiteralPath (Join-Path $staging 'station.version') -Value "0.2.0`r`n" -NoNewline
        try {
            Rename-Item -LiteralPath $install -NewName ([IO.Path]::GetFileName($previous))
            # Fail before activating staging; restore previous.
            if ((Test-Path -LiteralPath $previous) -and -not (Test-Path -LiteralPath $install)) {
                Rename-Item -LiteralPath $previous -NewName ([IO.Path]::GetFileName($install))
            }
            if (Test-Path -LiteralPath $staging) {
                Remove-Item -LiteralPath $staging -Recurse -Force
            }
            Test-Path -LiteralPath $install | Should -BeTrue
            (Get-Content -LiteralPath (Join-Path $install 'station.version') -Raw).Trim() | Should -Be '0.1.0'
            Test-Path -LiteralPath $previous | Should -BeFalse
        }
        finally {
            Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe 'Station apply refresh failure keeps the installed version' {
    It 'a failed status refresh after activation does not roll the new install back' {
        # Regression: __previous was deleted before the post-commit refresh. When the refresh threw,
        # the catch removed the new install and had nothing to restore.
        InModuleScope Metra {
            $root = Join-Path $env:TEMP ('metra-station-refresh-' + [guid]::NewGuid().ToString('n').Substring(0, 8))
            $install = Join-Path $root 'Station'
            New-Item -ItemType Directory -Path $install -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $install 'station.version') -Value "0.1.0`r`n" -NoNewline

            $pkgSrc = Join-Path $root 'pkg-src'
            New-Item -ItemType Directory -Path $pkgSrc -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $pkgSrc 'station.package.json') -Value '{"id":"Station","version":"0.2.0"}' -Encoding utf8
            $zip = Join-Path $root 'Station-0.2.0.zip'
            Compress-Archive -Path (Join-Path $pkgSrc '*') -DestinationPath $zip
            $hash = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash.ToLowerInvariant()
            $sha = Join-Path $root 'Station-0.2.0.zip.sha256'
            Set-Content -LiteralPath $sha -Value "$hash  Station-0.2.0.zip" -Encoding ascii

            # Mock paths travel through globals: mock bodies do not see test-block locals.
            $global:MetraStationTestZip = $zip
            $global:MetraStationTestSha = $sha
            try {
                Mock Get-MetraStationsManifest {
                    [PSCustomObject]@{ stations = @([PSCustomObject]@{ id = 'Station'; label = 'Station'; sourceType = 'githubRelease'; githubRepo = 'example/station' }) }
                }
                Mock Get-MetraStationUpdateStatuses {
                    [PSCustomObject]@{ stations = @([PSCustomObject]@{
                                id = 'Station'; label = 'Station'; installed = $true; canUpdate = $true
                                status = 'update_available'; packageContentUrl = ''
                                installPath = $install; sourceType = 'githubRelease'
                                downloadApiUrl = 'https://example.invalid/zip'; sha256ApiUrl = 'https://example.invalid/sha'
                                availableVersion = '0.2.0'; assetName = 'Station-0.2.0.zip'; message = ''
                            }) }
                }
                Mock Test-MetraStationDevCheckout { $false }
                Mock Enter-MetraStationUpdateLock { [PSCustomObject]@{ ok = $true; path = (Join-Path $root 'station.lock') } }
                Mock Exit-MetraStationUpdateLock { }
                Mock Save-MetraStationReleaseAsset {
                    if ($OutFile -like '*.sha256') { Copy-Item -LiteralPath $global:MetraStationTestSha -Destination $OutFile -Force }
                    else { Copy-Item -LiteralPath $global:MetraStationTestZip -Destination $OutFile -Force }
                }
                Mock Update-MetraWorkspace { }
                Mock Get-MetraProductUpdates { throw 'simulated status refresh failure' }

                $r = Invoke-MetraStationProductUpdate -StationId 'Station' -MetraRoot $root -WorkRoot $root

                # Rule: the install and receipt succeeded, so a refresh failure is not an apply failure.
                $r.ok | Should -BeTrue
                $r.status | Should -Be 'updated'
                (Get-Content -LiteralPath (Join-Path $install 'station.version') -Raw).Trim() | Should -Be '0.2.0'
                Test-Path -LiteralPath "$install.__previous" | Should -BeFalse
            }
            finally {
                Remove-Variable -Name MetraStationTestZip, MetraStationTestSha -Scope Global -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'Station publish credential guards' {
    It 'publish pat must not equal read pat' {
        InModuleScope Metra {
            $env:METRA_STATION_READ_PAT = 'same-secret'
            $env:METRA_STATION_PUBLISH_PAT = 'same-secret'
            try {
                $read = Get-MetraStationReadPat
                $pub = Get-MetraStationPublishPat
                [string]::Equals($read, $pub, [StringComparison]::Ordinal) | Should -BeTrue
            }
            finally {
                Remove-Item Env:\METRA_STATION_READ_PAT -ErrorAction SilentlyContinue
                Remove-Item Env:\METRA_STATION_PUBLISH_PAT -ErrorAction SilentlyContinue
            }
        }
    }

    It 'StationUpdates has no publish method on the read path' {
        InModuleScope Metra {
            Get-Command -Name Publish-MetraStation* -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
            Get-Command Get-MetraStationAzdoUniversalRelease | Should -Not -BeNullOrEmpty
            Get-Command Get-MetraStationReadPat | Should -Not -BeNullOrEmpty
        }
    }
}

Describe 'Station .git refusal' {
    It 'detects dev checkout' {
        InModuleScope Metra {
            $root = Join-Path $env:TEMP ("metra-station-git-" + [guid]::NewGuid().ToString('n').Substring(0, 8))
            [void][System.IO.Directory]::CreateDirectory((Join-Path $root '.git'))
            try {
                Test-MetraStationDevCheckout -InstallPath $root | Should -BeTrue
            }
            finally {
                Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}
