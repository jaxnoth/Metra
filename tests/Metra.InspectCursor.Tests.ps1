BeforeAll {
    $script:RepoRoot = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $script:RepoRoot 'scripts\Metra.psm1') -Force -WarningAction SilentlyContinue
    $script:Mod = Get-Module Metra
}

Describe 'Metra Cursor code reviewer' {
    Context 'Model family taxonomy and separation' {
        It 'maps model names to normalized makers' {
            & $script:Mod { Get-MetraCodeReviewerModelFamily -Model 'gpt-6.2-sol-high' } | Should -Be 'openai'
            & $script:Mod { Get-MetraCodeReviewerModelFamily -Model 'claude-sonnet-5-6-high' } | Should -Be 'anthropic'
            & $script:Mod { Get-MetraCodeReviewerModelFamily -Model 'gemini-4-argon-high' } | Should -Be 'google'
            & $script:Mod { Get-MetraCodeReviewerModelFamily -Model 'grok-4.7-high' } | Should -Be 'xai'
            & $script:Mod { Get-MetraCodeReviewerModelFamily -Model 'composer-2.5' } | Should -Be 'cursor'
            & $script:Mod { Get-MetraCodeReviewerModelFamily -Model 'gpt-6.2, claude-opus-5-6' } | Should -Be 'mixed'
            & $script:Mod { Get-MetraCodeReviewerModelFamily -Model 'mystery-model-9' } | Should -Be 'unknown'
        }

        It 'refuses same family, unknown builder, and mixed builder; accepts independent or explicit override' {
            $same = & $script:Mod { Test-MetraCodeReviewerFamilySeparation -ReviewerModel 'gpt-6.2-sol-high' -BuilderModel 'gpt-6.2-astra-high' }
            $same.Ok | Should -BeFalse
            $same.Code | Should -Be 'SHARED_MODEL_FAMILY'

            $unk = & $script:Mod { Test-MetraCodeReviewerFamilySeparation -ReviewerModel 'gpt-6.2-sol-high' -BuilderModel '' }
            $unk.Ok | Should -BeFalse
            $unk.Code | Should -Be 'BUILDER_PROVENANCE_REQUIRED'

            $mix = & $script:Mod { Test-MetraCodeReviewerFamilySeparation -ReviewerModel 'gpt-6.2-sol-high' -BuilderModel 'claude-opus-5-6, gemini-4-neon' }
            $mix.Ok | Should -BeFalse
            $mix.Code | Should -Be 'BUILDER_PROVENANCE_REQUIRED'

            $exp = & $script:Mod { Test-MetraCodeReviewerFamilySeparation -ReviewerModel 'gpt-6.2-sol-high' -BuilderModel 'mixed-local' -ExplicitChoice -ChoiceReason 'operator chose GPT-6.2' }
            $exp.Ok | Should -BeTrue
            $exp.Code | Should -Be 'EXPLICIT_OVERRIDE'

            $ind = & $script:Mod { Test-MetraCodeReviewerFamilySeparation -ReviewerModel 'gpt-6.2-sol-high' -BuilderModel 'claude-opus-5-6-high' }
            $ind.Ok | Should -BeTrue
            $ind.Code | Should -Be 'INDEPENDENT'
        }
    }

    Context 'Config values' {
        It 'reads quoted true and false as written and refuses anything else' {
            Mock -ModuleName Metra Get-MetraConfig { [PSCustomObject]@{ codeReviewer = [PSCustomObject]@{ requireRecordForGate = 'false'; sandbox = 'True' } } }
            $cfg = & $script:Mod { Get-MetraCodeReviewerConfig }
            $cfg.requireRecordForGate | Should -BeOfType [bool]
            $cfg.requireRecordForGate | Should -BeFalse
            $cfg.sandbox | Should -BeTrue

            Mock -ModuleName Metra Get-MetraConfig { [PSCustomObject]@{ codeReviewer = [PSCustomObject]@{ requireRecordForGate = 'nope' } } }
            { & $script:Mod { Get-MetraCodeReviewerConfig } } | Should -Throw '*must be true or false*'
        }

        It 'redacts the review key and key assignments from returned output' {
            $literal = 'reviewsecret' + [guid]::NewGuid().ToString('N')
            $out = & $script:Mod { param($s) Protect-MetraCursorReviewOutput -Text "failed $s; CURSOR_API_KEY=plainassignment123" -ApiKey $s } $literal
            $out | Should -Not -Match ([regex]::Escape($literal))
            $out | Should -Not -Match 'plainassignment123'
            $out | Should -Match '\[REDACTED'
        }
    }

    Context 'Project reviewer resolution and portfolio policy' {
        It 'gives a new project the default reviewer' {
            $res = & $script:Mod { Resolve-MetraProjectCodeReviewer -Project 'BrandNewProject' -Entry ([PSCustomObject]@{ name = 'BrandNewProject' }) }
            $res.Reviewer | Should -Be 'cursor'
            $res.IsDefault | Should -BeTrue
            $res.Valid | Should -BeTrue
        }

        It 'fails when an exception has no codeReviewerReason' {
            $res = & $script:Mod { Resolve-MetraProjectCodeReviewer -Project 'Special' -Entry ([PSCustomObject]@{ name = 'Special'; codeReviewer = 'boodle' }) }
            $res.Valid | Should -BeFalse
            $res.Code | Should -Be 'EXCEPTION_MISSING_REASON'
        }

        It 'refuses a project whose rules forbid hosted models before anything is sent' {
            $res = & $script:Mod { Resolve-MetraProjectCodeReviewer -Project 'PrivateApp' -Entry ([PSCustomObject]@{ name = 'PrivateApp'; noHostedModels = $true }) }
            $res.Valid | Should -BeFalse
            $res.Allowed | Should -BeFalse
            $res.Code | Should -Be 'HOSTED_MODELS_FORBIDDEN'
        }

        It 'keeps ChurchIntelligence on the default reviewer and holds back its experiments folders' {
            $local = Join-Path $script:RepoRoot 'projects.local.json'
            $entry = $null
            if (Test-Path -LiteralPath $local) {
                $entry = (Get-Content -LiteralPath $local -Raw | ConvertFrom-Json).projects | Where-Object { $_.name -eq 'ChurchIntelligence' }
            }
            if ($null -eq $entry) { Set-ItResult -Skipped -Because 'ChurchIntelligence is not registered on this machine'; return }
            $res = & $script:Mod { param($e) Resolve-MetraProjectCodeReviewer -Project 'ChurchIntelligence' -Entry $e } $entry
            $res.IsDefault | Should -BeTrue
            $res.Valid | Should -BeTrue

            $py = @'
import json, sys
sys.path.insert(0, sys.argv[1])
import cursor_review as cr
rules = sys.argv[2].split("|")
print(json.dumps([cr.never_send_match(p, rules) for p in sys.argv[3:]]))
'@
            $paths = 'experiments/breeze_probe.py', 'experiments/results/c3.json', 'docs/experiments/phase0-results.md', 'deploy/people.csv', 'deploy/app.py'
            $hits = $py | & python - (Join-Path $script:RepoRoot 'tools/cursor-review') (@($entry.boodleNeverSend) -join '|') @paths | ConvertFrom-Json
            $hits[0] | Should -Match '^project rule'
            $hits[1] | Should -Match '^project rule'
            $hits[2] | Should -Match '^project rule'
            $hits[3] | Should -Match '^data file'
            $hits[4] | Should -BeNullOrEmpty
        }

        It 'keeps Breeze on the default reviewer and holds back its imports folder' {
            $personal = Join-Path $script:RepoRoot 'projects.personal.json'
            $entry = $null
            if (Test-Path -LiteralPath $personal) {
                $entry = (Get-Content -LiteralPath $personal -Raw | ConvertFrom-Json).projects | Where-Object { $_.name -eq 'Breeze' }
            }
            if ($null -eq $entry) { Set-ItResult -Skipped -Because 'Breeze is not registered on this machine'; return }
            $res = & $script:Mod { param($e) Resolve-MetraProjectCodeReviewer -Project 'Breeze' -Entry $e } $entry
            $res.IsDefault | Should -BeTrue
            $res.Valid | Should -BeTrue

            $py = @'
import json, sys
sys.path.insert(0, sys.argv[1])
import cursor_review as cr
rules = sys.argv[2].split("|")
print(json.dumps([cr.never_send_match(p, rules) for p in sys.argv[3:]]))
'@
            $paths = 'imports/all-groups-inventory.md', 'imports/groups-vs-tags.md', 'module/Breeze.Api.ps1'
            $hits = $py | & python - (Join-Path $script:RepoRoot 'tools/cursor-review') (@($entry.boodleNeverSend) -join '|') @paths | ConvertFrom-Json
            $hits[0] | Should -Match '^project rule'
            $hits[1] | Should -Match '^project rule'
            $hits[2] | Should -BeNullOrEmpty
        }

        It 'prints a table when invoked through the real metra.ps1 inspect status command' {
            $metraCli = Join-Path $script:RepoRoot 'metra.ps1'
            $out = (& pwsh -NoProfile -File $metraCli inspect status 2>&1 | Out-String)
            $LASTEXITCODE | Should -Be 0
            $out | Should -Match 'project\s+source\s+reviewer'
            $out | Should -Match 'Wayside'
        }

        It 'resolves every project in the three lists to the default or a valid reasoned exception' {
            $rows = & $script:Mod { Get-MetraInspectPortfolioStatus -MetraRoot $args[0] } $script:RepoRoot
            $listed = @($rows | Where-Object { $_.source -ne '(unlisted)' })
            $listed.Count | Should -BeGreaterThan 0
            $bad = @($listed | Where-Object { -not $_.valid })
            $bad.Count | Should -Be 0
        }
    }

    Context 'Finding dispositions and gate enforcement' {
        BeforeEach {
            $script:TmpRt = Join-Path ([System.IO.Path]::GetTempPath()) ("metra-cursor-test-" + [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Path $script:TmpRt -Force | Out-Null
            $script:OldRt = $env:METRA_CURSOR_REVIEW_RUNTIME
            $env:METRA_CURSOR_REVIEW_RUNTIME = $script:TmpRt

            $rec = [ordered]@{
                schemaVersion = 1
                runId         = 'r1'
                project       = 'Demo'
                state         = 'completed'
                status        = 'REVIEW_READY'
                countsForGate = $true
                contentHash   = 'h1'
                verdict       = 'changes-requested'
                findings      = @(
                    [ordered]@{
                        id          = 'F001'
                        severity    = 'high'
                        file        = 'src/app.py'
                        detail      = 'add returns wrong value'
                        disposition = 'unmarked'
                        reason      = ''
                        codeRef     = ''
                        by          = ''
                        atUtc       = ''
                        ownerOk     = $false
                    }
                )
            }
            Set-Content -LiteralPath (Join-Path $script:TmpRt 'Demo.cursor-review.json') -Value ($rec | ConvertTo-Json -Depth 6)
        }

        AfterEach {
            $env:METRA_CURSOR_REVIEW_RUNTIME = $script:OldRt
            Remove-Item -LiteralPath $script:TmpRt -Recurse -Force -ErrorAction SilentlyContinue
        }

        It 'fails closed on a corrupt record and rejects path-like project names' {
            Set-Content -LiteralPath (Join-Path $script:TmpRt 'Broken.cursor-review.json') -Value '{not json'
            $g = & $script:Mod { Test-MetraCursorReviewGateReady -Project 'Broken' }
            $g.Ok | Should -BeFalse
            $g.HasRecord | Should -BeTrue
            $g.Reasons | Should -Contain 'cursor-review-record-unreadable'

            { & $script:Mod { Get-MetraCursorReviewRecord -Project '..\evil' } } | Should -Throw '*not a valid project name*'
        }

        It 'blocks on a review of older code, and blocks a project with no review yet once switched on' {
            $g = & $script:Mod { Test-MetraCursorReviewGateReady -Project 'Demo' -ExpectedContentHash 'other-hash' }
            $g.Ok | Should -BeFalse
            $g.StaleRecord | Should -BeTrue
            $g.Reasons | Should -Contain 'cursor-review-stale'

            $missing = & $script:Mod { Test-MetraCursorReviewGateReady -Project 'NeverReviewed' -ExpectedContentHash 'h1' }
            $missing.Ok | Should -BeFalse
            $missing.Reasons | Should -Contain 'cursor-review-required'
        }

        It 'blocks on a confirmed medium finding unless the owner deferred it' {
            $path = Join-Path $script:TmpRt 'Demo.cursor-review.json'
            $rec = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
            $rec.findings[0].severity = 'medium'
            Set-Content -LiteralPath $path -Value ($rec | ConvertTo-Json -Depth 6)

            & $script:Mod { Set-MetraCursorFindingDisposition -Project 'Demo' -FindingId 'F001' -Disposition confirmed -Reason 'real' -CodeRef 'src/app.py:2' } | Out-Null
            $g = & $script:Mod { Test-MetraCursorReviewGateReady -Project 'Demo' -ExpectedContentHash 'h1' }
            $g.Reasons | Should -Contain 'confirmed-medium-finding:F001'

            { & $script:Mod { Set-MetraCursorFindingDisposition -Project 'Demo' -FindingId 'F001' -Disposition deferred -Reason 'later' -CodeRef 'src/app.py:2' } } | Should -Throw '*OwnerOk*'
            & $script:Mod { Set-MetraCursorFindingDisposition -Project 'Demo' -FindingId 'F001' -Disposition deferred -Reason 'later' -CodeRef 'src/app.py:2' -OwnerOk } | Out-Null
            (& $script:Mod { Test-MetraCursorReviewGateReady -Project 'Demo' -ExpectedContentHash 'h1' }).Ok | Should -BeTrue
        }

        It 'skips the cursor gate entirely for non-cursor reviewer projects' {
            $entry = [PSCustomObject]@{ name = 'Demo'; codeReviewer = 'boodle'; codeReviewerReason = 'legacy lane' }
            $g = & $script:Mod { param($e) Test-MetraCursorReviewGateReady -Project 'Demo' -ExpectedContentHash 'h1' -Entry $e } $entry
            $g.Ok | Should -BeTrue
            $g.HasRecord | Should -BeFalse
        }

        It 'refuses a disposition while the project lock is held' {
            Set-Content -LiteralPath (Join-Path $script:TmpRt 'Demo.cursor-review.lock') -Value ('{"pid": ' + $PID + '}')
            { & $script:Mod { Set-MetraCursorFindingDisposition -Project 'Demo' -FindingId 'F001' -Disposition rejected -Reason 'x' -CodeRef 'src/app.py:1' } } | Should -Throw '*locked*'
            Remove-Item -LiteralPath (Join-Path $script:TmpRt 'Demo.cursor-review.lock') -Force
        }

        It 'neither locks nor writes on -WhatIf' {
            $lock = Join-Path $script:TmpRt 'Demo.cursor-review.lock'
            Set-Content -LiteralPath $lock -Value ('{"pid": ' + $PID + '}')
            $rec = Join-Path $script:TmpRt 'Demo.cursor-review.json'
            $before = Get-Content -LiteralPath $rec -Raw
            { & $script:Mod { Set-MetraCursorFindingDisposition -Project 'Demo' -FindingId 'F001' -Disposition rejected -Reason 'x' -CodeRef 'src/app.py:1' -WhatIf } } | Should -Not -Throw
            Get-Content -LiteralPath $rec -Raw | Should -Be $before
            Remove-Item -LiteralPath $lock -Force
        }

        It 'reclaims a stale disposition lock whose owner is gone' {
            Set-Content -LiteralPath (Join-Path $script:TmpRt 'Demo.cursor-review.lock') -Value '{"pid": 999999}'
            $f = & $script:Mod { Set-MetraCursorFindingDisposition -Project 'Demo' -FindingId 'F001' -Disposition rejected -Reason 'stale lock test' -CodeRef 'src/app.py:1' }
            $f.disposition | Should -Be 'rejected'
            Test-Path -LiteralPath (Join-Path $script:TmpRt 'Demo.cursor-review.lock') | Should -BeFalse
        }

        It 'blocks on unmarked finding, confirmed high finding, and deferred high without OwnerOk; allows rejected or owner-deferred' {
            $g1 = & $script:Mod { Test-MetraCursorReviewGateReady -Project 'Demo' -ExpectedContentHash 'h1' }
            $g1.Ok | Should -BeFalse
            $g1.Reasons | Should -Contain 'unmarked-finding:F001'

            & $script:Mod { Set-MetraCursorFindingDisposition -Project 'Demo' -FindingId 'F001' -Disposition confirmed -Reason 'real bug' -CodeRef 'src/app.py:2' } | Out-Null
            $g2 = & $script:Mod { Test-MetraCursorReviewGateReady -Project 'Demo' -ExpectedContentHash 'h1' }
            $g2.Ok | Should -BeFalse
            $g2.Reasons | Should -Contain 'confirmed-high-finding:F001'

            { & $script:Mod { Set-MetraCursorFindingDisposition -Project 'Demo' -FindingId 'F001' -Disposition deferred -Reason 'later' -CodeRef 'src/app.py:2' } } | Should -Throw '*OwnerOk*'

            & $script:Mod { Set-MetraCursorFindingDisposition -Project 'Demo' -FindingId 'F001' -Disposition deferred -Reason 'accepted risk' -CodeRef 'src/app.py:2' -OwnerOk } | Out-Null
            $g3 = & $script:Mod { Test-MetraCursorReviewGateReady -Project 'Demo' -ExpectedContentHash 'h1' }
            $g3.Ok | Should -BeTrue

            & $script:Mod { Set-MetraCursorFindingDisposition -Project 'Demo' -FindingId 'F001' -Disposition rejected -Reason 'false positive' -CodeRef 'src/app.py:2' } | Out-Null
            $g4 = & $script:Mod { Test-MetraCursorReviewGateReady -Project 'Demo' -ExpectedContentHash 'h1' }
            $g4.Ok | Should -BeTrue
        }
    }
}
