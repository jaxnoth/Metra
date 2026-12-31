#Requires -Version 7
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# BoodleBox review lane (plans/boodlebox-lane.plan.md, bite 2). Run this file on its own:
#   Invoke-Pester tests/Metra.InspectBoodle.Tests.ps1
# Never as part of the full tests/ suite (2026-12-11: the full suite wiped %LOCALAPPDATA%\Metra).
# Every runtime, inspect slot, and share path points into $TestDrive; no browser or network is used.

Describe 'Metra BoodleBox review lane' {
    BeforeAll {
        $metraRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
        Import-Module (Join-Path $metraRoot 'scripts\Metra.psd1') -Force
        $script:Saved = @{
            LOCALAPPDATA            = $env:LOCALAPPDATA
            METRA_COPILOT_RUNTIME   = $env:METRA_COPILOT_RUNTIME
            METRA_BOODLEBOX_RUNTIME = $env:METRA_BOODLEBOX_RUNTIME
        }
        $env:LOCALAPPDATA = Join-Path $TestDrive 'localappdata'
        $env:METRA_COPILOT_RUNTIME = Join-Path $TestDrive 'copilot-runtime'
        $env:METRA_BOODLEBOX_RUNTIME = Join-Path $TestDrive 'boodle-runtime'
        # Existing review tests leave chats alone unless a delete-focused It opts in.
        $script:SavedDeleteEnv = $env:METRA_BOODLE_DELETE_AFTER_IMPORT
        $env:METRA_BOODLE_DELETE_AFTER_IMPORT = '0'
        New-Item -ItemType Directory -Path $env:LOCALAPPDATA, $env:METRA_COPILOT_RUNTIME, $env:METRA_BOODLEBOX_RUNTIME -Force | Out-Null

        # Test helper in the module scope, so mocks can call it: what a stub BoodleBox driver leaves behind for one
        # valid diff review (submission manifest, review file, REVIEW_READY state).
        InModuleScope Metra {
            function script:New-MetraBoodleStubReview {
                param([string[]]$Arguments, [string]$Hash)
                $map = @{}
                for ($i = 0; $i -lt $Arguments.Count - 1; $i++) {
                    if ($Arguments[$i].StartsWith('--')) { $map[$Arguments[$i].Substring(2)] = $Arguments[$i + 1] }
                }
                $rt = (Get-MetraBoodlePaths).Runtime
                $attempt = '20261215T140000Z-eeeeee'
                New-Item -ItemType Directory -Path (Join-Path $rt 'submissions'), (Join-Path $rt 'replies') -Force | Out-Null
                $sub = [ordered]@{
                    attempt = $attempt; project = $map['project']; lane = 'review'; kind = 'diff'; bot = $map['bot']
                    hashField = 'contentHash'; hash = $map['hash']; gate = [ordered]@{ branch = $map['gate-branch']; head = $map['gate-head'] }
                    trigger = $map['trigger']; copilotChat = $map['copilot-chat']
                }
                $sub | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $rt "submissions\$attempt.json")
                $review = Join-Path $rt "replies\$attempt-review.md"
                @(
                    '## Demo External Review', "reviewer: BoodleBox $($map['bot'])", 'reviewType: diff', 'project: Demo',
                    "contentHash: $Hash", 'verdict: changes-requested', 'reviewDepth: L1', 'evidenceInspected: scripts/private/Ntfy.ps1',
                    '', '### Verified', '- function A is defined', '', '### Findings', '- Low | scripts/private/Ntfy.ps1 | no help block', '',
                    'NEEDS_SOURCE: NONE'
                ) -join "`n" | Set-Content -LiteralPath $review
                @{ project = 'Demo'; mode = 'review'; status = 'REVIEW_READY'; attempt = $attempt; bot = $map['bot']
                    chat = 'https://box.boodle.ai/c/11111111-2222-3333-4444-555555555555'; verdict = 'changes-requested'; reviewFile = $review
                    acceptance = @{ sent = $true; complete = $true; valid = $true; accepted = $false } } |
                    ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $rt 'Demo.review-diff.state.json')
            }
        }
    }

    AfterAll {
        foreach ($k in $script:Saved.Keys) {
            if ($null -eq $script:Saved[$k]) { Remove-Item -Path ("env:{0}" -f $k) -ErrorAction SilentlyContinue }
            else { Set-Item -Path ("env:{0}" -f $k) -Value $script:Saved[$k] }
        }
        if ($null -eq $script:SavedDeleteEnv) { Remove-Item Env:METRA_BOODLE_DELETE_AFTER_IMPORT -ErrorAction SilentlyContinue }
        else { $env:METRA_BOODLE_DELETE_AFTER_IMPORT = $script:SavedDeleteEnv }
    }

    BeforeEach {
        # Fresh runtimes and registry per test.
        $env:METRA_BOODLEBOX_RUNTIME = Join-Path $TestDrive ('boodle-' + [guid]::NewGuid().ToString('N'))
        $env:METRA_COPILOT_RUNTIME = Join-Path $TestDrive ('copilot-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $env:METRA_BOODLEBOX_RUNTIME, $env:METRA_COPILOT_RUNTIME -Force | Out-Null
        InModuleScope Metra {
            Mock Get-MetraProjectRegistry {
                [PSCustomObject]@{ projects = @(
                        [PSCustomObject]@{ name = 'Demo'; boodleNeverSendExempt = @('scripts/private/**'); boodleNeverSend = @('docs/hr/**')
                            boodlePersonalPatterns = @('\bSTU-\d{6}\b') },
                        [PSCustomObject]@{ name = 'Closed'; boodleAllowed = $false },
                        [PSCustomObject]@{ name = 'Plain' }
                    ) }
            }
            Mock Get-MetraConfig { [PSCustomObject]@{ boodlebox = [PSCustomObject]@{ reviewBot = '@chatgpt-6.1' } } }
        }
    }

    Context 'config' {
        It 'fills defaults and takes overrides from metra.config.json' {
            InModuleScope Metra {
                $c = Get-MetraBoodleConfig
                $c.enabled | Should -BeTrue
                $c.autoFallback | Should -BeTrue
                $c.researchBot | Should -Be '@perplexity'
                $c.mediaOrigins | Should -Contain 'box.boodle.ai'
                $c.replyTimeoutSec | Should -Be 900
                Mock Get-MetraConfig { [PSCustomObject]@{ boodlebox = [PSCustomObject]@{ autoFallback = $false; reviewBot = '@claude55-opus' } } }
                $c2 = Get-MetraBoodleConfig
                $c2.autoFallback | Should -BeFalse
                $c2.reviewBot | Should -Be '@claude55-opus'
            }
        }

        It 'keeps the runtime under the redirected test folder' {
            InModuleScope Metra {
                (Get-MetraBoodlePaths).Runtime | Should -Be $env:METRA_BOODLEBOX_RUNTIME
                (Get-MetraBoodlePaths).Runtime | Should -BeLike "$TestDrive*"
            }
        }
    }

    Context 'never-send list' {
        It 'refuses default patterns at any depth' {
            InModuleScope Metra {
                foreach ($p in @('.env', 'app/.env.local', 'certs/site.pfx', 'keys/id.pem', 'x/server.key', 'secrets/a.txt',
                        'app/secrets/b/c.json', 'data/private/notes.md', 'metra.local.json', 'projects.personal.json',
                        'docs/profile-sync.local.json')) {
                    Get-MetraBoodleNeverSendMatch -RelativePath $p -Project Plain | Should -Not -BeNullOrEmpty -Because $p
                }
                foreach ($p in @('scripts/public/Run.ps1', 'docs/keys.md', 'environment.md', 'README.md')) {
                    Get-MetraBoodleNeverSendMatch -RelativePath $p -Project Plain | Should -BeNullOrEmpty -Because $p
                }
            }
        }

        It 'an exemption lifts only the folder rule for the named path; file rules and the project''s own rules stay' {
            InModuleScope Metra {
                Get-MetraBoodleNeverSendMatch -RelativePath 'scripts/private/Inspect.ps1' -Project Plain | Should -Match 'private'
                Get-MetraBoodleNeverSendMatch -RelativePath 'scripts/private/Inspect.ps1' -Project Demo | Should -BeNullOrEmpty
                Get-MetraBoodleNeverSendMatch -RelativePath 'data/private/x.md' -Project Demo | Should -Match 'private'
                Get-MetraBoodleNeverSendMatch -RelativePath 'docs/hr/review.md' -Project Demo | Should -Match 'project rule'
                Get-MetraBoodleNeverSendMatch -RelativePath 'scripts\private\.env' -Project Demo | Should -Match 'env'
                Get-MetraBoodleNeverSendMatch -RelativePath 'scripts/private/cert.pem' -Project Demo | Should -Match 'pem'
            }
        }
    }

    Context 'personal-data check' {
        It 'refuses SSNs, card numbers, dates of birth, contact lists and project patterns' {
            InModuleScope Metra {
                (Test-MetraOutboundPersonalData -Text ('SSN ' + ('123', '45', '6789' -join '-'))).Refuse | Should -BeTrue
                (Test-MetraOutboundPersonalData -Text ('card ' + ('4111', '1111', '1111', '1111' -join ' '))).Refuse | Should -BeTrue
                (Test-MetraOutboundPersonalData -Text ('card ' + ('4111', '1111', '1111', '1112' -join ' '))).Refuse | Should -BeFalse
                (Test-MetraOutboundPersonalData -Text (('D', 'OB: ' -join '') + ('04', '12', '1998' -join '/'))).Refuse | Should -BeTrue
                (Test-MetraOutboundPersonalData -Text ((('a', 'x.org'), ('b', 'x.org'), ('c', 'y.org'), ('d', 'z.org') | ForEach-Object { $_ -join '@' }) -join ' ')).Refuse | Should -BeTrue
                (Test-MetraOutboundPersonalData -Text ((('a', 'x.org'), ('b', 'x.org'), ('c', 'y.org'), ('noreply', 'anthropic.com'), ('dev', 'example.com') | ForEach-Object { $_ -join '@' }) -join ' ')).Refuse | Should -BeFalse
                (Test-MetraOutboundPersonalData -Text ((101..104 | ForEach-Object { '317', '555', ('0' + $_) -join '-' }) -join ' ')).Refuse | Should -BeTrue
                $r = Test-MetraOutboundPersonalData -Text ('student ' + ('STU', '123456' -join '-')) -ExtraPatterns @('\bSTU-\d{6}\b')
                $r.Refuse | Should -BeTrue
                $r.Reasons -join ' ' | Should -Not -Match '123456'
            }
        }

        It 'lets ordinary pack text through (hashes, timestamps, version numbers)' {
            InModuleScope Metra {
                $text = "contentHash: $('a1' * 32)`nattempt 20261212T221513Z-d1b89a at 2026-12-12 17:16:10`nversion 1.2.3`nexit 4111111111111111x"
                (Test-MetraOutboundPersonalData -Text $text).Refuse | Should -BeFalse
            }
        }
    }

    Context 'outbound checks in order' {
        It 'names the first failing check' {
            InModuleScope Metra {
                $clean = [PSCustomObject]@{ Label = 'pack'; Text = 'function A {}' }
                (Test-MetraBoodleOutbound -Project Plain -Paths @('src/a.ps1') -Texts @($clean)).Status | Should -Be 'OUTBOUND_OK'
                $secret = [PSCustomObject]@{ Label = 'pack'; Text = 'token ghp_' + ('A' * 30) }
                $pii = [PSCustomObject]@{ Label = 'pack'; Text = ('SSN ' + ('123', '45', '6789' -join '-')) }
                (Test-MetraBoodleOutbound -Project Plain -Paths @('.env') -Texts @($secret, $pii)).Status | Should -Be 'NEVER_SEND'
                (Test-MetraBoodleOutbound -Project Plain -Paths @('a.ps1') -Texts @($secret, $pii)).Status | Should -Be 'SECRETS_REFUSED'
                (Test-MetraBoodleOutbound -Project Plain -Paths @('a.ps1') -Texts @($pii)).Status | Should -Be 'PERSONAL_DATA'
                (Test-MetraBoodleOutbound -Project Demo -Texts @([PSCustomObject]@{ Label = 'p'; Text = ('STU', '654321' -join '-') })).Status | Should -Be 'PERSONAL_DATA'
            }
        }
    }

    Context 'readiness and fallback eligibility' {
        It 'becomes ready only after one diff and one plan review are Accepted' {
            InModuleScope Metra {
                Test-MetraBoodleLaneReady -Lane review | Should -BeFalse
                Add-MetraBoodleAcceptance -Kind diff -Attempt '20261215T100000Z-aaaaaa' -Project Demo | Should -BeFalse
                Test-MetraBoodleLaneReady -Lane review | Should -BeFalse
                Add-MetraBoodleAcceptance -Kind plan -Attempt '20261215T110000Z-bbbbbb' -Project Demo | Should -BeTrue
                Test-MetraBoodleLaneReady -Lane review | Should -BeTrue
                Test-MetraBoodleLaneReady -Lane research | Should -BeFalse
                Add-MetraBoodleAcceptance -Kind diff -Attempt '20261215T120000Z-cccccc' -Project Demo | Should -BeFalse
                @((Get-MetraBoodleReadiness).review.attempts) | Should -Be @('20261215T100000Z-aaaaaa', '20261215T110000Z-bbbbbb')
            }
        }

        It 'falls back only on Copilot-side failures, with the lane ready and autoFallback on' {
            InModuleScope Metra {
                (Test-MetraBoodleFallbackEligible -CopilotStatus 'DRIVER_ERROR').Reason | Should -Match 'LANE_NOT_READY'
                $null = Add-MetraBoodleAcceptance -Kind diff -Attempt '20261215T100000Z-aaaaaa' -Project Demo
                $null = Add-MetraBoodleAcceptance -Kind plan -Attempt '20261215T110000Z-bbbbbb' -Project Demo
                foreach ($s in @('COPILOT_REFUSED', 'AUTH_NEEDED', 'REPLY_TIMEOUT', 'DRIVER_ERROR', 'PROJECT_MISSING')) {
                    (Test-MetraBoodleFallbackEligible -CopilotStatus $s).Eligible | Should -BeTrue -Because $s
                }
                foreach ($s in @('BUSY', 'POST_SEND_UNRESOLVED', 'SEND_BLOCKED', 'NO_VERIFIED_CHAT', 'REPLY_INCOMPLETE',
                        'ROUND2_NEEDS_ATTENTION', 'PACK_INCOMPLETE', 'DRIVER_EXIT_9', 'REVIEW_READY', 'WHATIF', '')) {
                    (Test-MetraBoodleFallbackEligible -CopilotStatus $s).Eligible | Should -BeFalse -Because $s
                }
                Mock Get-MetraConfig { [PSCustomObject]@{ boodlebox = [PSCustomObject]@{ autoFallback = $false } } }
                (Test-MetraBoodleFallbackEligible -CopilotStatus 'DRIVER_ERROR').Eligible | Should -BeFalse
                Mock Get-MetraConfig { [PSCustomObject]@{ boodlebox = [PSCustomObject]@{ enabled = $false } } }
                (Test-MetraBoodleFallbackEligible -CopilotStatus 'DRIVER_ERROR').Eligible | Should -BeFalse
            }
        }
    }

    Context 'diff lane with a temporary git repository' {
        BeforeEach {
            $env:METRA_BOODLE_DELETE_AFTER_IMPORT = '0'
            $script:Hash = 'b' * 64
            $script:Repo = Join-Path $TestDrive ('repo-' + [guid]::NewGuid().ToString('N'))
            $script:StateRoot = Join-Path $TestDrive ('inspect-' + [guid]::NewGuid().ToString('N'))
            $slot = Join-Path $script:StateRoot 'Demo'
            New-Item -ItemType Directory -Path (Join-Path $script:Repo 'scripts\private'), $slot -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $script:Repo 'scripts\private\Ntfy.ps1') -Value 'function A {}'
            & git -C $script:Repo init -q -b bite/demo/x 2>$null
            & git -C $script:Repo -c user.email=t@example.com -c user.name=t add -A 2>$null
            & git -C $script:Repo -c user.email=t@example.com -c user.name=t commit -q -m init 2>$null
            Set-Content -LiteralPath (Join-Path $slot 'handoff.md') -Value ("Project: Demo`ncontentHash: {0}`n" -f $script:Hash)
            Set-Content -LiteralPath (Join-Path $slot 'review-manifest.md') -Value 'manifest'
            Set-Content -LiteralPath (Join-Path $slot 'review-state.md') -Value 'state'
            Set-Content -LiteralPath (Join-Path $slot 'pack-diff.md') -Value "Files: scripts/private/Ntfy.ps1`n"
            $repo = $script:Repo; $hash = $script:Hash; $stateRoot = $script:StateRoot
            InModuleScope Metra -Parameters @{ Repo = $repo; Hash = $hash; StateRoot = $stateRoot } {
                param($Repo, $Hash, $StateRoot)
                Mock Resolve-MetraInspectProjectContext { [PSCustomObject]@{ Ok = $true; Project = 'Demo'; Root = $Repo; Error = $null } }.GetNewClosure()
                Mock Get-MetraInspectDiffContentHash { $Hash }.GetNewClosure()
                Mock Get-MetraInspectStateRoot { $StateRoot }.GetNewClosure()
                Mock Get-MetraInspectPackPath { Join-Path (Join-Path $StateRoot 'Demo') 'pack-diff.md' }.GetNewClosure()
                Mock Get-LoomShipState { $null }
                Mock Set-MetraInspectGateAffirm { throw 'gate must never be affirmed by the BoodleBox lane' }
                Mock Get-MetraInspectDiffAssessFreshness { [PSCustomObject]@{ Fresh = $true; Source = 'assess'; ContentHash = $Hash; AssessHash = $Hash; LiveHash = $Hash; Detail = '' } }.GetNewClosure()
            }
        }

        It 'refuses to send when the assess hash no longer matches the tree' {
            InModuleScope Metra {
                Mock Get-MetraInspectDiffAssessFreshness { [PSCustomObject]@{ Fresh = $false; Source = 'assess'; ContentHash = ('b' * 64); AssessHash = ('b' * 64); LiveHash = ('d' * 64); Detail = 'The code changed since the last assess.' } }
                Mock Invoke-MetraBoodleDriver { 0 }
                { Invoke-MetraInspectBoodleReview -Name Demo } | Should -Throw -ExpectedMessage '*code changed since the last assess*'
                Should -Invoke Invoke-MetraBoodleDriver -Times 0
            }
        }

        It 'rejects a review as stale when the tree changed while it ran, and files nothing' {
            $hash = $script:Hash
            InModuleScope Metra -Parameters @{ Hash = $hash } {
                param($Hash)
                $script:StubHash = $Hash
                $script:FreshCalls = 0
                # Fresh when the pack is sent, stale when the review comes back.
                Mock Get-MetraInspectDiffAssessFreshness {
                    $script:FreshCalls++
                    $isFresh = ($script:FreshCalls -eq 1)
                    [PSCustomObject]@{ Fresh = $isFresh; Source = 'assess'; ContentHash = $script:StubHash; AssessHash = $script:StubHash; LiveHash = $(if ($isFresh) { $script:StubHash } else { 'e' * 64 }); Detail = $(if ($isFresh) { '' } else { 'The code changed since the last assess.' }) }
                }
                Mock Import-MetraInspectExternalReview { throw 'must not import' }
                Mock Invoke-MetraBoodleDriver {
                    param($Arguments)
                    New-MetraBoodleStubReview -Arguments $Arguments -Hash $script:StubHash
                    0
                }
                $r = Invoke-MetraInspectBoodleReview -Name Demo -WarningAction SilentlyContinue 6>$null
                $r.status | Should -Be 'REVIEW_STALE'
                ($r.reasons -join ' ') | Should -Match 'no longer matches the reviewed hash'
                Should -Invoke Import-MetraInspectExternalReview -Times 0
            }
        }

        It 'BoodleBox import goes through the shared import, which refuses a dirty tree under a bound ship hash (<Case>)' -ForEach @(
            @{ Case = 'dirty'; Clean = $false }
            @{ Case = 'clean'; Clean = $true }
        ) {
            $hash = $script:Hash; $repo = $script:Repo
            InModuleScope Metra -Parameters @{ Hash = $hash; Clean = $Clean; Repo = $repo } {
                param($Hash, $Clean, $Repo)
                $script:StubHash = $Hash
                $script:StubClean = $Clean
                # Reviewed-identity freshness passes (bound ship); working-tree cleanliness is separate.
                Mock Get-MetraInspectDiffAssessFreshness { [PSCustomObject]@{ Fresh = $true; Source = 'ship'; ContentHash = $script:StubHash; AssessHash = ''; LiveHash = ''; Detail = '' } }
                Mock Test-MetraInspectWorkingTreeClean {
                    if ($script:StubClean) { [PSCustomObject]@{ Clean = $true; Detail = '' } }
                    else { [PSCustomObject]@{ Clean = $false; Detail = 'dirty: scripts/private/Ntfy.ps1' } }
                }
                Mock Invoke-MetraBoodleDriver {
                    param($Arguments)
                    New-MetraBoodleStubReview -Arguments $Arguments -Hash $script:StubHash
                    0
                }
                $r = Invoke-MetraInspectBoodleReview -Name Demo -WarningAction SilentlyContinue 6>$null
                Should -Invoke Test-MetraInspectWorkingTreeClean -Times 1 -Exactly -ParameterFilter { $Root -eq $Repo }
                if ($Clean) {
                    $r.importError | Should -BeNullOrEmpty
                    $r.imported | Should -BeTrue
                }
                else {
                    $r.imported | Should -BeFalse
                    $r.importError | Should -Match 'uncommitted changes the bound ship review does not cover'
                    $r.importError | Should -Match 'Ntfy.ps1'
                }
            }
        }

        It 'an assess-based import does not run the separate working-tree check' {
            $hash = $script:Hash
            InModuleScope Metra -Parameters @{ Hash = $hash } {
                param($Hash)
                $script:StubHash = $Hash
                Mock Test-MetraInspectWorkingTreeClean { throw 'assess freshness already rehashes the live tree' }
                Mock Invoke-MetraBoodleDriver {
                    param($Arguments)
                    New-MetraBoodleStubReview -Arguments $Arguments -Hash $script:StubHash
                    0
                }
                $r = Invoke-MetraInspectBoodleReview -Name Demo -WarningAction SilentlyContinue 6>$null
                $r.status | Should -Not -Be 'REVIEW_STALE'
                Should -Invoke Test-MetraInspectWorkingTreeClean -Times 0
            }
        }

        It 'refuses a stale pack and never launches the driver' {
            InModuleScope Metra {
                Mock Get-MetraInspectDiffContentHash { 'c' * 64 }
                Mock Invoke-MetraBoodleDriver { 0 }
                { Invoke-MetraInspectBoodleReview -Name Demo } | Should -Throw -ExpectedMessage '*stale*'
                Should -Invoke Invoke-MetraBoodleDriver -Times 0
            }
        }

        It 'refuses an opted-out project and a pack listing a never-send file' {
            $slot = Join-Path $script:StateRoot 'Demo'
            InModuleScope Metra -Parameters @{ Slot = $slot } {
                param($Slot)
                Mock Invoke-MetraBoodleDriver { 0 }
                Mock Resolve-MetraInspectProjectContext { [PSCustomObject]@{ Ok = $true; Project = 'Closed'; Root = $TestDrive; Error = $null } }
                (Invoke-MetraInspectBoodleReview -Name Closed -WarningAction SilentlyContinue).status | Should -Be 'PROJECT_OPTED_OUT'
                Set-Content -LiteralPath (Join-Path $Slot 'pack-diff.md') -Value "Files: scripts/private/Ntfy.ps1, config/.env.prod`n"
                Mock Resolve-MetraInspectProjectContext { [PSCustomObject]@{ Ok = $true; Project = 'Demo'; Root = $TestDrive; Error = $null } }
                $r = Invoke-MetraInspectBoodleReview -Name Demo -WarningAction SilentlyContinue 6>$null
                $r.status | Should -Be 'NEVER_SEND'
                Should -Invoke Invoke-MetraBoodleDriver -Times 0
            }
        }

        It 'refuses a pack holding personal data' {
            $slot = Join-Path $script:StateRoot 'Demo'
            InModuleScope Metra -Parameters @{ Slot = $slot } {
                param($Slot)
                Mock Invoke-MetraBoodleDriver { 0 }
                Add-Content -LiteralPath (Join-Path $Slot 'review-manifest.md') -Value ('Owner SSN ' + ('123', '45', '6789' -join '-'))
                (Invoke-MetraInspectBoodleReview -Name Demo -WarningAction SilentlyContinue 6>$null).status | Should -Be 'PERSONAL_DATA'
                Should -Invoke Invoke-MetraBoodleDriver -Times 0
            }
        }

        It 'check-only passes the checks, records the gate target, and sends nothing' {
            InModuleScope Metra {
                Mock Invoke-MetraBoodleDriver { 0 }
                $r = Invoke-MetraInspectBoodleReview -Name Demo -CheckOnly -WarningAction SilentlyContinue 6>$null
                $r.status | Should -Be 'CHECK_OK'
                $r.gateBranch | Should -Be 'bite/demo/x'
                $r.gateHead | Should -Match '^[0-9a-f]{40}$'
                $r.laneReady | Should -BeFalse
                Should -Invoke Invoke-MetraBoodleDriver -Times 0
            }
        }

        It 'a fallback run is skipped while the lane is not ready' {
            InModuleScope Metra {
                Mock Invoke-MetraBoodleDriver { 0 }
                (Invoke-MetraInspectBoodleDiff -Name Demo -Trigger DRIVER_ERROR -Fallback -WarningAction SilentlyContinue).status | Should -Be 'LANE_NOT_READY'
                Should -Invoke Invoke-MetraBoodleDriver -Times 0
            }
        }

        It 'rejects a review as stale when HEAD moved while it ran, and files nothing' {
            $repo = $script:Repo; $hash = $script:Hash
            InModuleScope Metra -Parameters @{ Repo = $repo; Hash = $hash } {
                param($Repo, $Hash)
                $script:StubHash = $Hash
                $script:StubRepo = $Repo
                Mock Import-MetraInspectExternalReview { throw 'must not import' }
                Mock Invoke-MetraBoodleDriver {
                    param($Arguments)
                    New-MetraBoodleStubReview -Arguments $Arguments -Hash $script:StubHash
                    Add-Content -LiteralPath (Join-Path $script:StubRepo 'scripts\private\Ntfy.ps1') -Value '# moved'
                    & git -C $script:StubRepo -c user.email=t@example.com -c user.name=t commit -q -am moved 2>$null
                    0
                }
                $r = Invoke-MetraInspectBoodleReview -Name Demo -WarningAction SilentlyContinue 6>$null
                $r.status | Should -Be 'REVIEW_STALE'
                ($r.reasons -join ' ') | Should -Match 'HEAD moved'
                $r.acceptance.valid | Should -BeTrue
                $r.acceptance.accepted | Should -BeFalse
                Should -Invoke Import-MetraInspectExternalReview -Times 0
            }
        }

        It 'files an approval only with Metra''s own passed checks (<Case>)' -ForEach @(
            @{ Case = 'checks passed'; Read = 'passed'; Counts = $true; How = 'saved'; Ok = $true; Why = '' }
            @{ Case = 'not proven read'; Read = 'not proven'; Counts = $false; How = 'saved'; Ok = $false; Why = '*does not count for the gate*' }
            @{ Case = 'typed check lines, no record'; Read = 'passed'; Counts = $true; How = 'no-record'; Ok = $false; Why = '*needs a passed read check*' }
            @{ Case = 'pasted chat text'; Read = 'passed'; Counts = $true; How = 'text'; Ok = $false; Why = '*needs a passed read check*' }
            @{ Case = 'edited after saving'; Read = 'passed'; Counts = $true; How = 'edited'; Ok = $false; Why = '*needs a passed read check*' }
            @{ Case = 'saved outside the replies folder'; Read = 'passed'; Counts = $true; How = 'elsewhere'; Ok = $false; Why = '*needs a passed read check*' }
        ) {
            $hash = $script:Hash
            InModuleScope Metra -Parameters @{ Hash = $hash; Read = $Read; Counts = $Counts; How = $How; Ok = $Ok; Why = $Why } {
                param($Hash, $Read, $Counts, $How, $Ok, $Why)
                $text = (@('## Demo External Review', 'reviewer: BoodleBox @chatgpt-6.1', 'reviewType: diff', 'project: Demo',
                        "contentHash: $Hash", 'verdict: approve', 'reviewDepth: L1', "readCheck: $Read", 'countsForGate: yes', 'evidenceInspected: scripts/private/Ntfy.ps1', '',
                        '### Findings', '- none', '', '### Verified', '- function A is defined', '', 'NEEDS_SOURCE: NONE')) -join "`n"
                $metaPath = (Get-MetraInspectExternalReviewPaths -SlotKey Demo).MetaPath
                $folder = Join-Path (Get-MetraBoodlePaths).Runtime $(if ($How -eq 'elsewhere') { 'other' } else { 'replies' })
                New-Item -ItemType Directory -Path $folder -Force | Out-Null
                $file = Join-Path $folder '20261230T130000Z-dddddd-review.md'
                Set-Content -LiteralPath $file -Value $text
                if ($How -ne 'no-record') {
                    @{ status = ''; readCheck = $Read; countsForGate = $Counts; casesExpected = 11; casesAnswered = 11; contentHash = $Hash
                        sha256 = (Get-FileHash -LiteralPath $file).Hash.ToLowerInvariant() } | ConvertTo-Json | Set-Content -LiteralPath "$file.checks.json"
                }
                if ($How -eq 'edited') { Add-Content -LiteralPath $file -Value 'one more line' }
                $source = if ($How -eq 'text') { @{ Text = $text } } else { @{ Path = $file } }
                if ($Ok) {
                    (Import-MetraInspectExternalReview -Name Demo @source -Confirm:$false 6>$null).ok | Should -BeTrue
                    $meta = Get-Content -LiteralPath $metaPath -Raw | ConvertFrom-Json
                    $meta.countsForGate | Should -BeTrue
                    $meta.readCheck | Should -Be 'passed'
                    $meta.caseCheck | Should -Match '^11 of 11'
                    (Show-MetraInspectExternalReviewStatus -Name Demo).countsForGate | Should -BeTrue
                }
                else {
                    { Import-MetraInspectExternalReview -Name Demo @source -Confirm:$false 6>$null } | Should -Throw -ExpectedMessage $Why
                    Test-Path -LiteralPath $metaPath | Should -BeFalse
                }
            }
        }

        It 'a review that fails Metra''s checks is saved but never imported (<Status>)' -ForEach @(
            @{ Status = 'REVIEW_NOT_PROVEN_READ' }, @{ Status = 'REVIEW_INCOMPLETE' }, @{ Status = 'REVIEW_UNSETTLED' }
        ) {
            InModuleScope Metra -Parameters @{ Status = $Status } {
                param($Status)
                $script:StubStatus = $Status
                Mock Import-MetraInspectExternalReview { throw 'must not import' }
                Mock Invoke-MetraBoodleDriver {
                    $rt = (Get-MetraBoodlePaths).Runtime
                    @{ status = $script:StubStatus; attempt = '20261230T130000Z-dddddd'; verdict = 'approve'; reviewFile = 'x.md'
                        problems = @('skipped case 2'); checks = @{ readCheck = 'passed'; countsForGate = $false } } |
                        ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Join-Path $rt 'Demo.review-diff.state.json')
                    4
                }
                $r = Invoke-MetraInspectBoodleReview -Name Demo -WarningAction SilentlyContinue 6>$null
                $r.status | Should -Be $Status
                $r.acceptance.accepted | Should -BeFalse
                $r.checks.countsForGate | Should -BeFalse
                $r.reasons | Should -Contain 'skipped case 2'
                Should -Invoke Import-MetraInspectExternalReview -Times 0
            }
        }

        It 'round 2 may send unchanged tracked source files, but not documents, untracked or never-send files' {
            $repo = $script:Repo
            New-Item -ItemType Directory -Path (Join-Path $repo 'src'), (Join-Path $repo 'secrets') -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $repo 'src\Store.swift') -Value 'let x = 1'
            Set-Content -LiteralPath (Join-Path $repo 'src\Leaky.swift') -Value ('let k = "ghp_' + ('A' * 30) + '"')
            Set-Content -LiteralPath (Join-Path $repo 'answers.md') -Value 'key'
            Set-Content -LiteralPath (Join-Path $repo 'secrets\s.json') -Value '{}'
            & git -C $repo add -A 2>$null
            Set-Content -LiteralPath (Join-Path $repo 'src\New.swift') -Value 'let y = 2'
            InModuleScope Metra -Parameters @{ Repo = $repo } {
                param($Repo)
                $list = @(Get-MetraBoodleRound2AllowList -Project Demo -PackText "Files: scripts/private/Ntfy.ps1`n" -Root $Repo)
                $list | Should -Be @('scripts/private/Ntfy.ps1', 'src/Store.swift')
            }
        }

        It 'reports POST_SEND_UNRESOLVED without importing or resending' {
            InModuleScope Metra {
                Mock Import-MetraInspectExternalReview { throw 'must not import' }
                Mock Invoke-MetraBoodleDriver {
                    $rt = (Get-MetraBoodlePaths).Runtime
                    @{ status = 'POST_SEND_UNRESOLVED'; attempt = '20261215T130000Z-dddddd'; stage = 'reply'; note = 'not resent' } |
                        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $rt 'Demo.review-diff.state.json')
                    10
                }
                $r = Invoke-MetraInspectBoodleReview -Name Demo -WarningAction SilentlyContinue 6>$null
                $r.status | Should -Be 'POST_SEND_UNRESOLVED'
                Should -Invoke Invoke-MetraBoodleDriver -Times 1
                Should -Invoke Import-MetraInspectExternalReview -Times 0
            }
        }

        It 'manual boodle diff import labels reviewKind primary (required code-pack gate)' {
            $hash = $script:Hash
            InModuleScope Metra -Parameters @{ Hash = $hash } {
                param($Hash)
                $null = Add-MetraBoodleAcceptance -Kind diff -Attempt '20261215T100000Z-aaaaaa' -Project Demo
                $null = Add-MetraBoodleAcceptance -Kind plan -Attempt '20261215T110000Z-bbbbbb' -Project Demo
                $script:StubHash = $Hash
                Mock Invoke-MetraBoodleDriver {
                    param($Arguments)
                    New-MetraBoodleStubReview -Arguments $Arguments -Hash $script:StubHash
                    0
                }
                $r = Invoke-MetraInspectBoodleReview -Name Demo -WarningAction SilentlyContinue 6>$null
                $r.status | Should -Be 'ACCEPTED'
                $r.reviewKind | Should -Be 'primary'
                $meta = Get-Content -LiteralPath (Get-MetraInspectExternalReviewPaths -SlotKey Demo).MetaPath -Raw | ConvertFrom-Json
                $meta.reviewKind | Should -Be 'primary'
                $meta.reviewer | Should -Be 'BoodleBox @chatgpt-6.1'
                @($meta.PSObject.Properties.Name) | Should -Not -Contain 'fallbackTrigger'
            }
        }

        It 'plan auto-fallback is refused (plans stay on Copilot)' {
            InModuleScope Metra {
                $null = Add-MetraBoodleAcceptance -Kind diff -Attempt '20261215T100000Z-aaaaaa' -Project Demo
                $null = Add-MetraBoodleAcceptance -Kind plan -Attempt '20261215T110000Z-bbbbbb' -Project Demo
                Mock Invoke-MetraBoodleDriver { 0 }
                $r = Invoke-MetraBoodleReviewFallback -Kind plan -Name Demo -CopilotStatus DRIVER_ERROR -PlanPath 'plans/x.plan.md'
                $r | Should -BeNullOrEmpty
                Should -Invoke Invoke-MetraBoodleDriver -Times 0
            }
        }

        It 'end to end: Copilot DRIVER_ERROR falls back once, the real import files it Accepted with fallback labels, and the gate stays unaffirmed' {
            $hash = $script:Hash
            InModuleScope Metra -Parameters @{ Hash = $hash } {
                param($Hash)
                # The review lane passed its live acceptance earlier.
                $null = Add-MetraBoodleAcceptance -Kind diff -Attempt '20261215T100000Z-aaaaaa' -Project Demo
                $null = Add-MetraBoodleAcceptance -Kind plan -Attempt '20261215T110000Z-bbbbbb' -Project Demo
                # Stub Copilot driver: Metra's local validation passed, then the driver failed on Copilot's side.
                Mock Invoke-MetraCopilotDriver {
                    $rt = (Get-MetraCopilotReviewPaths).Runtime
                    @{ project = 'Demo'; mode = 'diff'; status = 'DRIVER_ERROR'; note = 'TimeoutError: page closed'
                        chat = 'https://copilot.cloud.microsoft/chat/conversation/abc' } | ConvertTo-Json |
                        Set-Content -LiteralPath (Join-Path $rt 'Demo.diff.state.json')
                    9
                }
                # Stub BoodleBox driver: writes the submission manifest, a valid review, and REVIEW_READY.
                $script:StubHash = $Hash
                Mock Invoke-MetraBoodleDriver {
                    param($Arguments)
                    New-MetraBoodleStubReview -Arguments $Arguments -Hash $script:StubHash
                    0
                }

                $r = Invoke-MetraInspectCopilotReview -Name Demo -WarningAction SilentlyContinue 6>$null
                $r.status | Should -Be 'DRIVER_ERROR'
                Should -Invoke Invoke-MetraBoodleDriver -Times 1 -ParameterFilter {
                    ($Arguments -join ' ') -match '--trigger DRIVER_ERROR' -and ($Arguments -join ' ') -match '--bot @chatgpt-6.1'
                }
                $fb = $r.fallback
                $fb.status | Should -Be 'ACCEPTED'
                $fb.reviewKind | Should -Be 'fallback'
                $fb.acceptance.sent | Should -BeTrue
                $fb.acceptance.complete | Should -BeTrue
                $fb.acceptance.valid | Should -BeTrue
                $fb.acceptance.accepted | Should -BeTrue
                $fb.gateAffirmed | Should -BeFalse

                $meta = Get-Content -LiteralPath (Get-MetraInspectExternalReviewPaths -SlotKey Demo).MetaPath -Raw | ConvertFrom-Json
                $meta.contentHash | Should -Be $Hash
                $meta.verdict | Should -Be 'changes-requested'
                $meta.reviewer | Should -Be 'BoodleBox @chatgpt-6.1'
                $meta.reviewKind | Should -Be 'fallback'
                $meta.fallbackTrigger | Should -Be 'DRIVER_ERROR'
                $meta.copilotChat | Should -Be 'https://copilot.cloud.microsoft/chat/conversation/abc'
                $meta.boodleChat | Should -Match '^https://box\.boodle\.ai/c/'
                Should -Invoke Set-MetraInspectGateAffirm -Times 0
            }
        }

        It 'the fallback honors -NoImport: the review is saved, nothing is filed' {
            $hash = $script:Hash
            InModuleScope Metra -Parameters @{ Hash = $hash } {
                param($Hash)
                $null = Add-MetraBoodleAcceptance -Kind diff -Attempt '20261215T100000Z-aaaaaa' -Project Demo
                $null = Add-MetraBoodleAcceptance -Kind plan -Attempt '20261215T110000Z-bbbbbb' -Project Demo
                Mock Invoke-MetraCopilotDriver {
                    $rt = (Get-MetraCopilotReviewPaths).Runtime
                    @{ status = 'COPILOT_REFUSED' } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $rt 'Demo.diff.state.json')
                    6
                }
                $script:StubHash = $Hash
                Mock Invoke-MetraBoodleDriver { param($Arguments) New-MetraBoodleStubReview -Arguments $Arguments -Hash $script:StubHash; 0 }
                Mock Import-MetraInspectExternalReview { throw 'must not import with -NoImport' }
                $r = Invoke-MetraInspectCopilotReview -Name Demo -NoImport -WarningAction SilentlyContinue 6>$null
                $r.fallback.status | Should -Be 'REVIEW_READY'
                $r.fallback.acceptance.accepted | Should -BeFalse
                Should -Invoke Import-MetraInspectExternalReview -Times 0
            }
        }

        It 'refuses to send when the registry cannot be read' {
            InModuleScope Metra {
                Mock Get-MetraProjectRegistry { throw 'registry unreadable' }
                Mock Invoke-MetraBoodleDriver { 0 }
                (Invoke-MetraInspectBoodleReview -Name Demo -WarningAction SilentlyContinue).status | Should -Be 'REGISTRY_UNAVAILABLE'
                Should -Invoke Invoke-MetraBoodleDriver -Times 0
            }
        }

        It 'a non-trigger Copilot status (BUSY) never reaches BoodleBox' {
            InModuleScope Metra {
                $null = Add-MetraBoodleAcceptance -Kind diff -Attempt '20261215T100000Z-aaaaaa' -Project Demo
                $null = Add-MetraBoodleAcceptance -Kind plan -Attempt '20261215T110000Z-bbbbbb' -Project Demo
                Mock Invoke-MetraCopilotDriver { 8 }
                Mock Invoke-MetraBoodleDriver { 0 }
                $r = Invoke-MetraInspectCopilotReview -Name Demo -WarningAction SilentlyContinue 6>$null
                $r.status | Should -Be 'BUSY'
                $r.fallback | Should -BeNullOrEmpty
                Should -Invoke Invoke-MetraBoodleDriver -Times 0
            }
        }

        It 'eligibility is diff-only, import-bound, and respects the env fence' {
            InModuleScope Metra {
                $url = 'https://box.boodle.ai/c/11111111-2222-3333-4444-555555555555'
                $hash = 'a' * 64
                $env:METRA_BOODLE_DELETE_AFTER_IMPORT = '0'
                Test-MetraBoodleChatDeleteEligible -Imported $true -ChatUrl $url -ExpectHash $hash -ActualHash $hash -Mode diff |
                    Should -BeFalse
                $env:METRA_BOODLE_DELETE_AFTER_IMPORT = '1'
                Test-MetraBoodleChatDeleteEligible -Imported $true -ChatUrl $url -ExpectHash $hash -ActualHash $hash -Mode diff |
                    Should -BeTrue
                Test-MetraBoodleChatDeleteEligible -Imported $true -ChatUrl $url -ExpectHash $hash -ActualHash $hash -Mode plan |
                    Should -BeFalse
                Test-MetraBoodleChatDeleteEligible -Imported $false -ChatUrl $url -ExpectHash $hash -ActualHash $hash -Mode diff |
                    Should -BeFalse
                Test-MetraBoodleChatDeleteEligible -Imported $true -ChatUrl $url -ExpectHash $hash -ActualHash $hash -Mode diff -NoImport |
                    Should -BeFalse
                Test-MetraBoodleChatDeleteEligible -Imported $true -ChatUrl $url -ExpectHash $hash -ActualHash ('b' * 64) -Mode diff |
                    Should -BeFalse
                Test-MetraBoodleChatDeleteEligible -Imported $true -ChatUrl 'https://evil.example/c/x' -ExpectHash $hash -ActualHash $hash -Mode diff |
                    Should -BeFalse
                $env:METRA_BOODLE_DELETE_AFTER_IMPORT = '0'
            }
        }

        It 'deletes the chat after ACCEPTED when delete-after-import is enabled' {
            $hash = $script:Hash
            InModuleScope Metra -Parameters @{ Hash = $hash } {
                param($Hash)
                $env:METRA_BOODLE_DELETE_AFTER_IMPORT = '1'
                $null = Add-MetraBoodleAcceptance -Kind diff -Attempt '20261215T100000Z-aaaaaa' -Project Demo
                $null = Add-MetraBoodleAcceptance -Kind plan -Attempt '20261215T110000Z-bbbbbb' -Project Demo
                $script:StubHash = $Hash
                Mock Invoke-MetraBoodleDriver {
                    param($Arguments)
                    if ($Arguments[0] -eq 'delete-chat') {
                        $rt = (Get-MetraBoodlePaths).Runtime
                        @{ status = 'DELETED'; chat = $Arguments[[array]::IndexOf($Arguments, '--chat-url') + 1] } |
                            ConvertTo-Json | Set-Content -LiteralPath (Join-Path $rt 'Demo.delete-chat.state.json')
                        return 0
                    }
                    New-MetraBoodleStubReview -Arguments $Arguments -Hash $script:StubHash
                    0
                }
                $r = Invoke-MetraInspectBoodleReview -Name Demo -WarningAction SilentlyContinue 6>$null
                $r.status | Should -Be 'ACCEPTED'
                $r.deleted | Should -BeTrue
                $r.deleteStatus | Should -Be 'DELETED'
                Should -Invoke Invoke-MetraBoodleDriver -Times 1 -ParameterFilter {
                    $Arguments[0] -eq 'delete-chat' -and ($Arguments -join ' ') -match '--expect-hash'
                }
                $env:METRA_BOODLE_DELETE_AFTER_IMPORT = '0'
            }
        }

        It 'does not delete when -NoImport leaves the review unimported' {
            $hash = $script:Hash
            InModuleScope Metra -Parameters @{ Hash = $hash } {
                param($Hash)
                $env:METRA_BOODLE_DELETE_AFTER_IMPORT = '1'
                $null = Add-MetraBoodleAcceptance -Kind diff -Attempt '20261215T100000Z-aaaaaa' -Project Demo
                $null = Add-MetraBoodleAcceptance -Kind plan -Attempt '20261215T110000Z-bbbbbb' -Project Demo
                $script:StubHash = $Hash
                Mock Invoke-MetraBoodleDriver {
                    param($Arguments)
                    if ($Arguments[0] -eq 'delete-chat') { throw 'must not delete without import' }
                    New-MetraBoodleStubReview -Arguments $Arguments -Hash $script:StubHash
                    0
                }
                $r = Invoke-MetraInspectBoodleReview -Name Demo -NoImport -WarningAction SilentlyContinue 6>$null
                $r.acceptance.accepted | Should -BeFalse
                $r.deleted | Should -BeFalse
                Should -Invoke Invoke-MetraBoodleDriver -Times 0 -ParameterFilter { $Arguments[0] -eq 'delete-chat' }
                $env:METRA_BOODLE_DELETE_AFTER_IMPORT = '0'
            }
        }
    }
}

Describe 'Metra BoodleBox research lane' {
    BeforeAll {
        $metraRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
        Import-Module (Join-Path $metraRoot 'scripts\Metra.psd1') -Force
        $script:SavedResearch = @{
            LOCALAPPDATA            = $env:LOCALAPPDATA
            METRA_BOODLEBOX_RUNTIME = $env:METRA_BOODLEBOX_RUNTIME
        }
        $env:LOCALAPPDATA = Join-Path $TestDrive 'localappdata-research'
        New-Item -ItemType Directory -Path $env:LOCALAPPDATA -Force | Out-Null

        InModuleScope Metra {
            function script:New-MetraBoodleStubResearchReply {
                param(
                    [string[]]$Arguments,
                    [string]$Body,
                    [string[]]$SourceUrls = @(),
                    [hashtable]$Mapped = @{},
                    [object[]]$Unmapped = @(),
                    [string]$Attempt = '20261215T150000Z-ffffff',
                    [string]$Lane = 'research'
                )
                $map = @{}
                for ($i = 0; $i -lt $Arguments.Count - 1; $i++) {
                    if ($Arguments[$i].StartsWith('--')) { $map[$Arguments[$i].Substring(2)] = $Arguments[$i + 1] }
                }
                $rt = (Get-MetraBoodlePaths).Runtime
                $replies = Join-Path $rt 'replies'
                New-Item -ItemType Directory -Path $replies, (Join-Path $rt 'submissions') -Force | Out-Null
                $replyFile = Join-Path $replies "$Attempt.md"
                $metaFile = Join-Path $replies "$Attempt.json"
                Set-Content -LiteralPath $replyFile -Value $Body
                $meta = [ordered]@{
                    attempt            = $Attempt
                    bot                = $map['bot']
                    chat               = 'https://box.boodle.ai/c/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
                    sources            = @($SourceUrls)
                    citationsMapped    = $Mapped
                    unmappedCitations  = @($Unmapped)
                    links              = @($SourceUrls | ForEach-Object { @{ text = '[1]'; href = $_ } })
                }
                $meta | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $metaFile
                $project = $map['project']
                @{ project = $project; mode = 'ask'; status = 'REPLY_READY'; attempt = $Attempt; bot = $map['bot']
                    chat = $meta.chat; replyFile = $replyFile; metaFile = $metaFile
                    sources = $SourceUrls.Count; citationsMapped = $Mapped.Count; unmappedCitations = @($Unmapped) } |
                    ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $rt ("{0}.{1}.state.json" -f $project, $Lane))
            }
        }
    }

    AfterAll {
        foreach ($k in $script:SavedResearch.Keys) {
            if ($null -eq $script:SavedResearch[$k]) { Remove-Item -Path ("env:{0}" -f $k) -ErrorAction SilentlyContinue }
            else { Set-Item -Path ("env:{0}" -f $k) -Value $script:SavedResearch[$k] }
        }
    }

    BeforeEach {
        $env:METRA_BOODLEBOX_RUNTIME = Join-Path $TestDrive ('boodle-research-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $env:METRA_BOODLEBOX_RUNTIME -Force | Out-Null
        InModuleScope Metra {
            Mock Get-MetraProjectRegistry {
                [PSCustomObject]@{ projects = @(
                        [PSCustomObject]@{ name = 'Demo'; boodleNeverSendExempt = @('scripts/private/**') },
                        [PSCustomObject]@{ name = 'Closed'; boodleAllowed = $false }
                    ) }
            }
            Mock Get-MetraConfig { [PSCustomObject]@{ boodlebox = [PSCustomObject]@{ researchBot = '@perplexity' } } }
        }
    }

    Context 'helpers' {
        It 'builds a slug and research prompt with a Sources instruction' {
            InModuleScope Metra {
                ConvertTo-MetraBoodleResearchSlug -Question 'What is Playwright 1.49?' | Should -Be 'what-is-playwright-1-49'
                $p = New-MetraBoodleResearchPrompt -Question 'Why use citations?'
                $p | Should -Match 'Sources'
                $p | Should -Match '\[1\]'
                $p | Should -Match 'Why use citations\?'
            }
        }

        It 'detects DISAGREEMENT vs AGREEMENT on the first line' {
            InModuleScope Metra {
                Test-MetraBoodleCrossCheckDisagreed -ReplyText "AGREEMENT`nLooks fine." | Should -BeFalse
                Test-MetraBoodleCrossCheckDisagreed -ReplyText "DISAGREEMENT`nClaim 2 is wrong." | Should -BeTrue
            }
        }

        It 'marks research ready only through Set-MetraBoodleLaneReady' {
            InModuleScope Metra {
                Test-MetraBoodleLaneReady -Lane research | Should -BeFalse
                Set-MetraBoodleLaneReady -Lane research -Attempt '20261215T150000Z-ffffff' -Project Demo | Should -BeTrue
                Test-MetraBoodleLaneReady -Lane research | Should -BeTrue
                Set-MetraBoodleLaneReady -Lane research -Attempt '20261215T160000Z-aaaaaa' -Project Demo | Should -BeFalse
            }
        }
    }

    Context 'Invoke-MetraBoodleResearch' {
        BeforeEach {
            $script:Repo = Join-Path $TestDrive ('research-repo-' + [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path (Join-Path $script:Repo 'docs'), (Join-Path $script:Repo 'notes') -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $script:Repo 'notes\context.md') -Value 'safe context'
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
                    return @()
                }.GetNewClosure()
            }
        }

        It 'refuses opted-out projects and path escapes without launching the driver' {
            InModuleScope Metra {
                Mock Invoke-MetraBoodleDriver { 0 }
                (Invoke-MetraBoodleResearch -Question 'q' -Project Closed -WarningAction SilentlyContinue).status | Should -Be 'PROJECT_OPTED_OUT'
                $outside = Join-Path $TestDrive 'outside.md'
                Set-Content -LiteralPath $outside -Value 'x'
                (Invoke-MetraBoodleResearch -Question 'q' -Project Demo -File $outside -WarningAction SilentlyContinue).status | Should -Be 'PATH_OUTSIDE_PROJECT'
                Should -Invoke Invoke-MetraBoodleDriver -Times 0
            }
        }

        It 'refuses personal data in the question' {
            InModuleScope Metra {
                Mock Invoke-MetraBoodleDriver { 0 }
                $q = 'Lookup SSN ' + ('123', '45', '6789' -join '-')
                (Invoke-MetraBoodleResearch -Question $q -WarningAction SilentlyContinue 6>$null).status | Should -Be 'PERSONAL_DATA'
                Should -Invoke Invoke-MetraBoodleDriver -Times 0
            }
        }

        It 'check-only passes outbound checks and sends nothing' {
            InModuleScope Metra {
                Mock Invoke-MetraBoodleDriver { 0 }
                $r = Invoke-MetraBoodleResearch -Question 'What is Metra?' -Project Demo -CheckOnly -WarningAction SilentlyContinue 6>$null
                $r.status | Should -Be 'CHECK_OK'
                $r.bot | Should -Be '@perplexity'
                Should -Invoke Invoke-MetraBoodleDriver -Times 0
            }
        }

        It 'writes a research file under docs/research and reports RESEARCH_READY' {
            $repo = $script:Repo
            InModuleScope Metra -Parameters @{ Repo = $repo } {
                param($Repo)
                Mock Invoke-MetraBoodleDriver {
                    param($Arguments)
                    New-MetraBoodleStubResearchReply -Arguments $Arguments -Body "Answer [1].`n`n## Sources`n1. https://example.com/a" `
                        -SourceUrls @('https://example.com/a') -Mapped @{ '1' = 'https://example.com/a' }
                    0
                }
                $r = Invoke-MetraBoodleResearch -Question 'What is example?' -Project Demo -WarningAction SilentlyContinue 6>$null
                $r.status | Should -Be 'RESEARCH_READY'
                $r.sources | Should -Be 1
                $r.citationsMapped | Should -Be 1
                $r.humanVerified | Should -BeFalse
                $r.outputFile | Should -Match 'docs[\\/]research[\\/].*what-is-example\.md$'
                (Test-Path -LiteralPath $r.outputFile) | Should -BeTrue
                $text = Get-Content -LiteralPath $r.outputFile -Raw
                $text | Should -Match 'humanVerified: false'
                $text | Should -Match 'sources: 1'
                $text | Should -Match 'Answer \[1\]'
            }
        }

        It 'saves with NO_SOURCES when the reply has no URLs' {
            InModuleScope Metra {
                Mock Invoke-MetraBoodleDriver {
                    param($Arguments)
                    New-MetraBoodleStubResearchReply -Arguments $Arguments -Body "## Sources`nNone found." -SourceUrls @()
                    0
                }
                $r = Invoke-MetraBoodleResearch -Question 'Obscure thing?' -WarningAction SilentlyContinue 6>$null
                $r.status | Should -Be 'NO_SOURCES'
                $r.outputFile | Should -Match 'research'
                (Test-Path -LiteralPath $r.outputFile) | Should -BeTrue
            }
        }

        It 'runs -CrossCheck and marks the research lane ready when sources exist' {
            InModuleScope Metra {
                $script:Call = 0
                Mock Invoke-MetraBoodleDriver {
                    param($Arguments)
                    $script:Call++
                    $joined = $Arguments -join ' '
                    if ($joined -match 'research-xcheck') {
                        New-MetraBoodleStubResearchReply -Arguments $Arguments -Body "AGREEMENT`nLooks right." `
                            -Attempt '20261215T150100Z-111111' -Lane 'research-xcheck'
                    }
                    else {
                        New-MetraBoodleStubResearchReply -Arguments $Arguments -Body "Claim [1].`n## Sources" `
                            -SourceUrls @('https://example.com/a') -Mapped @{ '1' = 'https://example.com/a' }
                    }
                    0
                }
                Test-MetraBoodleLaneReady -Lane research | Should -BeFalse
                $r = Invoke-MetraBoodleResearch -Question 'Cross check me' -Project Demo -CrossCheck '@tavily-web' `
                    -WarningAction SilentlyContinue 6>$null
                $r.status | Should -Be 'RESEARCH_READY'
                $r.crossCheck.bot | Should -Be '@tavily-web'
                $r.crossCheck.disagreed | Should -BeFalse
                $r.laneReady | Should -BeTrue
                Test-MetraBoodleLaneReady -Lane research | Should -BeTrue
                Should -Invoke Invoke-MetraBoodleDriver -Times 2
            }
        }
    }

    It 'Test-MetraInspectWorkingTreeClean policy on a real repo: <Case>' -ForEach @(
        @{ Case = 'clean';        Clean = $true;  Path = '' }
        @{ Case = 'modified';     Clean = $false; Path = 'a.txt' }
        @{ Case = 'staged';       Clean = $false; Path = 'b.txt' }
        @{ Case = 'untracked';    Clean = $false; Path = 'new.txt' }
        @{ Case = 'ignored-only'; Clean = $true;  Path = '' }
        @{ Case = 'plans index';  Clean = $false; Path = 'plans/index.yaml' }
    ) {
        $repo = Join-Path $TestDrive ("wt-policy-" + ($Case -replace '\W', '-'))
        New-Item -ItemType Directory -Path (Join-Path $repo 'plans') -Force | Out-Null
        & git -C $repo init -q 2>&1 | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $repo 'a.txt'), 'one')
        [System.IO.File]::WriteAllText((Join-Path $repo 'plans\index.yaml'), 'x: 1')
        [System.IO.File]::WriteAllText((Join-Path $repo '.gitignore'), "cache/`n*.log`n")
        & git -C $repo add -A 2>&1 | Out-Null
        & git -C $repo -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q -m init 2>&1 | Out-Null
        switch ($Case) {
            'modified' { [System.IO.File]::WriteAllText((Join-Path $repo 'a.txt'), 'two (secret-ish content)') }
            'staged' {
                [System.IO.File]::WriteAllText((Join-Path $repo 'b.txt'), 'staged')
                & git -C $repo add b.txt 2>&1 | Out-Null
            }
            'untracked' { [System.IO.File]::WriteAllText((Join-Path $repo 'new.txt'), 'new') }
            'ignored-only' {
                New-Item -ItemType Directory -Path (Join-Path $repo 'cache') -Force | Out-Null
                [System.IO.File]::WriteAllText((Join-Path $repo 'cache\blob.bin'), 'cached')
                [System.IO.File]::WriteAllText((Join-Path $repo 'run.log'), 'log')
            }
            'plans index' { [System.IO.File]::WriteAllText((Join-Path $repo 'plans\index.yaml'), 'x: 2') }
        }
        InModuleScope Metra -Parameters @{ Repo = $repo; Clean = $Clean; Path = $Path } {
            param($Repo, $Clean, $Path)
            $w = Test-MetraInspectWorkingTreeClean -Root $Repo
            $w.Clean | Should -Be $Clean
            if ($Clean) { $w.Detail | Should -BeNullOrEmpty }
            else {
                $w.Detail | Should -Match ([regex]::Escape($Path))
                $w.Detail | Should -Not -Match 'secret-ish'
            }
        }
    }
}
