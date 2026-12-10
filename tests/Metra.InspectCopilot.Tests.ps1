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
                Mock Import-MetraInspectExternalReview { [PSCustomObject]@{ ok = $true; verdict = 'changes-requested' } }
                Mock Set-MetraInspectBingGateAffirm { throw 'gate must never be affirmed by the Copilot lane' }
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

        It 'imports a hash-echoed review and leaves the gate unaffirmed' {
            $hash = $script:Hash
            InModuleScope Metra -Parameters @{ Hash = $hash } {
                param($Hash)
                Mock Invoke-MetraCopilotDriver {
                    $rt = $env:METRA_COPILOT_RUNTIME
                    $review = Join-Path $rt 'Demo-diff-review.md'
                    Set-Content -LiteralPath $review -Value "## Demo External Review`ncontentHash: $Hash`nverdict: changes-requested"
                    @{ project = 'Demo'; mode = 'diff'; status = 'REVIEW_READY'; verdict = 'changes-requested'; contentHashEchoed = $true
                        reviewFile = $review; chat = 'https://copilot.cloud.microsoft/chat/conversation/x' } |
                        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $rt 'Demo.diff.state.json')
                    0
                }.GetNewClosure()
                $r = Invoke-MetraInspectCopilotReview -Name Demo
                $r.status | Should -Be 'REVIEW_READY'
                $r.imported | Should -BeTrue
                $r.gateAffirmed | Should -BeFalse
                Should -Invoke Import-MetraInspectExternalReview -Times 1 -ParameterFilter { $Name -eq 'Demo' -and $Path -like '*Demo-diff-review.md' }
                Should -Invoke Set-MetraInspectBingGateAffirm -Times 0
                # The driver got the allow list and every pack file.
                Should -Invoke Invoke-MetraCopilotDriver -Times 1 -ParameterFilter {
                    ($Arguments -join ' ') -match '--allowed-json' -and @($Arguments | Where-Object { $_ -eq '--pack-file' }).Count -eq 4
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
                    @{ status = 'REVIEW_READY'; verdict = 'blocked'; contentHashEchoed = $true; reviewFile = (Join-Path $rt 'x.md') } |
                        ConvertTo-Json | Set-Content -LiteralPath (Join-Path $rt 'Demo.diff.state.json')
                    0
                }
                $r = Invoke-MetraInspectCopilotReview -Name Demo -NoImport
                $r.imported | Should -BeFalse
                $r.verdict | Should -Be 'blocked'
                Should -Invoke Import-MetraInspectExternalReview -Times 0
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
                Mock Set-MetraInspectBingGateAffirm { throw 'gate must never be affirmed by the Copilot lane' }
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
                Should -Invoke Set-MetraInspectBingGateAffirm -Times 0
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
                    @{ status = 'REVIEW_READY'; verdict = 'changes-requested'; reviewFile = $review } | ConvertTo-Json |
                        Set-Content -LiteralPath (Join-Path $rt 'Demo.plan.state.json')
                    0
                }.GetNewClosure()
                $r = Invoke-MetraInspectCopilotReview -Mode plan -Name Demo -Latest
                $r.saved | Should -BeTrue
                $r.planHash | Should -Be $planHash
                Should -Invoke Invoke-MetraInspectPackOnly -Times 1 -ParameterFilter { $NoClipboard }
                $meta = Get-Content -LiteralPath (Join-Path $Slot 'plan-review.json') -Raw | ConvertFrom-Json
                $meta.approved | Should -BeFalse
                $meta.planHash | Should -Be $planHash
                (Get-Content -LiteralPath (Join-Path $Slot 'plan-review.md') -Raw) | Should -Match 'Demo Plan Review'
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
