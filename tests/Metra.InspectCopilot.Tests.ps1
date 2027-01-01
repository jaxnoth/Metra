#Requires -Version 7
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

Describe 'Metra inspect copilot review lane' {
    BeforeAll {
        $metraRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
        Import-Module (Join-Path $metraRoot 'scripts\Metra.psd1') -Force
        # Rule: tests never touch the real %LOCALAPPDATA%\Metra (a 2026-12-08 leak wiped the Copilot profile and inspect slots).
        $script:SavedLocalAppData = $env:LOCALAPPDATA
        $script:SavedRuntime = $env:METRA_COPILOT_RUNTIME
        $env:LOCALAPPDATA = Join-Path $TestDrive 'localappdata'
        $env:METRA_COPILOT_RUNTIME = Join-Path $TestDrive 'copilot-runtime'
        New-Item -ItemType Directory -Path $env:LOCALAPPDATA, $env:METRA_COPILOT_RUNTIME -Force | Out-Null
    }

    AfterAll {
        $env:LOCALAPPDATA = $script:SavedLocalAppData
        $env:METRA_COPILOT_RUNTIME = $script:SavedRuntime
    }

    BeforeEach {
        $script:Hash = 'b' * 64
        $script:Slot = Join-Path $TestDrive ('slot-' + [guid]::NewGuid().ToString('N'))
        $script:Repo = Join-Path $TestDrive ('repo-' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:Slot, (Join-Path $script:Repo 'scripts\private'), (Join-Path $script:Repo 'docs') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $script:Repo 'scripts\private\Ntfy.ps1') -Value 'function A {}'
        Set-Content -LiteralPath (Join-Path $script:Repo 'docs\note.md') -Value '# note'
        Set-Content -LiteralPath (Join-Path $script:Slot 'handoff.md') -Value ("Project: Demo`ncontentHash: {0}`n" -f $script:Hash)
        Set-Content -LiteralPath (Join-Path $script:Slot 'review-manifest.md') -Value 'manifest'
        Set-Content -LiteralPath (Join-Path $script:Slot 'review-state.md') -Value 'state'
        Set-Content -LiteralPath (Join-Path $script:Slot 'pack-diff.md') -Value "Files: scripts/private/Ntfy.ps1, docs/note.md, scripts/private/Gone.ps1, ../outside.ps1`n"
    }

    Context 'Copilot project name' {
        It 'uses the flag, then the registry copilotProject, then the Metra project name' {
            InModuleScope Metra {
                Mock Get-MetraProjectRegistry {
                    [PSCustomObject]@{ projects = @(
                            [PSCustomObject]@{ name = 'Mapped'; copilotProject = 'Mapped Review' },
                            [PSCustomObject]@{ name = 'Plain' }
                        ) }
                }
                Resolve-MetraCopilotProjectName -Project Mapped -Override ' Other ' | Should -Be 'Other'
                Resolve-MetraCopilotProjectName -Project Mapped | Should -Be 'Mapped Review'
                Resolve-MetraCopilotProjectName -Project Plain | Should -Be 'Plain'
                Resolve-MetraCopilotProjectName -Project Unlisted | Should -Be 'Unlisted'
            }
        }

        It 'maps Metra to the Metra Review Copilot project in the shared registry' {
            # Rule: the original "Metra" Copilot project refuses every message (2026-12-09); reviews go to "Metra Review".
            $metraRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
            $shared = Get-Content -LiteralPath (Join-Path $metraRoot 'projects.json') -Raw | ConvertFrom-Json
            (@($shared.projects) | Where-Object { $_.name -eq 'Metra' }).copilotProject | Should -Be 'Metra Review'
        }
    }

    Context 'diff lane' {
        BeforeEach {
            $slot = $script:Slot; $repo = $script:Repo; $hash = $script:Hash
            InModuleScope Metra -Parameters @{ Slot = $slot; Repo = $repo; Hash = $hash } {
                param($Slot, $Repo, $Hash)
                Mock Resolve-MetraInspectProjectContext { [PSCustomObject]@{ Ok = $true; Project = 'Demo'; Root = $Repo; Error = $null } }.GetNewClosure()
                Mock Get-MetraInspectDiffContentHash { $Hash }.GetNewClosure()
                Mock Get-MetraInspectReviewContractPaths {
                    [PSCustomObject]@{
                        SlotRoot        = $Slot
                        HandoffPath     = Join-Path $Slot 'handoff.md'
                        ManifestPath    = Join-Path $Slot 'review-manifest.md'
                        ReviewStatePath = Join-Path $Slot 'review-state.md'
                        PackDiffPath    = Join-Path $Slot 'pack-diff.md'
                    }
                }.GetNewClosure()
                Mock Import-MetraInspectExternalReview {
                    [PSCustomObject]@{ ok = $true; verdict = 'changes-requested'; contentHash = $Hash }
                }.GetNewClosure()
                Mock Invoke-MetraCopilotDeleteChat {
                    [PSCustomObject]@{ exitCode = 0; status = 'DELETED'; conversationUrl = 'u'; expectHash = $Hash; mode = 'diff'; note = '' }
                }.GetNewClosure()
                Mock Set-MetraInspectGateAffirm { throw 'gate must never be affirmed by the Copilot lane' }
            }
        }

        It 'refuses a stale pack and never launches the browser' {
            InModuleScope Metra {
                Mock Get-MetraInspectDiffContentHash { 'c' * 64 }
                Mock Invoke-MetraCopilotDriver { 0 }
                { Invoke-MetraInspectCopilotReview -Name Demo } | Should -Throw -ExpectedMessage '*stale*'
                Should -Invoke Invoke-MetraCopilotDriver -Times 0
            }
        }

        It 'check-only validates the pack and sends nothing' {
            InModuleScope Metra {
                Mock Invoke-MetraCopilotDriver { 0 }
                $r = Invoke-MetraInspectCopilotReview -Name Demo -CheckOnly
                $r.status | Should -Be 'CHECK_OK'
                $r.sourceAllowCount | Should -Be 1
                Should -Invoke Invoke-MetraCopilotDriver -Times 0
            }
        }

        It 'round 2 allow list keeps only existing changed source files inside the repo' {
            $repo = $script:Repo
            InModuleScope Metra -Parameters @{ Repo = $repo } {
                param($Repo)
                $list = Get-MetraCopilotSourceAllowList -PackText "Files: scripts/private/Ntfy.ps1, docs/note.md, scripts/private/Gone.ps1, ../outside.ps1" -Root $Repo
                @($list) | Should -Be @('scripts/private/Ntfy.ps1')
            }
        }

        It 'imports a hash-echoed review without deleting by default (delete fence off)' {
            $hash = $script:Hash
            InModuleScope Metra -Parameters @{ Hash = $hash } {
                param($Hash)
                Mock Invoke-MetraCopilotDriver {
                    $rt = $env:METRA_COPILOT_RUNTIME
                    $review = Join-Path $rt 'Demo-diff-review.md'
                    Set-Content -LiteralPath $review -Value "## Demo External Review`ncontentHash: $Hash`nverdict: changes-requested"
                    @{ project = 'Demo'; mode = 'diff'; status = 'REVIEW_READY'; verdict = 'changes-requested'; contentHashEchoed = $true
                        contentHash = $Hash
                        reviewFile = $review; chat = 'https://copilot.cloud.microsoft/chat/conversation/x' } |
                        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $rt 'Demo.diff.state.json')
                    0
                }.GetNewClosure()
                $r = Invoke-MetraInspectCopilotReview -Name Demo
                $r.status | Should -Be 'REVIEW_READY'
                $r.imported | Should -BeTrue
                $r.deleted | Should -BeFalse
                $r.gateAffirmed | Should -BeFalse
                Should -Invoke Import-MetraInspectExternalReview -Times 1 -ParameterFilter { $Name -eq 'Demo' -and $Path -like '*Demo-diff-review.md' }
                Should -Invoke Invoke-MetraCopilotDeleteChat -Times 0
                Should -Invoke Set-MetraInspectGateAffirm -Times 0
                Should -Invoke Invoke-MetraCopilotDriver -Times 1 -ParameterFilter {
                    ($Arguments -join ' ') -match '--allowed-json' -and
                    ($Arguments -join ' ') -notmatch '--use-project' -and
                    @($Arguments | Where-Object { $_ -eq '--pack-file' }).Count -eq 4
                }
            }
        }

        It 'Copilot import refuses a dirty working tree under a bound ship hash (shared import step)' {
            $hash = $script:Hash; $repo = $script:Repo
            InModuleScope Metra -Parameters @{ Hash = $hash; Repo = $repo } {
                param($Hash, $Repo)
                # Run the real shared import (the Context mocks it by default).
                $script:realImport = Get-Command Import-MetraInspectExternalReview -CommandType Function
                Mock Import-MetraInspectExternalReview { & $script:realImport -Name $Name -Path $Path }
                Mock Get-MetraInspectDiffAssessFreshness { [PSCustomObject]@{ Fresh = $true; Source = 'ship'; ContentHash = $Hash; AssessHash = ''; LiveHash = ''; Detail = '' } }.GetNewClosure()
                Mock Test-MetraInspectWorkingTreeClean { [PSCustomObject]@{ Clean = $false; Detail = 'dirty: scripts/private/Ntfy.ps1' } }
                Mock Invoke-MetraCopilotDriver {
                    $rt = $env:METRA_COPILOT_RUNTIME
                    $review = Join-Path $rt 'Demo-diff-review.md'
                    Set-Content -LiteralPath $review -Value "## Demo External Review`ncontentHash: $Hash`nverdict: changes-requested"
                    @{ project = 'Demo'; mode = 'diff'; status = 'REVIEW_READY'; verdict = 'changes-requested'; contentHashEchoed = $true
                        contentHash = $Hash
                        reviewFile = $review; chat = 'https://copilot.cloud.microsoft/chat/conversation/x' } |
                        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $rt 'Demo.diff.state.json')
                    0
                }.GetNewClosure()
                $r = Invoke-MetraInspectCopilotReview -Name Demo -WarningAction SilentlyContinue
                $r.imported | Should -BeFalse
                $r.importError | Should -Match 'uncommitted changes the bound ship review does not cover'
                Should -Invoke Test-MetraInspectWorkingTreeClean -Times 1 -Exactly -ParameterFilter { $Root -eq $Repo }
                Should -Invoke Set-MetraInspectGateAffirm -Times 0
            }
        }

        It 'deletes the chat only when METRA_COPILOT_DELETE_AFTER_IMPORT is enabled' {
            $hash = $script:Hash
            $saved = $env:METRA_COPILOT_DELETE_AFTER_IMPORT
            try {
                $env:METRA_COPILOT_DELETE_AFTER_IMPORT = '1'
                InModuleScope Metra -Parameters @{ Hash = $hash } {
                    param($Hash)
                    Mock Invoke-MetraCopilotDriver {
                        $rt = $env:METRA_COPILOT_RUNTIME
                        $review = Join-Path $rt 'Demo-diff-review.md'
                        Set-Content -LiteralPath $review -Value "## Demo External Review`ncontentHash: $Hash`nverdict: changes-requested"
                        @{ project = 'Demo'; mode = 'diff'; status = 'REVIEW_READY'; verdict = 'changes-requested'; contentHashEchoed = $true
                            contentHash = $Hash
                            reviewFile = $review; chat = 'https://copilot.cloud.microsoft/chat/conversation/x' } |
                            ConvertTo-Json | Set-Content -LiteralPath (Join-Path $rt 'Demo.diff.state.json')
                        0
                    }.GetNewClosure()
                    $r = Invoke-MetraInspectCopilotReview -Name Demo
                    $r.deleted | Should -BeTrue
                    Should -Invoke Invoke-MetraCopilotDeleteChat -Times 1 -ParameterFilter {
                        $ExpectHash -eq $Hash -and $ConversationUrl -like '*/conversation/x'
                    }
                }
            }
            finally {
                if ($null -eq $saved) { Remove-Item Env:METRA_COPILOT_DELETE_AFTER_IMPORT -ErrorAction SilentlyContinue }
                else { $env:METRA_COPILOT_DELETE_AFTER_IMPORT = $saved }
            }
        }
        It 'does not delete when -NoImport or -Hold' {
            $hash = $script:Hash
            InModuleScope Metra -Parameters @{ Hash = $hash } {
                param($Hash)
                Mock Invoke-MetraCopilotDriver {
                    $rt = $env:METRA_COPILOT_RUNTIME
                    @{ status = 'REVIEW_READY'; verdict = 'blocked'; contentHashEchoed = $true; contentHash = $Hash
                        reviewFile = (Join-Path $rt 'x.md'); chat = 'https://copilot.cloud.microsoft/chat/conversation/hold' } |
                        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $rt 'Demo.diff.state.json')
                    0
                }.GetNewClosure()
                $r1 = Invoke-MetraInspectCopilotReview -Name Demo -NoImport
                $r1.imported | Should -BeFalse
                Should -Invoke Invoke-MetraCopilotDeleteChat -Times 0
                $r2 = Invoke-MetraInspectCopilotReview -Name Demo -Hold
                $r2.imported | Should -BeTrue
                Should -Invoke Invoke-MetraCopilotDeleteChat -Times 0
            }
        }

        It 'blocks delete on contentHash mismatch (stale conversation)' {
            $hash = $script:Hash
            InModuleScope Metra -Parameters @{ Hash = $hash } {
                param($Hash)
                Mock Import-MetraInspectExternalReview {
                    [PSCustomObject]@{ ok = $true; verdict = 'approve'; contentHash = ('d' * 64) }
                }
                Mock Invoke-MetraCopilotDriver {
                    $rt = $env:METRA_COPILOT_RUNTIME
                    @{ status = 'REVIEW_READY'; verdict = 'approve'; contentHashEchoed = $true; contentHash = $Hash
                        reviewFile = (Join-Path $rt 'x.md'); chat = 'https://copilot.cloud.microsoft/chat/conversation/stale' } |
                        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $rt 'Demo.diff.state.json')
                    0
                }.GetNewClosure()
                $r = Invoke-MetraInspectCopilotReview -Name Demo
                $r.imported | Should -BeTrue
                $r.deleted | Should -BeFalse
                Should -Invoke Invoke-MetraCopilotDeleteChat -Times 0
            }
        }

        It 'passes --use-project when -UseProject is set' {
            InModuleScope Metra {
                Mock Invoke-MetraCopilotDriver {
                    $rt = $env:METRA_COPILOT_RUNTIME
                    @{ status = 'AUTH_NEEDED' } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $rt 'Demo.diff.state.json')
                    3
                }
                $null = Invoke-MetraInspectCopilotReview -Name Demo -UseProject -WarningAction SilentlyContinue
                Should -Invoke Invoke-MetraCopilotDriver -Times 1 -ParameterFilter {
                    ($Arguments -join ' ') -match '--use-project' -and ($Arguments -join ' ') -match '--copilot-project'
                }
            }
        }

        It 'does not import when Copilot did not echo the contentHash' {
            InModuleScope Metra {
                Mock Invoke-MetraCopilotDriver {
                    $rt = (Get-MetraCopilotReviewPaths).Runtime
                    @{ status = 'REVIEW_READY'; verdict = 'approve'; contentHashEchoed = $false; reviewFile = (Join-Path $rt 'x.md') } |
                        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $rt 'Demo.diff.state.json')
                    0
                }
                $r = Invoke-MetraInspectCopilotReview -Name Demo
                $r.imported | Should -BeFalse
                $r.importError | Should -Match 'contentHash'
                Should -Invoke Import-MetraInspectExternalReview -Times 0
            }
        }

        It '-NoImport saves the review without importing' {
            InModuleScope Metra {
                Mock Invoke-MetraCopilotDriver {
                    $rt = (Get-MetraCopilotReviewPaths).Runtime
                    @{ status = 'REVIEW_READY'; verdict = 'blocked'; contentHashEchoed = $true; reviewFile = (Join-Path $rt 'x.md')
                        chat = 'https://copilot.cloud.microsoft/chat/conversation/y' } |
                        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $rt 'Demo.diff.state.json')
                    0
                }
                $r = Invoke-MetraInspectCopilotReview -Name Demo -NoImport
                $r.imported | Should -BeFalse
                $r.verdict | Should -Be 'blocked'
                Should -Invoke Import-MetraInspectExternalReview -Times 0
                Should -Invoke Invoke-MetraCopilotDeleteChat -Times 0
            }
        }

        It 'delete eligibility requires opt-in env, import, URL, and matching hash' {
            $saved = $env:METRA_COPILOT_DELETE_AFTER_IMPORT
            try {
                Remove-Item Env:METRA_COPILOT_DELETE_AFTER_IMPORT -ErrorAction SilentlyContinue
                InModuleScope Metra {
                    $url = 'https://copilot.cloud.microsoft/chat/conversation/abc'
                    $h = 'a' * 64
                    Test-MetraCopilotDeleteAfterImportEnabled | Should -BeFalse
                    Test-MetraCopilotChatDeleteEligible -Imported:$true -ConversationUrl $url -ExpectHash $h -ActualHash $h |
                        Should -BeFalse
                }
                $env:METRA_COPILOT_DELETE_AFTER_IMPORT = '1'
                InModuleScope Metra {
                    $url = 'https://copilot.cloud.microsoft/chat/conversation/abc'
                    $h = 'a' * 64
                    Test-MetraCopilotDeleteAfterImportEnabled | Should -BeTrue
                    Test-MetraCopilotChatDeleteEligible -Imported:$true -ConversationUrl $url -ExpectHash $h -ActualHash $h |
                        Should -BeTrue
                    Test-MetraCopilotChatDeleteEligible -Imported:$false -ConversationUrl $url -ExpectHash $h -ActualHash $h |
                        Should -BeFalse
                    Test-MetraCopilotChatDeleteEligible -Imported:$true -ConversationUrl $url -ExpectHash $h -ActualHash $h -Hold |
                        Should -BeFalse
                    Test-MetraCopilotChatDeleteEligible -Imported:$true -ConversationUrl $url -ExpectHash $h -ActualHash ('b' * 64) |
                        Should -BeFalse
                    Test-MetraCopilotChatDeleteEligible -Imported:$true -ConversationUrl 'https://copilot.cloud.microsoft/home' `
                        -ExpectHash $h -ActualHash $h | Should -BeFalse
                    Test-MetraCopilotChatDeleteEligible -Imported:$true -ConversationUrl $url -ExpectHash $h -ActualHash $h `
                        -UnresolvedRound2 | Should -BeFalse
                    Test-MetraCopilotChatDeleteEligible -Imported:$true -ConversationUrl $url -ExpectHash $h -ActualHash $h `
                        -Mode plan | Should -BeFalse
                }
            }
            finally {
                if ($null -eq $saved) { Remove-Item Env:METRA_COPILOT_DELETE_AFTER_IMPORT -ErrorAction SilentlyContinue }
                else { $env:METRA_COPILOT_DELETE_AFTER_IMPORT = $saved }
            }
        }

        It 'reports AUTH_NEEDED without importing and ignores a stale state file' {
            InModuleScope Metra {
                $rt = (Get-MetraCopilotReviewPaths).Runtime
                # A leftover REVIEW_READY from an earlier run must not be read as this run's result.
                @{ status = 'REVIEW_READY'; contentHashEchoed = $true; reviewFile = 'old.md' } | ConvertTo-Json |
                    Set-Content -LiteralPath (Join-Path $rt 'Demo.diff.state.json')
                Mock Invoke-MetraCopilotDriver {
                    $rt2 = (Get-MetraCopilotReviewPaths).Runtime
                    @{ status = 'AUTH_NEEDED'; note = 'sign in' } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $rt2 'Demo.diff.state.json')
                    3
                }
                $r = Invoke-MetraInspectCopilotReview -Name Demo -WarningAction SilentlyContinue
                $r.status | Should -Be 'AUTH_NEEDED'
                Should -Invoke Import-MetraInspectExternalReview -Times 0
            }
        }

        It 'never imports when round 2 needs attention (no fallback to round 1)' {
            InModuleScope Metra {
                Mock Invoke-MetraCopilotDriver {
                    $rt = (Get-MetraCopilotReviewPaths).Runtime
                    @{ status = 'ROUND2_NEEDS_ATTENTION'; round1ReviewFile = (Join-Path $rt 'Demo-diff-round1-review.md')
                        note = 'Round 2 did not produce a usable review' } | ConvertTo-Json |
                        Set-Content -LiteralPath (Join-Path $rt 'Demo.diff.state.json')
                    10
                }
                $r = Invoke-MetraInspectCopilotReview -Name Demo -WarningAction SilentlyContinue
                $r.status | Should -Be 'ROUND2_NEEDS_ATTENTION'
                $r.imported | Should -BeFalse
                Should -Invoke Import-MetraInspectExternalReview -Times 0
            }
        }

        It 'reports BUSY when another driver run holds the lock (exit 8)' {
            # Rule: one Copilot driver run at a time; a second run reports BUSY instead of colliding (2026-12-10).
            InModuleScope Metra {
                Mock Invoke-MetraCopilotDriver { 8 }
                $r = Invoke-MetraInspectCopilotReview -Name Demo -WarningAction SilentlyContinue
                $r.status | Should -Be 'BUSY'
                Should -Invoke Import-MetraInspectExternalReview -Times 0
            }
        }
    }

    Context 'attach session and steps' {
        It 'step send refuses without a text file and sends nothing' {
            InModuleScope Metra {
                Mock Invoke-MetraCopilotDriver { 0 }
                { Invoke-MetraInspectCopilotReview -Mode step -Action send } | Should -Throw '*-TextFile*'
                { Invoke-MetraInspectCopilotReview -Mode step -Action goto } | Should -Throw '*-Url*'
                { Invoke-MetraInspectCopilotReview -Mode step } | Should -Throw '*needs an action*'
                Should -Invoke Invoke-MetraCopilotDriver -Times 0
            }
        }

        It 'step send passes one message and its attachments to the driver' {
            $text = Join-Path $TestDrive 'msg.txt'
            $att = Join-Path $TestDrive 'pack.md'
            Set-Content -LiteralPath $text -Value 'Please review the attached file.'
            Set-Content -LiteralPath $att -Value 'pack'
            InModuleScope Metra -Parameters @{ Text = $text; Att = $att } {
                param($Text, $Att)
                Mock Invoke-MetraCopilotDriver { 0 }
                Invoke-MetraInspectCopilotReview -Mode step -Action send -TextFile $Text -File @($Att) | Out-Null
                Should -Invoke Invoke-MetraCopilotDriver -Times 1 -ParameterFilter {
                    $Arguments[0] -eq 'step' -and $Arguments[1] -eq 'send' -and ($Arguments -join ' ') -match '--text-file' -and
                    @($Arguments | Where-Object { $_ -eq '--file' }).Count -eq 1
                }
            }
        }

        It 'step read-reply imports a recovered diff review against the current hash, gate unaffirmed' {
            $hash = $script:Hash
            InModuleScope Metra -Parameters @{ Hash = $hash } {
                param($Hash)
                Mock Resolve-MetraInspectProjectContext { [PSCustomObject]@{ Ok = $true; Project = 'Demo'; Root = 'x'; Error = $null } }
                Mock Get-MetraInspectDiffContentHash { $Hash }.GetNewClosure()
                Mock Import-MetraInspectExternalReview { [PSCustomObject]@{ ok = $true; verdict = 'approve' } }
                Mock Set-MetraInspectGateAffirm { throw 'gate must never be affirmed by the Copilot lane' }
                Mock Invoke-MetraCopilotDriver {
                    $rt = $env:METRA_COPILOT_RUNTIME
                    $review = Join-Path $rt 'Demo-diff-review.md'
                    Set-Content -LiteralPath $review -Value "## Demo External Review`ncontentHash: $Hash`nverdict: approve"
                    @{ mode = 'diff'; status = 'REVIEW_READY'; verdict = 'approve'; contentHashEchoed = $true; reviewFile = $review } |
                        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $rt 'Demo.diff.state.json')
                    @{ mode = 'step'; status = 'STEP_DONE'; action = 'read-reply' } | ConvertTo-Json |
                        Set-Content -LiteralPath (Join-Path $rt 'Demo.step.state.json')
                    0
                }.GetNewClosure()
                $r = Invoke-MetraInspectCopilotReview -Mode step -Action read-reply -Name Demo -Round2
                $r.review.imported | Should -BeTrue
                $r.review.gateAffirmed | Should -BeFalse
                Should -Invoke Invoke-MetraCopilotDriver -Times 1 -ParameterFilter {
                    ($Arguments -join ' ') -match "--hash $Hash" -and $Arguments -contains '--no-last-line'
                }
                Should -Invoke Set-MetraInspectGateAffirm -Times 0
            }
        }

        It 'step read-reply -PlanReview needs a recorded plan request' {
            InModuleScope Metra {
                Mock Resolve-MetraInspectProjectContext { [PSCustomObject]@{ Ok = $true; Project = 'NoPlan'; Root = 'x'; Error = $null } }
                Mock Invoke-MetraCopilotDriver { 0 }
                { Invoke-MetraInspectCopilotReview -Mode step -Action read-reply -Name NoPlan -PlanReview } | Should -Throw '*plan request*'
                Should -Invoke Invoke-MetraCopilotDriver -Times 0
            }
        }

        It 'session defaults to status and passes start/stop through' {
            InModuleScope Metra {
                Mock Invoke-MetraCopilotDriver { 0 }
                Invoke-MetraInspectCopilotReview -Mode session | Out-Null
                Should -Invoke Invoke-MetraCopilotDriver -Times 1 -ParameterFilter { $Arguments[0] -eq 'session' -and $Arguments[1] -eq 'status' }
                Invoke-MetraInspectCopilotReview -Mode session -Action start | Out-Null
                Should -Invoke Invoke-MetraCopilotDriver -Times 1 -ParameterFilter { $Arguments[1] -eq 'start' }
            }
        }
    }

    Context 'plan lane' {
        BeforeEach {
            $stickyPath = Join-Path $env:METRA_COPILOT_RUNTIME 'plan-sticky.json'
            if (Test-Path -LiteralPath $stickyPath) { Remove-Item -LiteralPath $stickyPath -Force }
        }

        It 'files a plan review with the planHash echoed and never marks it approved' {
            $planDir = Join-Path $TestDrive 'plans'
            New-Item -ItemType Directory -Path $planDir -Force | Out-Null
            $plan = Join-Path $planDir 'demo.plan.md'
            Set-Content -LiteralPath $plan -Value '# Demo plan' -NoNewline
            $slot = $script:Slot
            InModuleScope Metra -Parameters @{ Plan = $plan; Slot = $slot } {
                param($Plan, $Slot)
                $planHash = Get-MetraInspectSha256HexUtf8 -Text '# Demo plan'
                Mock Resolve-MetraInspectPlanPath { [PSCustomObject]@{ Ok = $true; ListOnly = $false; Path = $Plan } }.GetNewClosure()
                Mock Resolve-MetraInspectProjectContext { [PSCustomObject]@{ Ok = $true; Project = 'Demo'; Root = $Slot } }.GetNewClosure()
                Mock Invoke-MetraInspectPackOnly { [PSCustomObject]@{ Path = $Plan } }.GetNewClosure()
                Mock Resolve-MetraInspectReviewSlotRoot { [PSCustomObject]@{ SlotRoot = $Slot } }.GetNewClosure()
                Mock Ensure-MetraInspectSlotDirectory { }
                Mock Invoke-MetraCopilotDriver {
                    $rt = $env:METRA_COPILOT_RUNTIME
                    $review = Join-Path $rt 'Demo-plan-review.md'
                    Set-Content -LiteralPath $review -Value "## Demo Plan Review`nplanHash: $planHash`nverdict: changes-requested"
                    @{ status = 'REVIEW_READY'; verdict = 'changes-requested'; reviewFile = $review; chat = 'https://copilot.cloud.microsoft/chat/conversation/abc' } | ConvertTo-Json |
                        Set-Content -LiteralPath (Join-Path $rt 'Demo.plan.state.json')
                    0
                }.GetNewClosure()
                Mock Invoke-MetraCopilotDeleteChat { throw 'plan lane must not delete chats' }
                $r = Invoke-MetraInspectCopilotReview -Mode plan -Name Demo -Latest
                $r.saved | Should -BeTrue
                $r.deleted | Should -BeFalse
                $r.deleteStatus | Should -Be 'RETAINED'
                $r.planHash | Should -Be $planHash
                $r.passCount | Should -Be 1
                Should -Invoke Invoke-MetraInspectPackOnly -Times 1 -ParameterFilter { $NoClipboard }
                Should -Invoke Invoke-MetraCopilotDeleteChat -Times 0
                $meta = Get-Content -LiteralPath (Join-Path $Slot 'plan-review.json') -Raw | ConvertFrom-Json
                $meta.approved | Should -BeFalse
                $meta.planHash | Should -Be $planHash
                (Get-Content -LiteralPath (Join-Path $Slot 'plan-review.md') -Raw) | Should -Match 'Demo Plan Review'
                $sticky = Get-MetraCopilotPlanSticky -PlanPath $Plan
                $sticky.passCount | Should -Be 1
                $sticky.conversationUrl | Should -Match '/conversation/abc'
            }
        }

        It 'passes --conversation-url when sticky has a prior chat URL' {
            $planDir = Join-Path $TestDrive 'plans-reuse'
            New-Item -ItemType Directory -Path $planDir -Force | Out-Null
            $plan = Join-Path $planDir 'reuse.plan.md'
            Set-Content -LiteralPath $plan -Value "# Reuse plan`n`nbody v2"
            $slot = $script:Slot
            InModuleScope Metra -Parameters @{ Plan = $plan; Slot = $slot } {
                param($Plan, $Slot)
                $planHash = (Get-MetraPlanIdentity -Text (Get-Content -LiteralPath $Plan -Raw)).PlanHash
                Set-MetraCopilotPlanSticky -PlanPath $Plan -ConversationUrl 'https://copilot.cloud.microsoft/chat/conversation/sticky-1' `
                    -PassCount 1 -LastPlanHash ('a' * 64) -Project Demo
                Mock Resolve-MetraInspectPlanPath { [PSCustomObject]@{ Ok = $true; ListOnly = $false; Path = $Plan } }.GetNewClosure()
                Mock Resolve-MetraInspectProjectContext { [PSCustomObject]@{ Ok = $true; Project = 'Demo'; Root = $Slot } }.GetNewClosure()
                Mock Invoke-MetraInspectPackOnly { [PSCustomObject]@{ Path = $Plan } }.GetNewClosure()
                Mock Resolve-MetraInspectReviewSlotRoot { [PSCustomObject]@{ SlotRoot = $Slot } }.GetNewClosure()
                Mock Ensure-MetraInspectSlotDirectory { }
                Mock Invoke-MetraCopilotDriver {
                    $rt = $env:METRA_COPILOT_RUNTIME
                    $review = Join-Path $rt 'Demo-plan-review.md'
                    Set-Content -LiteralPath $review -Value "## Demo Plan Review`nplanHash: $planHash`nverdict: approve"
                    @{ status = 'REVIEW_READY'; verdict = 'approve'; reviewFile = $review; chat = 'https://copilot.cloud.microsoft/chat/conversation/sticky-1' } | ConvertTo-Json |
                        Set-Content -LiteralPath (Join-Path $rt 'Demo.plan.state.json')
                    0
                }.GetNewClosure()
                $r = Invoke-MetraInspectCopilotPlan -Name Demo -Path $Plan
                $r.saved | Should -BeTrue
                $r.stickyReuse | Should -BeTrue
                $r.passCount | Should -Be 2
                Should -Invoke Invoke-MetraCopilotDriver -Times 1 -ParameterFilter {
                    ($Arguments -join ' ') -match '--conversation-url\s+https://copilot\.cloud\.microsoft/chat/conversation/sticky-1'
                }
            }
        }

        It 'refuses PLAN_PASS_LIMIT after five successful sticky passes without -NewChat' {
            $planDir = Join-Path $TestDrive 'plans-limit'
            New-Item -ItemType Directory -Path $planDir -Force | Out-Null
            $plan = Join-Path $planDir 'limit.plan.md'
            Set-Content -LiteralPath $plan -Value "# Limit plan`n`npass six"
            $slot = $script:Slot
            InModuleScope Metra -Parameters @{ Plan = $plan; Slot = $slot } {
                param($Plan, $Slot)
                $planHash = (Get-MetraPlanIdentity -Text (Get-Content -LiteralPath $Plan -Raw)).PlanHash
                Set-MetraCopilotPlanSticky -PlanPath $Plan -ConversationUrl 'https://copilot.cloud.microsoft/chat/conversation/lim' `
                    -PassCount 5 -LastPlanHash ('b' * 64) -Project Demo
                Mock Resolve-MetraInspectPlanPath { [PSCustomObject]@{ Ok = $true; ListOnly = $false; Path = $Plan } }.GetNewClosure()
                Mock Resolve-MetraInspectProjectContext { [PSCustomObject]@{ Ok = $true; Project = 'Demo'; Root = $Slot } }.GetNewClosure()
                Mock Invoke-MetraCopilotDriver { throw 'driver must not run at PLAN_PASS_LIMIT' }
                $r = Invoke-MetraInspectCopilotPlan -Name Demo -Path $Plan
                $r.status | Should -Be 'PLAN_PASS_LIMIT'
                $r.saved | Should -BeFalse
                Should -Invoke Invoke-MetraCopilotDriver -Times 0
            }
        }

        It 'replaces the saved chat with -NewChat and omits --conversation-url' {
            $planDir = Join-Path $TestDrive 'plans-newchat'
            New-Item -ItemType Directory -Path $planDir -Force | Out-Null
            $plan = Join-Path $planDir 'newchat.plan.md'
            Set-Content -LiteralPath $plan -Value "# NewChat plan`n`nagain"
            $slot = $script:Slot
            InModuleScope Metra -Parameters @{ Plan = $plan; Slot = $slot } {
                param($Plan, $Slot)
                $planHash = (Get-MetraPlanIdentity -Text (Get-Content -LiteralPath $Plan -Raw)).PlanHash
                Set-MetraCopilotPlanSticky -PlanPath $Plan -ConversationUrl 'https://copilot.cloud.microsoft/chat/conversation/old' `
                    -PassCount 5 -LastPlanHash $planHash -Project Demo
                Mock Resolve-MetraInspectPlanPath { [PSCustomObject]@{ Ok = $true; ListOnly = $false; Path = $Plan } }.GetNewClosure()
                Mock Resolve-MetraInspectProjectContext { [PSCustomObject]@{ Ok = $true; Project = 'Demo'; Root = $Slot } }.GetNewClosure()
                Mock Invoke-MetraInspectPackOnly { [PSCustomObject]@{ Path = $Plan } }.GetNewClosure()
                Mock Resolve-MetraInspectReviewSlotRoot { [PSCustomObject]@{ SlotRoot = $Slot } }.GetNewClosure()
                Mock Ensure-MetraInspectSlotDirectory { }
                Mock Invoke-MetraCopilotDriver {
                    $rt = $env:METRA_COPILOT_RUNTIME
                    $review = Join-Path $rt 'Demo-plan-review.md'
                    Set-Content -LiteralPath $review -Value "## Demo Plan Review`nplanHash: $planHash`nverdict: approve"
                    @{ status = 'REVIEW_READY'; verdict = 'approve'; reviewFile = $review; chat = 'https://copilot.cloud.microsoft/chat/conversation/fresh' } | ConvertTo-Json |
                        Set-Content -LiteralPath (Join-Path $rt 'Demo.plan.state.json')
                    0
                }.GetNewClosure()
                $r = Invoke-MetraInspectCopilotPlan -Name Demo -Path $Plan -NewChat
                $r.saved | Should -BeTrue
                $r.stickyReuse | Should -BeFalse
                $r.passCount | Should -Be 1
                Should -Invoke Invoke-MetraCopilotDriver -Times 1 -ParameterFilter {
                    ($Arguments -join ' ') -notmatch '--conversation-url'
                }
            }
        }

        It 'refuses PLAN_UNCHANGED when sticky lastPlanHash matches' {
            $planDir = Join-Path $TestDrive 'plans-unchanged'
            New-Item -ItemType Directory -Path $planDir -Force | Out-Null
            $plan = Join-Path $planDir 'same.plan.md'
            Set-Content -LiteralPath $plan -Value "# Same plan`n`nunchanged" -NoNewline
            $slot = $script:Slot
            InModuleScope Metra -Parameters @{ Plan = $plan; Slot = $slot } {
                param($Plan, $Slot)
                $planText = [System.IO.File]::ReadAllText($Plan)
                $planHash = Get-MetraInspectSha256HexUtf8 -Text $planText
                Set-MetraCopilotPlanSticky -PlanPath $Plan -ConversationUrl 'https://copilot.cloud.microsoft/chat/conversation/u' `
                    -PassCount 1 -LastPlanHash $planHash -Project Demo
                Mock Resolve-MetraInspectPlanPath { [PSCustomObject]@{ Ok = $true; ListOnly = $false; Path = $Plan } }.GetNewClosure()
                Mock Resolve-MetraInspectProjectContext { [PSCustomObject]@{ Ok = $true; Project = 'Demo'; Root = $Slot } }.GetNewClosure()
                Mock Invoke-MetraCopilotDriver { throw 'driver must not run for PLAN_UNCHANGED' }
                $r = Invoke-MetraInspectCopilotPlan -Name Demo -Path $Plan
                $r.status | Should -Be 'PLAN_UNCHANGED'
                Should -Invoke Invoke-MetraCopilotDriver -Times 0
            }
        }

        It 'refuses heading and secrets gates without calling the driver' {
            $planDir = Join-Path $TestDrive 'plans-gate'
            New-Item -ItemType Directory -Path $planDir -Force | Out-Null
            $noHeading = Join-Path $planDir 'nohead.plan.md'
            Set-Content -LiteralPath $noHeading -Value 'plain text without a markdown heading'
            $begin = '-----BEGIN ' + 'PRIVATE KEY-----'
            $end = '-----END ' + 'PRIVATE KEY-----'
            $secretsPlan = Join-Path $planDir 'secrets.plan.md'
            Set-Content -LiteralPath $secretsPlan -Value ("# Secrets`n`n$begin`nMIIEvQIBADANBgkqhkiG9w0BAQEFA`n$end")
            $slot = $script:Slot
            InModuleScope Metra -Parameters @{ NoHeading = $noHeading; SecretsPlan = $secretsPlan; Slot = $slot } {
                param($NoHeading, $SecretsPlan, $Slot)
                Mock Resolve-MetraInspectProjectContext { [PSCustomObject]@{ Ok = $true; Project = 'Demo'; Root = $Slot } }.GetNewClosure()
                Mock Invoke-MetraCopilotDriver { throw 'driver must not run when gate fails' }
                Mock Resolve-MetraInspectPlanPath { [PSCustomObject]@{ Ok = $true; ListOnly = $false; Path = $NoHeading } }.GetNewClosure()
                $r1 = Invoke-MetraInspectCopilotPlan -Name Demo -Path $NoHeading
                $r1.status | Should -Be 'PLAN_NO_HEADING'
                Mock Resolve-MetraInspectPlanPath { [PSCustomObject]@{ Ok = $true; ListOnly = $false; Path = $SecretsPlan } }.GetNewClosure()
                $r2 = Invoke-MetraInspectCopilotPlan -Name Demo -Path $SecretsPlan
                $r2.status | Should -Be 'PLAN_SECRETS'
                Should -Invoke Invoke-MetraCopilotDriver -Times 0
            }
        }
    }

    Context 'CLI' {
        It 'routes inspect copilot and the submit alias with flags' {
            InModuleScope Metra {
                Mock Invoke-MetraInspectCopilotReview { 'ok' }
                Show-MetraInspectCli -Rest @('copilot', '-CheckOnly', '-Hold', '-MaxSourceFiles', '3') -Name Demo | Should -Be 'ok'
                Should -Invoke Invoke-MetraInspectCopilotReview -Times 1 -ParameterFilter {
                    $Mode -eq 'diff' -and $Name -eq 'Demo' -and $CheckOnly -and $Hold -and $MaxSourceFiles -eq 3
                }
                Show-MetraInspectCli -Rest @('submit', 'plan', 'my-plan', '-CopilotProject', 'Shelf') -Name Demo | Out-Null
                Should -Invoke Invoke-MetraInspectCopilotReview -Times 1 -ParameterFilter {
                    $Mode -eq 'plan' -and $Fragment -eq 'my-plan' -and $CopilotProject -eq 'Shelf'
                }
                Show-MetraInspectCli -Rest @('copilot', 'plan', '-Latest', '-NewChat') -Name Demo | Out-Null
                Should -Invoke Invoke-MetraInspectCopilotReview -Times 1 -ParameterFilter {
                    $Mode -eq 'plan' -and $Latest -and $NewChat
                }
                { Show-MetraInspectCli -Rest @('copilot', '-MaxSourceFiles', '99') -Name Demo } | Should -Throw '*0 to 20*'
                Show-MetraInspectCli -Rest @('copilot', 'session', 'start') -Name Demo | Out-Null
                Should -Invoke Invoke-MetraInspectCopilotReview -Times 1 -ParameterFilter { $Mode -eq 'session' -and $Action -eq 'start' }
                Show-MetraInspectCli -Rest @('copilot', 'step', 'send', '-TextFile', 'm.txt', '-File', 'a.md', '-File', 'b.md') -Name Demo | Out-Null
                Should -Invoke Invoke-MetraInspectCopilotReview -Times 1 -ParameterFilter {
                    $Mode -eq 'step' -and $Action -eq 'send' -and $TextFile -eq 'm.txt' -and @($File).Count -eq 2
                }
                Show-MetraInspectCli -Rest @('copilot', 'step', 'read-reply', '-PlanReview', '-Round2') -Name Demo | Out-Null
                Should -Invoke Invoke-MetraInspectCopilotReview -Times 1 -ParameterFilter {
                    $Mode -eq 'step' -and $Action -eq 'read-reply' -and $PlanReview -and $Round2
                }
                Show-MetraInspectCli -Rest @('copilot', 'snapshot') -Name Demo | Out-Null
                Should -Invoke Invoke-MetraInspectCopilotReview -Times 1 -ParameterFilter { $Mode -eq 'snapshot' }
                Show-MetraInspectCli -Rest @('copilot', 'cleanup', '-OlderThanHours', '0') -Name Demo | Out-Null
                Should -Invoke Invoke-MetraInspectCopilotReview -Times 1 -ParameterFilter {
                    $Mode -eq 'cleanup' -and $OlderThanHours -eq 0 -and $Name -eq 'Demo'
                }
                Show-MetraInspectCli -Rest @('copilot', '-UseProject') -Name Demo | Out-Null
                Should -Invoke Invoke-MetraInspectCopilotReview -Times 1 -ParameterFilter {
                    $Mode -eq 'diff' -and $UseProject
                }
            }
        }
    }

    Context 'driver self-test' {
        It 'browser-free driver helpers pass their unittest suite' {
            $py = Join-Path $script:SavedLocalAppData 'BrowseKit\venv\Scripts\python.exe'
            if ($env:METRA_COPILOT_PYTHON) { $py = $env:METRA_COPILOT_PYTHON }
            if (-not (Test-Path -LiteralPath $py)) {
                Set-ItResult -Skipped -Because 'no Python for the Copilot driver on this machine'
                return
            }
            $test = Join-Path (Resolve-Path (Join-Path $PSScriptRoot '..')).Path 'tools\copilot-review\test_copilot_review.py'
            $out = & $py -I $test 2>&1 | Out-String
            $LASTEXITCODE | Should -Be 0 -Because $out
        }
    }
}
