# Requires Pester 5+. Run via:
# pwsh -NoProfile -Command "Invoke-Pester -Path .\tests\Metra.Inspect.Tests.ps1"

BeforeAll {
    $metraRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    $script:RepoRoot = $metraRoot
    Import-Module (Join-Path $metraRoot 'scripts\Metra.psd1') -Force

    # Share isolation: pack/import paths mirror into Get-MetraShareRoot. Tests that do not mock it
    # themselves must never reach the operator's live OneDrive Share (Copilot reviews that copy).
    # Capture the real Share\Metra artifact stamps first so the final Describe can prove no write.
    $script:RealShareMetraStamps = @{}
    try {
        $realShareRoot = InModuleScope Metra { Get-MetraShareRoot }
        $realShareMetra = Join-Path $realShareRoot 'Share\Metra'
        if (Test-Path -LiteralPath $realShareMetra) {
            foreach ($f in Get-ChildItem -LiteralPath $realShareMetra -File) {
                $script:RealShareMetraStamps[$f.FullName] = $f.LastWriteTimeUtc
            }
        }
    }
    catch {
        $script:RealShareMetraStamps = @{}
    }
    $env:METRA_TEST_SHARE_ROOT = Join-Path ([System.IO.Path]::GetTempPath()) ('metra-inspect-test-share-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $env:METRA_TEST_SHARE_ROOT -Force | Out-Null
    Mock Get-MetraShareRoot -ModuleName Metra { $env:METRA_TEST_SHARE_ROOT }

    # Review import requires the full four-file contract set (same rule as the send gates).
    # Import tests that build a slot by hand call this to add whichever files are missing;
    # files a test wrote itself (for example a seeded review-state.md) are kept.
    InModuleScope Metra {
        function script:Initialize-MetraTestReviewContract {
            param([Parameter(Mandatory)][string]$SlotKey)
            $hash = [string](Get-MetraInspectDiffContentHash -SlotKey $SlotKey)
            $c = Get-MetraInspectReviewContractPaths -SlotKey $SlotKey
            $texts = [ordered]@{
                $c.HandoffPath     = "# test handoff`ncontentHash: $hash`n"
                $c.ManifestPath    = "# test manifest`ncontentHash: $hash`n"
                $c.ReviewStatePath = (New-MetraInspectReviewStateForPack -SlotKey $SlotKey -ContentHash $hash -PriorContentHash '')
                $c.PackDiffPath    = "# test pack`ncontentHash: $hash`n"
            }
            foreach ($path in $texts.Keys) {
                if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
                    Write-MetraAtomicUtf8Text -Path $path -Text ([string]$texts[$path])
                }
            }
        }
    }
}

AfterAll {
    if ($env:METRA_TEST_SHARE_ROOT -and (Test-Path -LiteralPath $env:METRA_TEST_SHARE_ROOT)) {
        Remove-Item -LiteralPath $env:METRA_TEST_SHARE_ROOT -Recurse -Force -ErrorAction SilentlyContinue
    }
    Remove-Item Env:\METRA_TEST_SHARE_ROOT -ErrorAction SilentlyContinue
}

Describe 'Inspect file classification' {
    It 'classifies PowerShell as code' {
        InModuleScope Metra {
            Get-MetraInspectFileClass -RelativePath 'scripts/private/Inspect.ps1' | Should -Be 'code'
        }
    }

    It 'skips lockfiles and credentials' {
        InModuleScope Metra {
            Get-MetraInspectFileClass -RelativePath 'package-lock.json' | Should -Be 'skip'
            Get-MetraInspectFileClass -RelativePath 'credentials/config.json' | Should -Be 'skip'
        }
    }

    It 'skips root env dotfiles without stripping the leading dot' {
        InModuleScope Metra {
            Get-MetraInspectFileClass -RelativePath '.env' | Should -Be 'skip'
            Get-MetraInspectFileClass -RelativePath './.env' | Should -Be 'skip'
            Get-MetraInspectFileClass -RelativePath '.env.local' | Should -Be 'skip'
            Get-MetraInspectFileClass -RelativePath './.env.production' | Should -Be 'skip'
        }
    }

    It 'does not classify harmless root dotfiles as env secrets' {
        InModuleScope Metra {
            Get-MetraInspectFileClass -RelativePath '.gitignore' | Should -Be 'config'
            Get-MetraInspectFileClass -RelativePath './.editorconfig' | Should -Be 'config'
        }
    }

    It 'classifies markdown as docs' {
        InModuleScope Metra {
            Get-MetraInspectFileClass -RelativePath 'AGENTS.md' | Should -Be 'docs'
        }
    }

    It 'classifies Swift and Objective-C as code' {
        InModuleScope Metra {
            Get-MetraInspectFileClass -RelativePath 'xcode-drop/Wayside/Gems/HTTPClient.swift' | Should -Be 'code'
            Get-MetraInspectFileClass -RelativePath 'xcode-drop/WaysideTests/Bite16eTests.swift' | Should -Be 'code'
            Get-MetraInspectFileClass -RelativePath 'Sources/Foo.m' | Should -Be 'code'
            Get-MetraInspectFileClass -RelativePath 'Sources/Bar.mm' | Should -Be 'code'
        }
    }

    It 'demotes bulk gem tiles and generated trees; keeps manifests as config' {
        InModuleScope Metra {
            Get-MetraInspectFileClass -RelativePath 'gems-site/v1/160_-350.json' | Should -Be 'generated'
            Get-MetraInspectFileClass -RelativePath 'gems-site/index.json' | Should -Be 'config'
            Get-MetraInspectFileClass -RelativePath 'gems-site/areas/illinois.json' | Should -Be 'config'
            Get-MetraInspectFileClass -RelativePath 'gems-site/_headers' | Should -Be 'config'
            Get-MetraInspectFileClass -RelativePath 'brands/wayne-autosales/generated/index.html' | Should -Be 'generated'
            Get-MetraInspectFileClass -RelativePath 'site/generated/out.css' | Should -Be 'generated'
        }
    }
}

Describe 'Inspect scope reducer' {
    It 'prefers code over docs and skips lockfiles' {
        InModuleScope Metra {
            $files = @(
                [PSCustomObject]@{ path = 'package-lock.json'; content = 'x' }
                [PSCustomObject]@{ path = 'README.md'; content = 'docs' }
                [PSCustomObject]@{ path = 'src/App.ps1'; content = 'code here' }
            )
            $r = Reduce-MetraInspectDiffFiles -Files $files
            $r.SkippedFileCount | Should -Be 1
            ($r.Files | Where-Object { $_.path -eq 'src/App.ps1' }).Count | Should -Be 1
            ($r.Files | Where-Object { $_.class -eq 'docs' }).Count | Should -BeGreaterThan 0
        }
    }

    It 'keeps Swift implementation ahead of bulk gem tiles under the external-review file cap' {
        InModuleScope Metra {
            $files = New-Object System.Collections.Generic.List[object]
            foreach ($i in 1..80) {
                [void]$files.Add([PSCustomObject]@{
                        path    = ("gems-site/v1/{0}_-350.json" -f (100 + $i))
                        content = "{`"id`":$i}"
                    })
            }
            foreach ($name in @('HTTPClient.swift', 'WebLink.swift', 'ExampleTrip.swift', 'Bite16eTests.swift')) {
                [void]$files.Add([PSCustomObject]@{
                        path    = "xcode-drop/Wayside/$name"
                        content = "// $name body"
                    })
            }
            [void]$files.Add([PSCustomObject]@{ path = 'gems-site/index.json'; content = '{"areas":[]}' })
            [void]$files.Add([PSCustomObject]@{ path = 'tools/build_gems.py'; content = 'def main(): pass' })

            $r = Reduce-MetraInspectDiffFiles -Files @($files.ToArray()) -MaxFiles 64 -MaxBytesPerFile 96000 -IncludeDocs
            $kept = @($r.Files | ForEach-Object { $_.path })
            $kept | Should -Contain 'xcode-drop/Wayside/HTTPClient.swift'
            $kept | Should -Contain 'xcode-drop/Wayside/WebLink.swift'
            $kept | Should -Contain 'xcode-drop/Wayside/ExampleTrip.swift'
            $kept | Should -Contain 'xcode-drop/Wayside/Bite16eTests.swift'
            $kept | Should -Contain 'tools/build_gems.py'
            $kept | Should -Contain 'gems-site/index.json'
            (@($kept | Where-Object { $_ -like 'gems-site/v1/*' }).Count) | Should -BeLessThan 60
            $r.OmittedByFileCap.Count | Should -BeGreaterThan 0
            (@($r.OmittedByFileCap | Where-Object { $_ -like 'gems-site/v1/*' }).Count) | Should -BeGreaterThan 0
        }
    }
}

Describe 'Inspect findings JSON parse' {
    It 'parses a findings array' {
        InModuleScope Metra {
            $msg = '[{"severity":"High","confidence":"Low","category":"Security","file":"a.ps1","line":1,"finding":"x","recommendation":"y","evidence":"z"}]'
            $p = ConvertTo-MetraInspectFindings -Message $msg
            $p.Ok | Should -BeTrue
            $p.Findings.Count | Should -Be 1
            $p.Findings[0].severity | Should -Be 'High'
            $p.Findings[0].confidence | Should -Be 'Low'
        }
    }

    It 'parses fenced JSON wrapper object' {
        InModuleScope Metra {
            $msg = @'
```json
{"findings":[]}
```
'@
            $p = ConvertTo-MetraInspectFindings -Message $msg
            $p.Ok | Should -BeTrue
            $p.Findings.Count | Should -Be 0
        }
    }

    It 'fails closed on non-JSON' {
        InModuleScope Metra {
            $p = ConvertTo-MetraInspectFindings -Message 'not json at all'
            $p.Ok | Should -BeFalse
            $p.Excerpt | Should -Not -BeNullOrEmpty
        }
    }

    It 'non-integer line becomes null while Ok' {
        InModuleScope Metra {
            $msg = '[{"severity":"High","confidence":"Low","category":"Security","file":"a.ps1","line":"abc","finding":"x","recommendation":"y","evidence":"z"}]'
            $p = ConvertTo-MetraInspectFindings -Message $msg
            $p.Ok | Should -BeTrue
            $p.Findings.Count | Should -Be 1
            $p.Findings[0].line | Should -BeNullOrEmpty
        }
    }

    It 'clamps invalid severity confidence and category enums' {
        InModuleScope Metra {
            $msg = '[{"severity":"bogus","confidence":"Maybe","category":"Unknown","file":"a.ps1","line":null,"finding":"x","recommendation":"","evidence":""}]'
            $p = ConvertTo-MetraInspectFindings -Message $msg
            $p.Ok | Should -BeTrue
            $p.Findings[0].severity | Should -Be 'Info'
            $p.Findings[0].confidence | Should -Be 'Medium'
            $p.Findings[0].category | Should -Be 'Standards'
        }
    }

    It 'preserves Critical severity in findings JSON' {
        InModuleScope Metra {
            $msg = '[{"severity":"Critical","confidence":"Maybe","category":"Unknown","file":"a.ps1","line":null,"finding":"x","recommendation":"","evidence":""}]'
            $p = ConvertTo-MetraInspectFindings -Message $msg
            $p.Ok | Should -BeTrue
            $p.Findings[0].severity | Should -Be 'Critical'
        }
    }

    It 'extracts JSON object from leading prose' {
        InModuleScope Metra {
            $msg = @'
Here is my review output:
{"findings":[{"severity":"Low","confidence":"Medium","category":"Standards","file":"a.ps1","line":1,"finding":"x","recommendation":"y","evidence":"z"}]}
'@
            $p = ConvertTo-MetraInspectFindings -Message $msg
            $p.Ok | Should -BeTrue
            $p.Findings.Count | Should -Be 1
        }
    }

    It 'extracts fenced json block not at message start' {
        InModuleScope Metra {
            $msg = @'
Review complete:
```json
{"findings":[]}
```
'@
            $p = ConvertTo-MetraInspectFindings -Message $msg
            $p.Ok | Should -BeTrue
            $p.Findings.Count | Should -Be 0
        }
    }

    It 'flags plan-summary JSON as wrong shape with actionable error' {
        InModuleScope Metra {
            $msg = '{"overview":"AzDO integration","implementation_steps":[{"step_name":"Config"}]}'
            $p = ConvertTo-MetraInspectFindings -Message $msg
            $p.Ok | Should -BeFalse
            $p.ShapeMismatch | Should -BeTrue
            $p.Error | Should -Match 'wrong JSON shape'
            $p.Error | Should -Match 'overview'
        }
    }

    It 'does not flag valid findings wrapper as wrong shape' {
        InModuleScope Metra {
            $msg = '{"findings":[{"severity":"Low","confidence":"Medium","category":"Scope","file":"plan.md","line":1,"finding":"x","recommendation":"y","evidence":"z"}]}'
            $p = ConvertTo-MetraInspectFindings -Message $msg
            $p.Ok | Should -BeTrue
            $p.ShapeMismatch | Should -BeFalse
            $p.Findings.Count | Should -Be 1
        }
    }
}

Describe 'Inspect engine parse retry' {
    It 'retries once when engine returns plan-summary JSON then findings' {
        InModuleScope Metra {
            $script:AskCount = 0
            Mock Invoke-MetraAskEngine {
                $script:AskCount++
                if ($script:AskCount -eq 1) {
                    return [PSCustomObject]@{
                        ok      = $true
                        message = '{"overview":"summary","implementation_steps":[]}'
                        engine  = 'ollama'
                        model   = 'qwen2.5:14b'
                    }
                }
                return [PSCustomObject]@{
                    ok      = $true
                    message = '{"findings":[]}'
                    engine  = 'ollama'
                    model   = 'qwen2.5:14b'
                }
            }
            $r = Invoke-MetraInspectEngine -Prompt 'review plan' -Cwd 'C:\Projects\_meta'
            $r.Ok | Should -BeTrue
            $r.RetryAttempt | Should -Be 1
            $r.Findings.Count | Should -Be 0
            $script:AskCount | Should -Be 2
        }
    }

    It 'cursor auth failure does not restart sidecar or Ops desk' {
        InModuleScope Metra {
            Mock Resolve-MetraInspectEngineSelection {
                [PSCustomObject]@{
                    Engine             = 'cursor'
                    RequestedModel     = 'gemini-3.7-flash'
                    ConfigurationSource = 'inspect'
                    Independence       = 'unknown'
                }
            }
            Mock Write-MetraInspectReviewerBanner { }
            Mock Invoke-MetraAskEngine {
                [PSCustomObject]@{
                    ok            = $false
                    status        = 'error'
                    error         = 'engine_request_failed'
                    errorCode     = 'cursor_auth_error'
                    errorDetail   = 'Authentication error If you are logged in, try logging out and back in.'
                    retryClass    = 'model_error'
                    message       = 'The Ask engine run failed: Authentication error If you are logged in, try logging out and back in.'
                    engine        = 'cursor'
                    model         = 'gemini-3.7-flash'
                    secretsRefuse = $false
                }
            }
            Mock Restart-MetraAskEngine { throw 'Inspect must not restart Ask on cursor_auth_error' }
            Mock Restart-MetraOpsDesk { throw 'Inspect must not recycle Ops desk on cursor_auth_error' }
            $r = Invoke-MetraInspectEngine -Prompt 'review diff' -Cwd 'C:\Projects\_meta'
            $r.Ok | Should -BeFalse
            $r.Message | Should -Match 'Authentication error'
            $r.RetryAttempt | Should -Be 0
            Should -Invoke Restart-MetraAskEngine -Times 0
            Should -Invoke Restart-MetraOpsDesk -Times 0
            Should -Invoke Invoke-MetraAskEngine -Times 1
        }
    }

    It 'ask_timeout recycles sidecar-only once then retries assess' {
        InModuleScope Metra {
            Mock Resolve-MetraInspectEngineSelection {
                [PSCustomObject]@{
                    Engine              = 'cursor'
                    RequestedModel      = 'gemini-3.7-flash'
                    ConfigurationSource = 'inspect'
                    Independence        = 'unknown'
                }
            }
            Mock Write-MetraInspectReviewerBanner { }
            $script:AskCount = 0
            Mock Invoke-MetraAskEngine {
                $script:AskCount++
                if ($script:AskCount -eq 1) {
                    return [PSCustomObject]@{
                        ok              = $false
                        status          = 'error'
                        error           = 'ask_timeout'
                        errorCode       = 'ask_timeout'
                        errorDetail     = 'Ask complete timed out after 285s'
                        retryClass      = 'transport_timeout'
                        cancelAttempted = $true
                        cancelSucceeded = $false
                        cancelDetail    = 'wait_still_pending_after_cancel'
                        message         = 'The Ask engine run failed: Ask complete timed out after 285s'
                        engine          = 'cursor'
                        model           = 'gemini-3.7-flash'
                        secretsRefuse   = $false
                    }
                }
                return [PSCustomObject]@{
                    ok      = $true
                    message = '{"findings":[]}'
                    engine  = 'cursor'
                    model   = 'gemini-3.7-flash'
                }
            }
            Mock Restart-MetraAskEngine {
                param($SidecarOnly)
                if (-not $SidecarOnly) { throw 'Inspect timeout recovery must use -SidecarOnly' }
                $script:SidecarOnlyRestart = $true
                return [PSCustomObject]@{ available = $true; engineHealthy = $true }
            }
            Mock Restart-MetraOpsDesk { throw 'Inspect must not recycle Ops desk on ask_timeout' }
            $script:SidecarOnlyRestart = $false
            $r = Invoke-MetraInspectEngine -Prompt 'review diff' -Cwd 'C:\Projects\ColleagueDataMover'
            $r.Ok | Should -BeTrue
            $script:AskCount | Should -Be 2
            $script:SidecarOnlyRestart | Should -BeTrue
            Should -Invoke Restart-MetraAskEngine -Times 1
            Should -Invoke Restart-MetraOpsDesk -Times 0
        }
    }

    It 'ask_timeout with cancelSucceeded soft-retries without sidecar recycle' {
        InModuleScope Metra {
            Mock Resolve-MetraInspectEngineSelection {
                [PSCustomObject]@{
                    Engine              = 'cursor'
                    RequestedModel      = 'gemini-3.7-flash'
                    ConfigurationSource = 'inspect'
                    Independence        = 'unknown'
                }
            }
            Mock Write-MetraInspectReviewerBanner { }
            $script:AskCount = 0
            Mock Invoke-MetraAskEngine {
                $script:AskCount++
                if ($script:AskCount -eq 1) {
                    return [PSCustomObject]@{
                        ok              = $false
                        status          = 'error'
                        errorCode       = 'ask_timeout'
                        retryClass      = 'transport_timeout'
                        cancelAttempted = $true
                        cancelSucceeded = $true
                        cancelDetail    = 'wait_settled_after_cancel'
                        message         = 'Ask complete timed out after 285s'
                        engine          = 'cursor'
                        model           = 'gemini-3.7-flash'
                        secretsRefuse   = $false
                    }
                }
                return [PSCustomObject]@{
                    ok      = $true
                    message = '{"findings":[]}'
                    engine  = 'cursor'
                    model   = 'gemini-3.7-flash'
                }
            }
            Mock Restart-MetraAskEngine { throw 'cancel-cleared Inspect must not recycle sidecar' }
            Mock Restart-MetraOpsDesk { throw 'Inspect must not recycle Ops desk' }
            $r = Invoke-MetraInspectEngine -Prompt 'review diff' -Cwd 'C:\Projects\ColleagueDataMover'
            $r.Ok | Should -BeTrue
            $script:AskCount | Should -Be 2
            Should -Invoke Restart-MetraAskEngine -Times 0
            Should -Invoke Restart-MetraOpsDesk -Times 0
        }
    }

    It 'second ask_timeout after soft-retry escalates to SidecarOnly once' {
        InModuleScope Metra {
            Mock Resolve-MetraInspectEngineSelection {
                [PSCustomObject]@{
                    Engine              = 'cursor'
                    RequestedModel      = 'gemini-3.7-flash'
                    ConfigurationSource = 'inspect'
                    Independence        = 'unknown'
                }
            }
            Mock Write-MetraInspectReviewerBanner { }
            $script:AskCount = 0
            Mock Invoke-MetraAskEngine {
                $script:AskCount++
                if ($script:AskCount -le 2) {
                    return [PSCustomObject]@{
                        ok              = $false
                        status          = 'error'
                        errorCode       = 'ask_timeout'
                        retryClass      = 'transport_timeout'
                        cancelAttempted = $true
                        cancelSucceeded = $true
                        cancelDetail    = 'wait_settled_after_cancel'
                        message         = 'The Ask engine run failed: Ask complete timed out after 285s'
                        engine          = 'cursor'
                        model           = 'gemini-3.7-flash'
                        secretsRefuse   = $false
                    }
                }
                return [PSCustomObject]@{
                    ok      = $true
                    message = '{"findings":[]}'
                    engine  = 'cursor'
                    model   = 'gemini-3.7-flash'
                }
            }
            Mock Restart-MetraAskEngine {
                param($SidecarOnly)
                if (-not $SidecarOnly) { throw 'second-timeout recovery must use -SidecarOnly' }
                $script:SidecarOnlyRestart = $true
                return [PSCustomObject]@{ available = $true; engineHealthy = $true }
            }
            Mock Restart-MetraOpsDesk { throw 'Inspect must not recycle Ops desk on second ask_timeout' }
            $script:SidecarOnlyRestart = $false
            $r = Invoke-MetraInspectEngine -Prompt 'review diff' -Cwd 'C:\Projects\ColleagueDataMover'
            $r.Ok | Should -BeTrue
            $script:AskCount | Should -Be 3
            $script:SidecarOnlyRestart | Should -BeTrue
            $r.SoftRetryUsed | Should -BeTrue
            $r.SidecarRecycleUsed | Should -BeTrue
            Should -Invoke Restart-MetraAskEngine -Times 1
            Should -Invoke Restart-MetraOpsDesk -Times 0
        }
    }

    It 'third ask_timeout after soft-retry and SidecarOnly fails with structured fields' {
        InModuleScope Metra {
            Mock Resolve-MetraInspectEngineSelection {
                [PSCustomObject]@{
                    Engine              = 'cursor'
                    RequestedModel      = 'gemini-3.7-flash'
                    ConfigurationSource = 'inspect'
                    Independence        = 'unknown'
                }
            }
            Mock Write-MetraInspectReviewerBanner { }
            Mock Invoke-MetraAskEngine {
                [PSCustomObject]@{
                    ok              = $false
                    status          = 'error'
                    error           = 'ask_timeout'
                    errorCode       = 'ask_timeout'
                    errorDetail     = 'Ask complete timed out after 885s'
                    retryClass      = 'transport_timeout'
                    cancelAttempted = $true
                    cancelSucceeded = $true
                    cancelDetail    = 'wait_settled_after_cancel'
                    message         = 'The Ask engine run failed: Ask complete timed out after 885s'
                    engine          = 'cursor'
                    model           = 'gemini-3.7-flash'
                    secretsRefuse   = $false
                }
            }
            Mock Restart-MetraAskEngine {
                param($SidecarOnly)
                if (-not $SidecarOnly) { throw 'Inspect must use -SidecarOnly' }
                return [PSCustomObject]@{ available = $true; engineHealthy = $true }
            }
            Mock Restart-MetraOpsDesk { throw 'Inspect must not recycle Ops desk' }
            $r = Invoke-MetraInspectEngine -Prompt 'review diff' -Cwd 'C:\Projects\ColleagueDataMover' `
                -EstimatedPayloadChars 60001
            $r.Ok | Should -BeFalse
            $r.ErrorCode | Should -Be 'ask_timeout'
            $r.RetryClass | Should -Be 'transport_timeout'
            $r.CancelSucceeded | Should -BeTrue
            $r.TimeoutSec | Should -Be 900
            $r.Attempts | Should -Be 3
            $r.SoftRetryUsed | Should -BeTrue
            $r.SidecarRecycleUsed | Should -BeTrue
            $r.Message | Should -Match 'errorCode=ask_timeout'
            $r.Message | Should -Match 'timeoutSec=900'
            $r.Message | Should -Match 'attempts=3'
            Should -Invoke Restart-MetraAskEngine -Times 1
            Should -Invoke Restart-MetraOpsDesk -Times 0
        }
    }

    It 'EstimatedPayloadChars lifts short prompt into WARN/PRUNE 900s budget' {
        InModuleScope Metra {
            Mock Resolve-MetraInspectEngineSelection {
                [PSCustomObject]@{
                    Engine              = 'cursor'
                    RequestedModel      = 'gemini-3.7-flash'
                    ConfigurationSource = 'inspect'
                    Independence        = 'unknown'
                }
            }
            Mock Write-MetraInspectReviewerBanner { }
            $script:SeenTimeout = 0
            Mock Invoke-MetraAskEngine {
                param($TimeoutSec)
                $script:SeenTimeout = [int]$TimeoutSec
                return [PSCustomObject]@{
                    ok      = $true
                    message = '{"findings":[]}'
                    engine  = 'cursor'
                    model   = 'gemini-3.7-flash'
                }
            }
            $r = Invoke-MetraInspectEngine -Prompt 'tiny' -Cwd 'C:\Projects\_meta' -EstimatedPayloadChars 60001
            $r.Ok | Should -BeTrue
            $script:SeenTimeout | Should -Be 900
            $r.TimeoutSec | Should -Be 900
        }
    }
}

Describe 'Inspect report wrapper' {
    It 'builds schemaVersion 1 report with provenance' {
        InModuleScope Metra {
            $prov = [ordered]@{
                engine         = 'ollama'
                model          = 'test'
                inspectedAtUtc = '2026-08-12T00:00:00Z'
                inputHash      = 'abc'
                contextLimited = $false
            }
            $report = New-MetraInspectReport -Mode diff -Provenance $prov -Findings @()
            $report.schemaVersion | Should -Be 1
            $report.mode | Should -Be 'diff'
            $report.provenance.engine | Should -Be 'ollama'
            $report.findings.Count | Should -Be 0
        }
    }
}

Describe 'Inspect plan path resolution' {
    It 'list-only when no selector' {
        InModuleScope Metra {
            $r = Resolve-MetraInspectPlanPath
            $r.ListOnly | Should -BeTrue
            $r.Ok | Should -BeFalse
        }
    }

    It 'fails closed when multiple selectors' {
        InModuleScope Metra {
            $r = Resolve-MetraInspectPlanPath -Latest -Fragment 'metra'
            $r.Ok | Should -BeFalse
            $r.Error | Should -Match 'Only one plan selector'
        }
    }

    It 'fails closed on missing -Path' {
        InModuleScope Metra {
            $r = Resolve-MetraInspectPlanPath -Path 'C:\definitely\missing\nope.plan.md'
            $r.Ok | Should -BeFalse
            $r.Error | Should -Match 'not found'
        }
    }

    It 'resolves unique fragment against fixture plans' {
        InModuleScope Metra {
            $temp = Join-Path $env:TEMP ("metra-inspect-plans-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $temp -Force | Out-Null
            try {
                $a = Join-Path $temp 'alpha-unique-xyz.plan.md'
                $b = Join-Path $temp 'beta-other.plan.md'
                Set-Content -LiteralPath $a -Value '# a' -Encoding utf8
                Set-Content -LiteralPath $b -Value '# b' -Encoding utf8
                Mock Get-MetraInspectPlanRoots { @($temp) }
                $r = Resolve-MetraInspectPlanPath -Fragment 'unique-xyz'
                $r.Ok | Should -BeTrue
                $r.Path | Should -Be ([System.IO.Path]::GetFullPath($a))
            }
            finally {
                Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'fails closed on ambiguous fragment' {
        InModuleScope Metra {
            $temp = Join-Path $env:TEMP ("metra-inspect-plans-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $temp -Force | Out-Null
            try {
                Set-Content -LiteralPath (Join-Path $temp 'metra-one.plan.md') -Value '#1' -Encoding utf8
                Set-Content -LiteralPath (Join-Path $temp 'metra-two.plan.md') -Value '#2' -Encoding utf8
                Mock Get-MetraInspectPlanRoots { @($temp) }
                $r = Resolve-MetraInspectPlanPath -Fragment 'metra'
                $r.Ok | Should -BeFalse
                $r.Matches.Count | Should -Be 2
            }
            finally {
                Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'fails closed when -Path is outside plan roots' {
        InModuleScope Metra {
            $outside = Join-Path $env:TEMP ("metra-inspect-outside-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $outside -Force | Out-Null
            try {
                $file = Join-Path $outside 'outside.plan.md'
                Set-Content -LiteralPath $file -Value '# outside' -Encoding utf8
                Mock Get-MetraInspectPlanRoots { @((Join-Path $env:TEMP 'metra-inspect-no-such-root')) }
                $r = Resolve-MetraInspectPlanPath -Path $file
                $r.Ok | Should -BeFalse
                $r.Error | Should -Match 'known plan root'
            }
            finally {
                Remove-Item -LiteralPath $outside -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'resolves -Path under a mocked plan root' {
        InModuleScope Metra {
            $temp = Join-Path $env:TEMP ("metra-inspect-plans-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $temp -Force | Out-Null
            try {
                $file = Join-Path $temp 'under-root.plan.md'
                Set-Content -LiteralPath $file -Value '# ok' -Encoding utf8
                Mock Get-MetraInspectPlanRoots { @($temp) }
                $r = Resolve-MetraInspectPlanPath -Path $file
                $r.Ok | Should -BeTrue
                $r.Path | Should -Be ([System.IO.Path]::GetFullPath($file))
            }
            finally {
                Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'fails closed when -Path is not *.plan.md' {
        InModuleScope Metra {
            $temp = Join-Path $env:TEMP ("metra-inspect-plans-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $temp -Force | Out-Null
            try {
                $file = Join-Path $temp 'notes.md'
                Set-Content -LiteralPath $file -Value '# not a plan' -Encoding utf8
                Mock Get-MetraInspectPlanRoots { @($temp) }
                $r = Resolve-MetraInspectPlanPath -Path $file
                $r.Ok | Should -BeFalse
                $r.Error | Should -Match 'plan\.md'
            }
            finally {
                Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'Inspect project context' {
    It 'resolves Metra by -Name' {
        InModuleScope Metra {
            $c = Resolve-MetraInspectProjectContext -Name 'Metra' -Mode diff
            $c.Ok | Should -BeTrue
            $c.Project | Should -Be 'Metra'
            $c.ContextLimited | Should -BeFalse
        }
    }

    It 'plan mode continues context-limited without -Name or cwd project' {
        InModuleScope Metra {
            $c = Resolve-MetraInspectProjectContext -Mode plan -Cwd $env:TEMP
            $c.Ok | Should -BeTrue
            $c.ContextLimited | Should -BeTrue
            $c.Warning | Should -Match 'Project context not resolved'
        }
    }

    It 'diff mode fails without project root' {
        InModuleScope Metra {
            $c = Resolve-MetraInspectProjectContext -Mode diff -Cwd $env:TEMP
            $c.Ok | Should -BeFalse
            $c.Error | Should -Match 'resolve project'
        }
    }
}

Describe 'Inspect pack pointer honesty' {
    It 'warns when inputHash differs from pointer' {
        InModuleScope Metra {
            $state = Join-Path $env:TEMP ("metra-inspect-state-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $state -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $state }

            $slot = Join-Path $state 'Metra'
            New-Item -ItemType Directory -Path $slot -Force | Out-Null
            $report = [ordered]@{
                schemaVersion = 1
                mode          = 'diff'
                provenance    = [ordered]@{
                    engine         = 'ollama'
                    model          = 'test'
                    inspectedAtUtc = [datetime]::UtcNow.ToString('o')
                    project        = 'Metra'
                    root           = (Get-MetraRoot)
                    inputHash      = 'deadbeef'
                    assessedFiles  = @('x.ps1')
                    base           = ''
                }
                findings      = @()
            }
            $latest = Join-Path $slot 'latest.json'
            ($report | ConvertTo-Json -Depth 8) | Set-Content -LiteralPath $latest -Encoding utf8
            $pointer = [ordered]@{
                mode             = 'diff'
                latestReportPath = $latest
                project          = 'Metra'
                root             = (Get-MetraRoot)
                inputHash        = 'deadbeef'
                createdAtUtc     = [datetime]::UtcNow.ToString('o')
            }
            ($pointer | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath (Join-Path $state 'last-diff.json') -Encoding utf8

            Mock Get-MetraInspectGitDiffFiles {
                [PSCustomObject]@{
                    Empty            = $false
                    Files            = @([PSCustomObject]@{ path = 'x.ps1'; content = 'new-content' })
                    GitHead          = 'abc'
                    RawDiff          = 'diff'
                    UntrackedCount   = 0
                    WorkingTreeDirty = $false
                    Warning          = $null
                    BaseMode         = 'working-tree'
                    Base             = ''
                }
            }
            Mock Reduce-MetraInspectDiffFiles {
                [PSCustomObject]@{
                    Files            = @([PSCustomObject]@{ path = 'x.ps1'; content = 'new-content'; class = 'code' })
                    FileCount        = 1
                    ReducedFileCount = 1
                    SkippedFileCount = 0
                    SkippedPaths     = @()
                    DocsCollapsed    = @()
                    Truncated        = $false
                    OmittedByFileCap = @()
                }
            }
            Mock ConvertTo-MetraInspectScrubbedDiffParts {
                @([PSCustomObject]@{ path = 'x.ps1'; content = 'new-content'; class = 'code' })
            }
            # Pack stale check uses assess-aligned Get-MetraInspectReviewWorkingTreeInputHash
            # (not review-appendix hash). Mock the shared path so pointer vs live diverge.
            Mock Get-MetraInspectReviewWorkingTreeInputHash { 'freshhash' }
            Mock Set-Clipboard { }

            try {
                $pack = Invoke-MetraInspectPack -Mode diff
                $pack.Stale | Should -BeTrue
                $pack.Text | Should -Match 'assessed snapshot'
                $pack.Text | Should -Match 'new-content'
            }
            finally {
                Remove-Item -LiteralPath $state -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}


Describe 'Inspect pack plan disk scrub' {
    It 'throws when plan disk scrub refuses (no planBody persistence required)' {
        InModuleScope Metra {
            $state = Join-Path $env:TEMP ("metra-inspect-state-" + [guid]::NewGuid().ToString('n'))
            $planDir = Join-Path $env:TEMP ("metra-inspect-planfile-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $state -Force | Out-Null
            New-Item -ItemType Directory -Path $planDir -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $state }

            $planPath = Join-Path $planDir 'secret.plan.md'
            Set-Content -LiteralPath $planPath -Value 'plan body' -Encoding utf8

            $slot = Join-Path $state 'plan-Metra'
            New-Item -ItemType Directory -Path $slot -Force | Out-Null
            $report = [ordered]@{
                schemaVersion = 1
                mode          = 'plan'
                provenance    = [ordered]@{
                    engine         = 'ollama'
                    model          = 'test'
                    inspectedAtUtc = [datetime]::UtcNow.ToString('o')
                    project        = 'Metra'
                    planPath       = $planPath
                    inputHash      = 'deadbeef'
                }
                findings      = @()
            }
            $latest = Join-Path $slot 'latest.json'
            ($report | ConvertTo-Json -Depth 8) | Set-Content -LiteralPath $latest -Encoding utf8
            $pointer = [ordered]@{
                mode             = 'plan'
                latestReportPath = $latest
                project          = 'Metra'
                inputHash        = 'deadbeef'
                planPath         = $planPath
                createdAtUtc     = [datetime]::UtcNow.ToString('o')
            }
            ($pointer | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath (Join-Path $state 'last-plan.json') -Encoding utf8

            Mock Get-MetraInspectPlanRoots { @($planDir) }
            Mock Get-MetraInspectScrubbedPlanText { throw 'Plan content refused by secrets scrub: mocked' }
            Mock Set-Clipboard { }

            try {
                { Invoke-MetraInspectPack -Mode plan } | Should -Throw '*refused by secrets scrub*'
            }
            finally {
                Remove-Item -LiteralPath $state -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $planDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}


Describe 'Inspect pack path confine' {
    It 'rejects latestReportPath outside state root' {
        InModuleScope Metra {
            $state = Join-Path $env:TEMP ("metra-inspect-state-" + [guid]::NewGuid().ToString('n'))
            $outside = Join-Path $env:TEMP ("metra-inspect-outside-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $state -Force | Out-Null
            New-Item -ItemType Directory -Path $outside -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $state }

            $evil = Join-Path $outside 'evil-latest.json'
            Set-Content -LiteralPath $evil -Value '{"schemaVersion":1,"mode":"diff","provenance":{},"findings":[]}' -Encoding utf8
            $pointer = [ordered]@{
                mode             = 'diff'
                latestReportPath = $evil
                project          = 'Metra'
                inputHash        = 'deadbeef'
                createdAtUtc     = [datetime]::UtcNow.ToString('o')
            }
            ($pointer | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath (Join-Path $state 'last-diff.json') -Encoding utf8

            try {
                { Invoke-MetraInspectPack -Mode diff } | Should -Throw '*inspect state root*'
            }
            finally {
                Remove-Item -LiteralPath $state -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $outside -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'Inspect WhatIf honesty' {
    It 'diff WhatIf skips Invoke-MetraInspectEngine' {
        InModuleScope Metra {
            Mock Resolve-MetraInspectProjectContext {
                [PSCustomObject]@{
                    Ok             = $true
                    Project        = 'Metra'
                    Root           = (Get-MetraRoot)
                    ContextLimited = $false
                    Warning        = $null
                    Error          = $null
                }
            }
            Mock Get-MetraInspectGitDiffFiles {
                [PSCustomObject]@{
                    Empty            = $false
                    Files            = @([PSCustomObject]@{ path = 'a.ps1'; content = 'x' })
                    GitHead          = 'abc'
                    RawDiff          = 'diff'
                    UntrackedCount   = 0
                    WorkingTreeDirty = $false
                    Warning          = $null
                    BaseMode         = 'working-tree'
                    Base             = ''
                }
            }
            Mock Reduce-MetraInspectDiffFiles {
                [PSCustomObject]@{
                    Files            = @([PSCustomObject]@{ path = 'a.ps1'; content = 'x'; class = 'code' })
                    FileCount        = 1
                    ReducedFileCount = 1
                    SkippedFileCount = 0
                    SkippedPaths     = @()
                    DocsCollapsed    = @()
                    Truncated        = $false
                }
            }
            Mock Invoke-MetraInspectEngine { throw 'engine should not run under WhatIf' }

            $r = Invoke-MetraInspectDiff -Name Metra -WhatIf
            $r.WhatIf | Should -BeTrue
            $r.Mode | Should -Be 'diff'
            $r.FileCount | Should -Be 1
        }
    }

    It 'plan WhatIf skips Invoke-MetraInspectEngine' {
        InModuleScope Metra {
            $temp = Join-Path $env:TEMP ("metra-inspect-plans-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $temp -Force | Out-Null
            try {
                $plan = Join-Path $temp 'whatif.plan.md'
                Set-Content -LiteralPath $plan -Value '# plan' -Encoding utf8
                Mock Get-MetraInspectPlanRoots { @($temp) }
                Mock Resolve-MetraInspectProjectContext {
                    [PSCustomObject]@{
                        Ok             = $true
                        Project        = 'Metra'
                        Root           = (Get-MetraRoot)
                        ContextLimited = $false
                        Warning        = $null
                        Error          = $null
                    }
                }
                Mock Invoke-MetraInspectEngine { throw 'engine should not run under WhatIf' }
                Mock Get-MetraInspectScrubbedPlanText { throw 'scrub should not run under WhatIf' }

                $r = Invoke-MetraInspectPlan -Name Metra -Path $plan -WhatIf
                $r.WhatIf | Should -BeTrue
                $r.Mode | Should -Be 'plan'
                $r.PlanPath | Should -Be ([System.IO.Path]::GetFullPath($plan))
                }
            finally {
                Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'Inspect pack empty-diff stale' {
    It 'marks stale when current diff is empty' {
        InModuleScope Metra {
            $state = Join-Path $env:TEMP ("metra-inspect-state-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $state -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $state }

            $slot = Join-Path $state 'Metra'
            New-Item -ItemType Directory -Path $slot -Force | Out-Null
            $report = [ordered]@{
                schemaVersion = 1
                mode          = 'diff'
                provenance    = [ordered]@{
                    engine         = 'ollama'
                    model          = 'test'
                    inspectedAtUtc = [datetime]::UtcNow.ToString('o')
                    project        = 'Metra'
                    root           = (Get-MetraRoot)
                    inputHash      = 'deadbeef'
                    assessedFiles  = @('x.ps1')
                    base           = ''
                }
                findings      = @()
            }
            $latest = Join-Path $slot 'latest.json'
            ($report | ConvertTo-Json -Depth 8) | Set-Content -LiteralPath $latest -Encoding utf8
            $pointer = [ordered]@{
                mode             = 'diff'
                latestReportPath = $latest
                project          = 'Metra'
                root             = (Get-MetraRoot)
                inputHash        = 'deadbeef'
                createdAtUtc     = [datetime]::UtcNow.ToString('o')
            }
            ($pointer | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath (Join-Path $state 'last-diff.json') -Encoding utf8

            Mock Get-MetraInspectGitDiffFiles {
                [PSCustomObject]@{
                    Empty            = $true
                    Files            = @()
                    GitHead          = 'abc'
                    RawDiff          = ''
                    UntrackedCount   = 0
                    WorkingTreeDirty = $false
                    Warning          = $null
                    BaseMode         = 'working-tree'
                    Base             = ''
                }
            }
            Mock Set-Clipboard { }

            try {
                $pack = Invoke-MetraInspectPack -Mode diff
                $pack.Stale | Should -BeTrue
                $pack.Text | Should -Match 'Working tree is now empty'
            }
            finally {
                Remove-Item -LiteralPath $state -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'Inspect input hash' {
    It 'is stable for same parts' {
        InModuleScope Metra {
            $parts = @(
                [PSCustomObject]@{ path = 'a.ps1'; content = 'hello' }
            )
            $h1 = Get-MetraInspectInputHash -Parts $parts
            $h2 = Get-MetraInspectInputHash -Parts $parts
            $h1 | Should -Be $h2
            $h1.Length | Should -Be 64
        }
    }
}

Describe 'Inspect git base validation' {
    It 'rejects leading dash' {
        InModuleScope Metra {
            { Resolve-MetraInspectGitBase -Root (Get-MetraRoot) -Base '-evil' } | Should -Throw "*must not start*"
        }
    }

    It 'rejects path traversal segments' {
        InModuleScope Metra {
            { Resolve-MetraInspectGitBase -Root (Get-MetraRoot) -Base 'foo/..' } | Should -Throw '*path traversal*'
        }
    }

    It 'rejects whitespace-only' {
        InModuleScope Metra {
            { Resolve-MetraInspectGitBase -Root (Get-MetraRoot) -Base '   ' } | Should -Throw '*empty or whitespace*'
        }
    }

    It 'rejects unknown revision' {
        InModuleScope Metra {
            { Resolve-MetraInspectGitBase -Root (Get-MetraRoot) -Base 'this-rev-definitely-does-not-exist-zzzz' } | Should -Throw '*not a valid git revision*'
        }
    }
}

Describe 'Inspect untracked working-tree inclusion' {
    It 'formats untracked bodies as /dev/null unified add hunks' {
        InModuleScope Metra {
            $text = Format-MetraInspectUntrackedAsUnifiedDiff -Path 'src/New.ps1' -Body "Write-Host 1`nWrite-Host 2`n"
            $text | Should -Match '(?m)^--- /dev/null$'
            $text | Should -Match '(?m)^\+\+\+ b/src/New\.ps1$'
            $text | Should -Match '(?m)^new file mode 100644$'
            $text | Should -Match '(?m)^\+Write-Host 1$'
            $text | Should -Match '(?m)^\+Write-Host 2$'
            Test-MetraInspectDiffFileIsAdd -File ([PSCustomObject]@{ path = 'src/New.ps1'; content = $text }) | Should -BeTrue
            Test-MetraInspectDiffFileIsDelete -File ([PSCustomObject]@{ path = 'src/New.ps1'; content = $text }) | Should -BeFalse
        }
    }

    It 'includes untracked text files in a temp git repo' {
        InModuleScope Metra {
            $tmp = Join-Path $env:TEMP ("metra-inspect-git-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $tmp -Force | Out-Null
            try {
                Push-Location -LiteralPath $tmp
                try {
                    & git init 2>&1 | Out-Null
                    & git config user.email 'metra-inspect@example.com' 2>&1 | Out-Null
                    & git config user.name 'Metra Inspect' 2>&1 | Out-Null
                    Set-Content -LiteralPath (Join-Path $tmp 'tracked.txt') -Value 'tracked' -Encoding utf8
                    & git add tracked.txt 2>&1 | Out-Null
                    & git commit -m 'init' 2>&1 | Out-Null
                    Set-Content -LiteralPath (Join-Path $tmp 'new-feature.ps1') -Value 'Write-Host "hi"' -Encoding utf8
                }
                finally {
                    Pop-Location
                }

                $diff = Get-MetraInspectGitDiffFiles -Root $tmp
                $diff.Empty | Should -BeFalse
                $diff.UntrackedCount | Should -BeGreaterThan 0
                $diff.BaseMode | Should -Be 'working-tree'
                ($diff.Files | Where-Object { $_.path -eq 'new-feature.ps1' }).Count | Should -Be 1
                $content = [string](($diff.Files | Where-Object { $_.path -eq 'new-feature.ps1' }).content)
                $content | Should -Match '(?m)^--- /dev/null$'
                $content | Should -Match '(?m)^\+\+\+ b/new-feature\.ps1$'
                $content | Should -Match '(?m)^\+Write-Host "hi"$'
                $content | Should -Not -Match 'UNTRACKED FILE'
            }
            finally {
                Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'Reduce keeps untracked-shaped code files' {
        InModuleScope Metra {
            $files = @(
                [PSCustomObject]@{
                    path    = 'fresh.ps1'
                    content = (Format-MetraInspectUntrackedAsUnifiedDiff -Path 'fresh.ps1' -Body "Write-Host 1`n")
                }
            )
            $r = Reduce-MetraInspectDiffFiles -Files $files
            $r.ReducedFileCount | Should -Be 1
            $r.Files[0].class | Should -Be 'code'
        }
    }
}

Describe 'Inspect CLI Name arity' {
    It 'throws when -Name has more than one project' {
        InModuleScope Metra {
            { Show-MetraInspectCli -Name @('Metra', 'Trivia') } | Should -Throw '*single -Name*'
        }
    }
}

Describe 'Inspect provenance omits large bodies' {
    It 'New-MetraInspectReport keeps caller provenance without requiring assessedDiff/planBody' {
        InModuleScope Metra {
            $prov = [PSCustomObject]@{
                engine             = 'ollama'
                model              = 'test'
                inputHash          = 'abc'
                assessedFiles      = @('a.ps1')
                baseMode           = 'working-tree'
                untrackedFileCount = 1
                workingTreeDirty   = $false
            }
            $report = New-MetraInspectReport -Mode diff -Provenance $prov -Findings @()
            $report.provenance.assessedFiles | Should -Contain 'a.ps1'
            $report.provenance.PSObject.Properties.Name | Should -Not -Contain 'assessedDiff'
            $report.provenance.PSObject.Properties.Name | Should -Not -Contain 'planBody'
            $report.provenance.baseMode | Should -Be 'working-tree'
        }
    }
}

Describe 'Inspect pack-only' {
    It 'plan pack-only skips Invoke-MetraInspectEngine and marks External-only findings' {
        InModuleScope Metra {
            $state = Join-Path $env:TEMP ("metra-inspect-state-" + [guid]::NewGuid().ToString('n'))
            $planDir = Join-Path $env:TEMP ("metra-inspect-planfile-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $state -Force | Out-Null
            New-Item -ItemType Directory -Path $planDir -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $state }

            $planPath = Join-Path $planDir 'bing-only.plan.md'
            Set-Content -LiteralPath $planPath -Value '# External-only plan body' -Encoding utf8

            Mock Get-MetraInspectPlanRoots { @($planDir) }
            Mock Resolve-MetraInspectProjectContext {
                [PSCustomObject]@{
                    Ok             = $true
                    Project        = 'Metra'
                    Root           = (Get-MetraRoot)
                    ContextLimited = $false
                    Warning        = $null
                    Error          = $null
                }
            }
            Mock Invoke-MetraInspectEngine { throw 'engine should not run for pack-only' }
            Mock Set-Clipboard { }

            try {
                $pack = Invoke-MetraInspectPackOnly -Mode plan -Name Metra -Path $planPath
                $pack.Mode | Should -Be 'plan'
                $pack.Text | Should -Match 'External-only: no Ask engine run'
                $pack.Text | Should -Match 'none - External-only pack; no Ask engine run'
                $pack.Text | Should -Match 'External-only plan body'
                $pack.Text | Should -Match 'Assessed report: \(none - External-only pack\)'
            }
            finally {
                Remove-Item -LiteralPath $state -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $planDir -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'diff pack-only skips Invoke-MetraInspectEngine' {
        InModuleScope Metra {
            $state = Join-Path $env:TEMP ("metra-inspect-state-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $state -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $state }

            Mock Resolve-MetraInspectProjectContext {
                [PSCustomObject]@{
                    Ok             = $true
                    Project        = 'Metra'
                    Root           = (Get-MetraRoot)
                    ContextLimited = $false
                    Warning        = $null
                    Error          = $null
                }
            }
            Mock Get-MetraInspectGitDiffFiles {
                [PSCustomObject]@{
                    Empty            = $false
                    Files            = @([PSCustomObject]@{ path = 'a.ps1'; content = 'diff content' })
                    GitHead          = 'abc'
                    RawDiff          = 'diff'
                    UntrackedCount   = 0
                    WorkingTreeDirty = $false
                    Warning          = $null
                    BaseMode         = 'working-tree'
                    Base             = ''
                }
            }
            Mock Reduce-MetraInspectDiffFiles {
                [PSCustomObject]@{
                    Files            = @([PSCustomObject]@{ path = 'a.ps1'; content = 'diff content'; class = 'code' })
                    FileCount        = 1
                    ReducedFileCount = 1
                    SkippedFileCount = 0
                    SkippedPaths     = @()
                    DocsCollapsed    = @()
                    Truncated        = $false
                    OmittedByFileCap = @()
                }
            }
            Mock ConvertTo-MetraInspectScrubbedDiffParts {
                @([PSCustomObject]@{ path = 'a.ps1'; content = 'scrubbed'; class = 'code' })
            }
            Mock Invoke-MetraInspectEngine { throw 'engine should not run for pack-only' }
            Mock Get-MetraInspectDiffContentHash { 'hash-pack-only-fixture-1' }
            Mock Set-Clipboard { }

            try {
                $pack = Invoke-MetraInspectPackOnly -Mode diff -Name Metra
                $pack.Mode | Should -Be 'diff'
                $pack.Text | Should -Match 'External-only: no Ask engine run'
                $pack.Text | Should -Match 'scrubbed'
                $pack.Text | Should -Match 'a.ps1'
                $pack.Text | Should -Match 'Pack profile: bing'
            }
            finally {
                Remove-Item -LiteralPath $state -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'Inspect A2 desk pack' {
    It 'Test-MetraInspectRelativePathInA2DeskScope matches stub and playbooks only' {
        InModuleScope Metra {
            Test-MetraInspectRelativePathInA2DeskScope -RelativePath 'AGENTS.md' | Should -Be $true
            Test-MetraInspectRelativePathInA2DeskScope -RelativePath 'docs/playbooks/stuck-session-in-use.md' | Should -Be $true
            Test-MetraInspectRelativePathInA2DeskScope -RelativePath 'Colleague/Colleague.psm1' | Should -Be $false
            Test-MetraInspectRelativePathInA2DeskScope -RelativePath 'docs/Other.md' | Should -Be $false
        }
    }

    It 'agents pack-only skips Invoke-MetraInspectEngine and includes A2 audit summary' {
        InModuleScope Metra {
            $state = Join-Path $env:TEMP ("metra-inspect-state-" + [guid]::NewGuid().ToString('n'))
            $repo = Join-Path $env:TEMP ("metra-inspect-a2-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $state -Force | Out-Null
            New-Item -ItemType Directory -Path (Join-Path $repo 'docs/playbooks') -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $state }

            Set-Content -LiteralPath (Join-Path $repo 'AGENTS.md') -Value ("# Stub`n" + ("line`n" * 4)) -Encoding utf8
            Set-Content -LiteralPath (Join-Path $repo 'docs/playbooks/sample.md') -Value '# Playbook' -Encoding utf8

            Mock Resolve-MetraInspectProjectContext {
                [PSCustomObject]@{
                    Ok             = $true
                    Project        = 'Sample'
                    Root           = $repo
                    ContextLimited = $false
                    Warning        = $null
                    Error          = $null
                }
            }
            Mock Get-MetraInspectGitDiffFiles {
                [PSCustomObject]@{
                    Empty            = $false
                    Files            = @([PSCustomObject]@{ path = 'scripts/noise.ps1'; content = 'diff noise' })
                    GitHead          = 'abc'
                    RawDiff          = 'diff'
                    UntrackedCount   = 0
                    WorkingTreeDirty = $false
                    Warning          = $null
                    BaseMode         = 'working-tree'
                    Base             = ''
                }
            }
            Mock Invoke-MetraInspectEngine { throw 'engine should not run for pack-only' }
            Mock Set-Clipboard { }

            try {
                $pack = Invoke-MetraInspectPackOnly -Mode agents -Name Sample
                $pack.Mode | Should -Be 'agents'
                $pack.Text | Should -Match 'External-only: no Ask engine run'
                $pack.Text | Should -Match 'review A2 desk split'
                $pack.Text | Should -Match '## A2 desk audit'
                $pack.Text | Should -Match 'AGENTS.md:'
                $pack.Text | Should -Match 'docs/playbooks/sample.md'
                $pack.Text | Should -Not -Match 'scripts/noise.ps1'
            }
            finally {
                Remove-Item -LiteralPath $state -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $repo -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'Inspect A2 AGENTS consumer' {
    It 'Get-MetraInspectAgentsPlaybookIndexPathsFromStub parses On-demand playbooks table links' {
        InModuleScope Metra {
            $stub = @'
# Pilot stub

## On-demand playbooks

| Trigger | Read |
| --- | --- |
| stuck session | [docs/playbooks/stuck-session-in-use.md](docs/playbooks/stuck-session-in-use.md) |
| wafm | [docs/playbooks/wafm.md](docs/playbooks/wafm.md) |
| stuck session dup | [docs/playbooks/stuck-session-in-use.md](docs/playbooks/stuck-session-in-use.md) |

## Token rules

- scoped grep only
'@
            $paths = @(Get-MetraInspectAgentsPlaybookIndexPathsFromStub -StubText $stub)
            $paths.Count | Should -Be 2
            $paths[0] | Should -Be 'docs/playbooks/stuck-session-in-use.md'
            $paths[1] | Should -Be 'docs/playbooks/wafm.md'
        }
    }

    It 'Resolve-MetraInspectAgentsPlaybookIndexRelativePath rejects .. traversal and accepts canonical paths' {
        InModuleScope Metra {
            Resolve-MetraInspectAgentsPlaybookIndexRelativePath -RawPath 'docs/playbooks/sample.md' |
                Should -Be 'docs/playbooks/sample.md'
            Resolve-MetraInspectAgentsPlaybookIndexRelativePath -RawPath 'docs/playbooks/../../AGENTS.md' |
                Should -Be $null
            Resolve-MetraInspectAgentsPlaybookIndexRelativePath -RawPath 'docs/playbooks/nested/sample.md' |
                Should -Be 'docs/playbooks/nested/sample.md'
        }
    }

    It 'Get-MetraInspectAgentsPlaybookIndexPathsFromStub ignores traversal links in the table' {
        InModuleScope Metra {
            $stub = @'
## On-demand playbooks

| Trigger | Read |
| --- | --- |
| escape | [docs/playbooks/../../AGENTS.md](docs/playbooks/../../AGENTS.md) |
| ok | [docs/playbooks/sample.md](docs/playbooks/sample.md) |
'@
            $paths = @(Get-MetraInspectAgentsPlaybookIndexPathsFromStub -StubText $stub)
            $paths.Count | Should -Be 1
            $paths[0] | Should -Be 'docs/playbooks/sample.md'
        }
    }

    It 'Get-MetraInspectAgentsText appends playbook path index without cabinet bodies' {
        InModuleScope Metra {
            $repo = Join-Path $env:TEMP ("metra-inspect-agents-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path (Join-Path $repo 'docs/playbooks') -Force | Out-Null
            try {
                $stub = @'
# Stub

## On-demand playbooks

| Trigger | Read |
| --- | --- |
| sample | [docs/playbooks/sample.md](docs/playbooks/sample.md) |

## Token rules
'@
                Set-Content -LiteralPath (Join-Path $repo 'AGENTS.md') -Value $stub -Encoding utf8
                Set-Content -LiteralPath (Join-Path $repo 'docs/playbooks/sample.md') -Value 'CABINET_BODY_NOT_FOR_INSPECT' -Encoding utf8

                $text = Get-MetraInspectAgentsText -Root $repo
                $text | Should -Match 'On-demand playbooks'
                $text | Should -Match 'A2 on-demand playbook paths'
                $text | Should -Match '- docs/playbooks/sample.md'
                $text | Should -Not -Match 'CABINET_BODY_NOT_FOR_INSPECT'
            }
            finally {
                Remove-Item -LiteralPath $repo -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'Get-MetraInspectAgentsText leaves legacy monolith AGENTS unchanged when no On-demand playbooks section' {
        InModuleScope Metra {
            $repo = Join-Path $env:TEMP ("metra-inspect-agents-legacy-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $repo -Force | Out-Null
            try {
                Set-Content -LiteralPath (Join-Path $repo 'AGENTS.md') -Value "# Legacy`n`nLong procedural body stays attached.`n" -Encoding utf8
                $text = Get-MetraInspectAgentsText -Root $repo
                $text | Should -Match 'Long procedural body stays attached'
                $text | Should -Not -Match 'A2 on-demand playbook paths'
            }
            finally {
                Remove-Item -LiteralPath $repo -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'Get-MetraInspectAgentsText README fallback does not append playbook index block' {
        InModuleScope Metra {
            $repo = Join-Path $env:TEMP ("metra-inspect-readme-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $repo -Force | Out-Null
            try {
                $readme = @'
# README

## On-demand playbooks

| Trigger | Read |
| --- | --- |
| sample | [docs/playbooks/sample.md](docs/playbooks/sample.md) |
'@
                Set-Content -LiteralPath (Join-Path $repo 'README.md') -Value $readme -Encoding utf8
                $text = Get-MetraInspectAgentsText -Root $repo
                $text | Should -Match 'On-demand playbooks'
                $text | Should -Not -Match 'A2 on-demand playbook paths'
            }
            finally {
                Remove-Item -LiteralPath $repo -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'Inspect code pack profile' {
    It 'extracts Describe and It names for test catalog' {
        InModuleScope Metra {
            $root = Join-Path $env:TEMP ("metra-inspect-catalog-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path (Join-Path $root 'tests') -Force | Out-Null
            try {
                $testPath = Join-Path $root 'tests/Sample.Tests.ps1'
                @(
                    "Describe 'Outer block' {"
                    "    It 'does the thing' {"
                    '    }'
                    "    It 'inventory-path check' {"
                    '    }'
                    '}'
                ) | Set-Content -LiteralPath $testPath -Encoding utf8

                $catalog = Get-MetraInspectPesterTestCatalogText -Root $root -RelativePaths @('tests/Sample.Tests.ps1')
                $catalog | Should -Match 'Test catalog'
                $catalog | Should -Match "Describe 'Outer block'"
                $catalog | Should -Match "It 'does the thing'"
                $catalog | Should -Match "It 'inventory-path check'"
            }
            finally {
                Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'Build-MetraInspectPackDiffAppendix appends test catalog and manifest for bing profile' {
        InModuleScope Metra {
            $root = Join-Path $env:TEMP ("metra-inspect-bingpack-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path (Join-Path $root 'tests') -Force | Out-Null
            try {
                $testPath = Join-Path $root 'tests/Widget.Tests.ps1'
                Set-Content -LiteralPath $testPath -Value "Describe 'Widget' { It 'works' { } }" -Encoding utf8

                Mock ConvertTo-MetraInspectScrubbedDiffParts {
                    param($Files)
                    @($Files | ForEach-Object {
                            [PSCustomObject]@{ path = $_.path; content = $_.content; class = $_.class }
                        })
                }

                $appendix = Build-MetraInspectPackDiffAppendix -Root $root -Files @(
                    [PSCustomObject]@{ path = 'tests/Widget.Tests.ps1'; content = 'diff body' },
                    [PSCustomObject]@{ path = 'docs/Notes.md'; content = '# notes' }
                ) -Profile review

                $appendix.Manifest | Should -Match 'Pack profile: bing'
                $appendix.Manifest | Should -Match 'MaxPackBodyChars=750000'
                $appendix.Manifest | Should -Match 'MaxFiles=64'
                $appendix.Manifest | Should -Match 'MaxBytesPerFile=96000'
                $appendix.TestCatalog | Should -Match 'tests/Widget.Tests.ps1'
                $appendix.TestCatalog | Should -Match "It 'works'"
                $appendix.FileList | Should -Contain 'docs/Notes.md'
                $appendix.Body | Should -Match 'docs/Notes.md'
            }
            finally {
                Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'bing profile includes doc bodies; default inspect prompt still collapses docs' {
        InModuleScope Metra {
            $files = @(
                [PSCustomObject]@{ path = 'src/a.ps1'; content = 'code'; class = 'code' },
                [PSCustomObject]@{ path = 'docs/readme.md'; content = '# readme body'; class = 'docs' }
            )
            $bing = Reduce-MetraInspectDiffFiles -Files $files -MaxFiles 64 -MaxBytesPerFile 96000 -IncludeDocs
            $ask = Reduce-MetraInspectDiffFiles -Files $files
            @($bing.Files | ForEach-Object { $_.path }) | Should -Contain 'docs/readme.md'
            @($ask.Files | ForEach-Object { $_.path }) | Should -Not -Contain 'docs/readme.md'
            $ask.DocsCollapsed | Should -Contain 'docs/readme.md'
        }
    }

    It 'emits rich truncate markers and unverified symbols without counting them as fidelity metrics' {
        InModuleScope Metra {
            $body = ("x" * 100) + "`nfunction Get-Alpha { }`nfunction Get-Beta { }`n" + ("y" * 50)
            $reduced = Reduce-MetraInspectDiffFiles -Files @(
                [PSCustomObject]@{ path = 'src/Big.ps1'; content = $body }
            ) -MaxFiles 10 -MaxBytesPerFile 100 -IncludeDocs

            $f = @($reduced.Files | Where-Object { $_.path -eq 'src/Big.ps1' })[0]
            $f.truncated | Should -Be $true
            $f.originalChars | Should -Be $body.Length
            $f.visibleChars | Should -Be 100
            $f.content | Should -Match '\[truncated: visible 100/'
            $f.content | Should -Match '\[do not assume remaining implementation\]'
            $f.content | Should -Match '\[symbols after truncate \(unverified\):'
            $f.content | Should -Match 'Get-Alpha'
            # Symbol inventory must not inflate truncatedFiles-style counts beyond the file itself
            $reduced.Truncated | Should -Be $true
        }
    }

    It 'grades file truncated vs pack cutoff and emits coverage fields' {
        InModuleScope Metra {
            $root = Join-Path $env:TEMP ("metra-inspect-fidelity-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $root -Force | Out-Null
            try {
                Mock ConvertTo-MetraInspectScrubbedDiffParts {
                    param($Files)
                    @($Files | ForEach-Object {
                            [PSCustomObject]@{
                                path          = $_.path
                                content       = $_.content
                                class         = $(if ($_.class) { $_.class } else { 'code' })
                                truncated     = [bool](Get-MetraProp -Object $_ -Name 'truncated' -Default $false)
                                originalChars = [int](Get-MetraProp -Object $_ -Name 'originalChars' -Default 0)
                                visibleChars  = [int](Get-MetraProp -Object $_ -Name 'visibleChars' -Default 0)
                            }
                        })
                }

                # Force per-file truncate via small MaxBytes; force pack cutoff via default profile MaxPackBodyChars=80000
                # Use many large files so joined body exceeds 80k under default profile.
                $files = @(
                    [PSCustomObject]@{ path = 'src/a.ps1'; content = ('A' * 50000) + "`nfunction Keep-A { }" },
                    [PSCustomObject]@{ path = 'src/b.ps1'; content = ('B' * 50000) + "`nfunction Keep-B { }" },
                    [PSCustomObject]@{ path = 'src/c.ps1'; content = ('C' * 50000) },
                    [PSCustomObject]@{ path = 'src/d.ps1'; content = ('D' * 50000) }
                )

                # Temporarily exercise default profile (80k pack body) by calling Build with Profile default
                # but Reduce uses MaxBytesPerFile from profile - default is 24k so file truncate applies.
                $appendix = Build-MetraInspectPackDiffAppendix -Root $root -Files $files -Profile default

                $appendix.Manifest | Should -Match '## Evidence fidelity'
                $appendix.Manifest | Should -Match 'fidelity: partial'
                $appendix.Manifest | Should -Match 'visibleChars:'
                $appendix.Manifest | Should -Match 'sourceChars:'
                $appendix.Manifest | Should -Match 'bodyCoverage:'
                $appendix.Manifest | Should -Match 'Grade B \(file truncated\)'
                $appendix.PackBodyTruncated | Should -Be $true
                $appendix.Manifest | Should -Match 'Grade B \(pack cutoff\)|Grade B \(file truncated; pack cutoff\)|Grade C \(omitted by pack body cap\)'
                $appendix.Body | Should -Match 'pack body cutoff'
                # Unverified symbols must not appear as a fidelity count key
                $appendix.Manifest | Should -Not -Match '(?i)symbolCount|functionsIncluded'
            }
            finally {
                Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'Reviewer preamble requires Observed / Missing visibility / Recommendation and no-defect rule' {
        InModuleScope Metra {
            $md = Format-MetraInspectPackMarkdown -Mode diff -Findings @() -PackBody 'body' -PackFileList @('a.ps1') `
                -AssessedReportPath 'latest.json' -InspectedAtUtc '2026-09-16T00:00:00Z' -Engine cursor -Model test `
                -Project Metra -PackManifest 'Pack profile: bing'
            $md | Should -Match 'Observed'
            $md | Should -Match 'Missing visibility'
            $md | Should -Match 'Recommendation'
            $md | Should -Match 'must not also be reported as a defect'
            $md | Should -Match 'Do not report missing protections when the implementation body is not visible'
        }
    }
}

Describe 'Inspect review loop helpers' {
    It 'maps Info to Low tier for review counts' {
        InModuleScope Metra {
            $counts = Get-MetraInspectReviewSeverityCounts -Findings @(
                [PSCustomObject]@{ severity = 'High' },
                [PSCustomObject]@{ severity = 'Info' },
                [PSCustomObject]@{ severity = 'Low' }
            )
            $counts.High | Should -Be 1
            $counts.Low | Should -Be 2
        }
    }

    It 'Test-MetraInspectReviewGoalMet requires Critical=0 High=0 Medium<=2' {
        InModuleScope Metra {
            Test-MetraInspectReviewGoalMet -Counts ([PSCustomObject]@{ Critical = 0; High = 0; Medium = 2; Low = 5 }) | Should -BeTrue
            Test-MetraInspectReviewGoalMet -Counts ([PSCustomObject]@{ Critical = 0; High = 0; Medium = 3; Low = 0 }) | Should -BeFalse
            Test-MetraInspectReviewGoalMet -Counts ([PSCustomObject]@{ Critical = 0; High = 1; Medium = 0; Low = 0 }) | Should -BeFalse
        }
    }

    It 'Get-MetraInspectReviewGrade is informational only' {
        InModuleScope Metra {
            Get-MetraInspectReviewGrade -Counts ([PSCustomObject]@{ Critical = 0; High = 0; Medium = 2; Low = 0 }) | Should -Be 'A'
            Get-MetraInspectReviewGrade -Counts ([PSCustomObject]@{ Critical = 0; High = 0; Medium = 5; Low = 0 }) | Should -Be 'B'
            Get-MetraInspectReviewGrade -Counts ([PSCustomObject]@{ Critical = 0; High = 1; Medium = 0; Low = 0 }) | Should -Be 'C'
            Get-MetraInspectReviewGrade -Counts ([PSCustomObject]@{ Critical = 1; High = 0; Medium = 0; Low = 0 }) | Should -Be 'D'
        }
    }

    It 'Resolve-MetraInspectReviewTermination detects goal convergence and max loops' {
        InModuleScope Metra {
            $goalCounts = [PSCustomObject]@{ Critical = 0; High = 0; Medium = 2; Low = 1 }
            $r = Resolve-MetraInspectReviewTermination -LatestCounts $goalCounts -CompletedCycles 1 -MaxLoops 5
            $r.Complete | Should -BeTrue
            $r.TerminationReason | Should -Be 'Goal achieved'

            $flat = [PSCustomObject]@{ Critical = 0; High = 0; Medium = 3; Low = 0 }
            $r2 = Resolve-MetraInspectReviewTermination -LatestCounts $flat -CompletedCycles 2 -PreviousVerifyCounts $flat -MaxLoops 5
            $r2.Complete | Should -BeTrue
            $r2.TerminationReason | Should -Be 'Convergence detected'

            $r3 = Resolve-MetraInspectReviewTermination -LatestCounts ([PSCustomObject]@{ Critical = 0; High = 1; Medium = 2; Low = 0 }) -CompletedCycles 5 -MaxLoops 5
            $r3.Complete | Should -BeTrue
            $r3.TerminationReason | Should -Be 'Maximum loop count reached'
        }
    }

    It 'Test-MetraInspectReviewManifestRelativePath rejects traversal and rooted paths' {
        InModuleScope Metra {
            Test-MetraInspectReviewManifestRelativePath -RelativePath 'scripts/foo.ps1' | Should -BeTrue
            Test-MetraInspectReviewManifestRelativePath -RelativePath '.cursor/rules/x.mdc' | Should -BeTrue
            Test-MetraInspectReviewManifestRelativePath -RelativePath '..\outside.txt' | Should -BeFalse
            Test-MetraInspectReviewManifestRelativePath -RelativePath 'scripts\..\..\outside.txt' | Should -BeFalse
            Test-MetraInspectReviewManifestRelativePath -RelativePath 'C:\Windows\System32\cmd.exe' | Should -BeFalse
        }
    }

    It 'Assert-MetraInspectReviewBaselinePath confines persisted baselinePath to expected slot directory' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-inspect-baseline-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $stateRoot -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $stateRoot }
            try {
                $expected = Get-MetraInspectReviewBaselineDirectory -SlotKey 'Metra' -RoundNum 1
                New-Item -ItemType Directory -Path $expected -Force | Out-Null
                { Assert-MetraInspectReviewBaselinePath -BaselinePath $expected -SlotKey 'Metra' -RoundNum 1 } | Should -Not -Throw

                $foreign = Join-Path $stateRoot 'Metra\baselines\r9'
                New-Item -ItemType Directory -Path $foreign -Force | Out-Null
                { Assert-MetraInspectReviewBaselinePath -BaselinePath $foreign -SlotKey 'Metra' -RoundNum 1 } | Should -Throw '*does not match expected*'

                $outside = Join-Path $env:TEMP 'metra-evil-baseline'
                New-Item -ItemType Directory -Path $outside -Force | Out-Null
                { Assert-MetraInspectReviewBaselinePath -BaselinePath $outside -SlotKey 'Metra' -RoundNum 1 } | Should -Throw '*outside inspect state root*'
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath (Join-Path $env:TEMP 'metra-evil-baseline') -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'Assert-MetraInspectReviewLoopRootMatch rejects persisted root drift' {
        InModuleScope Metra {
            $root = (Get-MetraRoot)
            { Assert-MetraInspectReviewLoopRootMatch -PersistedRoot $root -CurrentRoot $root } | Should -Not -Throw
            { Assert-MetraInspectReviewLoopRootMatch -PersistedRoot 'C:\Old\Metra' -CurrentRoot $root } |
                Should -Throw '*root mismatch*'
        }
    }

    It 'Get-MetraInspectReviewLoopState fails closed on corrupt JSON' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-inspect-state-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path (Join-Path $stateRoot 'Metra') -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $stateRoot }
            $path = Get-MetraInspectReviewLoopStatePath -SlotKey 'Metra'
            Set-Content -LiteralPath $path -Value '{ not-json' -Encoding UTF8
            try {
                { Get-MetraInspectReviewLoopState -SlotKey 'Metra' } | Should -Throw '*Run inspect loop -Reset*'
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'Resolve-MetraInspectReviewManifestPathPair throws on unsafe manifest entries' {
        InModuleScope Metra {
            $root = Join-Path $env:TEMP ("metra-manifest-" + [guid]::NewGuid().ToString('n'))
            $baseline = Join-Path $root 'baseline'
            New-Item -ItemType Directory -Path $baseline -Force | Out-Null
            try {
                { Resolve-MetraInspectReviewManifestPathPair -RelativePath '..\escape.txt' -ProjectRoot $root -ContainerRoot $baseline } |
                    Should -Throw '*unsafe manifest path*'
            }
            finally {
                Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'Save-MetraInspectReviewGitBaseline warns when diff paths are omitted from manifest' {
        InModuleScope Metra {
            $root = Join-Path $env:TEMP ("metra-save-" + [guid]::NewGuid().ToString('n'))
            $stateRoot = Join-Path $root 'state'
            $project = Join-Path $root 'project'
            Mock Get-MetraInspectStateRoot { $stateRoot }
            New-Item -ItemType Directory -Path (Join-Path $project 'scripts') -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $project 'scripts\present.ps1') -Value 'present' -Encoding UTF8

            Mock Get-MetraInspectGitDiffFiles {
                [PSCustomObject]@{
                    GitHead = 'abc'
                    Files   = @(
                        [PSCustomObject]@{ path = 'scripts/present.ps1'; content = 'diff' }
                        [PSCustomObject]@{ path = 'scripts/deleted.ps1'; content = 'diff' }
                    )
                }
            }
            Mock Get-MetraInspectReviewWorkingTreeInputHash { 'hash' }

            try {
                $snap = Save-MetraInspectReviewGitBaseline -Confirm:$false -Root $project -SlotKey 'Metra' -RoundNum 3
                $snap.ManifestPathCount | Should -Be 1
                $snap.DiffPathCount | Should -Be 2
                $snap.OmittedPaths | Should -Contain 'scripts/deleted.ps1'
            }
            finally {
                Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'Invoke-MetraInspectReviewLoop prefers explicit -MaxLoops over persisted session' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-maxloops-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $stateRoot -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Resolve-MetraInspectProjectContext {
                [PSCustomObject]@{
                    Ok      = $true
                    Project = 'Metra'
                    Root    = (Get-MetraRoot)
                    Error   = $null
                }
            }
            $persisted = [PSCustomObject]@{
                schemaVersion   = 1
                project         = 'Metra'
                root            = (Get-MetraRoot)
                inspectMode     = 'diff'
                maxLoops        = 5
                active          = $true
                phase           = $null
                runUntilGoal    = $false
                completedCycles = 0
                rounds          = @()
            }
            Write-MetraAtomicUtf8Text -Path (Join-Path $stateRoot 'review-loop.json') -Text ($persisted | ConvertTo-Json -Depth 6)

            try {
                $result = Invoke-MetraInspectReviewLoop -Name Metra -MaxLoops 8 -WhatIf
                $result.MaxLoops | Should -Be 8
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'Restore-MetraInspectReviewGitBaseline leaves diff extras unchanged (manifest-only revert)' {
        InModuleScope Metra {
            $root = Join-Path $env:TEMP ("metra-restore-" + [guid]::NewGuid().ToString('n'))
            $stateRoot = Join-Path $root 'state'
            $project = Join-Path $root 'project'
            Mock Get-MetraInspectStateRoot { $stateRoot }
            $baseline = Get-MetraInspectReviewBaselineDirectory -SlotKey 'Metra' -RoundNum 1
            New-Item -ItemType Directory -Path $baseline -Force | Out-Null
            New-Item -ItemType Directory -Path (Join-Path $project 'scripts') -Force | Out-Null
            New-Item -ItemType Directory -Path (Join-Path $baseline 'scripts') -Force | Out-Null
            $listed = Join-Path $project 'scripts\listed.ps1'
            $extra = Join-Path $project 'scripts\extra.ps1'
            Set-Content -LiteralPath $listed -Value 'listed v1' -Encoding UTF8
            Set-Content -LiteralPath $extra -Value 'extra new file' -Encoding UTF8
            Set-Content -LiteralPath (Join-Path $baseline 'scripts\listed.ps1') -Value 'listed baseline' -Encoding UTF8
            Write-MetraAtomicUtf8Text -Path (Join-Path $baseline 'manifest.json') -Text '["scripts/listed.ps1"]'

            Mock Get-MetraInspectGitDiffFiles {
                [PSCustomObject]@{
                    Files = @(
                        [PSCustomObject]@{ path = 'scripts/listed.ps1'; content = 'diff' }
                        [PSCustomObject]@{ path = 'scripts/extra.ps1'; content = 'diff' }
                    )
                }
            }

            try {
                Restore-MetraInspectReviewGitBaseline -Confirm:$false -Root $project -BaselinePath $baseline -SlotKey 'Metra' -RoundNum 1
                (Get-Content -LiteralPath $listed -Raw).Trim() | Should -Be 'listed baseline'
                Test-Path -LiteralPath $extra | Should -BeTrue
                (Get-Content -LiteralPath $extra -Raw).Trim() | Should -Be 'extra new file'
            }
            finally {
                Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'finding fingerprints are stable across whitespace path separators and casing' {
        InModuleScope Metra {
            $base = @{
                File     = 'scripts/private/Inspect.ps1'
                Severity = 'High'
                Category = 'Correctness'
                Finding  = 'example finding text'
            }
            $fp1 = Get-MetraInspectFindingFingerprint @base
            $fp2 = Get-MetraInspectFindingFingerprint -File '  scripts\private\Inspect.ps1  ' -Severity 'High' -Category 'Correctness' -Finding "example`tfinding`r`ntext"
            $fp3 = Get-MetraInspectFindingFingerprint -File 'SCRIPTS/PRIVATE/Inspect.ps1' -Severity 'High' -Category 'Correctness' -Finding 'example finding text'
            $fp1 | Should -Be $fp2
            $fp1 | Should -Be $fp3
        }
    }

    It 'finding fingerprint changes with file severity or category; issueKey ignores severity' {
        InModuleScope Metra {
            $fpA = Get-MetraInspectFindingFingerprint -File 'a.ps1' -Severity 'High' -Category 'Correctness' -Finding 'msg'
            $fpB = Get-MetraInspectFindingFingerprint -File 'b.ps1' -Severity 'High' -Category 'Correctness' -Finding 'msg'
            $fpC = Get-MetraInspectFindingFingerprint -File 'a.ps1' -Severity 'Medium' -Category 'Correctness' -Finding 'msg'
            $fpD = Get-MetraInspectFindingFingerprint -File 'a.ps1' -Severity 'High' -Category 'Security' -Finding 'msg'
            $fpA | Should -Not -Be $fpB
            $fpA | Should -Not -Be $fpC
            $fpA | Should -Not -Be $fpD

            $keyHigh = Get-MetraInspectFindingIssueKey -File 'a.ps1' -Category 'Correctness' -Finding 'msg'
            $keyMed = Get-MetraInspectFindingIssueKey -File 'a.ps1' -Category 'Correctness' -Finding 'msg'
            $keyHigh | Should -Be $keyMed
            $keyHigh | Should -Not -Be (Get-MetraInspectFindingIssueKey -File 'a.ps1' -Category 'Security' -Finding 'msg')
        }
    }

    It 'finding message normalization truncates after 240 chars and tolerates null' {
        InModuleScope Metra {
            $long = ('x' * 300)
            $fp1 = Get-MetraInspectFindingFingerprint -File 'a.ps1' -Severity 'High' -Category 'C' -Finding $long
            $fp2 = Get-MetraInspectFindingFingerprint -File 'a.ps1' -Severity 'High' -Category 'C' -Finding (('x' * 240) + 'YYYY')
            $fp1 | Should -Be $fp2
            { Get-MetraInspectFindingFingerprint -File 'a.ps1' -Severity 'High' -Category 'C' -Finding $null } | Should -Not -Throw
            { Get-MetraInspectFindingIssueKey -File 'a.ps1' -Category 'C' -Finding $null } | Should -Not -Throw
        }
    }

    It 'Test-MetraInspectReviewRegressed ignores New High outside touch set' {
        InModuleScope Metra {
            $baseFinding = [PSCustomObject]@{
                file = 'scripts/touched.ps1'; severity = 'High'; category = 'Correctness'; finding = 'original'
            }
            $baseId = New-MetraInspectFindingIdentityRecord -Finding $baseFinding
            $pending = [PSCustomObject]@{
                findingFingerprintVersion = 1
                findingFingerprints       = @($baseId)
                critical                  = 0
                high                      = 1
                medium                    = 0
            }
            $current = @(
                $baseFinding
                [PSCustomObject]@{
                    file = 'scripts/other.ps1'; severity = 'High'; category = 'Correctness'; finding = 'brand new elsewhere'
                }
            )
            $r = Test-MetraInspectReviewRegressed -PendingBaseline $pending -CurrentFindings $current -TouchSet @('scripts/touched.ps1')
            $r.IncompatibleBaseline | Should -BeFalse
            $r.Regressed | Should -BeFalse
            $r.NewFindingCount | Should -Be 1
        }
    }

    It 'Test-MetraInspectReviewRegressed detects New High inside touch set' {
        InModuleScope Metra {
            $baseFinding = [PSCustomObject]@{
                file = 'scripts/touched.ps1'; severity = 'High'; category = 'Correctness'; finding = 'original'
            }
            $baseId = New-MetraInspectFindingIdentityRecord -Finding $baseFinding
            $pending = [PSCustomObject]@{
                findingFingerprintVersion = 1
                findingFingerprints       = @($baseId)
                critical                  = 0
                high                      = 1
                medium                    = 0
            }
            $current = @(
                $baseFinding
                [PSCustomObject]@{
                    file = 'scripts/touched.ps1'; severity = 'High'; category = 'Correctness'; finding = 'new in touch set'
                }
            )
            $r = Test-MetraInspectReviewRegressed -PendingBaseline $pending -CurrentFindings $current -TouchSet @('scripts/touched.ps1')
            $r.Regressed | Should -BeTrue
            $r.Reasons | Should -Contain 'TouchSetHighIncrease'
            $r.TouchHighBaseline | Should -Be 1
            $r.TouchHighCurrent | Should -Be 2
        }
    }

    It 'Test-MetraInspectReviewRegressed detects Critical increase outside touch set' {
        InModuleScope Metra {
            $baseFinding = [PSCustomObject]@{
                file = 'scripts/touched.ps1'; severity = 'High'; category = 'Correctness'; finding = 'original'
            }
            $baseId = New-MetraInspectFindingIdentityRecord -Finding $baseFinding
            $pending = [PSCustomObject]@{
                findingFingerprintVersion = 1
                findingFingerprints       = @($baseId)
                critical                  = 0
                high                      = 1
                medium                    = 0
            }
            $current = @(
                $baseFinding
                [PSCustomObject]@{
                    file = 'scripts/elsewhere.ps1'; severity = 'Critical'; category = 'Security'; finding = 'new critical'
                }
            )
            $r = Test-MetraInspectReviewRegressed -PendingBaseline $pending -CurrentFindings $current -TouchSet @('scripts/touched.ps1')
            $r.Regressed | Should -BeTrue
            $r.Reasons[0] | Should -Be 'CriticalIncrease'
        }
    }

    It 'Test-MetraInspectReviewRegressed detects affirmed issueKey still High' {
        InModuleScope Metra {
            $affirmed = [PSCustomObject]@{
                file = 'scripts/touched.ps1'; severity = 'High'; category = 'Correctness'; finding = 'must fix'
            }
            $affId = New-MetraInspectFindingIdentityRecord -Finding $affirmed
            $pending = [PSCustomObject]@{
                findingFingerprintVersion = 1
                findingFingerprints       = @($affId)
                critical                  = 0
                high                      = 1
                medium                    = 0
            }

            # Exact fingerprint remains High (counts unchanged) - still regresses via affirmed predicate.
            $rExact = Test-MetraInspectReviewRegressed `
                -PendingBaseline $pending `
                -CurrentFindings @($affirmed) `
                -TouchSet @('scripts/touched.ps1') `
                -AffirmedPackageFindings @($affId)
            $rExact.Regressed | Should -BeTrue
            $rExact.Reasons | Should -Be @('AffirmedFindingReappeared')
            $rExact.AffirmedReappearedCount | Should -Be 1

            # issueKey survives severity-bearing fingerprint change (High -> Critical).
            $elevated = [PSCustomObject]@{
                file = 'scripts/touched.ps1'; severity = 'Critical'; category = 'Correctness'; finding = 'must fix'
            }
            $elevId = New-MetraInspectFindingIdentityRecord -Finding $elevated
            $elevId.issueKey | Should -Be $affId.issueKey
            $elevId.fingerprint | Should -Not -Be $affId.fingerprint
            $rKey = Test-MetraInspectReviewRegressed `
                -PendingBaseline $pending `
                -CurrentFindings @($elevated) `
                -TouchSet @('scripts/touched.ps1') `
                -AffirmedPackageFindings @($affId)
            $rKey.Reasons | Should -Contain 'AffirmedFindingReappeared'
            $rKey.Reasons | Should -Contain 'CriticalIncrease'
        }
    }

    It 'Test-MetraInspectReviewRegressed accepts affirmed High downgraded to Medium without Medium population rise' {
        InModuleScope Metra {
            $affirmed = [PSCustomObject]@{
                file = 'scripts/touched.ps1'; severity = 'High'; category = 'Correctness'; finding = 'must fix'
            }
            $affId = New-MetraInspectFindingIdentityRecord -Finding $affirmed
            $pending = [PSCustomObject]@{
                findingFingerprintVersion = 1
                findingFingerprints       = @($affId)
                critical                  = 0
                high                      = 1
                medium                    = 0
            }
            $downgraded = [PSCustomObject]@{
                file = 'scripts/touched.ps1'; severity = 'Medium'; category = 'Correctness'; finding = 'must fix'
            }
            $r = Test-MetraInspectReviewRegressed `
                -PendingBaseline $pending `
                -CurrentFindings @($downgraded) `
                -TouchSet @('scripts/touched.ps1') `
                -AffirmedPackageFindings @($affId)
            # Demotion of the same issueKey does not count as TouchSetMediumIncrease.
            $r.Regressed | Should -BeFalse
            $r.TouchMediumCurrent | Should -Be 0
        }
    }

    It 'Test-MetraInspectReviewRegressed ignores New Medium inside touch set' {
        InModuleScope Metra {
            $base = [PSCustomObject]@{
                file = 'scripts/touched.ps1'; severity = 'Medium'; category = 'Correctness'; finding = 'old medium'
            }
            $baseId = New-MetraInspectFindingIdentityRecord -Finding $base
            $pending = [PSCustomObject]@{
                findingFingerprintVersion = 1
                findingFingerprints       = @($baseId)
                critical                  = 0
                high                      = 0
                medium                    = 1
            }
            $current = @(
                $base
                [PSCustomObject]@{
                    file = 'scripts/touched.ps1'; severity = 'Medium'; category = 'Correctness'; finding = 'brand new medium invent'
                }
            )
            $r = Test-MetraInspectReviewRegressed -PendingBaseline $pending -CurrentFindings $current -TouchSet @('scripts/touched.ps1')
            $r.Regressed | Should -BeFalse
            $r.Reasons | Should -BeNullOrEmpty
        }
    }

    It 'Test-MetraInspectReviewRegressed empty touch set falls back to baseline finding files only' {
        InModuleScope Metra {
            $baseFinding = [PSCustomObject]@{
                file = 'scripts/base-only.ps1'; severity = 'High'; category = 'Correctness'; finding = 'base'
            }
            $baseId = New-MetraInspectFindingIdentityRecord -Finding $baseFinding
            $pending = [PSCustomObject]@{
                findingFingerprintVersion = 1
                findingFingerprints       = @($baseId)
                critical                  = 0
                high                      = 1
                medium                    = 0
            }
            $touch = Get-MetraInspectReviewTouchSet -BaselineFindingFingerprints @($baseId) -PackageTargetFiles @() -CurrentDiffFiles @()
            $touch | Should -Contain 'scripts/base-only.ps1'
            $current = @(
                $baseFinding
                [PSCustomObject]@{
                    file = 'scripts/unrelated.ps1'; severity = 'High'; category = 'Correctness'; finding = 'noise'
                }
            )
            $r = Test-MetraInspectReviewRegressed -PendingBaseline $pending -CurrentFindings $current -TouchSet @()
            # empty TouchSet arg triggers fallback inside regressor via baseline fingerprints
            $r.Regressed | Should -BeFalse
            $r.TouchSet | Should -Contain 'scripts/base-only.ps1'
        }
    }

    It 'Get-MetraInspectReviewTouchSet uses content delta vs baseline not full dirty tree' {
        InModuleScope Metra {
            $root = Join-Path $env:TEMP ("metra-touch-" + [guid]::NewGuid().ToString('n'))
            $project = Join-Path $root 'project'
            $baseline = Join-Path $root 'baseline'
            New-Item -ItemType Directory -Path (Join-Path $project 'scripts') -Force | Out-Null
            New-Item -ItemType Directory -Path (Join-Path $baseline 'scripts') -Force | Out-Null
            Set-Content -LiteralPath (Join-Path $project 'scripts\touched.ps1') -Value 'changed' -Encoding utf8
            Set-Content -LiteralPath (Join-Path $project 'scripts\untouched.ps1') -Value 'same' -Encoding utf8
            Set-Content -LiteralPath (Join-Path $baseline 'scripts\touched.ps1') -Value 'original' -Encoding utf8
            Set-Content -LiteralPath (Join-Path $baseline 'scripts\untouched.ps1') -Value 'same' -Encoding utf8
            try {
                $touch = Get-MetraInspectReviewTouchSet `
                    -ProjectRoot $project `
                    -BaselinePath $baseline `
                    -PackageTargetFiles @('scripts/touched.ps1') `
                    -BaselineManifest @('scripts/touched.ps1', 'scripts/untouched.ps1') `
                    -CurrentDiffFiles @(
                        [PSCustomObject]@{ path = 'scripts/touched.ps1' }
                        [PSCustomObject]@{ path = 'scripts/untouched.ps1' }
                        [PSCustomObject]@{ path = 'scripts/other.ps1' }
                    )
                $touch | Should -Contain 'scripts/touched.ps1'
                $touch | Should -Contain 'scripts/other.ps1'  # new vs manifest
                $touch | Should -Not -Contain 'scripts/untouched.ps1'
            }
            finally {
                Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'Test-MetraInspectReviewRegressed with no baseline finding files only Critical or affirmed can regress' {
        InModuleScope Metra {
            $pending = [PSCustomObject]@{
                findingFingerprintVersion = 1
                findingFingerprints       = @()
                critical                  = 0
                high                      = 0
                medium                    = 0
            }
            $current = @(
                [PSCustomObject]@{
                    file = 'scripts/anywhere.ps1'; severity = 'High'; category = 'Correctness'; finding = 'new high'
                }
            )
            $r = Test-MetraInspectReviewRegressed -PendingBaseline $pending -CurrentFindings $current -TouchSet @()
            $r.Regressed | Should -BeFalse
            $r.TouchSet.Count | Should -Be 0

            $rCrit = Test-MetraInspectReviewRegressed -PendingBaseline $pending -CurrentFindings @(
                [PSCustomObject]@{
                    file = 'scripts/anywhere.ps1'; severity = 'Critical'; category = 'Security'; finding = 'boom'
                }
            ) -TouchSet @()
            $rCrit.Regressed | Should -BeTrue
            $rCrit.Reasons | Should -Contain 'CriticalIncrease'
        }
    }

    It 'Test-MetraInspectReviewRegressed marks incompatible baseline for missing or unsupported version' {
        InModuleScope Metra {
            $legacy = [PSCustomObject]@{
                critical = 0
                high     = 1
                medium   = 0
            }
            $r = Test-MetraInspectReviewRegressed -PendingBaseline $legacy -CurrentFindings @() -TouchSet @()
            $r.IncompatibleBaseline | Should -BeTrue
            $r.Regressed | Should -BeFalse

            $v2 = [PSCustomObject]@{
                findingFingerprintVersion = 2
                findingFingerprints       = @()
                critical                  = 0
            }
            $r2 = Test-MetraInspectReviewRegressed -PendingBaseline $v2 -CurrentFindings @() -TouchSet @()
            $r2.IncompatibleBaseline | Should -BeTrue
        }
    }

    It 'Test-MetraInspectReviewRegressed Reasons follow locked precedence' {
        InModuleScope Metra {
            $affirmed = [PSCustomObject]@{
                file = 'scripts/touched.ps1'; severity = 'High'; category = 'Correctness'; finding = 'affirmed'
            }
            $lowBase = [PSCustomObject]@{
                file = 'scripts/touched.ps1'; severity = 'Low'; category = 'Correctness'; finding = 'will worsen'
            }
            $affId = New-MetraInspectFindingIdentityRecord -Finding $affirmed
            $lowId = New-MetraInspectFindingIdentityRecord -Finding $lowBase
            $pending = [PSCustomObject]@{
                findingFingerprintVersion = 1
                findingFingerprints       = @($affId, $lowId)
                critical                  = 0
                high                      = 1
                medium                    = 0
            }
            $current = @(
                $affirmed
                [PSCustomObject]@{
                    file = 'scripts/touched.ps1'; severity = 'High'; category = 'Correctness'; finding = 'extra high'
                }
                # Same issueKey as lowBase, raised to Medium - counts for TouchSetMediumIncrease (not New).
                [PSCustomObject]@{
                    file = 'scripts/touched.ps1'; severity = 'Medium'; category = 'Correctness'; finding = 'will worsen'
                }
                [PSCustomObject]@{
                    file = 'scripts/other.ps1'; severity = 'Critical'; category = 'Security'; finding = 'crit'
                }
            )
            $r = Test-MetraInspectReviewRegressed `
                -PendingBaseline $pending `
                -CurrentFindings $current `
                -TouchSet @('scripts/touched.ps1') `
                -AffirmedPackageFindings @($affId)
            $r.Reasons[0] | Should -Be 'CriticalIncrease'
            $r.Reasons[1] | Should -Be 'AffirmedFindingReappeared'
            $r.Reasons[2] | Should -Be 'TouchSetHighIncrease'
            $r.Reasons[3] | Should -Be 'TouchSetMediumIncrease'
        }
    }


    It 'Invoke-MetraInspectReviewLoop assess then verify reaches goal' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-inspect-loop-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $stateRoot -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Resolve-MetraInspectProjectContext {
                [PSCustomObject]@{
                    Ok      = $true
                    Project = 'Metra'
                    Root    = (Get-MetraRoot)
                    Error   = $null
                }
            }

            Mock Get-MetraInspectReviewWorkingTreeInputHash { return 'after-fix-hash' }
            Mock Save-MetraInspectReviewGitBaseline {
                param($Root, $SlotKey, $RoundNum)
                $dir = Join-Path $stateRoot ("baselines/r{0}" -f $RoundNum)
                New-Item -ItemType Directory -Path $dir -Force | Out-Null
                [PSCustomObject]@{
                    Path      = $dir
                    GitHead   = 'abc'
                    InputHash = 'baseline-hash'
                    Manifest  = @('mock.txt')
                }
            }
            Mock Export-MetraInspectReviewFixQueue { Join-Path $stateRoot 'fix-queue.json' }

            $script:LoopCall = 0
            Mock Invoke-MetraInspectDiff {
                $script:LoopCall++
                $findings = if ($script:LoopCall -eq 1) {
                    @([PSCustomObject]@{ severity = 'High' }, [PSCustomObject]@{ severity = 'Medium' })
                }
                else {
                    @([PSCustomObject]@{ severity = 'Medium' })
                }
                [PSCustomObject]@{
                    findings   = $findings
                    provenance = [PSCustomObject]@{ reportPath = 'mock.json' }
                    Skipped    = $false
                }
            }

            try {
                $s1 = Invoke-MetraInspectReviewLoop -Name Metra -Reset
                $s1.active | Should -BeTrue
                $s1.phase | Should -Be 'AwaitingFix'
                $s1.LoopsUsed | Should -Be 1
                $s1.HighCount | Should -Be 1

                $s2 = Invoke-MetraInspectReviewLoop -Name Metra
                $s2.active | Should -BeFalse
                $s2.TerminationReason | Should -Be 'Goal achieved'
                $s2.FinalGrade | Should -Be 'A'
                $s2.LoopsUsed | Should -Be 1

                $historyPath = Join-Path $stateRoot 'review-loop-history.jsonl'
                Test-Path -LiteralPath $historyPath | Should -BeTrue
                $line = Get-Content -LiteralPath $historyPath -Tail 1
                $entry = $line | ConvertFrom-Json
                $entry.TerminationReason | Should -Be 'Goal achieved'
                $entry.FinalGrade | Should -Be 'A'
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'Inspect engine selection' {
    It 'falls back to ask when inspect block is absent' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{
                    engine             = 'ollama'
                    ollamaModel        = 'qwen2.5-coder:7b'
                    cursorModel        = 'composer-2.5'
                    cursorOptimizeFor  = 'cost'
                    enterpriseModel    = ''
                    llamacppModel      = ''
                }
            }
            Mock Get-MetraConfig { [PSCustomObject]@{ ask = [PSCustomObject]@{} } }
            $sel = Resolve-MetraInspectEngineSelection
            $sel.Engine | Should -Be 'ollama'
            $sel.RequestedModel | Should -Be 'qwen2.5-coder:7b'
            $sel.ConfigurationSource | Should -Be 'ask-fallback'
            $sel.FellBackToAsk | Should -BeTrue
        }
    }

    It 'uses inspect engine and cursor model when both set' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{
                    engine             = 'ollama'
                    ollamaModel        = 'qwen2.5-coder:7b'
                    cursorModel        = 'composer-2.5'
                    cursorOptimizeFor  = 'cost'
                    enterpriseModel    = ''
                    llamacppModel      = ''
                }
            }
            Mock Get-MetraConfig {
                [PSCustomObject]@{
                    inspect = [PSCustomObject]@{
                        engine = 'cursor'
                        cursor = [PSCustomObject]@{ model = 'gemini-3.7-flash' }
                    }
                }
            }
            $sel = Resolve-MetraInspectEngineSelection
            $sel.Engine | Should -Be 'cursor'
            $sel.RequestedModel | Should -Be 'gemini-3.7-flash'
            $sel.ConfigurationSource | Should -Be 'inspect'
            $sel.FellBackToAsk | Should -BeFalse
        }
    }

    It 'mixed fallback: inspect.engine=cursor with ask.cursor.model when inspect.cursor.model omitted' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{
                    engine             = 'ollama'
                    ollamaModel        = 'qwen2.5-coder:7b'
                    cursorModel        = 'composer-2.5'
                    cursorOptimizeFor  = 'cost'
                    enterpriseModel    = ''
                    llamacppModel      = ''
                }
            }
            Mock Get-MetraConfig {
                [PSCustomObject]@{
                    inspect = [PSCustomObject]@{
                        engine = 'cursor'
                    }
                }
            }
            $sel = Resolve-MetraInspectEngineSelection
            $sel.Engine | Should -Be 'cursor'
            $sel.RequestedModel | Should -Be 'composer-2.5'
            $sel.EngineSource | Should -Be 'inspect'
            $sel.ModelSource | Should -Be 'ask-fallback'
            $sel.FellBackToAsk | Should -BeTrue
            $sel.ConfigurationSource | Should -Be 'inspect'
        }
    }

    It 'ignores inspect.cursor.model when effective engine is ollama' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{
                    engine             = 'ollama'
                    ollamaModel        = 'qwen2.5:7b'
                    cursorModel        = 'composer-2.5'
                    cursorOptimizeFor  = 'cost'
                    enterpriseModel    = ''
                    llamacppModel      = ''
                }
            }
            Mock Get-MetraConfig {
                [PSCustomObject]@{
                    inspect = [PSCustomObject]@{
                        cursor = [PSCustomObject]@{ model = 'gemini-3.7-flash' }
                    }
                }
            }
            $sel = Resolve-MetraInspectEngineSelection
            $sel.Engine | Should -Be 'ollama'
            $sel.RequestedModel | Should -Be 'qwen2.5:7b'
        }
    }

    It 'fails closed on unknown inspect.engine' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{
                    engine             = 'ollama'
                    ollamaModel        = 'qwen2.5:7b'
                    cursorModel        = 'composer-2.5'
                    cursorOptimizeFor  = 'cost'
                    enterpriseModel    = ''
                    llamacppModel      = ''
                }
            }
            Mock Get-MetraConfig {
                [PSCustomObject]@{
                    inspect = [PSCustomObject]@{ engine = 'nope' }
                }
            }
            { Resolve-MetraInspectEngineSelection } | Should -Throw '*Unknown inspect.engine*'
        }
    }

    It 'does not synthesize resolvedModel in engineProvenance' {
        InModuleScope Metra {
            $sel = [PSCustomObject]@{
                Engine              = 'cursor'
                RequestedModel      = 'gemini-3.7-flash'
                ConfigurationSource = 'inspect'
                EngineSource        = 'inspect'
                ModelSource         = 'inspect'
            }
            $p = New-MetraInspectEngineProvenance -Selection $sel -ResolvedModel '' -CodingModel ''
            $p.requestedModel | Should -Be 'gemini-3.7-flash'
            [string]::IsNullOrWhiteSpace([string](Get-MetraProp -Object $p -Name 'resolvedModel' -Default '')) | Should -BeTrue
            $p.independence | Should -Be 'unknown'
        }
    }

    It 'classifies composer vs gemini as independent' {
        InModuleScope Metra {
            Resolve-MetraInspectIndependenceStatus -ReviewModel 'gemini-3.7-flash' -CodingModel 'composer-2.5' | Should -Be 'independent'
            Resolve-MetraInspectIndependenceStatus -ReviewModel 'qwen2.5:7b' -CodingModel 'qwen2.5-coder:7b' | Should -Be 'shared-family'
            Resolve-MetraInspectIndependenceStatus -ReviewModel 'gemini-3.7-flash' -CodingModel 'auto-smart/cost' | Should -Be 'unknown'
        }
    }
}

Describe 'Inspect fix dispatch queue hash' {
    It 'Assert-MetraInspectReviewFixQueueHashMatchesPackage throws when queue drifted' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-fix-hash-" + [guid]::NewGuid().ToString('n'))
            $slotRoot = Join-Path $stateRoot 'Metra'
            New-Item -ItemType Directory -Path (Join-Path $slotRoot 'packages') -Force | Out-Null
            Mock Resolve-MetraInspectReviewSlotRoot {
                [PSCustomObject]@{ SlotRoot = $slotRoot; StateRoot = $stateRoot }
            }
            $queue = [PSCustomObject]@{
                round    = 1
                findings = @([PSCustomObject]@{
                        id = 'R1-F001'; severity = 'High'; file = 'a.ps1'; finding = 'x'; status = 'Affirmed'
                    })
            }
            $hash = Get-MetraInspectReviewFixQueueContentHash -Queue $queue
            $pkg = [PSCustomObject]@{ sourceQueueHash = $hash }
            Save-MetraInspectReviewFixQueue -SlotKey 'Metra' -Queue $queue -Confirm:$false
            { Assert-MetraInspectReviewFixQueueHashMatchesPackage -SlotKey 'Metra' -Package $pkg } | Should -Not -Throw

            $queue.findings[0].status = 'Deferred'
            Save-MetraInspectReviewFixQueue -SlotKey 'Metra' -Queue $queue -Confirm:$false
            { Assert-MetraInspectReviewFixQueueHashMatchesPackage -SlotKey 'Metra' -Package $pkg } | Should -Throw '*sourceQueueHash mismatch*'
        }
    }
}

Describe 'Inspect inspect gate slot scoping' {
    It 'reads inputHash from slot latest.json not the global last-diff pointer' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-gate-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }

            $metraSlot = Join-Path $stateRoot 'Metra'
            $otherSlot = Join-Path $stateRoot 'TicketTracker'
            New-Item -ItemType Directory -Path $metraSlot -Force | Out-Null
            New-Item -ItemType Directory -Path $otherSlot -Force | Out-Null

            $metraReport = [PSCustomObject]@{
                schemaVersion = 1
                mode          = 'diff'
                provenance    = [PSCustomObject]@{
                    project   = 'Metra'
                    inputHash = 'hash-metra-slot'
                }
                findings      = @()
            }
            $otherReport = [PSCustomObject]@{
                schemaVersion = 1
                mode          = 'diff'
                provenance    = [PSCustomObject]@{
                    project   = 'TicketTracker'
                    inputHash = 'hash-other-slot'
                }
                findings      = @()
            }
            ($metraReport | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath (Join-Path $metraSlot 'latest.json') -Encoding UTF8
            ($otherReport | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath (Join-Path $otherSlot 'latest.json') -Encoding UTF8

            $globalPointer = [ordered]@{
                mode             = 'diff'
                project          = 'TicketTracker'
                inputHash        = 'hash-other-slot'
                latestReportPath = (Join-Path $otherSlot 'latest.json')
            }
            ($globalPointer | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath (Join-Path $stateRoot 'last-diff.json') -Encoding UTF8

            try {
                $assess = Get-MetraInspectSlotDiffAssess -SlotKey 'Metra'
                $assess.inputHash | Should -Be 'hash-metra-slot'
                $assess.project | Should -Be 'Metra'
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'accepts case-insensitive slot project provenance' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-gate-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            $slot = Join-Path $stateRoot 'Metra'
            New-Item -ItemType Directory -Path $slot -Force | Out-Null
            $report = [PSCustomObject]@{
                schemaVersion = 1
                mode          = 'diff'
                provenance    = [PSCustomObject]@{ project = 'metra'; inputHash = 'hash-a' }
                findings      = @()
            }
            ($report | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath (Join-Path $slot 'latest.json') -Encoding UTF8
            try {
                { Get-MetraInspectSlotDiffAssess -SlotKey 'Metra' } | Should -Not -Throw
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'Inspect inspect gate affirm policy' {
    It 'allows commit when live assess and gate hashes match' {
        InModuleScope Metra {
            function Set-GateTestArtifacts {
                param([string]$StateRoot, [string]$SlotKey, [string]$AssessHash, [string]$GateHash = $null)
                $slot = Join-Path $StateRoot $SlotKey
                New-Item -ItemType Directory -Path $slot -Force | Out-Null
                $report = [PSCustomObject]@{
                    schemaVersion = 1; mode = 'diff'
                    provenance = [PSCustomObject]@{ project = $SlotKey; inputHash = $AssessHash }
                    findings = @()
                }
                ($report | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath (Join-Path $slot 'latest.json') -Encoding UTF8
                if ($null -ne $GateHash) {
                    $gate = [ordered]@{ schemaVersion = 1; project = $SlotKey; inputHash = $GateHash; affirmedAtUtc = '2026-08-31T00:00:00Z' }
                    ($gate | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath (Join-Path $slot 'inspect-gate.json') -Encoding UTF8
                }
            }
            $stateRoot = Join-Path $env:TEMP ("metra-triad-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Set-GateTestArtifacts -StateRoot $stateRoot -SlotKey 'Metra' -AssessHash 'hash-a' -GateHash 'hash-a'
            try {
                $triad = Test-MetraInspectGateCommitAllowed -SlotKey 'Metra' -LiveInputHash 'hash-a'
                $triad.allowed | Should -BeTrue
                $triad.reason | Should -Be 'ok'
                $triad.liveDrift | Should -BeFalse
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'allows with live-drift when working tree differs from affirmed assessment' {
        InModuleScope Metra {
            function Set-GateTestArtifacts {
                param([string]$StateRoot, [string]$SlotKey, [string]$AssessHash, [string]$GateHash = $null)
                $slot = Join-Path $StateRoot $SlotKey
                New-Item -ItemType Directory -Path $slot -Force | Out-Null
                $report = [PSCustomObject]@{
                    schemaVersion = 1; mode = 'diff'
                    provenance = [PSCustomObject]@{ project = $SlotKey; inputHash = $AssessHash }
                    findings = @()
                }
                ($report | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath (Join-Path $slot 'latest.json') -Encoding UTF8
                if ($null -ne $GateHash) {
                    $gate = [ordered]@{ schemaVersion = 1; project = $SlotKey; inputHash = $GateHash; affirmedAtUtc = '2026-08-31T00:00:00Z' }
                    ($gate | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath (Join-Path $slot 'inspect-gate.json') -Encoding UTF8
                }
            }
            $stateRoot = Join-Path $env:TEMP ("metra-triad-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Set-GateTestArtifacts -StateRoot $stateRoot -SlotKey 'Metra' -AssessHash 'hash-a' -GateHash 'hash-a'
            try {
                $triad = Test-MetraInspectGateCommitAllowed -SlotKey 'Metra' -LiveInputHash 'hash-b'
                $triad.allowed | Should -BeTrue
                $triad.reason | Should -Be 'live-drift'
                $triad.liveDrift | Should -BeTrue
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'blocks when assessment and gate hashes diverge' {
        InModuleScope Metra {
            function Set-GateTestArtifacts {
                param([string]$StateRoot, [string]$SlotKey, [string]$AssessHash, [string]$GateHash = $null)
                $slot = Join-Path $StateRoot $SlotKey
                New-Item -ItemType Directory -Path $slot -Force | Out-Null
                $report = [PSCustomObject]@{
                    schemaVersion = 1; mode = 'diff'
                    provenance = [PSCustomObject]@{ project = $SlotKey; inputHash = $AssessHash }
                    findings = @()
                }
                ($report | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath (Join-Path $slot 'latest.json') -Encoding UTF8
                if ($null -ne $GateHash) {
                    $gate = [ordered]@{ schemaVersion = 1; project = $SlotKey; inputHash = $GateHash; affirmedAtUtc = '2026-08-31T00:00:00Z' }
                    ($gate | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath (Join-Path $slot 'inspect-gate.json') -Encoding UTF8
                }
            }
            $stateRoot = Join-Path $env:TEMP ("metra-triad-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Set-GateTestArtifacts -StateRoot $stateRoot -SlotKey 'Metra' -AssessHash 'hash-b' -GateHash 'hash-a'
            try {
                $triad = Test-MetraInspectGateCommitAllowed -SlotKey 'Metra' -LiveInputHash 'hash-b'
                $triad.allowed | Should -BeFalse
                $triad.reason | Should -Be 'assess-gate-mismatch'
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'blocks when assessment changed after gate affirmation (live matches assess)' {
        InModuleScope Metra {
            function Set-GateTestArtifacts {
                param([string]$StateRoot, [string]$SlotKey, [string]$AssessHash, [string]$GateHash = $null)
                $slot = Join-Path $StateRoot $SlotKey
                New-Item -ItemType Directory -Path $slot -Force | Out-Null
                $report = [PSCustomObject]@{
                    schemaVersion = 1; mode = 'diff'
                    provenance = [PSCustomObject]@{ project = $SlotKey; inputHash = $AssessHash }
                    findings = @()
                }
                ($report | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath (Join-Path $slot 'latest.json') -Encoding UTF8
                if ($null -ne $GateHash) {
                    $gate = [ordered]@{ schemaVersion = 1; project = $SlotKey; inputHash = $GateHash; affirmedAtUtc = '2026-08-31T00:00:00Z' }
                    ($gate | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath (Join-Path $slot 'inspect-gate.json') -Encoding UTF8
                }
            }
            $stateRoot = Join-Path $env:TEMP ("metra-triad-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Set-GateTestArtifacts -StateRoot $stateRoot -SlotKey 'Metra' -AssessHash 'hash-a' -GateHash 'hash-b'
            try {
                $triad = Test-MetraInspectGateCommitAllowed -SlotKey 'Metra' -LiveInputHash 'hash-a'
                $triad.allowed | Should -BeFalse
                $triad.reason | Should -Be 'assess-gate-mismatch'
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'pre-commit warns but allows after post-affirmation working-tree drift' {
        InModuleScope Metra {
            function Set-GateTestArtifacts {
                param([string]$StateRoot, [string]$SlotKey, [string]$AssessHash, [string]$GateHash = $null)
                $slot = Join-Path $StateRoot $SlotKey
                New-Item -ItemType Directory -Path $slot -Force | Out-Null
                $report = [PSCustomObject]@{
                    schemaVersion = 1; mode = 'diff'
                    provenance = [PSCustomObject]@{ project = $SlotKey; inputHash = $AssessHash }
                    findings = @()
                }
                ($report | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath (Join-Path $slot 'latest.json') -Encoding UTF8
                if ($null -ne $GateHash) {
                    $gate = [ordered]@{ schemaVersion = 1; project = $SlotKey; inputHash = $GateHash; affirmedAtUtc = '2026-08-31T00:00:00Z' }
                    ($gate | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath (Join-Path $slot 'inspect-gate.json') -Encoding UTF8
                }
            }
            $stateRoot = Join-Path $env:TEMP ("metra-pre-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Set-GateTestArtifacts -StateRoot $stateRoot -SlotKey 'Metra' -AssessHash 'hash-a' -GateHash 'hash-a'
            Mock Resolve-MetraInspectProjectContext {
                [PSCustomObject]@{ Ok = $true; Project = 'Metra'; Root = (Get-MetraRoot); Error = $null }
            }
            Mock Get-MetraInspectCurrentDiffInput {
                [PSCustomObject]@{ project = 'Metra'; root = (Get-MetraRoot); inputHash = 'hash-b'; empty = $false }
            }
            try {
                # Pass a non-git RepoRoot so the test exercises the legacy inspect-gate drift path
                # regardless of whether the checkout is on a bite/* work branch.
                $result = Invoke-MetraInspectPreCommitHook -Name 'Metra' -RepoRoot $stateRoot
                $result.ok | Should -BeTrue
                $result.liveDrift | Should -BeTrue
                $result.reason | Should -Be 'live-drift'
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'prepare-code does not reuse completed session when live hash drifted' {
        InModuleScope Metra {
            Mock Resolve-MetraInspectProjectContext {
                [PSCustomObject]@{ Ok = $true; Project = 'Metra'; Root = (Get-MetraRoot); Error = $null }
            }
            Mock Get-MetraInspectReviewLoopState {
                [PSCustomObject]@{
                    active = $false; TerminationReason = 'Goal achieved'
                    CriticalCount = 0; HighCount = 0; MediumCount = 0; LowCount = 0
                }
            }
            Mock Get-MetraInspectCurrentDiffInput {
                [PSCustomObject]@{ project = 'Metra'; root = (Get-MetraRoot); inputHash = 'hash-b'; empty = $false }
            }
            Mock Get-MetraInspectSlotDiffAssess {
                [PSCustomObject]@{ slotKey = 'Metra'; inputHash = 'hash-a'; latestReportPath = 'x' }
            }
            Mock Invoke-MetraInspectReviewLoop {
                [PSCustomObject]@{
                    active = $false; TerminationReason = 'Goal achieved'
                    CriticalCount = 0; HighCount = 0; MediumCount = 2; LowCount = 1
                }
            }
            Mock Invoke-MetraInspectAutoPack {
                [PSCustomObject]@{ ok = $true; packPath = 'C:\pack.md' }
            }

            $result = Invoke-MetraInspectPrepareCode -Name 'Metra'
            [bool](Get-MetraProp -Object $result -Name 'reusedSession' -Default $false) | Should -Be $false
            $result.project | Should -Be 'Metra'
            [bool](Get-MetraProp -Object $result -Name 'readyForReview' -Default $false) | Should -Be $true
            [bool](Get-MetraProp -Object $result -Name 'readyForBing' -Default $false) | Should -Be $true
        }
    }

    It 'gate affirm records assessed hash when live hash differs' {
        InModuleScope Metra {
            function Set-GateTestArtifacts {
                param([string]$StateRoot, [string]$SlotKey, [string]$AssessHash, [string]$GateHash = $null)
                $slot = Join-Path $StateRoot $SlotKey
                New-Item -ItemType Directory -Path $slot -Force | Out-Null
                $report = [PSCustomObject]@{
                    schemaVersion = 1; mode = 'diff'
                    provenance = [PSCustomObject]@{ project = $SlotKey; inputHash = $AssessHash }
                    findings = @()
                }
                ($report | ConvertTo-Json -Depth 6) | Set-Content -LiteralPath (Join-Path $slot 'latest.json') -Encoding UTF8
            }
            $stateRoot = Join-Path $env:TEMP ("metra-aff-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Set-GateTestArtifacts -StateRoot $stateRoot -SlotKey 'Metra' -AssessHash 'hash-a'
            Mock Resolve-MetraInspectProjectContext {
                [PSCustomObject]@{ Ok = $true; Project = 'Metra'; Root = (Get-MetraRoot); Error = $null }
            }
            Mock Get-MetraInspectCurrentDiffInput {
                [PSCustomObject]@{ project = 'Metra'; root = (Get-MetraRoot); inputHash = 'hash-b'; empty = $false }
            }
            try {
                Initialize-MetraTestReviewContract -SlotKey 'Metra'
                $result = Set-MetraInspectGateAffirm -Name 'Metra' -Confirm:$false
                $result.ok | Should -BeTrue
                $result.inputHash | Should -Be 'hash-a'
                $gate = Get-Content -LiteralPath (Join-Path $stateRoot 'Metra\inspect-gate.json') -Raw | ConvertFrom-Json
                [string]$gate.inputHash | Should -Be 'hash-a'

                # A review marked as not counting blocks the affirm for its own hash, and says why.
                $metaPath = (Get-MetraInspectExternalReviewPaths -SlotKey 'Metra').MetaPath
                $marked = @{ contentHash = 'hash-a'; verdict = 'not-counted'; reviewDepth = 'L1'; countsForGate = $false; notCountedReason = 'Cases skipped.' }
                $marked | ConvertTo-Json | Set-Content -LiteralPath $metaPath -Encoding UTF8
                { Set-MetraInspectGateAffirm -Name 'Metra' -Confirm:$false } | Should -Throw -ExpectedMessage '*does not count for the gate*Cases skipped*'
                $status = Show-MetraInspectExternalReviewStatus -Name 'Metra'
                $status.countsForGate | Should -BeFalse
                $status.stateDetail | Should -Match 'Cases skipped'
                New-MetraInspectReviewStateForPack -SlotKey 'Metra' -ContentHash 'hash-c' -PriorContentHash 'hash-a' | Should -Not -Match 'priorReviewDepth: L1'
                $marked.contentHash = 'hash-old'
                $marked | ConvertTo-Json | Set-Content -LiteralPath $metaPath -Encoding UTF8
                (Set-MetraInspectGateAffirm -Name 'Metra' -Confirm:$false).ok | Should -BeTrue
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'Inspect external reviewer retrieval gate' {
    It 'allows review when direct current files are readable with matching contentHash' {
        $four = @('handoff.md', 'review-manifest.md', 'review-state.md', 'pack-diff.md')
        $readable = @(
            foreach ($n in $four) {
                [PSCustomObject]@{ Name = $n; ContentHash = 'hash-current-1'; Product = 'ColleagueDataMover'; Source = 'direct' }
            }
        )
        InModuleScope Metra -Parameters @{ Four = $four; Readable = $readable } {
            $obs = [PSCustomObject]@{
                FolderFound            = $true
                Product                = 'ColleagueDataMover'
                ResolvedArtifactNames  = $Four
                GenerationContentHash  = 'hash-current-1'
                ContentReaderAvailable = $true
                MetadataOnly           = $false
                ReadableArtifacts      = $Readable
            }
            $gate = Test-MetraInspectReviewerRetrievalGate -ExpectedProduct 'ColleagueDataMover' -ExpectedContentHash 'hash-current-1' -Observation $obs
            $gate.Allowed | Should -BeTrue
            $gate.ReasonCode | Should -BeNullOrEmpty
            $gate.CurrentGenerationResolved | Should -BeTrue
            $gate.ContentReadable | Should -BeTrue
            $gate.EvidenceInspectedEligible | Should -BeTrue
        }
    }

    It 'requires fallback when generation is resolved but content reader is unavailable' {
        $four = @('handoff.md', 'review-manifest.md', 'review-state.md', 'pack-diff.md')
        InModuleScope Metra -Parameters @{ Four = $four } {
            $obs = [PSCustomObject]@{
                FolderFound            = $true
                Product                = 'ColleagueDataMover'
                ResolvedArtifactNames  = $Four
                GenerationContentHash  = 'hash-current-1'
                ContentReaderAvailable = $false
                MetadataOnly           = $false
                ReadableArtifacts      = @()
            }
            $gate = Test-MetraInspectReviewerRetrievalGate -ExpectedProduct 'ColleagueDataMover' -ExpectedContentHash 'hash-current-1' -Observation $obs
            $gate.Allowed | Should -BeFalse
            $gate.ReasonCode | Should -Be 'content-reader-unavailable'
            $gate.CurrentGenerationResolved | Should -BeTrue
            $gate.ContentReadable | Should -BeFalse
            $gate.Detail | Should -Match 'fallback|content reader unavailable'
        }
    }

    It 'blocks stale indexed readable bodies that disagree with current DriveItem generation' {
        $four = @('handoff.md', 'review-manifest.md', 'review-state.md', 'pack-diff.md')
        $readable = @(
            foreach ($n in $four) {
                [PSCustomObject]@{ Name = $n; ContentHash = 'hash-old-9'; Product = 'ColleagueDataMover'; Source = 'indexed' }
            }
        )
        InModuleScope Metra -Parameters @{ Four = $four; Readable = $readable } {
            $obs = [PSCustomObject]@{
                FolderFound            = $true
                Product                = 'ColleagueDataMover'
                ResolvedArtifactNames  = $Four
                GenerationContentHash  = 'hash-current-1'
                ContentReaderAvailable = $true
                MetadataOnly           = $false
                ReadableArtifacts      = $Readable
            }
            $gate = Test-MetraInspectReviewerRetrievalGate -ExpectedProduct 'ColleagueDataMover' -ExpectedContentHash 'hash-current-1' -Observation $obs
            $gate.Allowed | Should -BeFalse
            $gate.ReasonCode | Should -Be 'stale-index-only'
            $gate.CurrentGenerationResolved | Should -BeTrue
            $gate.ContentReadable | Should -BeFalse
        }
    }

    It 'blocks when the four readable artifacts do not share contentHash' {
        $four = @('handoff.md', 'review-manifest.md', 'review-state.md', 'pack-diff.md')
        $mixed = @(
            [PSCustomObject]@{ Name = 'handoff.md'; ContentHash = 'hash-a'; Product = 'ColleagueDataMover'; Source = 'direct' }
            [PSCustomObject]@{ Name = 'review-manifest.md'; ContentHash = 'hash-a'; Product = 'ColleagueDataMover'; Source = 'direct' }
            [PSCustomObject]@{ Name = 'review-state.md'; ContentHash = 'hash-b'; Product = 'ColleagueDataMover'; Source = 'direct' }
            [PSCustomObject]@{ Name = 'pack-diff.md'; ContentHash = 'hash-a'; Product = 'ColleagueDataMover'; Source = 'direct' }
        )
        InModuleScope Metra -Parameters @{ Four = $four; Mixed = $mixed } {
            $obs = [PSCustomObject]@{
                FolderFound            = $true
                Product                = 'ColleagueDataMover'
                ResolvedArtifactNames  = $Four
                GenerationContentHash  = 'hash-a'
                ContentReaderAvailable = $true
                MetadataOnly           = $false
                ReadableArtifacts      = $Mixed
            }
            $gate = Test-MetraInspectReviewerRetrievalGate -ExpectedProduct 'ColleagueDataMover' -ExpectedContentHash 'hash-a' -Observation $obs
            $gate.Allowed | Should -BeFalse
            $gate.ReasonCode | Should -Be 'generation-mismatch'
            $gate.Detail | Should -Match 'review-state\.md'
        }
    }

    It 'allows review when readable fallback matches current contentHash' {
        $four = @('handoff.md', 'review-manifest.md', 'review-state.md', 'pack-diff.md')
        $readable = @(
            foreach ($n in $four) {
                [PSCustomObject]@{ Name = $n; ContentHash = 'hash-current-1'; Product = 'ColleagueDataMover'; Source = 'grounded' }
            }
        )
        InModuleScope Metra -Parameters @{ Four = $four; Readable = $readable } {
            $obs = [PSCustomObject]@{
                FolderFound            = $true
                Product                = 'ColleagueDataMover'
                ResolvedArtifactNames  = $Four
                GenerationContentHash  = 'hash-current-1'
                ContentReaderAvailable = $true
                MetadataOnly           = $false
                ReadableArtifacts      = $Readable
            }
            $gate = Test-MetraInspectReviewerRetrievalGate -ExpectedProduct 'ColleagueDataMover' -ExpectedContentHash 'hash-current-1' -Observation $obs
            $gate.Allowed | Should -BeTrue
            $gate.ReasonCode | Should -BeNullOrEmpty
            $gate.CurrentGenerationResolved | Should -BeTrue
            $gate.ContentReadable | Should -BeTrue
        }
    }

    It 'rejects same-named files from another product Share folder' {
        $four = @('handoff.md', 'review-manifest.md', 'review-state.md', 'pack-diff.md')
        $readable = @(
            foreach ($n in $four) {
                [PSCustomObject]@{ Name = $n; ContentHash = 'hash-current-1'; Product = 'OtherProduct'; Source = 'direct' }
            }
        )
        InModuleScope Metra -Parameters @{ Four = $four; Readable = $readable } {
            $obs = [PSCustomObject]@{
                FolderFound            = $true
                Product                = 'OtherProduct'
                ResolvedArtifactNames  = $Four
                GenerationContentHash  = 'hash-current-1'
                ContentReaderAvailable = $true
                MetadataOnly           = $false
                ReadableArtifacts      = $Readable
            }
            $gate = Test-MetraInspectReviewerRetrievalGate -ExpectedProduct 'ColleagueDataMover' -ExpectedContentHash 'hash-current-1' -Observation $obs
            $gate.Allowed | Should -BeFalse
            $gate.ReasonCode | Should -Be 'folder-not-found'
            $gate.CurrentGenerationResolved | Should -BeFalse
        }
    }

    It 'treats metadata-only retrieval as not evidenceInspected and blocks review' {
        $four = @('handoff.md', 'review-manifest.md', 'review-state.md', 'pack-diff.md')
        InModuleScope Metra -Parameters @{ Four = $four } {
            $obs = [PSCustomObject]@{
                FolderFound            = $true
                Product                = 'ColleagueDataMover'
                ResolvedArtifactNames  = $Four
                GenerationContentHash  = 'hash-current-1'
                ContentReaderAvailable = $false
                MetadataOnly           = $true
                ReadableArtifacts      = @()
            }
            $gate = Test-MetraInspectReviewerRetrievalGate -ExpectedProduct 'ColleagueDataMover' -ExpectedContentHash 'hash-current-1' -Observation $obs
            $gate.Allowed | Should -BeFalse
            $gate.ReasonCode | Should -Be 'content-reader-unavailable'
            $gate.CurrentGenerationResolved | Should -BeTrue
            $gate.ContentReadable | Should -BeFalse
            $gate.EvidenceInspectedEligible | Should -BeFalse
            $gate.Detail | Should -Match 'evidenceInspected'
        }
    }

    It 'surfaces ReasonCode for the retrieval stage that failed' {
        InModuleScope Metra {
            $missing = [PSCustomObject]@{
                FolderFound            = $true
                Product                = 'ColleagueDataMover'
                ResolvedArtifactNames  = @('handoff.md', 'review-manifest.md')
                GenerationContentHash  = 'hash-current-1'
                ContentReaderAvailable = $true
                MetadataOnly           = $false
                ReadableArtifacts      = @()
            }
            $gateMissing = Test-MetraInspectReviewerRetrievalGate -ExpectedProduct 'ColleagueDataMover' -ExpectedContentHash 'hash-current-1' -Observation $missing
            $gateMissing.Allowed | Should -BeFalse
            $gateMissing.ReasonCode | Should -Be 'artifact-missing'
            $gateMissing.Detail | Should -Match 'pack-diff\.md'

            $noFolder = [PSCustomObject]@{
                FolderFound            = $false
                Product                = ''
                ResolvedArtifactNames  = @()
                GenerationContentHash  = ''
                ContentReaderAvailable = $false
                MetadataOnly           = $false
                ReadableArtifacts      = @()
            }
            $gateFolder = Test-MetraInspectReviewerRetrievalGate -ExpectedProduct 'ColleagueDataMover' -ExpectedContentHash 'hash-current-1' -Observation $noFolder
            $gateFolder.ReasonCode | Should -Be 'folder-not-found'
        }
    }
}

Describe 'Inspect review pack (no Share copy) and external review' {
    It 'writes the contract set to the local slot only, never Share, and skips plan/agents' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-share-m-" + [guid]::NewGuid().ToString('n'))
            $shareRoot = Join-Path $env:TEMP ("metra-share-s-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path (Join-Path $shareRoot 'Share') -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Get-MetraShareRoot { $shareRoot }
            Mock Get-MetraInspectDiffContentHash { 'hash-exact-1' }
            $slot = "ShareM_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            $packText = "# pack body`ncontentHash: hash-exact-1`n"
            try {
                $diff = Write-MetraInspectPackArtifact -PackText $packText -SlotKey $slot -Mode 'diff' -NoClipboard -ContentHash 'hash-exact-1' -Confirm:$false
                Test-Path -LiteralPath (Join-Path $shareRoot "Share\$slot") | Should -BeFalse
                @(Get-ChildItem -LiteralPath $shareRoot -Recurse -File).Count | Should -Be 0
                Should -Invoke Get-MetraShareRoot -Times 0
                $diff.PSObject.Properties.Name | Should -Not -Contain 'SharePack'

                $localHandoff = Join-Path $stateRoot "$slot\handoff.md"
                $handoffText = [System.IO.File]::ReadAllText($localHandoff, (Get-MetraUtf8NoBomEncoding))
                $slotEscaped = [regex]::Escape($slot)
                $handoffText | Should -Match $slotEscaped
                $handoffText | Should -Match 'contentHash: hash-exact-1'
                $handoffText | Should -Match ([regex]::Escape("## $slot External Review"))
                $handoffText | Should -Match 'Preferred return: reply in chat'
                $handoffText | Should -Match '-Clipboard'
                $handoffText | Should -Match 'Do not modify pack-diff\.md, handoff\.md, review-manifest\.md, or review-state\.md'
                $handoffText | Should -Match 'inspect review import'
                $handoffText | Should -Match 'inspect gate affirm'
                $handoffText | Should -Match 'Open order: handoff\.md'
                $handoffText | Should -Match 'evidenceInspected identifies evidence whose substantive contents'
                $handoffText | Should -Match 'reviewDepth:'
                $handoffText | Should -Match 'Retrieval contract checklist'
                $handoffText | Should -Match 'Expected contentHash: hash-exact-1'
                $handoffText | Should -Match 'artifact-missing \| generation-mismatch \| content-reader-unavailable'
                $handoffText | Should -Match 'local Metra inspect slot'
                $handoffText | Should -Match '\[ \] all contentHashes equal expected contentHash'
                # No Share / SharePoint / OneDrive retrieval instructions remain.
                $handoffText | Should -Not -Match '(?m)^ShareRoot:'
                $handoffText | Should -Not -Match 'Documents/Metra/Share'
                $handoffText | Should -Not -Match 'SharePoint|OneDrive|DriveItem'
                $handoffText | Should -Not -Match 'Share generation|Share copy|Share/<Project>'
                $names = @(Get-MetraInspectReviewArtifactNames)
                $names.Count | Should -Be 4
                $names[0] | Should -Be 'handoff.md'
                foreach ($n in $names) {
                    $handoffText | Should -Match ([regex]::Escape($n))
                }

                $localManifest = Join-Path $stateRoot "$slot\review-manifest.md"
                $localState = Join-Path $stateRoot "$slot\review-state.md"
                Test-Path -LiteralPath $localManifest | Should -BeTrue
                Test-Path -LiteralPath $localState | Should -BeTrue
                $manifestText = [System.IO.File]::ReadAllText($localManifest, (Get-MetraUtf8NoBomEncoding))
                $manifestText | Should -Match 'contentHash: hash-exact-1'
                $manifestText | Should -Match 'Intended depth: L1'
                $manifestText | Should -Match 'Evidence map'
                Test-Path -LiteralPath ([string]$diff.LocalHandoff) | Should -BeTrue
                Test-Path -LiteralPath ([string]$diff.LocalManifest) | Should -BeTrue
                Test-Path -LiteralPath ([string]$diff.LocalReviewState) | Should -BeTrue
                [System.IO.Path]::GetFileName([string]$diff.LocalHandoff) | Should -Be 'handoff.md'
                [System.IO.Path]::GetFileName([string]$diff.LocalManifest) | Should -Be 'review-manifest.md'
                [System.IO.Path]::GetFileName([string]$diff.LocalReviewState) | Should -Be 'review-state.md'

                $planSlot = "ShareP_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
                Write-MetraInspectPackArtifact -PackText '# plan only' -SlotKey $planSlot -Mode 'plan' -NoClipboard -Confirm:$false
                Test-Path -LiteralPath (Join-Path $shareRoot "Share\$planSlot\pack-diff.md") | Should -BeFalse

                $agentsSlot = "ShareA_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
                Write-MetraInspectPackArtifact -PackText '# agents only' -SlotKey $agentsSlot -Mode 'agents' -NoClipboard -Confirm:$false
                Test-Path -LiteralPath (Join-Path $shareRoot "Share\$agentsSlot\pack-diff.md") | Should -BeFalse
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $shareRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'leaves files already in an old Share project folder untouched on a new pack' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-share-rev-" + [guid]::NewGuid().ToString('n'))
            $shareRoot = Join-Path $env:TEMP ("metra-share-rev-s-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Get-MetraShareRoot { $shareRoot }
            Mock Get-MetraInspectDiffContentHash { 'hash-new-gen-1' }
            $slot = "ShareRev_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            $shareDir = Join-Path $shareRoot "Share\$slot"
            New-Item -ItemType Directory -Path $shareDir -Force | Out-Null
            $oldReview = "## $slot External Review`ncontentHash: hash-old-gen-9`nverdict: approve`n"
            Write-MetraAtomicUtf8Text -Path (Join-Path $shareDir 'review.md') -Text $oldReview
            Write-MetraAtomicUtf8Text -Path (Join-Path $shareDir 'pack-diff.md') -Text "# old pack`ncontentHash: hash-old-gen-9`n"
            try {
                $null = Write-MetraInspectPackArtifact -PackText "# pack`ncontentHash: hash-new-gen-1`n" -SlotKey $slot -Mode 'diff' -NoClipboard -ContentHash 'hash-new-gen-1' -Confirm:$false
                ([System.IO.File]::ReadAllText((Join-Path $shareDir 'review.md'))) | Should -Match 'hash-old-gen-9'
                ([System.IO.File]::ReadAllText((Join-Path $shareDir 'pack-diff.md'))) | Should -Match 'hash-old-gen-9'
                Test-Path -LiteralPath (Join-Path $shareDir 'review.prior.md') | Should -BeFalse
                Test-Path -LiteralPath (Join-Path $shareDir 'handoff.md') | Should -BeFalse
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $shareRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'imports matching review with full body and does not affirm gate; rejects stale hash' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-rev-" + [guid]::NewGuid().ToString('n'))
            $shareRoot = Join-Path $env:TEMP ("metra-rev-s-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path (Join-Path $shareRoot 'Share') -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Get-MetraShareRoot { $shareRoot }
            Mock Resolve-MetraInspectProjectContext {
                [PSCustomObject]@{ Ok = $true; Project = 'Metra'; Root = (Get-MetraRoot); Error = $null }
            }
            Mock Get-MetraInspectDiffContentHash { 'hash-review-1' }

            $slot = Join-Path $stateRoot 'Metra'
            New-Item -ItemType Directory -Path $slot -Force | Out-Null
            $reviewBody = @"
## Metra External Review

reviewer: Microsoft Copilot
reviewType: diff
project: Metra
contentHash: hash-review-1
verdict: approve

### Findings

#### Blocking
None.

#### Recommended
- Keep contentHash centralized.

#### Optional
None.

### Review
Ship it.
"@
            $reviewPath = Join-Path $env:TEMP ("metra-ext-rev-" + [guid]::NewGuid().ToString('n') + '.md')
            [System.IO.File]::WriteAllText($reviewPath, $reviewBody, (Get-MetraUtf8NoBomEncoding))
            try {
                Initialize-MetraTestReviewContract -SlotKey 'Metra'
                $imported = Import-MetraInspectExternalReview -Name 'Metra' -Path $reviewPath -Confirm:$false
                $imported.ok | Should -BeTrue
                $imported.verdict | Should -Be 'approve'
                $imported.gateAffirmed | Should -BeFalse
                Test-Path -LiteralPath (Join-Path $slot 'inspect-gate.json') | Should -BeFalse
                $bodyPath = Join-Path $slot 'external-review.body.md'
                Test-Path -LiteralPath $bodyPath | Should -BeTrue
                $storedBody = [System.IO.File]::ReadAllText($bodyPath, (Get-MetraUtf8NoBomEncoding))
                $storedBody | Should -Match 'Keep contentHash centralized'
                $storedBody | Should -Match 'Ship it'
                $storedBody.Length | Should -BeGreaterThan 100
                $status = Show-MetraInspectExternalReviewStatus -Name 'Metra'
                $status.state | Should -Be 'current'
                $status.bodyLength | Should -BeGreaterThan 0
                $status.stateDetail | Should -BeNullOrEmpty

                # A diagnostic-only pack retires the contract: the imported review reads stale
                # even though its hash still equals the current hash.
                $packPath = Get-MetraInspectPackPath -SlotKey 'Metra' -Mode 'diff'
                $null = Write-MetraInspectDiagnosticPack -PackText "# stale pack`n" -SlotKey 'Metra' -PackPath $packPath -NoClipboard
                $diagStatus = Show-MetraInspectExternalReviewStatus -Name 'Metra'
                $diagStatus.state | Should -Be 'stale'
                $diagStatus.stateDetail | Should -Be 'diagnostic pack, contract retired'
                $diagStatus.importedContentHash | Should -Be 'hash-review-1'

                Mock Get-MetraInspectDiffContentHash { 'hash-review-2' }
                { Import-MetraInspectExternalReview -Name 'Metra' -Path $reviewPath -Confirm:$false } |
                    Should -Throw '*stale or mismatched*'
                $staleStatus = Show-MetraInspectExternalReviewStatus -Name 'Metra'
                $staleStatus.state | Should -Be 'stale'
            }
            finally {
                Remove-Item -LiteralPath $reviewPath -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $shareRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'pack header contentHash comes from Get-MetraInspectDiffContentHash' {
        InModuleScope Metra {
            $text = Format-MetraInspectPackMarkdown -Mode 'diff' -Findings @() -PackBody 'x' -PackFileList @('a.ps1') `
                -ExternalOnly -Project 'Metra' -InspectedAtUtc '2026-01-01T00:00:00Z' -ContentHash 'central-hash-9'
            $text | Should -Match '(?m)^contentHash: central-hash-9\s*$'
        }
    }

    It 'imports external review from -Text into the local slot only, never Share review.md' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-rev-text-" + [guid]::NewGuid().ToString('n'))
            $shareRoot = Join-Path $env:TEMP ("metra-rev-text-s-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path (Join-Path $shareRoot 'Share') -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Get-MetraShareRoot { $shareRoot }
            Mock Resolve-MetraInspectProjectContext {
                [PSCustomObject]@{ Ok = $true; Project = 'Metra'; Root = (Get-MetraRoot); Error = $null }
            }
            Mock Get-MetraInspectDiffContentHash { 'hash-text-1' }
            New-Item -ItemType Directory -Path (Join-Path $stateRoot 'Metra') -Force | Out-Null
            $text = @"
## Metra External Review

reviewer: Microsoft Copilot
reviewType: diff
project: Metra
contentHash: hash-text-1
verdict: changes-requested

### Review
Paste path works.
"@
            try {
                Initialize-MetraTestReviewContract -SlotKey 'Metra'
                $imported = Import-MetraInspectExternalReview -Name 'Metra' -Text $text -Confirm:$false
                $imported.ok | Should -BeTrue
                $imported.verdict | Should -Be 'changes-requested'
                Test-Path -LiteralPath (Join-Path $stateRoot 'Metra\inspect-gate.json') | Should -BeFalse
                Test-Path -LiteralPath (Join-Path $shareRoot 'Share\Metra') | Should -BeFalse
                $imported.PSObject.Properties.Name | Should -Not -Contain 'shareReview'
                (Get-Content -LiteralPath (Join-Path $stateRoot 'Metra\external-review.body.md') -Raw) | Should -Match 'Paste path works'
                Should -Invoke Get-MetraShareRoot -Times 0

                # An old Share review.md is no longer a default import source.
                New-Item -ItemType Directory -Path (Join-Path $shareRoot 'Share\Metra') -Force | Out-Null
                Write-MetraAtomicUtf8Text -Path (Join-Path $shareRoot 'Share\Metra\review.md') -Text $text
                { Import-MetraInspectExternalReview -Name 'Metra' -Confirm:$false } |
                    Should -Throw -ExpectedMessage '*requires -Clipboard (preferred for chat paste), -Text, or -Path <review.md>.'
                $meta = Get-Content -LiteralPath (Join-Path $stateRoot 'Metra\external-review.json') -Raw | ConvertFrom-Json
                [string]$meta.sourcePath | Should -Be '(text)'
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $shareRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'external review CRLF normalization keeps letter r/rn and only collapses newlines' {
        InModuleScope Metra {
            $crlf = ([string][char]13) + ([string][char]10)
            $body = @(
                '## Metra External Review'
                ''
                'reviewer: Microsoft Copilot'
                'reviewType: diff'
                'project: Metra'
                'contentHash: hash-crlf-1'
                'verdict: approve'
                ''
                '### Review'
                'Keep words like review and return and rn intact across CRLF lines.'
            ) -join $crlf
            $body.Contains([char]13) | Should -BeTrue
            $parsed = ConvertFrom-MetraInspectExternalReviewMarkdown -Text $body
            $parsed.ContentHash | Should -Be 'hash-crlf-1'
            $parsed.Verdict | Should -Be 'approve'
            $parsed.Body | Should -Match 'Keep words like review and return and rn intact'
            $parsed.Body.Contains([char]13) | Should -BeFalse
            ($parsed.Body -split "`n").Count | Should -BeGreaterThan 5
        }
    }

    It 'reviewer fixed prose becomes claimed-fixed never verified-fixed' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-rev-cf-" + [guid]::NewGuid().ToString('n'))
            $shareRoot = Join-Path $env:TEMP ("metra-rev-cf-s-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path (Join-Path $shareRoot 'Share') -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Get-MetraShareRoot { $shareRoot }
            Mock Resolve-MetraInspectProjectContext {
                [PSCustomObject]@{ Ok = $true; Project = 'Metra'; Root = (Get-MetraRoot); Error = $null }
            }
            Mock Get-MetraInspectDiffContentHash { 'hash-claimed-1' }
            $slot = Join-Path $stateRoot 'Metra'
            New-Item -ItemType Directory -Path $slot -Force | Out-Null
            $seed = Format-MetraInspectReviewState -Product 'Metra' -PriorContentHash 'hash-old' `
                -CurrentContentHash 'hash-claimed-1' -PriorReviewDepth 'L1' -Findings @(
                [ordered]@{ id = 'B1'; severity = 'blocker'; status = 'open'; evidence = 'a.ps1'; rationale = 'prior' }
            )
            Write-MetraAtomicUtf8Text -Path (Join-Path $slot 'review-state.md') -Text $seed
            $text = @"
## Metra External Review

reviewer: Microsoft Copilot
reviewType: diff
project: Metra
contentHash: hash-claimed-1
verdict: changes-requested
reviewDepth: L1
evidenceInspected:
  - a.ps1

### Blocking findings
B1 was fixed in the latest pack.

### Verified
None.
"@
            try {
                Initialize-MetraTestReviewContract -SlotKey 'Metra'
                $imported = Import-MetraInspectExternalReview -Name 'Metra' -Text $text -Confirm:$false
                $imported.ok | Should -BeTrue
                $stateText = [System.IO.File]::ReadAllText((Join-Path $slot 'review-state.md'), (Get-MetraUtf8NoBomEncoding))
                $stateText | Should -Match '(?m)^\s+status:\s*claimed-fixed\s*$'
                $stateText | Should -Not -Match '(?m)^\s+status:\s*verified-fixed\s*$'
                $stateText | Should -Match 'not verified-fixed'
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $shareRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'B10 fixed prose does not mark B1 claimed-fixed' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-rev-b10-" + [guid]::NewGuid().ToString('n'))
            $shareRoot = Join-Path $env:TEMP ("metra-rev-b10-s-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path (Join-Path $shareRoot 'Share') -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Get-MetraShareRoot { $shareRoot }
            Mock Resolve-MetraInspectProjectContext {
                [PSCustomObject]@{ Ok = $true; Project = 'Metra'; Root = (Get-MetraRoot); Error = $null }
            }
            Mock Get-MetraInspectDiffContentHash { 'hash-b10-1' }
            $slot = Join-Path $stateRoot 'Metra'
            New-Item -ItemType Directory -Path $slot -Force | Out-Null
            $seed = Format-MetraInspectReviewState -Product 'Metra' -PriorContentHash 'hash-old' `
                -CurrentContentHash 'hash-b10-1' -PriorReviewDepth 'L1' -Findings @(
                [ordered]@{ id = 'B1'; severity = 'blocker'; status = 'open'; evidence = 'a.ps1'; rationale = 'prior' }
                [ordered]@{ id = 'B10'; severity = 'blocker'; status = 'open'; evidence = 'b.ps1'; rationale = 'prior' }
            )
            Write-MetraAtomicUtf8Text -Path (Join-Path $slot 'review-state.md') -Text $seed
            $text = @"
## Metra External Review

contentHash: hash-b10-1
verdict: changes-requested
reviewDepth: L1

### Blocking findings
B10 was fixed. B1 remains open.

### Verified
None.
"@
            try {
                Initialize-MetraTestReviewContract -SlotKey 'Metra'
                $imported = Import-MetraInspectExternalReview -Name 'Metra' -Text $text -Confirm:$false
                $imported.ok | Should -BeTrue
                $parsed = ConvertFrom-MetraInspectReviewStateMarkdown -Text ([System.IO.File]::ReadAllText((Join-Path $slot 'review-state.md'), (Get-MetraUtf8NoBomEncoding)))
                $b1 = @($parsed.Findings | Where-Object { $_.id -eq 'B1' })[0]
                $b10 = @($parsed.Findings | Where-Object { $_.id -eq 'B10' })[0]
                [string]$b1.status | Should -Be 'open'
                [string]$b10.status | Should -Be 'claimed-fixed'
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $shareRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'negated fixed prose leaves finding open' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-rev-nf-" + [guid]::NewGuid().ToString('n'))
            $shareRoot = Join-Path $env:TEMP ("metra-rev-nf-s-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path (Join-Path $shareRoot 'Share') -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Get-MetraShareRoot { $shareRoot }
            Mock Resolve-MetraInspectProjectContext {
                [PSCustomObject]@{ Ok = $true; Project = 'Metra'; Root = (Get-MetraRoot); Error = $null }
            }
            Mock Get-MetraInspectDiffContentHash { 'hash-notfixed-1' }
            $slot = Join-Path $stateRoot 'Metra'
            New-Item -ItemType Directory -Path $slot -Force | Out-Null
            $seed = Format-MetraInspectReviewState -Product 'Metra' -PriorContentHash 'hash-old' `
                -CurrentContentHash 'hash-notfixed-1' -PriorReviewDepth 'L1' -Findings @(
                [ordered]@{ id = 'B1'; severity = 'blocker'; status = 'open'; evidence = 'a.ps1'; rationale = 'prior' }
            )
            Write-MetraAtomicUtf8Text -Path (Join-Path $slot 'review-state.md') -Text $seed
            $text = @"
## Metra External Review

contentHash: hash-notfixed-1
verdict: changes-requested
reviewDepth: L1

### Blocking findings
B1 was not fixed yet.

### Verified
None.
"@
            try {
                Initialize-MetraTestReviewContract -SlotKey 'Metra'
                $imported = Import-MetraInspectExternalReview -Name 'Metra' -Text $text -Confirm:$false
                $imported.ok | Should -BeTrue
                $stateText = [System.IO.File]::ReadAllText((Join-Path $slot 'review-state.md'), (Get-MetraUtf8NoBomEncoding))
                $stateText | Should -Match '(?m)^\s*-\s*id:\s*B1\s*$'
                $stateText | Should -Match '(?m)^\s+status:\s*open\s*$'
                $stateText | Should -Not -Match '(?m)^\s+status:\s*claimed-fixed\s*$'
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $shareRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'L1 approve does not imply L2 or L3 package audit' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-rev-l1-" + [guid]::NewGuid().ToString('n'))
            $shareRoot = Join-Path $env:TEMP ("metra-rev-l1-s-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path (Join-Path $shareRoot 'Share') -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Get-MetraShareRoot { $shareRoot }
            Mock Resolve-MetraInspectProjectContext {
                [PSCustomObject]@{ Ok = $true; Project = 'Metra'; Root = (Get-MetraRoot); Error = $null }
            }
            Mock Get-MetraInspectDiffContentHash { 'hash-l1-1' }
            New-Item -ItemType Directory -Path (Join-Path $stateRoot 'Metra') -Force | Out-Null
            $text = @"
## Metra External Review

reviewer: Microsoft Copilot
reviewType: diff
project: Metra
contentHash: hash-l1-1
verdict: approve
reviewDepth: L1
evidenceInspected:
  - changed-file.ps1
suggestedNextAction: affirm gate

### Verified
V1 changed-file.ps1 delta looks correct for this L1 scope.

### Not verified
U1 callers outside delta not inspected (L1).
"@
            try {
                Initialize-MetraTestReviewContract -SlotKey 'Metra'
                $imported = Import-MetraInspectExternalReview -Name 'Metra' -Text $text -Confirm:$false
                $imported.ok | Should -BeTrue
                $imported.reviewDepth | Should -Be 'L1'
                $imported.evidenceInspected | Should -Contain 'changed-file.ps1'
                $meta = Get-Content -LiteralPath (Join-Path $stateRoot 'Metra\external-review.json') -Raw | ConvertFrom-Json
                [string]$meta.reviewDepth | Should -Be 'L1'
                @($meta.evidenceInspected) | Should -Contain 'changed-file.ps1'
                $stateText = [System.IO.File]::ReadAllText((Join-Path $stateRoot 'Metra\review-state.md'), (Get-MetraUtf8NoBomEncoding))
                $stateText | Should -Match '(?m)^priorReviewDepth:\s*L1\s*$'
                $stateText | Should -Not -Match '(?m)^priorReviewDepth:\s*L2\s*$'
                $stateText | Should -Not -Match '(?m)^priorReviewDepth:\s*L3\s*$'
                $stateText | Should -Match 'L1 approve never means L2/L3'
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $shareRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'contractual approve refuses empty Verified None and missing evidenceInspected' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-rev-b1-" + [guid]::NewGuid().ToString('n'))
            $shareRoot = Join-Path $env:TEMP ("metra-rev-b1-s-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path (Join-Path $shareRoot 'Share') -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Get-MetraShareRoot { $shareRoot }
            Mock Resolve-MetraInspectProjectContext {
                [PSCustomObject]@{ Ok = $true; Project = 'Metra'; Root = (Get-MetraRoot); Error = $null }
            }
            Mock Get-MetraInspectDiffContentHash { 'hash-b1-refuse' }
            New-Item -ItemType Directory -Path (Join-Path $stateRoot 'Metra') -Force | Out-Null
            $emptyVerified = @"
## Metra External Review
contentHash: hash-b1-refuse
verdict: approve
reviewDepth: L1
evidenceInspected:
  - a.ps1
### Verified
None.
"@
            $noEvidence = @"
## Metra External Review
contentHash: hash-b1-refuse
verdict: approve
reviewDepth: L1
### Verified
V1 looked at a.ps1.
"@
            try {
                { Import-MetraInspectExternalReview -Name 'Metra' -Text $emptyVerified -Confirm:$false } |
                    Should -Throw -ExceptionType ([System.Exception])
                { Import-MetraInspectExternalReview -Name 'Metra' -Text $noEvidence -Confirm:$false } |
                    Should -Throw -ExceptionType ([System.Exception])
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $shareRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'diff pack publish leaves prior pack when contract write fails after staging' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-pack-b2-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Get-MetraShareRoot { throw 'share unavailable for B2 test' }
            Mock Get-MetraInspectDiffContentHash { 'hash-b2-pack' }
            $slot = Join-Path $stateRoot 'Demo'
            New-Item -ItemType Directory -Path $slot -Force | Out-Null
            $packPath = Join-Path $slot 'pack-diff.md'
            Write-MetraAtomicUtf8Text -Path $packPath -Text "# prior pack`ncontentHash: old`n"
            Mock Format-MetraInspectShareHandoff { throw 'simulated contract failure' }
            try {
                { Write-MetraInspectPackArtifact -PackText "# new pack`ncontentHash: hash-b2-pack`n" -SlotKey 'Demo' -Mode diff -NoClipboard -ContentHash 'hash-b2-pack' -Confirm:$false } |
                    Should -Throw '*IncompleteContract*'
                (Test-Path -LiteralPath "$packPath.partial") | Should -BeFalse
                ([System.IO.File]::ReadAllText($packPath)) | Should -Match 'prior pack'
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'restores prior local four-artifact generation when pack promote fails (B1)' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-pack-b1-rb-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Get-MetraShareRoot { throw 'share unavailable for B1 rollback test' }
            Mock Get-MetraInspectDiffContentHash { 'hash-b1-rb' }
            $slot = Join-Path $stateRoot 'Demo'
            New-Item -ItemType Directory -Path $slot -Force | Out-Null
            $packPath = Join-Path $slot 'pack-diff.md'
            $handoffPath = Join-Path $slot 'handoff.md'
            $manifestPath = Join-Path $slot 'review-manifest.md'
            $statePath = Join-Path $slot 'review-state.md'
            Write-MetraAtomicUtf8Text -Path $packPath -Text "# prior pack`ncontentHash: old-pack`n"
            Write-MetraAtomicUtf8Text -Path $handoffPath -Text "# prior handoff`n"
            Write-MetraAtomicUtf8Text -Path $manifestPath -Text "# prior manifest`n"
            Write-MetraAtomicUtf8Text -Path $statePath -Text "# prior state`n"
            Mock Move-MetraInspectStagedPartial {
                param($PartialPath, $FinalPath)
                if ([string]$FinalPath -like '*pack-diff.md') {
                    throw 'injected pack promote failure'
                }
                Move-Item -LiteralPath $PartialPath -Destination $FinalPath -Force
            }
            try {
                { Write-MetraInspectPackArtifact -PackText "# new pack`ncontentHash: hash-b1-rb`n" -SlotKey 'Demo' -Mode diff -NoClipboard -ContentHash 'hash-b1-rb' -Confirm:$false } |
                    Should -Throw '*IncompleteContract*'
                ([System.IO.File]::ReadAllText($packPath)) | Should -Match 'prior pack'
                ([System.IO.File]::ReadAllText($handoffPath)) | Should -Match 'prior handoff'
                ([System.IO.File]::ReadAllText($manifestPath)) | Should -Match 'prior manifest'
                ([System.IO.File]::ReadAllText($statePath)) | Should -Match 'prior state'
                (Test-Path -LiteralPath "$packPath.partial") | Should -BeFalse
                (Test-Path -LiteralPath "$packPath.rollback") | Should -BeFalse
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'diff pack WhatIf on a stale pack with no hash says it retires the contract and writes the diagnostic pack' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-pack-whatif-diag-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            $slotName = "WhatIfDiag_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            try {
                Mock Get-MetraInspectPackShouldProcessMessage { 'diag-msg' } -ParameterFilter { $DiagnosticOnly }
                $r = Write-MetraInspectPackArtifact -PackText "# stale pack`n" -SlotKey $slotName -Mode diff -NoClipboard -Stale -WhatIf
                $r.Skipped | Should -BeTrue
                Should -Invoke Get-MetraInspectPackShouldProcessMessage -Times 1 -Exactly -ParameterFilter { $DiagnosticOnly }
                Test-Path -LiteralPath (Join-Path $stateRoot $slotName) | Should -BeFalse
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'pack ShouldProcess target is the diagnostic file for a diagnostic pack, else pack-diff.md' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-should-target-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            $packPath = Get-MetraInspectPackPath -SlotKey 'Demo' -Mode 'diff'
            $t = Get-MetraInspectPackShouldProcessTarget -SlotKey 'Demo' -PackPath $packPath -DiagnosticOnly
            $t | Should -Be (Get-MetraInspectDiagnosticPackPath -SlotKey 'Demo')
            [System.IO.Path]::GetFileName($t) | Should -Be 'pack-diff.diagnostic.md'
            Get-MetraInspectPackShouldProcessTarget -SlotKey 'Demo' -PackPath $packPath | Should -Be $packPath
        }
    }

    It 'a failed diagnostic write leaves the earlier review contract in place and throws' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-diag-fail-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Get-MetraInspectDiffContentHash { 'hash-diag-fail' }
            $slot = 'DiagFail'
            try {
                Initialize-MetraTestReviewContract -SlotKey $slot
                $c = Get-MetraInspectReviewContractPaths -SlotKey $slot
                $before = @{}
                foreach ($f in @($c.HandoffPath, $c.ManifestPath, $c.ReviewStatePath, $c.PackDiffPath)) {
                    $before[$f] = [System.IO.File]::ReadAllText($f)
                }
                Mock Write-MetraAtomicUtf8Text { throw 'disk full (injected)' } -ParameterFilter { $Path -like '*pack-diff.diagnostic.md' }
                $packPath = Get-MetraInspectPackPath -SlotKey $slot -Mode 'diff'
                { Write-MetraInspectDiagnosticPack -PackText "# stale`n" -SlotKey $slot -PackPath $packPath -NoClipboard } |
                    Should -Throw -ExpectedMessage '*Could not write the diagnostic pack*disk full (injected)*left unchanged*'
                foreach ($f in $before.Keys) {
                    Test-Path -LiteralPath $f -PathType Leaf | Should -BeTrue
                    [System.IO.File]::ReadAllText($f) | Should -Be $before[$f]
                }
                Test-Path -LiteralPath (Get-MetraInspectDiagnosticPackPath -SlotKey $slot) | Should -BeFalse
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'gate affirm refuses a diagnostic-only slot and an incomplete contract, with the import message' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-aff-contract-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Resolve-MetraInspectProjectContext { [PSCustomObject]@{ Ok = $true; Project = 'Metra'; Root = (Get-MetraRoot); Error = $null } }
            Mock Get-MetraInspectDiffContentHash { 'hash-aff-1' }
            Mock Get-MetraInspectCurrentDiffInput { [PSCustomObject]@{ project = 'Metra'; root = (Get-MetraRoot); inputHash = 'hash-aff-1'; empty = $false } }
            Mock Get-MetraInspectSlotDiffAssess { [PSCustomObject]@{ latestReportPath = 'latest.json' } }
            try {
                Initialize-MetraTestReviewContract -SlotKey 'Metra'
                $c = Get-MetraInspectReviewContractPaths -SlotKey 'Metra'
                $gatePath = Get-MetraInspectGatePath -SlotKey 'Metra'

                Remove-Item -LiteralPath $c.ReviewStatePath -Force
                { Set-MetraInspectGateAffirm -Name 'Metra' -Confirm:$false } |
                    Should -Throw -ExpectedMessage '*Refusing to affirm the inspect gate for Metra: the review contract is incomplete (missing: review-state.md)*'
                Test-Path -LiteralPath $gatePath | Should -BeFalse

                Initialize-MetraTestReviewContract -SlotKey 'Metra'
                $packPath = Get-MetraInspectPackPath -SlotKey 'Metra' -Mode 'diff'
                $null = Write-MetraInspectDiagnosticPack -PackText "# stale`n" -SlotKey 'Metra' -PackPath $packPath -NoClipboard 6>$null
                { Set-MetraInspectGateAffirm -Name 'Metra' -Confirm:$false } |
                    Should -Throw -ExpectedMessage '*Refusing to affirm the inspect gate for Metra: its last pack was DIAGNOSTIC ONLY*'
                Test-Path -LiteralPath $gatePath | Should -BeFalse

                Remove-Item -LiteralPath (Get-MetraInspectDiagnosticPackPath -SlotKey 'Metra') -Force
                Initialize-MetraTestReviewContract -SlotKey 'Metra'
                (Set-MetraInspectGateAffirm -Name 'Metra' -Confirm:$false).ok | Should -BeTrue
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'diagnostic pack refuses a -PackPath outside the slot and deletes nothing' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-diag-path-" + [guid]::NewGuid().ToString('n'))
            $outside = Join-Path $env:TEMP ("metra-diag-outside-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $outside -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Get-MetraInspectDiffContentHash { 'hash-path-1' }
            try {
                Initialize-MetraTestReviewContract -SlotKey 'Metra'
                $victim = Join-Path $outside 'important.md'
                [System.IO.File]::WriteAllText($victim, 'keep me')
                { Write-MetraInspectDiagnosticPack -PackText "# stale`n" -SlotKey 'Metra' -PackPath $victim -NoClipboard } |
                    Should -Throw -ExpectedMessage "*is not the slot's pack-diff.md*Nothing was written or deleted*"
                [System.IO.File]::ReadAllText($victim) | Should -Be 'keep me'
                $c = Get-MetraInspectReviewContractPaths -SlotKey 'Metra'
                foreach ($f in @($c.HandoffPath, $c.ManifestPath, $c.ReviewStatePath, $c.PackDiffPath)) {
                    Test-Path -LiteralPath $f -PathType Leaf | Should -BeTrue
                }
                Test-Path -LiteralPath (Get-MetraInspectDiagnosticPackPath -SlotKey 'Metra') | Should -BeFalse
            }
            finally {
                Remove-Item -LiteralPath $stateRoot, $outside -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'a delete that fails partway leaves a half-retired contract that neither import nor gate affirm accepts' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-diag-partial-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Resolve-MetraInspectProjectContext { [PSCustomObject]@{ Ok = $true; Project = 'Metra'; Root = (Get-MetraRoot); Error = $null } }
            Mock Get-MetraInspectDiffContentHash { 'hash-half-1' }
            Mock Get-MetraInspectDiffAssessFreshness { [PSCustomObject]@{ Fresh = $true; Source = 'assess'; ContentHash = 'hash-half-1'; AssessHash = 'hash-half-1'; LiveHash = 'hash-half-1'; Detail = '' } }
            Mock Get-MetraInspectCurrentDiffInput { [PSCustomObject]@{ project = 'Metra'; root = (Get-MetraRoot); inputHash = 'hash-half-1'; empty = $false } }
            Mock Get-MetraInspectSlotDiffAssess { [PSCustomObject]@{ latestReportPath = 'latest.json' } }
            try {
                Initialize-MetraTestReviewContract -SlotKey 'Metra'
                $c = Get-MetraInspectReviewContractPaths -SlotKey 'Metra'
                # Fail the second contract delete (review-manifest.md): handoff.md is already gone.
                $counter = @{ n = 0 }
                $realRemove = Get-Command Remove-Item -CommandType Cmdlet
                Mock Remove-Item {
                    $p = [string]($LiteralPath | Select-Object -First 1)
                    if ($p -like '*\Metra\*' -and $p -notlike '*.tmp') {
                        $counter.n++
                        if ($counter.n -eq 2) { throw 'access denied (injected)' }
                    }
                    if ($LiteralPath) { & $realRemove -LiteralPath $LiteralPath -Force -Recurse:$Recurse -ErrorAction SilentlyContinue }
                    elseif ($Path) { & $realRemove -Path $Path -Force -Recurse:$Recurse -ErrorAction SilentlyContinue }
                }
                $packPath = Get-MetraInspectPackPath -SlotKey 'Metra' -Mode 'diff'
                { Write-MetraInspectDiagnosticPack -PackText "# stale`n" -SlotKey 'Metra' -PackPath $packPath -NoClipboard } |
                    Should -Throw -ExpectedMessage '*access denied (injected)*'
                Test-Path -LiteralPath (Get-MetraInspectDiagnosticPackPath -SlotKey 'Metra') -PathType Leaf | Should -BeTrue
                Test-Path -LiteralPath $c.HandoffPath | Should -BeFalse
                Test-Path -LiteralPath $c.ManifestPath | Should -BeTrue

                $text = "## Metra External Review`nreviewer: test`nreviewType: diff`nproject: Metra`ncontentHash: hash-half-1`nverdict: approve`n"
                { Import-MetraInspectExternalReview -Name 'Metra' -Text $text -Confirm:$false } |
                    Should -Throw -ExpectedMessage '*Refusing to import a review for Metra*'
                { Set-MetraInspectGateAffirm -Name 'Metra' -Confirm:$false } |
                    Should -Throw -ExpectedMessage '*Refusing to affirm the inspect gate for Metra*'
                Test-Path -LiteralPath (Get-MetraInspectGatePath -SlotKey 'Metra') | Should -BeFalse
                Test-Path -LiteralPath (Get-MetraInspectExternalReviewPaths -SlotKey 'Metra').MetaPath | Should -BeFalse

                # Even with the diagnostic file gone, the missing handoff still refuses both.
                & $realRemove -LiteralPath (Get-MetraInspectDiagnosticPackPath -SlotKey 'Metra') -Force
                { Import-MetraInspectExternalReview -Name 'Metra' -Text $text -Confirm:$false } |
                    Should -Throw -ExpectedMessage '*missing: handoff.md*'
                { Set-MetraInspectGateAffirm -Name 'Metra' -Confirm:$false } |
                    Should -Throw -ExpectedMessage '*missing: handoff.md*'
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'review import refuses an incomplete contract and names the missing files' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-import-partial-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Resolve-MetraInspectProjectContext { [PSCustomObject]@{ Ok = $true; Project = 'Metra'; Root = (Get-MetraRoot); Error = $null } }
            Mock Get-MetraInspectDiffContentHash { 'hash-partial-1' }
            Mock Get-MetraInspectDiffAssessFreshness { [PSCustomObject]@{ Fresh = $true; Source = 'assess'; ContentHash = 'hash-partial-1'; AssessHash = 'hash-partial-1'; LiveHash = 'hash-partial-1'; Detail = '' } }
            $text = "## Metra External Review`nreviewer: test`nreviewType: diff`nproject: Metra`ncontentHash: hash-partial-1`nverdict: changes-requested`n"
            try {
                Initialize-MetraTestReviewContract -SlotKey 'Metra'
                $c = Get-MetraInspectReviewContractPaths -SlotKey 'Metra'
                Remove-Item -LiteralPath $c.ManifestPath, $c.PackDiffPath -Force
                { Import-MetraInspectExternalReview -Name 'Metra' -Text $text -Confirm:$false } |
                    Should -Throw -ExpectedMessage '*review contract is incomplete (missing: review-manifest.md, pack-diff.md)*'
                Test-Path -LiteralPath (Get-MetraInspectExternalReviewPaths -SlotKey 'Metra').MetaPath | Should -BeFalse

                Initialize-MetraTestReviewContract -SlotKey 'Metra'
                (Import-MetraInspectExternalReview -Name 'Metra' -Text $text -Confirm:$false 6>$null).ok | Should -BeTrue
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'pack ShouldProcess text for a diagnostic pack names the retire and the diagnostic file' {
        InModuleScope Metra {
            $m = Get-MetraInspectPackShouldProcessMessage -Mode diff -DiagnosticOnly -NoClipboard
            $m | Should -Match '^Retire the review contract'
            $m | Should -Match 'DIAGNOSTIC ONLY pack-diff\.diagnostic\.md'
            $m | Should -Match 'not importable'
            (Get-MetraInspectPackShouldProcessMessage -Mode diff -DiagnosticOnly) | Should -Match 'copy it to clipboard$'
            $msg = Get-MetraInspectPackShouldProcessMessage -Mode diff -NoClipboard
            $msg | Should -Be 'Write inspect pack plus handoff/review-manifest/review-state'
            $msg | Should -Not -Match 'Share'
        }
    }

    It 'diff pack WhatIf does not create a missing slot directory (N1)' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-pack-whatif-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Get-MetraShareRoot { throw 'share unused under WhatIf' }
            $slotName = "WhatIfSlot_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            $slotPath = Join-Path $stateRoot $slotName
            try {
                Test-Path -LiteralPath $slotPath | Should -BeFalse
                $result = Write-MetraInspectPackArtifact -PackText "# whatif pack`n" -SlotKey $slotName -Mode diff -NoClipboard -ContentHash 'hash-whatif' -WhatIf
                $result.Skipped | Should -BeTrue
                Test-Path -LiteralPath $slotPath | Should -BeFalse
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'new-hash pack agrees on prior between manifest and review-state without Meta' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-prior-agree-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Get-MetraShareRoot { throw 'share unused for prior-agree test' }
            Mock Get-MetraInspectDiffContentHash { 'hash-h2' }
            $slot = Join-Path $stateRoot 'Demo'
            New-Item -ItemType Directory -Path $slot -Force | Out-Null
            $seed = Format-MetraInspectReviewState -Product 'Demo' -PriorContentHash '(none)' `
                -CurrentContentHash 'hash-h1' -PriorReviewDepth 'L1' -Findings @()
            Write-MetraAtomicUtf8Text -Path (Join-Path $slot 'review-state.md') -Text $seed
            try {
                $null = Write-MetraInspectPackArtifact -PackText "# pack`ncontentHash: hash-h2`n" -SlotKey 'Demo' -Mode diff -NoClipboard -ContentHash 'hash-h2' -Confirm:$false
                $manifest = [System.IO.File]::ReadAllText((Join-Path $slot 'review-manifest.md'))
                $state = ConvertFrom-MetraInspectReviewStateMarkdown -Text ([System.IO.File]::ReadAllText((Join-Path $slot 'review-state.md')))
                $manifest | Should -Match '(?m)^Prior reviewed commit / contentHash:\s*hash-h1\s*$'
                $state.PriorContentHash | Should -Be 'hash-h1'
                $state.CurrentContentHash | Should -Be 'hash-h2'
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'claimed-fixed requires tight affirmative prose not nothing/No/incorrectly' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-claim-tight-" + [guid]::NewGuid().ToString('n'))
            $shareRoot = Join-Path $env:TEMP ("metra-claim-tight-s-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path (Join-Path $shareRoot 'Share') -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Get-MetraShareRoot { $shareRoot }
            Mock Resolve-MetraInspectProjectContext {
                [PSCustomObject]@{ Ok = $true; Project = 'Metra'; Root = (Get-MetraRoot); Error = $null }
            }
            Mock Get-MetraInspectDiffContentHash { 'hash-claim-tight' }
            $slot = Join-Path $stateRoot 'Metra'
            New-Item -ItemType Directory -Path $slot -Force | Out-Null
            $seed = Format-MetraInspectReviewState -Product 'Metra' -PriorContentHash 'hash-old' `
                -CurrentContentHash 'hash-claim-tight' -Findings @(
                [ordered]@{ id = 'B1'; severity = 'blocker'; status = 'open'; evidence = ''; rationale = '' }
                [ordered]@{ id = 'B2'; severity = 'blocker'; status = 'open'; evidence = ''; rationale = '' }
                [ordered]@{ id = 'B3'; severity = 'blocker'; status = 'open'; evidence = ''; rationale = '' }
                [ordered]@{ id = 'B4'; severity = 'blocker'; status = 'open'; evidence = ''; rationale = '' }
            )
            Write-MetraAtomicUtf8Text -Path (Join-Path $slot 'review-state.md') -Text $seed
            $text = @"
## Metra External Review
contentHash: hash-claim-tight
verdict: changes-requested
reviewDepth: L1
### Blocking findings
B1: nothing was fixed
B2 was fixed? No.
B3 was incorrectly fixed
B4 was fixed in this pack
### Verified
None.
"@
            try {
                Initialize-MetraTestReviewContract -SlotKey 'Metra'
                $null = Import-MetraInspectExternalReview -Name 'Metra' -Text $text -Confirm:$false
                $parsed = ConvertFrom-MetraInspectReviewStateMarkdown -Text ([System.IO.File]::ReadAllText((Join-Path $slot 'review-state.md')))
                (@($parsed.Findings | Where-Object { $_.id -eq 'B1' })[0].status) | Should -Be 'open'
                (@($parsed.Findings | Where-Object { $_.id -eq 'B2' })[0].status) | Should -Be 'open'
                (@($parsed.Findings | Where-Object { $_.id -eq 'B3' })[0].status) | Should -Be 'open'
                (@($parsed.Findings | Where-Object { $_.id -eq 'B4' })[0].status) | Should -Be 'claimed-fixed'
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $shareRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'refuses external review import when secrets scrub Refuse fires' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-scrub-refuse-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Get-MetraShareRoot { throw 'share unused for scrub refuse' }
            Mock Resolve-MetraInspectProjectContext {
                [PSCustomObject]@{ Ok = $true; Project = 'Metra'; Root = (Get-MetraRoot); Error = $null }
            }
            Mock Get-MetraInspectDiffContentHash { 'hash-scrub-1' }
            Mock Invoke-MetraAskSecretsScrubText {
                [PSCustomObject]@{
                    Text               = ''
                    Refuse             = $true
                    Reason             = 'pem_private_key'
                    Notice             = 'blocked'
                    Matched            = $true
                    Kinds              = @('pem')
                    RedactedCharsRatio = 1.0
                }
            }
            New-Item -ItemType Directory -Path (Join-Path $stateRoot 'Metra') -Force | Out-Null
            $text = @"
## Metra External Review
contentHash: hash-scrub-1
verdict: changes-requested
reviewDepth: L1
### Blocking findings
B1 open
"@
            try {
                Initialize-MetraTestReviewContract -SlotKey 'Metra'
                { Import-MetraInspectExternalReview -Name 'Metra' -Text $text -Confirm:$false } |
                    Should -Throw '*refused by secrets scrub*'
                Test-Path -LiteralPath (Join-Path $stateRoot 'Metra\external-review.body.md') | Should -BeFalse
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'preserves rollbacks and restores priors when restore Copy fails mid-set' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-rb-preserve-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Get-MetraShareRoot { throw 'share unused for rollback preserve' }
            Mock Get-MetraInspectDiffContentHash { 'hash-rb-preserve' }
            $slot = Join-Path $stateRoot 'Demo'
            New-Item -ItemType Directory -Path $slot -Force | Out-Null
            $packPath = Join-Path $slot 'pack-diff.md'
            $handoffPath = Join-Path $slot 'handoff.md'
            $manifestPath = Join-Path $slot 'review-manifest.md'
            $statePath = Join-Path $slot 'review-state.md'
            Write-MetraAtomicUtf8Text -Path $packPath -Text "# prior pack`n"
            Write-MetraAtomicUtf8Text -Path $handoffPath -Text "# prior handoff`n"
            Write-MetraAtomicUtf8Text -Path $manifestPath -Text "# prior manifest`n"
            Write-MetraAtomicUtf8Text -Path $statePath -Text "# prior state`n"
            Mock Move-MetraInspectStagedPartial {
                param($PartialPath, $FinalPath)
                if ([string]$FinalPath -like '*pack-diff.md') {
                    throw 'injected pack promote failure'
                }
                Microsoft.PowerShell.Management\Move-Item -LiteralPath $PartialPath -Destination $FinalPath -Force
            }
            $script:restoreHits = 0
            Mock Copy-MetraInspectRollbackRestore {
                param($RollbackPath, $FinalPath)
                $script:restoreHits++
                if ($script:restoreHits -eq 2) {
                    throw 'injected restore failure'
                }
                Microsoft.PowerShell.Management\Copy-Item -LiteralPath $RollbackPath -Destination $FinalPath -Force
            }
            try {
                { Write-MetraInspectPackArtifact -PackText "# new pack`n" -SlotKey 'Demo' -Mode diff -NoClipboard -ContentHash 'hash-rb-preserve' -Confirm:$false } |
                    Should -Throw '*Preserved rollback*'
                (Test-Path -LiteralPath "$handoffPath.rollback") | Should -BeTrue
                (Test-Path -LiteralPath "$manifestPath.rollback") | Should -BeTrue
                (Test-Path -LiteralPath "$statePath.rollback") | Should -BeTrue
                (Test-Path -LiteralPath "$packPath.rollback") | Should -BeTrue
                # Successful Copy restores leave prior content; failed member still has recoverable .rollback.
                ([System.IO.File]::ReadAllText("$handoffPath.rollback")) | Should -Match 'prior handoff'
                ([System.IO.File]::ReadAllText($handoffPath)) | Should -Match 'prior handoff'
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'same-hash repack preserves claimed-fixed review-state dispositions' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-same-hash-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Get-MetraShareRoot { throw 'share unused for same-hash test' }
            Mock Get-MetraInspectDiffContentHash { 'hash-h1' }
            $slot = Join-Path $stateRoot 'Demo'
            New-Item -ItemType Directory -Path $slot -Force | Out-Null
            $seed = Format-MetraInspectReviewState -Product 'Demo' -PriorContentHash 'hash-old' `
                -CurrentContentHash 'hash-h1' -PriorReviewDepth 'L1' -Findings @(
                [ordered]@{ id = 'B1'; severity = 'blocker'; status = 'claimed-fixed'; evidence = 'import'; rationale = 'reviewer claimed fixed' }
            )
            Write-MetraAtomicUtf8Text -Path (Join-Path $slot 'review-state.md') -Text $seed
            # Prefer imported hash equal to current so the old bug would collapse prior==current.
            $meta = @{ schemaVersion = 1; project = 'Demo'; contentHash = 'hash-h1'; verdict = 'changes-requested'; reviewDepth = 'L1' } |
                ConvertTo-Json -Depth 4
            Write-MetraAtomicUtf8Text -Path (Join-Path $slot 'external-review.json') -Text ($meta + "`n")
            try {
                $null = Write-MetraInspectPackArtifact -PackText "# pack`ncontentHash: hash-h1`n" -SlotKey 'Demo' -Mode diff -NoClipboard -ContentHash 'hash-h1' -Confirm:$false
                $statePath = Join-Path $slot 'review-state.md'
                $parsed = ConvertFrom-MetraInspectReviewStateMarkdown -Text ([System.IO.File]::ReadAllText($statePath))
                $parsed.CurrentContentHash | Should -Be 'hash-h1'
                $parsed.PriorContentHash | Should -Be 'hash-old'
                $b1 = @($parsed.Findings | Where-Object { $_.id -eq 'B1' }) | Select-Object -First 1
                $b1 | Should -Not -BeNullOrEmpty
                $b1.status | Should -Be 'claimed-fixed'
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'strips CR LF and Unicode line separators from contract Product scalars' {
        InModuleScope Metra {
            $text = Format-MetraInspectReviewState -Product ("Metra`r`ninjected: bad") -PriorContentHash 'a' -CurrentContentHash 'b' -Findings @()
            $text | Should -Not -Match '(?m)^injected:'
            $text | Should -Match '(?m)^product: Metrainjected: bad\s*$'
            $nel = [string]([char]0x0085)
            $ls = [string]([char]0x2028)
            $ps = [string]([char]0x2029)
            $uni = Format-MetraInspectReviewState -Product ("Metra${nel}x${ls}y${ps}z") -PriorContentHash 'a' -CurrentContentHash 'b' -Findings @()
            $uni | Should -Match '(?m)^product: Metraxyz\s*$'
            $uni | Should -Not -Match ([regex]::Escape($nel))
        }
    }

    It 'parses display verdict aliases and evidenceInspected list' {
        InModuleScope Metra {
            $text = @"
## Metra External Review

contentHash: hash-alias-1
verdict: PASS
reviewDepth: L2
evidenceInspected:
  - scripts/private/Inspect.ps1
  - tests/Metra.Inspect.Tests.ps1
"@
            $parsed = ConvertFrom-MetraInspectExternalReviewMarkdown -Text $text
            $parsed.Verdict | Should -Be 'approve'
            $parsed.ReviewDepth | Should -Be 'L2'
            $parsed.EvidenceInspected | Should -Contain 'scripts/private/Inspect.ps1'
            $parsed.EvidenceInspected | Should -Contain 'tests/Metra.Inspect.Tests.ps1'
        }
    }

    It 'contractual approve without substantive Verified fails closed' {
        InModuleScope Metra {
            $text = @"
## Metra External Review

contentHash: hash-fail-approve-1
verdict: approve
reviewDepth: L1
evidenceInspected:
  - a.ps1

### Verified
None.
"@
            $parsed = ConvertFrom-MetraInspectExternalReviewMarkdown -Text $text
            Test-MetraInspectExternalReviewIsContractual -Parsed $parsed | Should -BeTrue
            Test-MetraInspectVerifiedSectionHasSubstantiveEvidence -Body $parsed.Body | Should -BeFalse
        }
    }

    It 'rejects contractual approve import without substantive Verified' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-rev-failap-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Resolve-MetraInspectProjectContext {
                [PSCustomObject]@{ Ok = $true; Project = 'Metra'; Root = (Get-MetraRoot); Error = $null }
            }
            Mock Get-MetraInspectDiffContentHash { 'hash-fail-approve-2' }
            New-Item -ItemType Directory -Path (Join-Path $stateRoot 'Metra') -Force | Out-Null
            $text = @"
## Metra External Review

contentHash: hash-fail-approve-2
verdict: approve
reviewDepth: L1
evidenceInspected:
  - a.ps1

### Verified
None.
"@
            try {
                Initialize-MetraTestReviewContract -SlotKey 'Metra'
                { Import-MetraInspectExternalReview -Name 'Metra' -Text $text -Confirm:$false } |
                    Should -Throw '*Contractual approve requires*'
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'does not publish pack-diff when contract write fails (B2)' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-share-b2-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Get-MetraInspectDiffContentHash { 'hash-b2-1' }
            Mock Get-MetraShareRoot { throw 'share unavailable' }
            Mock Format-MetraInspectShareHandoff { throw 'forced contract failure' }
            $slot = "ShareB2_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            try {
                { Write-MetraInspectPackArtifact -PackText "# pack`ncontentHash: hash-b2-1`n" -SlotKey $slot -Mode 'diff' -NoClipboard -ContentHash 'hash-b2-1' -Confirm:$false } |
                    Should -Throw '*IncompleteContract*'
                $packPath = Join-Path $stateRoot "$slot\pack-diff.md"
                $partial = "$packPath.partial"
                Test-Path -LiteralPath $packPath | Should -BeFalse
                Test-Path -LiteralPath $partial | Should -BeFalse
                Test-Path -LiteralPath (Join-Path $stateRoot "$slot\handoff.md") | Should -BeFalse
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'accepts bare Project External Review heading and plain evidence paths' {
        InModuleScope Metra {
            $text = @"
TicketTracker External Review

contentHash: hash-bare-1
verdict: changes-requested
reviewDepth: L1
evidenceInspected:

scripts/private/Inspect.ps1
tests/Metra.Inspect.Tests.ps1

suggestedNextAction: fix then repack
"@
            $parsed = ConvertFrom-MetraInspectExternalReviewMarkdown -Text $text -ExpectedProject 'TicketTracker'
            $parsed.Verdict | Should -Be 'changes-requested'
            $parsed.ReviewDepth | Should -Be 'L1'
            $parsed.Body | Should -Match '(?m)^##\s*TicketTracker External Review\s*$'
            $parsed.EvidenceInspected | Should -Contain 'scripts/private/Inspect.ps1'
            $parsed.EvidenceInspected | Should -Contain 'tests/Metra.Inspect.Tests.ps1'
        }
    }

    It 'accepts a leading-underscore project heading: <Heading>' -ForEach @(
        @{ Heading = '## _meta-keys External Review' }
        @{ Heading = '_meta-keys External Review' }
        @{ Heading = '**_meta-keys** External Review' }
        @{ Heading = '## *_meta-keys* External Review' }
        @{ Heading = '__meta-keys_ External Review' }
    ) {
        InModuleScope Metra -Parameters @{ Heading = $Heading } {
            param($Heading)
            $text = "$Heading`n`ncontentHash: hash-underscore-1`nverdict: approve`nreviewDepth: L1`n"
            $parsed = ConvertFrom-MetraInspectExternalReviewMarkdown -Text $text -ExpectedProject '_meta-keys'
            $parsed.Verdict | Should -Be 'approve'
            $parsed.Body | Should -Match '(?m)^## _meta-keys External Review\s*$'
            # Without an expected project the heading still names _meta-keys.
            (ConvertFrom-MetraInspectExternalReviewMarkdown -Text $text).Body | Should -Match '(?m)^## _meta-keys External Review\s*$'
        }
    }

    It 'leading-underscore heading still checks the project name' {
        InModuleScope Metra {
            $text = "## _meta-keys External Review`ncontentHash: hash-underscore-2`nverdict: approve`n"
            { ConvertFrom-MetraInspectExternalReviewMarkdown -Text $text -ExpectedProject '_meta-heading' } |
                Should -Throw "*heading project '_meta-keys' does not match import target '_meta-heading'*"
            { ConvertFrom-MetraInspectExternalReviewMarkdown -Text $text -ExpectedProject 'meta-keys' } |
                Should -Throw '*does not match import target*'
            $plain = "## meta-keys External Review`ncontentHash: hash-underscore-3`nverdict: approve`n"
            { ConvertFrom-MetraInspectExternalReviewMarkdown -Text $plain -ExpectedProject '_meta-keys' } |
                Should -Throw '*does not match import target*'
        }
    }

    It 'italic unwrap keeps underscores that belong to the expected project name' {
        InModuleScope Metra {
            $text = "## _meta_ External Review`ncontentHash: hash-underscore-4`nverdict: approve`n"
            (ConvertFrom-MetraInspectExternalReviewMarkdown -Text $text -ExpectedProject '_meta_').Body | Should -Match '(?m)^## _meta_ External Review\s*$'
            # Italics around a plain name are still unwrapped.
            $ital = "## _TicketTracker_ External Review`ncontentHash: hash-underscore-5`nverdict: approve`n"
            (ConvertFrom-MetraInspectExternalReviewMarkdown -Text $ital -ExpectedProject 'TicketTracker').Body | Should -Match '(?m)^## TicketTracker External Review\s*$'
        }
    }

    It '_TicketTracker_ heading resolves deterministically (expected <Expected>)' -ForEach @(
        @{ Expected = ''; Canonical = 'TicketTracker' }
        @{ Expected = 'TicketTracker'; Canonical = 'TicketTracker' }
        @{ Expected = 'tickettracker'; Canonical = 'tickettracker' }
        @{ Expected = '_TicketTracker_'; Canonical = '_TicketTracker_' }
        @{ Expected = '_tickettracker_'; Canonical = '_tickettracker_' }
    ) {
        InModuleScope Metra -Parameters @{ Expected = $Expected; Canonical = $Canonical } {
            param($Expected, $Canonical)
            $text = "## _TicketTracker_ External Review`ncontentHash: hash-ital-1`nverdict: approve`n"
            $parsed = if ($Expected) {
                ConvertFrom-MetraInspectExternalReviewMarkdown -Text $text -ExpectedProject $Expected
            }
            else {
                ConvertFrom-MetraInspectExternalReviewMarkdown -Text $text
            }
            $parsed.Body | Should -Match ('(?m)^## ' + [regex]::Escape($Canonical) + ' External Review\s*$')
            @([regex]::Matches($parsed.Body, '(?m)^## .* External Review')).Count | Should -Be 1
        }
    }

    It '_TicketTracker_ heading still refuses a different expected project' {
        InModuleScope Metra {
            $text = "## _TicketTracker_ External Review`ncontentHash: hash-ital-2`nverdict: approve`n"
            { ConvertFrom-MetraInspectExternalReviewMarkdown -Text $text -ExpectedProject 'Metra' } |
                Should -Throw "*heading project 'TicketTracker' does not match import target 'Metra'*"
        }
    }

    It 'project names stay capped at 64 characters with or without a leading underscore' {
        InModuleScope Metra {
            $ok64 = '_' + 'a' * 63
            $text = "## $ok64 External Review`ncontentHash: hash-cap-1`nverdict: approve`n"
            (ConvertFrom-MetraInspectExternalReviewMarkdown -Text $text).Body | Should -Match ('(?m)^## ' + $ok64 + ' External Review\s*$')
            $tooLong = '_' + 'a' * 64
            { ConvertFrom-MetraInspectExternalReviewMarkdown -Text "## $tooLong External Review`ncontentHash: hash-cap-2`nverdict: approve`n" } |
                Should -Throw '*must include heading*'
            { ConvertFrom-MetraInspectExternalReviewMarkdown -Text "## $('a' * 65) External Review`ncontentHash: hash-cap-3`nverdict: approve`n" } |
                Should -Throw '*must include heading*'
        }
    }

    It 'rejects External Review heading that names a different project' {
        InModuleScope Metra {
            $text = @"
## Metra External Review
contentHash: hash-heading-mismatch
verdict: changes-requested
"@
            { ConvertFrom-MetraInspectExternalReviewMarkdown -Text $text -ExpectedProject 'TicketTracker' } |
                Should -Throw '*does not match import target*'
        }
    }

    It 'refuses empty hashForShare when publishing review contract pack' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-empty-hash-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Get-MetraInspectDiffContentHash { '' }
            Mock Get-MetraShareRoot { Join-Path $env:TEMP 'metra-empty-hash-share-unused' }
            $slot = "EmptyHash_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            try {
                { Write-MetraInspectPackArtifact -PackText "# pack`n" -SlotKey $slot -Mode 'diff' -NoClipboard -ContentHash '' -Confirm:$false } |
                    Should -Throw '*empty*'
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'IncompleteContract publish catch preserves a non-empty detail message' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-pub-detail-" + [guid]::NewGuid().ToString('n'))
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Get-MetraInspectDiffContentHash { 'hash-pub-detail-1' }
            Mock Get-MetraShareRoot { throw 'share unavailable' }
            Mock Format-MetraInspectShareHandoff { throw [System.Exception]::new('') }
            $slot = "PubDetail_$([guid]::NewGuid().ToString('N').Substring(0, 8))"
            try {
                { Write-MetraInspectPackArtifact -PackText "# pack`ncontentHash: hash-pub-detail-1`n" -SlotKey $slot -Mode 'diff' -NoClipboard -ContentHash 'hash-pub-detail-1' -Confirm:$false } |
                    Should -Throw '*IncompleteContract*unknown publish failure*'
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'rejects External Review headings with lead-in junk in the project token' {
        InModuleScope Metra {
            $text = @"
## >>> Metra External Review
contentHash: hash-lead-in
verdict: changes-requested
"@
            { ConvertFrom-MetraInspectExternalReviewMarkdown -Text $text -ExpectedProject 'Metra' } |
                Should -Throw '*External Review*'
        }
    }

    It 'keeps dashless Windows drive-letter paths in evidenceInspected' {
        InModuleScope Metra {
            $text = @"
## Metra External Review
contentHash: hash-drive-1
verdict: changes-requested
reviewDepth: L1
evidenceInspected:
C:\Projects\_meta\scripts\private\Inspect.ps1
suggestedNextAction: continue
"@
            $parsed = ConvertFrom-MetraInspectExternalReviewMarkdown -Text $text -ExpectedProject 'Metra'
            $parsed.EvidenceInspected | Should -Contain 'C:\Projects\_meta\scripts\private\Inspect.ps1'
        }
    }

    It 'mints review-state ids from finding headers not mid-prose BN tokens' {
        InModuleScope Metra {
            $stateRoot = Join-Path $env:TEMP ("metra-mint-id-" + [guid]::NewGuid().ToString('n'))
            $shareRoot = Join-Path $env:TEMP ("metra-mint-id-s-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path (Join-Path $shareRoot 'Share') -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $stateRoot }
            Mock Get-MetraShareRoot { $shareRoot }
            Mock Resolve-MetraInspectProjectContext {
                [PSCustomObject]@{ Ok = $true; Project = 'Metra'; Root = (Get-MetraRoot); Error = $null }
            }
            Mock Get-MetraInspectDiffContentHash { 'hash-mint-1' }
            $slot = Join-Path $stateRoot 'Metra'
            New-Item -ItemType Directory -Path $slot -Force | Out-Null
            $seed = Format-MetraInspectReviewState -Product 'Metra' -PriorContentHash '' `
                -CurrentContentHash 'hash-mint-1' -PriorReviewDepth 'L1' -Findings @()
            Write-MetraAtomicUtf8Text -Path (Join-Path $slot 'review-state.md') -Text $seed
            $text = @"
## Metra External Review
contentHash: hash-mint-1
verdict: changes-requested
reviewDepth: L1
evidenceInspected:
  - a.ps1

### Nonblocking findings
N8 (Observed): real finding header.
B4 Observed: space style.
N2 Medium: severity style.
**B5** bold style.
B6 [Observed] bracket style.
  B7 (indented).
See also B99 in the narrative which must not mint.

### Verified
None.
"@
            try {
                Initialize-MetraTestReviewContract -SlotKey 'Metra'
                $null = Import-MetraInspectExternalReview -Name 'Metra' -Text $text -Confirm:$false
                $stateText = [System.IO.File]::ReadAllText((Join-Path $slot 'review-state.md'), (Get-MetraUtf8NoBomEncoding))
                foreach ($id in @('N8', 'B4', 'N2', 'B5', 'B6', 'B7')) {
                    $stateText | Should -Match ("(?m)^\s+-\s+id:\s*{0}\s*$" -f $id)
                }
                $stateText | Should -Not -Match '(?m)id:\s*B99\b'
            }
            finally {
                Remove-Item -LiteralPath $stateRoot -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item -LiteralPath $shareRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'accepts External Review headings with one layer of markdown emphasis on the project name' {
        InModuleScope Metra {
            $text = @"
## **Metra** External Review
contentHash: hash-emphasis-1
verdict: changes-requested
"@
            $parsed = ConvertFrom-MetraInspectExternalReviewMarkdown -Text $text -ExpectedProject 'Metra'
            $parsed.Body | Should -Match '(?m)^##\s*Metra External Review\s*$'
        }
    }
}

Describe 'Inspect hooks install' {
    It 'throws for an invalid named project instead of installing against cwd' {
        InModuleScope Metra {
            Mock Resolve-MetraInspectProjectContext {
                [PSCustomObject]@{ Ok = $false; Project = $null; Root = $null; Error = "Unknown project 'Nope'." }
            }
            { Show-MetraInspectCli -Rest @('hooks', 'install') -Name @('Nope') } |
                Should -Throw "*Unknown project 'Nope'*"
        }
    }
}

Describe 'Inspect git config metra.root' {
    It 'returns the first trimmed metra.root value' {
        InModuleScope Metra {
            $repo = Join-Path $env:TEMP ("metra-cfg-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $repo -Force | Out-Null
            Push-Location $repo
            try {
                git init 2>$null | Out-Null
                git config metra.root "  C:\Metra  " 2>$null | Out-Null
                git config --add metra.root 'C:\Other' 2>$null | Out-Null
                Get-MetraGitConfiguredMetraRoot -RepoRoot $repo | Should -Be 'C:\Metra'
            }
            finally {
                Pop-Location
                Remove-Item -LiteralPath $repo -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }
}

Describe 'Inspect payload band' {
    It 'maps char boundaries per policy' {
        InModuleScope Metra {
            Get-MetraInspectPayloadBand -EstimatedTotalChars 29999 | Should -Be 'GREEN'
            Get-MetraInspectPayloadBand -EstimatedTotalChars 30000 | Should -Be 'WARN'
            Get-MetraInspectPayloadBand -EstimatedTotalChars 59999 | Should -Be 'WARN'
            Get-MetraInspectPayloadBand -EstimatedTotalChars 60000 | Should -Be 'WARN'
            Get-MetraInspectPayloadBand -EstimatedTotalChars 60001 | Should -Be 'PRUNE'
        }
    }

    It 'maps assess TimeoutSec by payload band (GREEN 300; WARN/PRUNE 900)' {
        InModuleScope Metra {
            Get-MetraInspectAssessTimeoutSec -EstimatedPromptChars 1000 | Should -Be 300
            Get-MetraInspectAssessTimeoutSec -EstimatedPromptChars 29999 | Should -Be 300
            Get-MetraInspectAssessTimeoutSec -EstimatedPromptChars 30000 | Should -Be 900
            Get-MetraInspectAssessTimeoutSec -EstimatedPromptChars 60001 | Should -Be 900
        }
    }
}

Describe 'Inspect rename collapse' {
    It 'collapses unique suffix-pair delete+add and drops source body' {
        InModuleScope Metra {
            $files = @(
                [PSCustomObject]@{
                    path    = 'modules/AutoProgram/Private/Runner.ps1'
                    content = "--- a/modules/AutoProgram/Private/Runner.ps1`n+++ /dev/null`n-deleted"
                }
                [PSCustomObject]@{
                    path    = 'modules/Loom/Private/Runner.ps1'
                    content = "UNTRACKED FILE: modules/Loom/Private/Runner.ps1`nThis entire file is new in the working tree.`nfunction x {}"
                }
            )
            $m = Merge-MetraInspectRenamePairs -Files $files
            $m.CollapsedPairCount | Should -Be 1
            @($m.Files | Where-Object { $_.path -eq 'modules/AutoProgram/Private/Runner.ps1' }).Count | Should -Be 0
            $dest = $m.Files | Where-Object { $_.path -eq 'modules/Loom/Private/Runner.ps1' } | Select-Object -First 1
            $dest.collapseKind | Should -Be 'suffix-pair'
            $dest.pathFrom | Should -Be 'modules/AutoProgram/Private/Runner.ps1'
            [string]$dest.content | Should -Match 'DETECTION: suffix-pair'
        }
    }

    It 'does not collapse when only leaf matches (no parent segment)' {
        InModuleScope Metra {
            $files = @(
                [PSCustomObject]@{ path = 'a/Foo.ps1'; content = "--- a/a/Foo.ps1`n+++ /dev/null`n-x" }
                [PSCustomObject]@{ path = 'b/Foo.ps1'; content = "UNTRACKED FILE: b/Foo.ps1`nx" }
            )
            $m = Merge-MetraInspectRenamePairs -Files $files
            $m.CollapsedPairCount | Should -Be 0
            $m.Files.Count | Should -Be 2
        }
    }

    It 'fails open on equal-score ambiguous suffix pairs' {
        InModuleScope Metra {
            $files = @(
                [PSCustomObject]@{ path = 'old/X/Y/Bar.ps1'; content = "--- a/old/X/Y/Bar.ps1`n+++ /dev/null" }
                [PSCustomObject]@{ path = 'new/A/Y/Bar.ps1'; content = "UNTRACKED FILE: new/A/Y/Bar.ps1`n{}" }
                [PSCustomObject]@{ path = 'new/B/Y/Bar.ps1'; content = "UNTRACKED FILE: new/B/Y/Bar.ps1`n{}" }
            )
            $m = Merge-MetraInspectRenamePairs -Files $files
            $m.CollapsedPairCount | Should -Be 0
            $m.Files.Count | Should -Be 3
            @($m.Files.path) | Should -Contain 'old/X/Y/Bar.ps1'
            @($m.Files.path) | Should -Contain 'new/A/Y/Bar.ps1'
            @($m.Files.path) | Should -Contain 'new/B/Y/Bar.ps1'
        }
    }

    It 'marks git-rename pairs separately from suffix-pair' {
        InModuleScope Metra {
            $files = @(
                [PSCustomObject]@{
                    path     = 'modules/Loom/Private/Domain.ps1'
                    pathFrom = 'modules/AutoProgram/Private/Domain.ps1'
                    content  = "diff --git`nRENAMED"
                }
            )
            $m = Merge-MetraInspectRenamePairs -Files $files
            $m.Files[0].collapseKind | Should -Be 'git-rename'
            [string]$m.Files[0].content | Should -Match 'DETECTION: git-rename'
        }
    }
}

Describe 'Inspect KeepPaths reduction' {
    It 'matches destination path and source pathFrom for bodies' {
        InModuleScope Metra {
            $merged = @(
                [PSCustomObject]@{
                    path         = 'modules/Loom/Private/Runner.ps1'
                    pathFrom     = 'modules/AutoProgram/Private/Runner.ps1'
                    content      = 'function Test-Loom {}'
                    collapseKind = 'suffix-pair'
                }
                [PSCustomObject]@{
                    path    = 'modules/Loom/Private/Other.ps1'
                    content = 'other'
                }
            )
            $r = Reduce-MetraInspectDiffFiles -Files $merged -KeepPaths @('modules/AutoProgram/Private/Runner.ps1')
            @($r.Files | Where-Object { $_.path -eq 'modules/Loom/Private/Runner.ps1' }).Count | Should -Be 1
            @($r.Files | Where-Object { $_.path -eq '(outside-touch-set)' }).Count | Should -Be 1
            [string](($r.Files | Where-Object { $_.path -eq '(outside-touch-set)' }).content) | Should -Match 'Other.ps1'
        }
    }

    It 'falls back to full reduce when KeepPaths is empty' {
        InModuleScope Metra {
            $files = @(
                [PSCustomObject]@{ path = 'src/A.ps1'; content = 'a' }
                [PSCustomObject]@{ path = 'src/B.ps1'; content = 'b' }
            )
            $r = Reduce-MetraInspectDiffFiles -Files $files
            @($r.Files | Where-Object { $_.path -eq '(outside-touch-set)' }).Count | Should -Be 0
            $r.ReducedFileCount | Should -BeGreaterThan 0
        }
    }
}

Describe 'Inspect ForceInclude pin-before-cap' {
    # Scar: Wayside permission-outreach code pack (2026-11-06) - catalog JSON filled MaxFiles
    # before control-plane docs/settings. Pin-before-cap keeps pack size while choosing evidence.

    It 'includes a late-sorting forced path and drops ordinary files past MaxFiles' {
        InModuleScope Metra {
            $files = New-Object System.Collections.Generic.List[object]
            for ($i = 1; $i -le 5; $i++) {
                [void]$files.Add([PSCustomObject]@{
                        path    = ("tools/sources/entries/a{0:D2}.json" -f $i)
                        content = "{`"id`":$i}"
                    })
            }
            [void]$files.Add([PSCustomObject]@{
                    path    = 'tools/sources/outreach-settings.json'
                    content = '{"fromAddress":"partners@example.app"}'
                })
            $r = Reduce-MetraInspectDiffFiles -Files @($files.ToArray()) -MaxFiles 3 -MaxBytesPerFile 96000 -IncludeDocs `
                -ForceInclude @('tools/sources/outreach-settings.json')
            $paths = @($r.Files | ForEach-Object { [string]$_.path })
            $paths | Should -Contain 'tools/sources/outreach-settings.json'
            $paths[0] | Should -Be 'tools/sources/outreach-settings.json'
            @($r.Files | Where-Object { $_.path -notlike '(*)' }).Count | Should -Be 3
            $r.OmittedByFileCap.Count | Should -BeGreaterThan 0
            $r.OmittedByFileCap | Should -Not -Contain 'tools/sources/outreach-settings.json'
        }
    }

    It 'dedupes forced paths that also appear in normal order' {
        InModuleScope Metra {
            $files = @(
                [PSCustomObject]@{ path = 'src/A.ps1'; content = 'a' }
                [PSCustomObject]@{ path = 'src/B.ps1'; content = 'b' }
                [PSCustomObject]@{ path = 'docs/plan.md'; content = '# plan' }
            )
            $r = Reduce-MetraInspectDiffFiles -Files $files -MaxFiles 10 -IncludeDocs `
                -ForceInclude @('docs/plan.md', 'docs/plan.md')
            @($r.Files | Where-Object { $_.path -eq 'docs/plan.md' }).Count | Should -Be 1
        }
    }

    It 'ignores nonexistent forced paths without inventing bodies' {
        InModuleScope Metra {
            $files = @(
                [PSCustomObject]@{ path = 'src/A.ps1'; content = 'a' }
            )
            $r = Reduce-MetraInspectDiffFiles -Files $files -MaxFiles 5 -IncludeDocs `
                -ForceInclude @('docs/missing-control-plane.md')
            @($r.Files | ForEach-Object { $_.path }) | Should -Not -Contain 'docs/missing-control-plane.md'
            @($r.Files | Where-Object { $_.path -eq 'src/A.ps1' }).Count | Should -Be 1
        }
    }

    It 'still truncates force-included bodies at MaxBytesPerFile' {
        InModuleScope Metra {
            $body = 'x' * 500
            $files = @(
                [PSCustomObject]@{ path = 'tools/outreach.py'; content = $body }
            )
            $r = Reduce-MetraInspectDiffFiles -Files $files -MaxFiles 5 -MaxBytesPerFile 100 -IncludeDocs `
                -ForceInclude @('tools/outreach.py')
            $f = @($r.Files | Where-Object { $_.path -eq 'tools/outreach.py' })[0]
            $f.truncated | Should -Be $true
            $f.visibleChars | Should -Be 100
            $f.content | Should -Match '\[truncated:'
        }
    }

    It 'keeps forced order when forced count exceeds MaxFiles and omits the rest deterministically' {
        InModuleScope Metra {
            $files = @(
                [PSCustomObject]@{ path = 'docs/a.md'; content = 'a' }
                [PSCustomObject]@{ path = 'docs/b.md'; content = 'b' }
                [PSCustomObject]@{ path = 'docs/c.md'; content = 'c' }
                [PSCustomObject]@{ path = 'src/z.ps1'; content = 'z' }
            )
            $r = Reduce-MetraInspectDiffFiles -Files $files -MaxFiles 2 -IncludeDocs `
                -ForceInclude @('docs/c.md', 'docs/a.md', 'docs/b.md')
            $paths = @($r.Files | Where-Object { $_.path -notlike '(*)' } | ForEach-Object { $_.path })
            $paths.Count | Should -Be 2
            $paths[0] | Should -Be 'docs/c.md'
            $paths[1] | Should -Be 'docs/a.md'
            $r.OmittedByFileCap | Should -Contain 'docs/b.md'
            $r.OmittedByFileCap | Should -Contain 'src/z.ps1'
        }
    }
}

Describe 'Inspect budget estimator' {
    It 'returns band without calling the Ask engine' {
        InModuleScope Metra {
            Mock Get-MetraInspectGitDiffFiles {
                [PSCustomObject]@{
                    Empty = $false
                    Files = @(
                        [PSCustomObject]@{ path = 'src/App.ps1'; content = ('x' * 65000) }
                    )
                }
            }
            Mock Invoke-MetraInspectEngine { throw 'engine should not run' }
            $parts = Measure-MetraInspectDiffPayload -Root 'C:\fake' -IncludeAgentsEstimate -MaxBytesPerFile 80000
            $parts.band | Should -Be 'PRUNE'
            $parts.collapsedPairCount | Should -BeGreaterOrEqual 0
        }
    }

    It 'shows collapse savings when pairs exist' {
        InModuleScope Metra {
            $files = @(
                [PSCustomObject]@{ path = 'modules/AutoProgram/Private/X.ps1'; content = "--- a/modules/AutoProgram/Private/X.ps1`n+++ /dev/null`n" + ('-' * 5000) }
                [PSCustomObject]@{ path = 'modules/Loom/Private/X.ps1'; content = "UNTRACKED FILE: modules/Loom/Private/X.ps1`n" + ('y' * 5000) }
            )
            Mock Get-MetraInspectGitDiffFiles {
                [PSCustomObject]@{ Empty = $false; Files = $files }
            }
            $parts = Measure-MetraInspectDiffPayload -Root 'C:\fake'
            $parts.collapsedPairCount | Should -Be 1
            $parts.collapseSavingsChars | Should -BeGreaterThan 0
        }
    }
}

Describe 'Inspect token economy rules docs' {
    It 'always-on inspect rule references fix-queue and forbids pack body reads during implement' {
        $rulePath = Join-Path $script:RepoRoot '.cursor\rules\metra-inspect-loop.mdc'
        $text = Get-Content -LiteralPath $rulePath -Raw
        $text | Should -Match 'fix-queue\.json'
        $text | Should -Match 'must not read `pack-diff\.md`'
        $text | Should -Match '2026-09-04'
    }

    It 'OCC does not own the permanent pack-body rule' {
        # Permanent pack-body rule lives in the committed inspect-loop rule (asserted above).
        # OCC overlays/examples must not restate it; do not bind to private overlay date text.
        $occExample = Join-Path $script:RepoRoot '.cursor\rules\metra-learned.local.example.mdc'
        if (Test-Path -LiteralPath $occExample) {
            (Get-Content -LiteralPath $occExample -Raw) | Should -Not -Match 'must not read.*pack-diff'
        }
        $occPath = Join-Path $script:RepoRoot '.cursor\rules\metra-learned.local.mdc'
        if (Test-Path -LiteralPath $occPath) {
            (Get-Content -LiteralPath $occPath -Raw) | Should -Not -Match 'must not read.*pack-diff'
        }
        else {
            Set-ItResult -Inconclusive -Because 'local OCC overlay not present; example checked when available'
        }
    }
}

Describe 'Inspect test Share isolation' {
    It 'routes unmocked Get-MetraShareRoot to the per-run temp Share root' {
        InModuleScope Metra {
            Get-MetraShareRoot | Should -Be $env:METRA_TEST_SHARE_ROOT
        }
    }

    # Keep this Describe last: it proves no earlier test wrote to the operator's live Share\Metra.
    It 'leaves the real Share\Metra artifacts untouched' {
        if ($script:RealShareMetraStamps.Count -eq 0) {
            Set-ItResult -Skipped -Because 'real Share\Metra folder not present on this machine'
            return
        }
        foreach ($path in @($script:RealShareMetraStamps.Keys)) {
            (Get-Item -LiteralPath $path).LastWriteTimeUtc | Should -Be $script:RealShareMetraStamps[$path] -Because "$path must not be written by tests"
        }
    }
}

Describe 'Inspect pack-only refuses a stale assess hash' {
    BeforeAll {
        $script:PackOnlyDiffMocks = {
            Mock Resolve-MetraInspectProjectContext {
                [PSCustomObject]@{ Ok = $true; Project = 'Metra'; Root = (Get-MetraRoot); ContextLimited = $false; Warning = $null; Error = $null }
            }
            Mock Get-MetraInspectGitDiffFiles {
                [PSCustomObject]@{
                    Empty = $false; Files = @([PSCustomObject]@{ path = 'a.ps1'; content = 'diff content' }); GitHead = 'abc'; RawDiff = 'diff'
                    UntrackedCount = 0; WorkingTreeDirty = $false; Warning = $null; BaseMode = 'working-tree'; Base = ''
                }
            }
            Mock Reduce-MetraInspectDiffFiles {
                [PSCustomObject]@{
                    Files = @([PSCustomObject]@{ path = 'a.ps1'; content = 'diff content'; class = 'code' }); FileCount = 1; ReducedFileCount = 1
                    SkippedFileCount = 0; SkippedPaths = @(); DocsCollapsed = @(); Truncated = $false; OmittedByFileCap = @()
                }
            }
            Mock ConvertTo-MetraInspectScrubbedDiffParts { @([PSCustomObject]@{ path = 'a.ps1'; content = 'scrubbed'; class = 'code' }) }
            Mock Invoke-MetraInspectEngine { throw 'engine should not run for pack-only' }
            Mock Set-Clipboard { }
        }
    }

    It 'refuses when the tree changed since the last assess, and -AllowStale packs without a contentHash' {
        InModuleScope Metra -Parameters @{ Setup = $script:PackOnlyDiffMocks } {
            param($Setup)
            $state = Join-Path $env:TEMP ("metra-inspect-state-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $state -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $state }
            . ([scriptblock]::Create($Setup.ToString()))
            Mock Get-MetraInspectDiffContentHash { 'a' * 64 }
            Mock Get-MetraInspectSlotDiffAssess {
                [PSCustomObject]@{ slotKey = 'Metra'; inputHash = ('a' * 64); project = 'Metra'; root = (Get-MetraRoot)
                    report = [PSCustomObject]@{ provenance = [PSCustomObject]@{ base = 'origin/main'; inspectedAtUtc = '2026-12-24T10:00:00Z' } } }
            }
            Mock Get-MetraInspectDiffAssessFreshness {
                [PSCustomObject]@{ Fresh = $false; Source = 'assess'; ContentHash = ('a' * 64); AssessHash = ('a' * 64); LiveHash = ('f' * 64); Detail = 'The code changed since the last assess at 2026-12-24T10:00:00Z.' }
            }
            try {
                { Invoke-MetraInspectPackOnly -Mode diff -Name Metra -Base 'origin/main' 6>$null } | Should -Throw -ExpectedMessage '*Refusing to pack Metra*code changed since the last assess*'
                $pack = Invoke-MetraInspectPackOnly -Mode diff -Name Metra -Base 'origin/main' -AllowStale 6>$null
                $pack.Stale | Should -BeTrue
                $pack.Text | Should -Not -Match ('a' * 64)
            }
            finally {
                Remove-Item -LiteralPath $state -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'packs from different commits cannot share one assess hash' {
        # 2026-12-30: four Wayside packs from different commits carried the hash of one earlier assess.
        $repo = Join-Path $TestDrive ('shared-hash-' + [guid]::NewGuid().ToString('n'))
        New-Item -ItemType Directory -Path $repo -Force | Out-Null
        $commit = { param($Text) Set-Content -LiteralPath (Join-Path $repo 'a.ps1') -Value $Text
            & git -C $repo add -A 2>$null; & git -C $repo -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q -m $Text 2>$null }
        & git -C $repo init -q -b main 2>$null
        & $commit 'function A { 0 }'
        $base = [string](& git -C $repo rev-parse HEAD)
        & $commit 'function A { 1 }'
        InModuleScope Metra -Parameters @{ Repo = $repo; Base = $base; Commit = $commit } {
            param($Repo, $Base, $Commit)
            $state = Join-Path $TestDrive ('shared-state-' + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path (Join-Path $state 'Demo') -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $state }
            Mock Get-LoomShipState { $null }
            $first = Get-MetraInspectReviewWorkingTreeInputHash -Root $Repo -Base $Base
            @{ schemaVersion = 1; mode = 'diff'; findings = @(); provenance = @{ project = 'Demo'; root = $Repo; base = $Base; inputHash = $first } } |
                ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $state 'Demo\latest.json')
            (Get-MetraInspectDiffAssessFreshness -SlotKey Demo).Fresh | Should -BeTrue
            & $Commit 'function A { 2 }'
            $fresh = Get-MetraInspectDiffAssessFreshness -SlotKey Demo
            $fresh.Fresh | Should -BeFalse
            $fresh.LiveHash | Should -Not -Be $first
            { Get-MetraBoodleDiffPack -SlotKey Demo } | Should -Throw -ExpectedMessage '*code changed since the last assess*'
        }
    }

    It '-AllowStale writes a diagnostic-only pack: no contract files, no stale hash, and import and BoodleBox refuse' {
        InModuleScope Metra -Parameters @{ Setup = $script:PackOnlyDiffMocks } {
            param($Setup)
            $state = Join-Path $env:TEMP ("metra-inspect-state-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $state -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $state }
            . ([scriptblock]::Create($Setup.ToString()))
            $hash = 'a' * 64
            Mock Get-MetraInspectDiffContentHash { 'a' * 64 }
            Mock Get-MetraInspectSlotDiffAssess {
                [PSCustomObject]@{ slotKey = 'Metra'; inputHash = ('a' * 64); project = 'Metra'; root = (Get-MetraRoot)
                    report = [PSCustomObject]@{ provenance = [PSCustomObject]@{ base = 'origin/main'; inspectedAtUtc = '2026-12-24T10:00:00Z' } } }
            }
            try {
                # An earlier fresh pack left a full contract set under the same hash.
                Mock Get-MetraInspectDiffAssessFreshness { [PSCustomObject]@{ Fresh = $true; Source = 'assess'; ContentHash = ('a' * 64); AssessHash = ('a' * 64); LiveHash = ('a' * 64); Detail = '' } }
                $good = Invoke-MetraInspectPackOnly -Mode diff -Name Metra -Base 'origin/main' -NoClipboard 6>$null
                $contract = Get-MetraInspectReviewContractPaths -SlotKey 'Metra'
                Test-Path -LiteralPath $contract.HandoffPath | Should -BeTrue
                Test-Path -LiteralPath $contract.PackDiffPath | Should -BeTrue

                # Now the tree moved: the real -AllowStale path, end to end.
                Mock Get-MetraInspectDiffAssessFreshness { [PSCustomObject]@{ Fresh = $false; Source = 'assess'; ContentHash = ('a' * 64); AssessHash = ('a' * 64); LiveHash = ('f' * 64); Detail = 'The code changed since the last assess.' } }
                $diag = Invoke-MetraInspectPackOnly -Mode diff -Name Metra -Base 'origin/main' -AllowStale -NoClipboard 6>$null
                $diag.Diagnostic | Should -BeTrue
                $diag.Stale | Should -BeTrue
                $diag.Path | Should -Be (Get-MetraInspectDiagnosticPackPath -SlotKey 'Metra')
                foreach ($f in @($contract.HandoffPath, $contract.ManifestPath, $contract.ReviewStatePath, $contract.PackDiffPath)) {
                    Test-Path -LiteralPath $f | Should -BeFalse
                }
                $diagText = [System.IO.File]::ReadAllText($diag.Path)
                $diagText | Should -Match 'DIAGNOSTIC ONLY - NOT IMPORTABLE'
                $diagText | Should -Not -Match $hash
                foreach ($f in @(Get-ChildItem -LiteralPath $contract.SlotRoot -File -Recurse)) {
                    [System.IO.File]::ReadAllText($f.FullName) | Should -Not -Match $hash -Because $f.Name
                }

                # Import refuses even a review that echoes the (stale) current hash.
                $review = "## Metra External Review`nreviewer: test`nreviewType: diff`nproject: Metra`ncontentHash: $hash`nverdict: approve`nreviewDepth: L1`nevidenceInspected: a.ps1`n"
                { Import-MetraInspectExternalReview -Name Metra -Text $review } | Should -Throw -ExpectedMessage '*DIAGNOSTIC ONLY*'

                # BoodleBox cannot send it either: the contract set is gone.
                Mock Get-MetraInspectDiffAssessFreshness { [PSCustomObject]@{ Fresh = $true; Source = 'assess'; ContentHash = ('a' * 64); AssessHash = ('a' * 64); LiveHash = ('a' * 64); Detail = '' } }
                { Get-MetraBoodleDiffPack -SlotKey 'Metra' } | Should -Throw -ExpectedMessage '*incomplete*'

                # A fresh pack afterwards is reviewable again and removes the diagnostic file.
                $again = Invoke-MetraInspectPackOnly -Mode diff -Name Metra -Base 'origin/main' -NoClipboard 6>$null
                Test-Path -LiteralPath $contract.HandoffPath | Should -BeTrue
                Test-Path -LiteralPath (Get-MetraInspectDiagnosticPackPath -SlotKey 'Metra') | Should -BeFalse
            }
            finally {
                Remove-Item -LiteralPath $state -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'manual review import refuses a dirty working tree under a bound ship hash, and imports once clean' {
        $repo = Join-Path $TestDrive ('manual-import-' + [guid]::NewGuid().ToString('n'))
        New-Item -ItemType Directory -Path $repo -Force | Out-Null
        & git -C $repo init -q 2>&1 | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $repo 'a.ps1'), 'one')
        & git -C $repo add a.ps1 2>&1 | Out-Null
        & git -C $repo -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q -m init 2>&1 | Out-Null
        InModuleScope Metra -Parameters @{ Repo = $repo } {
            param($Repo)
            $state = Join-Path $env:TEMP ("metra-inspect-state-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $state -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $state }
            $script:manualRepo = $Repo
            Mock Resolve-MetraInspectProjectContext { [PSCustomObject]@{ Ok = $true; Project = 'Metra'; Root = $script:manualRepo; ContextLimited = $false; Warning = $null; Error = $null } }
            Mock Get-MetraInspectDiffContentHash { 's' * 64 }
            Mock Get-MetraInspectDiffAssessFreshness { [PSCustomObject]@{ Fresh = $true; Source = 'ship'; ContentHash = ('s' * 64); AssessHash = ''; LiveHash = ''; Detail = '' } }
            Mock Get-LoomShipState { $null }
            $review = "## Metra External Review`nreviewer: test`nreviewType: diff`nproject: Metra`ncontentHash: $('s' * 64)`nverdict: changes-requested`nreviewDepth: L1`nevidenceInspected: a.ps1`n"
            try {
                [System.IO.File]::WriteAllText((Join-Path $Repo 'a.ps1'), 'two (uncommitted)')
                Initialize-MetraTestReviewContract -SlotKey 'Metra'
                { Import-MetraInspectExternalReview -Name Metra -Text $review } |
                    Should -Throw -ExpectedMessage '*uncommitted changes the bound ship review does not cover*a.ps1*'
                Test-Path -LiteralPath (Get-MetraInspectExternalReviewPaths -SlotKey 'Metra').MetaPath | Should -BeFalse

                & git -C $Repo checkout -q -- a.ps1
                $ok = Import-MetraInspectExternalReview -Name Metra -Text $review 6>$null
                $ok.ok | Should -BeTrue
            }
            finally {
                Remove-Item -LiteralPath $state -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'refuses a normal pack with no assess hash and no bound ship hash, and says to run inspect first' {
        InModuleScope Metra -Parameters @{ Setup = $script:PackOnlyDiffMocks } {
            param($Setup)
            $state = Join-Path $env:TEMP ("metra-inspect-state-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $state -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $state }
            . ([scriptblock]::Create($Setup.ToString()))
            Mock Get-MetraInspectDiffContentHash { '' }
            Mock Get-MetraInspectDiffAssessFreshness { throw 'no freshness check without a hash' }
            try {
                $err = $null
                try { Invoke-MetraInspectPackOnly -Mode diff -Name Metra -Base 'origin/main' 6>$null } catch { $err = $_.Exception.Message }
                $err | Should -Match 'Refusing to pack Metra: no review identity'
                $err | Should -Match ([regex]::Escape('.\metra.ps1 inspect -Name Metra -Base origin/main first'))
                $err | Should -Not -Match ([regex]::Escape('work|personal'))
                # -AllowStale cannot conjure an identity: it writes a diagnostic-only pack, no contract.
                $diag = Invoke-MetraInspectPackOnly -Mode diff -Name Metra -Base 'origin/main' -AllowStale -NoClipboard 6>$null
                $diag.Diagnostic | Should -BeTrue
                $diag.LocalHandoff | Should -BeNullOrEmpty
                Test-Path -LiteralPath (Get-MetraInspectReviewContractPaths -SlotKey 'Metra').HandoffPath | Should -BeFalse
            }
            finally {
                Remove-Item -LiteralPath $state -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'refuses when -Base differs from the assess base even if the hash matches' {
        InModuleScope Metra -Parameters @{ Setup = $script:PackOnlyDiffMocks } {
            param($Setup)
            $state = Join-Path $env:TEMP ("metra-inspect-state-" + [guid]::NewGuid().ToString('n'))
            New-Item -ItemType Directory -Path $state -Force | Out-Null
            Mock Get-MetraInspectStateRoot { $state }
            . ([scriptblock]::Create($Setup.ToString()))
            Mock Get-MetraInspectDiffContentHash { 'a' * 64 }
            Mock Get-MetraInspectSlotDiffAssess {
                [PSCustomObject]@{ slotKey = 'Metra'; inputHash = ('a' * 64); project = 'Metra'; root = (Get-MetraRoot)
                    report = [PSCustomObject]@{ provenance = [PSCustomObject]@{ base = ''; inspectedAtUtc = '2026-12-24T10:00:00Z' } } }
            }
            Mock Get-MetraInspectDiffAssessFreshness {
                [PSCustomObject]@{ Fresh = $true; Source = 'assess'; ContentHash = ('a' * 64); AssessHash = ('a' * 64); LiveHash = ('a' * 64); Detail = '' }
            }
            try {
                { Invoke-MetraInspectPackOnly -Mode diff -Name Metra -Base 'origin/main' 6>$null } | Should -Throw -ExpectedMessage "*assess used base*origin/main*"
                $ok = Invoke-MetraInspectPackOnly -Mode diff -Name Metra 6>$null
                $ok.Stale | Should -BeFalse
                $ok.Text | Should -Match ('a' * 64)
            }
            finally {
                Remove-Item -LiteralPath $state -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'freshness compares the live tree hash with the assess inputHash and skips bound ship hashes' {
        InModuleScope Metra {
            Mock Get-MetraInspectSlotDiffAssess {
                [PSCustomObject]@{ slotKey = 'Metra'; inputHash = ('a' * 64); project = 'Metra'; root = 'C:\fake-root'
                    report = [PSCustomObject]@{ provenance = [PSCustomObject]@{ base = 'origin/main'; inspectedAtUtc = '2026-12-24T10:00:00Z' } } }
            }
            Mock Get-MetraInspectDiffContentHash { 'a' * 64 }
            Mock Get-MetraInspectReviewWorkingTreeInputHash { 'a' * 64 }
            (Get-MetraInspectDiffAssessFreshness -SlotKey Metra).Fresh | Should -BeTrue
            Should -Invoke Get-MetraInspectReviewWorkingTreeInputHash -Times 1 -ParameterFilter { $Root -eq 'C:\fake-root' -and $Base -eq 'origin/main' }

            Mock Get-MetraInspectReviewWorkingTreeInputHash { 'b' * 64 }
            $f = Get-MetraInspectDiffAssessFreshness -SlotKey Metra
            $f.Fresh | Should -BeFalse
            $f.Detail | Should -Match 'code changed since the last assess'
            $f.Detail | Should -Match '-Base origin/main'

            Mock Get-MetraInspectDiffContentHash { 'c' * 64 }
            Mock Test-MetraInspectBoundShipHash { [PSCustomObject]@{ Ok = $true; Problem = '' } }
            $s = Get-MetraInspectDiffAssessFreshness -SlotKey Metra
            $s.Fresh | Should -BeTrue
            $s.Source | Should -Be 'ship'
            Should -Invoke Test-MetraInspectBoundShipHash -Times 1 -ParameterFilter { $ContentHash -eq ('c' * 64) }
        }
    }

    It 'freshness refuses a hash that differs from the assess hash but is not a bound ship hash' {
        InModuleScope Metra {
            Mock Get-MetraInspectSlotDiffAssess {
                [PSCustomObject]@{ slotKey = 'Metra'; inputHash = ('a' * 64); project = 'Metra'; root = 'C:\fake-root'
                    report = [PSCustomObject]@{ provenance = [PSCustomObject]@{ base = 'origin/main' } } }
            }
            Mock Get-MetraInspectDiffContentHash { 'c' * 64 }
            Mock Get-MetraInspectReviewWorkingTreeInputHash { throw 'no live rehash for an unbound hash' }
            Mock Test-MetraInspectBoundShipHash { [PSCustomObject]@{ Ok = $false; Problem = 'ship review evidence is not bound' } }
            $f = Get-MetraInspectDiffAssessFreshness -SlotKey Metra
            $f.Fresh | Should -BeFalse
            $f.Source | Should -Be 'unbound'
            $f.Detail | Should -Match 'neither the last assess hash nor a bound ship hash'
            $f.Detail | Should -Match 'not bound'
        }
    }

    It 'bound ship check needs an active ship, bound evidence, the same hash and a full tuple: <Case>' -ForEach @(
        @{ Case = 'bound';            Ok = $true;  Phase = 'active';      Bound = $true;  StateHash = 'h'; PackHash = 'h'; Head = 'abc'; Match = '' }
        @{ Case = 'legacy bing flag'; Ok = $true;  Phase = 'active';      Bound = 'bing'; StateHash = 'h'; PackHash = '';  Head = 'abc'; Match = '' }
        @{ Case = 'unbound';          Ok = $false; Phase = 'active';      Bound = $false; StateHash = 'h'; PackHash = 'h'; Head = 'abc'; Match = 'not bound' }
        @{ Case = 'inactive';         Ok = $false; Phase = 'mergedLocal'; Bound = $true;  StateHash = 'h'; PackHash = 'h'; Head = 'abc'; Match = 'not active' }
        @{ Case = 'other hash';       Ok = $false; Phase = 'active';      Bound = $true;  StateHash = 'x'; PackHash = 'x'; Head = 'abc'; Match = 'reviewed contentHash differs' }
        @{ Case = 'pack hash differs'; Ok = $false; Phase = 'active';     Bound = $true;  StateHash = 'h'; PackHash = 'x'; Head = 'abc'; Match = 'pack contentHash differs' }
        @{ Case = 'no headSha';       Ok = $false; Phase = 'active';      Bound = $true;  StateHash = 'h'; PackHash = 'h'; Head = '';    Match = 'no headSha' }
    ) {
        InModuleScope Metra -Parameters @{ Ok = $Ok; Phase = $Phase; Bound = $Bound; StateHash = $StateHash; PackHash = $PackHash; Head = $Head; Match = $Match } {
            param($Ok, $Phase, $Bound, $StateHash, $PackHash, $Head, $Match)
            $hash = 'c' * 64
            $map = @{ h = $hash; x = ('d' * 64); '' = '' }
            $packId = [PSCustomObject]@{ shipContentHash = $map[$PackHash] }
            if ($Bound -eq 'bing') { $packId | Add-Member -NotePropertyName bingEvidenceBound -NotePropertyValue $true }
            else { $packId | Add-Member -NotePropertyName reviewEvidenceBound -NotePropertyValue ([bool]$Bound) }
            $script:shipStub = [PSCustomObject]@{
                shipPhase = $Phase; contentHash = $map[$StateHash]; packIdentity = $packId
                headSha = $Head; baseSha = 'base1'; workBranch = 'bite/metra/x'
            }
            Mock Get-LoomShipState { $script:shipStub }
            $r = Test-MetraInspectBoundShipHash -SlotKey 'Metra' -ContentHash $hash
            $r.Ok | Should -Be $Ok
            if ($Match) { $r.Problem | Should -Match $Match } else { $r.Problem | Should -BeNullOrEmpty }
        }
    }
}
