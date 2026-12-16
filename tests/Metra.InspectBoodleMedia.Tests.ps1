#Requires -Version 7
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# BoodleBox media lane (plans/boodlebox-lane.plan.md bite 4). Run alone:
#   Invoke-Pester tests/Metra.InspectBoodleMedia.Tests.ps1

Describe 'Metra BoodleBox media lane' {
    BeforeAll {
        $metraRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
        Import-Module (Join-Path $metraRoot 'scripts\Metra.psd1') -Force
        $script:Saved = @{
            LOCALAPPDATA            = $env:LOCALAPPDATA
            METRA_BOODLEBOX_RUNTIME = $env:METRA_BOODLEBOX_RUNTIME
        }
        $env:LOCALAPPDATA = Join-Path $TestDrive 'localappdata-media'
        New-Item -ItemType Directory -Path $env:LOCALAPPDATA -Force | Out-Null

        $script:SamplePng = [byte[]](0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A) + ([byte[]]::new(1200))

        InModuleScope Metra {
            function script:New-MetraBoodleStubMediaReply {
                param(
                    [string[]]$Arguments,
                    [string[]]$ImageSrcs = @('https://box.boodle.ai/_next/image?url=https%3A%2F%2Fboodleai-public-image-prod.s3.us-east-2.amazonaws.com%2Fdemo.png'),
                    [string]$Attempt = '20261215T160000Z-abcdef'
                )
                $map = @{}
                for ($i = 0; $i -lt $Arguments.Count - 1; $i++) {
                    if ($Arguments[$i].StartsWith('--')) { $map[$Arguments[$i].Substring(2)] = $Arguments[$i + 1] }
                }
                $rt = (Get-MetraBoodlePaths).Runtime
                $replies = Join-Path $rt 'replies'
                New-Item -ItemType Directory -Path $replies -Force | Out-Null
                $replyFile = Join-Path $replies "$Attempt.md"
                $metaFile = Join-Path $replies "$Attempt.json"
                Set-Content -LiteralPath $replyFile -Value 'image reply'
                $imgs = @($ImageSrcs | ForEach-Object { @{ src = $_; loaded = $true } })
                $meta = [ordered]@{
                    attempt = $Attempt
                    bot     = $map['bot']
                    chat    = 'https://box.boodle.ai/c/bbbbbbbb-cccc-dddd-eeee-ffffffffffff'
                    images  = $imgs
                }
                $meta | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $metaFile
                $project = $map['project']
                @{ project = $project; mode = 'ask'; status = 'REPLY_READY'; attempt = $Attempt; bot = $map['bot']
                    chat = $meta.chat; replyFile = $replyFile; metaFile = $metaFile } |
                    ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $rt ("{0}.media.state.json" -f $project))
            }
        }
    }

    AfterAll {
        foreach ($k in $script:Saved.Keys) {
            if ($null -eq $script:Saved[$k]) { Remove-Item -Path ("env:{0}" -f $k) -ErrorAction SilentlyContinue }
            else { Set-Item -Path ("env:{0}" -f $k) -Value $script:Saved[$k] }
        }
    }

    BeforeEach {
        $env:METRA_BOODLEBOX_RUNTIME = Join-Path $TestDrive ('boodle-media-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $env:METRA_BOODLEBOX_RUNTIME -Force | Out-Null
        InModuleScope Metra {
            Mock Get-MetraProjectRegistry {
                [PSCustomObject]@{ projects = @(
                        [PSCustomObject]@{ name = 'Demo' },
                        [PSCustomObject]@{ name = 'Closed'; boodleAllowed = $false }
                    ) }
            }
            Mock Get-MetraConfig { [PSCustomObject]@{ boodlebox = [PSCustomObject]@{ imageBot = '@sdxl' } } }
        }
    }

    Context 'mediaOrigins and URL policy' {
        It 'seeds default mediaOrigins and merges config overrides' {
            InModuleScope Metra {
                $c = Get-MetraBoodleConfig
                $c.mediaOrigins | Should -Contain 'box.boodle.ai'
                $c.mediaOrigins | Should -Contain 'boodleai-public-image-prod.s3.us-east-2.amazonaws.com'
                $c.mediaOrigins | Should -Contain 'boodleai-dev-storage.s3.amazonaws.com'
                Mock Get-MetraConfig {
                    [PSCustomObject]@{ boodlebox = [PSCustomObject]@{ mediaOrigins = @('cdn.example.com') } }
                }
                $c2 = Get-MetraBoodleConfig
                $c2.mediaOrigins | Should -BeExactly @('cdn.example.com')
            }
        }

        It 'unwraps _next/image and requires the inner host on the allowlist' {
            InModuleScope Metra {
                $origins = Get-MetraBoodleMediaOrigins
                $inner = 'https://boodleai-public-image-prod.s3.us-east-2.amazonaws.com/path/x.png'
                $wrap = 'https://box.boodle.ai/_next/image?url=' + [uri]::EscapeDataString($inner) + '&w=512'
                $expanded = Expand-MetraBoodleMediaSrcUrls -Src $wrap
                $expanded.Count | Should -Be 2
                (Test-MetraBoodleMediaSrcAllowed -Src $wrap -Origins $origins).Ok | Should -BeTrue
                $badInner = 'https://box.boodle.ai/_next/image?url=' + [uri]::EscapeDataString('https://evil.example/x.png')
                (Test-MetraBoodleMediaSrcAllowed -Src $badInner -Origins $origins).Ok | Should -BeFalse
            }
        }

        It 'refuses http and hosts not on mediaOrigins' {
            InModuleScope Metra {
                $origins = Get-MetraBoodleMediaOrigins
                (Test-MetraBoodleMediaUrlAllowed -Url 'http://box.boodle.ai/x' -Origins $origins).Ok | Should -BeFalse
                (Test-MetraBoodleMediaUrlAllowed -Url 'https://other.example/x' -Origins $origins).Ok | Should -BeFalse
            }
        }

        It 'refuses localhost and private resolved hosts' {
            InModuleScope Metra {
                $origins = @('localhost', 'box.boodle.ai')
                (Test-MetraBoodleMediaUrlAllowed -Url 'https://localhost/x' -Origins $origins).Ok | Should -BeFalse
                (Test-MetraBoodleMediaHostPrivate -HostName '127.0.0.1') | Should -BeTrue
            }
        }
    }

    Context 'magic bytes and download validation' {
        It 'detects magic-byte mismatch as MEDIA_INVALID' {
            InModuleScope Metra {
                $bytes = [byte[]](0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A) + ([byte[]]::new(1200))
                (Test-MetraBoodleMediaMagicMatch -Bytes $bytes -Extension '.png') | Should -BeTrue
                (Test-MetraBoodleMediaMagicMatch -Bytes $bytes -Extension '.jpg') | Should -BeFalse
                Mock Invoke-MetraBoodleMediaHttpDownload {
                    [PSCustomObject]@{ Ok = $true; Status = 'OK'; Reason = ''; Bytes = $bytes }
                }
                $r = Invoke-MetraBoodleMediaFetchValidated -Src 'https://box.boodle.ai/a.png' -Origins (Get-MetraBoodleMediaOrigins)
                $r.Ok | Should -BeTrue
                $r.Extension | Should -Be '.png'
                $html = [byte[]][char[]]'<!DOCTYPE html>'
                Mock Invoke-MetraBoodleMediaHttpDownload {
                    [PSCustomObject]@{ Ok = $true; Status = 'OK'; Reason = ''; Bytes = $html + ([byte[]]::new(1200)) }
                }
                (Invoke-MetraBoodleMediaFetchValidated -Src 'https://box.boodle.ai/x' -Origins (Get-MetraBoodleMediaOrigins)).Ok | Should -BeFalse
            }
        }
    }

    Context 'Invoke-MetraBoodleMedia' {
        BeforeEach {
            $script:Repo = Join-Path $TestDrive ('media-repo-' + [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $script:Repo -Force | Out-Null
            $repo = $script:Repo
            InModuleScope Metra -Parameters @{ Repo = $repo } {
                param($Repo)
                Mock Get-MetraProject {
                    param($Name)
                    if ($Name -eq 'Demo' -or ($Name -is [array] -and $Name -contains 'Demo')) {
                        return @([PSCustomObject]@{ Name = 'Demo'; Path = $Repo; Shadowed = $false })
                    }
                    if ($Name -eq 'Closed' -or ($Name -is [array] -and $Name -contains 'Closed')) {
                        return @([PSCustomObject]@{ Name = 'Closed'; Path = $Repo; Shadowed = $false })
                    }
                    if ($Name -eq 'Metra' -or ($Name -is [array] -and $Name -contains 'Metra')) {
                        return @([PSCustomObject]@{ Name = 'Metra'; Path = $Repo; Shadowed = $false })
                    }
                    return @()
                }.GetNewClosure()
                Mock Get-MetraOrchestrationProject { [PSCustomObject]@{ Name = 'Metra'; Path = $Repo } }.GetNewClosure()
            }
        }

        It 'requires -Project and refuses opted-out projects' {
            InModuleScope Metra {
                { Invoke-MetraBoodleMedia -Prompt 'x' -Project ' ' } | Should -Throw '*-Project*'
                Mock Invoke-MetraBoodleDriver { 0 }
                (Invoke-MetraBoodleMedia -Prompt 'icon' -Project Closed -WarningAction SilentlyContinue).status | Should -Be 'PROJECT_OPTED_OUT'
                Should -Invoke Invoke-MetraBoodleDriver -Times 0
            }
        }

        It 'check-only validates outbound checks without sending' {
            InModuleScope Metra {
                Mock Invoke-MetraBoodleDriver { 0 }
                $r = Invoke-MetraBoodleMedia -Prompt 'A blue circle icon' -Project Demo -Bot '@sdxl' -CheckOnly -WarningAction SilentlyContinue 6>$null
                $r.status | Should -Be 'CHECK_OK'
                $r.bot | Should -Be '@sdxl'
                Should -Invoke Invoke-MetraBoodleDriver -Times 0
            }
        }

        It 'saves a validated image and sidecar under assets/generated' {
            $repo = $script:Repo
            InModuleScope Metra -Parameters @{ Repo = $repo; Png = $script:SamplePng } {
                param($Repo, $Png)
                Mock Invoke-MetraBoodleDriver {
                    param($Arguments)
                    New-MetraBoodleStubMediaReply -Arguments $Arguments
                    0
                }
                Mock Invoke-MetraBoodleMediaHttpDownload {
                    [PSCustomObject]@{ Ok = $true; Status = 'OK'; Reason = ''; Bytes = $Png }
                }
                $r = Invoke-MetraBoodleMedia -Prompt 'Simple red dot' -Project Demo -Bot '@sdxl' -WarningAction SilentlyContinue 6>$null
                $r.status | Should -Be 'MEDIA_READY'
                $r.saved.Count | Should -Be 1
                $r.saved[0] | Should -Match 'assets[\\/]generated[\\/].*\.png$'
                (Test-Path -LiteralPath $r.saved[0]) | Should -BeTrue
                (Test-Path -LiteralPath ($r.saved[0] + '.json')) | Should -BeTrue
                $meta = Get-Content -LiteralPath ($r.saved[0] + '.json') -Raw | ConvertFrom-Json
                $meta.bot | Should -Be '@sdxl'
                $meta.prompt | Should -Be 'Simple red dot'
                $meta.sha256 | Should -Match '^[0-9a-f]{64}$'
            }
        }
    }
}