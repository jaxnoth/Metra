#Requires -Version 7
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# AC-nn names are the acceptance cases of the Copilot project manager plan (phase 1: record and chat rules).
Describe 'Metra plan manager records and chat rules' {
    BeforeAll {
        $metraRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
        Import-Module (Join-Path $metraRoot 'scripts\Metra.psd1') -Force
        # Rule: tests never touch the real %LOCALAPPDATA%\Metra.
        $script:SavedLocalAppData = $env:LOCALAPPDATA
        $script:SavedRuntime = $env:METRA_COPILOT_RUNTIME
        $env:LOCALAPPDATA = Join-Path $TestDrive 'localappdata'
        New-Item -ItemType Directory -Path $env:LOCALAPPDATA -Force | Out-Null

        $script:ChatBase = 'https://copilot.cloud.microsoft/chat/conversation/'
        $script:PlanBody = "---`nname: Demo`ntodos:`n  - id: one`n    content: First thing`n    status: pending`n---`n# Demo plan`n`nBody.`n"
    }

    AfterAll {
        $env:LOCALAPPDATA = $script:SavedLocalAppData
        $env:METRA_COPILOT_RUNTIME = $script:SavedRuntime
    }

    BeforeEach {
        $id = [guid]::NewGuid().ToString('N')
        $env:METRA_COPILOT_RUNTIME = Join-Path $TestDrive "runtime-$id"
        $script:Slot = Join-Path $TestDrive "slot-$id"
        $script:Plan = Join-Path $TestDrive "$id.plan.md"
        New-Item -ItemType Directory -Path $env:METRA_COPILOT_RUNTIME, $script:Slot -Force | Out-Null
        [System.IO.File]::WriteAllText($script:Plan, $script:PlanBody)

        # Fake driver settings, read by the mock on every call.
        $script:Fake = @{ Status = 'REVIEW_READY'; Chat = $script:ChatBase + 'one'; Verdict = 'approve'; Exit = 0; Echo = $true; During = $null; Calls = 0; Args = @(); Head = 'head-1' }
        InModuleScope Metra -Parameters @{ Plan = $script:Plan; Slot = $script:Slot; Fake = $script:Fake } {
            param($Plan, $Slot, $Fake)
            Mock Resolve-MetraInspectPlanPath { [PSCustomObject]@{ Ok = $true; ListOnly = $false; Path = $Plan } }.GetNewClosure()
            Mock Resolve-MetraInspectProjectContext { [PSCustomObject]@{ Ok = $true; Project = 'Demo'; Root = $Slot } }.GetNewClosure()
            Mock Invoke-MetraInspectPackOnly { [PSCustomObject]@{ Path = $Plan } }.GetNewClosure()
            Mock Resolve-MetraInspectReviewSlotRoot { [PSCustomObject]@{ SlotRoot = $Slot } }.GetNewClosure()
            Mock Ensure-MetraInspectSlotDirectory { }
            Mock Get-MetraPlanHeadCommit { $Fake.Head }.GetNewClosure()
            Mock Invoke-MetraCopilotDriver {
                param($Arguments)
                $Fake.Calls++
                $Fake.Args = @($Arguments)
                if ($Fake.During) { & $Fake.During }
                if ($Fake.Exit -eq 8) { return 8 }
                $rt = $env:METRA_COPILOT_RUNTIME
                $hash = $Arguments[[array]::IndexOf($Arguments, '--hash') + 1]
                if (-not $Fake.Echo) { $hash = 'not-the-hash' }
                $review = Join-Path $rt 'Demo-plan-review.md'
                [System.IO.File]::WriteAllText($review, "## Demo Plan Review`nplanHash: $hash`nverdict: $($Fake.Verdict)`n")
                @{ status = $Fake.Status; verdict = $Fake.Verdict; reviewFile = $review; chat = $Fake.Chat } | ConvertTo-Json |
                    Set-Content -LiteralPath (Join-Path $rt 'Demo.plan.state.json')
                return $Fake.Exit
            }.GetNewClosure()
        }

        function script:Send { param([switch]$NewChat, [switch]$CheckOnly)
            InModuleScope Metra -Parameters @{ Plan = $script:Plan; NewChat = $NewChat; CheckOnly = $CheckOnly } {
                param($Plan, $NewChat, $CheckOnly)
                Invoke-MetraInspectCopilotPlan -Name Demo -Path $Plan -NewChat:$NewChat -CheckOnly:$CheckOnly -WarningAction SilentlyContinue
            }
        }
        function script:Sticky { InModuleScope Metra -Parameters @{ Plan = $script:Plan } { param($Plan) Get-MetraCopilotPlanSticky -PlanPath $Plan } }
        function script:Record { InModuleScope Metra -Parameters @{ Plan = $script:Plan } { param($Plan) Read-MetraPlanRecord -SlotKey Demo -PlanPath $Plan } }
        function script:Counts { InModuleScope Metra -Parameters @{ Plan = $script:Plan } { param($Plan) Test-MetraPlanResultCounts -SlotKey Demo -PlanPath $Plan } }
        function script:RecordPath { InModuleScope Metra -Parameters @{ Plan = $script:Plan } { param($Plan) Get-MetraPlanRecordPath -SlotKey Demo -PlanPath $Plan } }
        function script:Identity { param([string]$Text) InModuleScope Metra -Parameters @{ Text = $Text } { param($Text) Get-MetraPlanIdentity -Text $Text } }
        function script:EditPlan { param([string]$From = 'Body.', [string]$To = 'Body, revised.')
            [System.IO.File]::WriteAllText($script:Plan, [System.IO.File]::ReadAllText($script:Plan).Replace($From, $To))
        }
        function script:SetSticky { param([hashtable]$Values)
            InModuleScope Metra -Parameters @{ Plan = $script:Plan; Values = $Values } { param($Plan, $Values) [void](Set-MetraCopilotPlanSticky -PlanPath $Plan @Values) }
        }
        # A completed review whose pass count could not be saved.
        function script:SendWithFailedCount {
            InModuleScope Metra { Mock Complete-MetraPlanPass { throw 'disk full' } }
            $r = Send
            InModuleScope Metra {
                Mock Complete-MetraPlanPass {
                    Set-MetraCopilotPlanSticky -PlanPath $PlanPath -Project $SlotKey -ConversationUrl $Sticky.conversationUrl `
                        -PassCount ([int]$Result.priorPassCount + 1) -LastPlanHash $Result.planHash `
                        -PlanHashVersion $Result.planHashVersion -LastRunId $Result.runId
                }
            }
            return $r
        }
    }

    Context 'plan hash' {
        It 'AC-04 ignores a todo status change and line endings, but not wording' {
            $base = Identity $script:PlanBody
            $done = Identity $script:PlanBody.Replace('status: pending', 'status: completed')
            $done.PlanHash | Should -Be $base.PlanHash
            $done.TodoHash | Should -Not -Be $base.TodoHash
            (Identity $script:PlanBody.Replace("`n", "`r`n")).PlanHash | Should -Be $base.PlanHash
            (Identity $script:PlanBody.Replace('First thing', 'Second thing')).PlanHash | Should -Not -Be $base.PlanHash
            (Identity $script:PlanBody.Replace('Body.', 'Other.')).PlanHash | Should -Not -Be $base.PlanHash
            (Identity $script:PlanBody.Replace('name: Demo', 'name: Other')).PlanHash | Should -Not -Be $base.PlanHash
        }

        It 'keeps a status line in the plan body in the hash' {
            $a = Identity ($script:PlanBody + "`nstatus: pending`n")
            $b = Identity ($script:PlanBody + "`nstatus: completed`n")
            $a.PlanHash | Should -Not -Be $b.PlanHash
        }

        It 'AC-25 refuses <Case> before anything is sent' -ForEach @(
            @{ Case = 'a duplicate key'; From = 'name: Demo'; To = "name: Demo`nname: Again" }
            @{ Case = 'a duplicate todo key'; From = '    status: pending'; To = "    status: pending`n    status: completed" }
            @{ Case = 'a todo without a status'; From = "    status: pending`n"; To = '' }
            @{ Case = 'an inline todo list'; From = "todos:`n"; To = "todos: [{id: one}]`n" }
            @{ Case = 'a malformed line'; From = 'name: Demo'; To = "name: Demo`nnot a key" }
            @{ Case = 'unclosed front matter'; From = "---`n# Demo"; To = '# Demo' }
        ) {
            EditPlan -From $From -To $To
            (Send).status | Should -Be 'PLAN_MALFORMED'
            $script:Fake.Calls | Should -Be 0
            Sticky | Should -BeNullOrEmpty
        }
    }

    Context 'one chat per plan' {
        It 'AC-01 sends nothing and keeps the entry when the saved chat belongs to another project' {
            SetSticky @{ ConversationUrl = $script:ChatBase + 'theirs'; PassCount = 2; LastPlanHash = 'a' * 64; Project = 'Other' }
            (Send).status | Should -Be 'CHAT_MISMATCH'
            $script:Fake.Calls | Should -Be 0
            (Sticky).conversationId | Should -Be 'theirs'
            (Sticky).passCount | Should -Be 2
        }

        It 'AC-01 opens no other chat when the saved one is <_>' -ForEach @('CHAT_GONE', 'NO_VERIFIED_CHAT') {
            SetSticky @{ ConversationUrl = $script:ChatBase + 'one'; PassCount = 1; LastPlanHash = 'a' * 64; Project = 'Demo' }
            $script:Fake.Status = $_
            $script:Fake.Exit = 5
            (Send).status | Should -Be $_
            $script:Fake.Calls | Should -Be 1
            (Sticky).conversationId | Should -Be 'one'
            (Sticky).passCount | Should -Be 1
        }

        It 'keeps the saved chat when -NewChat fails before a chat exists, and replaces it once one does' {
            SetSticky @{ ConversationUrl = $script:ChatBase + 'old'; PassCount = 5; LastPlanHash = 'a' * 64; Project = 'Demo' }
            $script:Fake.Status = 'AUTH_NEEDED'; $script:Fake.Chat = ''; $script:Fake.Exit = 3
            (Send -NewChat).status | Should -Be 'AUTH_NEEDED'
            (Sticky).conversationId | Should -Be 'old'
            $script:Fake.Status = 'REVIEW_READY'; $script:Fake.Chat = $script:ChatBase + 'new'; $script:Fake.Exit = 0
            (Send -NewChat).passCount | Should -Be 1
            (Sticky).conversationId | Should -Be 'new'
        }

        It 'stops counting the old chat''s result once -NewChat opens another, and keeps the history' {
            [void](Send)
            EditPlan
            [void](Send)
            Counts | Should -BeTrue
            $script:Fake.Status = 'DRIVER_ERROR'; $script:Fake.Exit = 9; $script:Fake.Chat = $script:ChatBase + 'two'
            [void](Send -NewChat)
            (Sticky).conversationId | Should -Be 'two'
            Counts | Should -BeFalse
            @((Record).results).Count | Should -Be 2
        }

        It 'AC-02 reuses the opened chat, with no pass counted, after a failed upload' {
            $script:Fake.Status = 'DRIVER_ERROR'; $script:Fake.Exit = 9
            (Send).status | Should -Be 'DRIVER_ERROR'
            (Sticky).conversationId | Should -Be 'one'
            (Sticky).passCount | Should -Be 0
            Record | Should -BeNullOrEmpty
            $script:Fake.Status = 'REVIEW_READY'; $script:Fake.Exit = 0
            $r = Send
            $r.stickyReuse | Should -BeTrue
            $r.passCount | Should -Be 1
            ($script:Fake.Args -join ' ') | Should -Match '--conversation-url \S+/conversation/one'
        }

        It 'does not record a reply that came from another conversation' {
            [void](Send)
            EditPlan
            $script:Fake.Chat = $script:ChatBase + 'elsewhere'
            (Send).status | Should -Be 'CHAT_MISMATCH'
            (Sticky).passCount | Should -Be 1
            @((Record).results).Count | Should -Be 1
        }

        It 'AC-15 keeps an old entry''s chat and count, and still refuses the unchanged plan' {
            $old = InModuleScope Metra -Parameters @{ Text = $script:PlanBody } { param($Text) Get-MetraInspectSha256HexUtf8 -Text $Text }
            $key = InModuleScope Metra -Parameters @{ Plan = $script:Plan } { param($Plan) Get-MetraCopilotPlanStickyKey -PlanPath $Plan }
            @{ $key = @{ conversationUrl = $script:ChatBase + 'one'; conversationId = 'one'; passCount = 3; lastPlanHash = $old; project = 'Demo' } } |
                ConvertTo-Json | Set-Content -LiteralPath (Join-Path $env:METRA_COPILOT_RUNTIME 'plan-sticky.json')
            (Send).status | Should -Be 'PLAN_UNCHANGED'
            $script:Fake.Calls | Should -Be 0
            EditPlan
            (Send).passCount | Should -Be 4
            (Sticky).conversationId | Should -Be 'one'
            (Sticky).planHashVersion | Should -Be 2
        }
    }

    Context 'record and counter' {
        It 'AC-03 stops counting a result when the saved chat is a different conversation' {
            [void](Send)
            Counts | Should -BeTrue
            $s = Sticky
            SetSticky @{ ConversationUrl = $script:ChatBase + 'two'; PassCount = 1; LastPlanHash = $s.lastPlanHash; Project = 'Demo'; PlanHashVersion = 2; LastRunId = $s.lastRunId }
            Counts | Should -BeFalse
        }

        It 'AC-05 leaves approval unset and writes no gate after Copilot approves' {
            [void](Send)
            (Get-Content -LiteralPath (Join-Path $script:Slot 'plan-review.json') -Raw | ConvertFrom-Json).approved | Should -BeFalse
            @(Get-ChildItem -LiteralPath $TestDrive -Recurse -Filter 'inspect-gate.json').Count | Should -Be 0
            [System.IO.File]::ReadAllText($script:Plan) | Should -BeExactly $script:PlanBody
            (Record).PSObject.Properties.Name | Should -Not -Contain 'approvedPlanHash'
        }

        It 'AC-14 leaves the record and count alone after <Case>' -ForEach @(
            @{ Case = 'a reply without the hash'; Set = @{ Echo = $false } }
            @{ Case = 'an unknown verdict'; Set = @{ Verdict = 'looks-fine' } }
            @{ Case = 'a busy driver'; Set = @{ Exit = 8 } }
            @{ Case = 'a refused send'; Set = @{ Status = 'SEND_BLOCKED'; Exit = 6 } }
        ) {
            [void](Send)
            EditPlan
            $before = Get-Content -LiteralPath (RecordPath) -Raw
            foreach ($k in $Set.Keys) { $script:Fake[$k] = $Set[$k] }
            (Send).saved | Should -BeFalse
            Get-Content -LiteralPath (RecordPath) -Raw | Should -BeExactly $before
            (Sticky).passCount | Should -Be 1
            (Sticky).checkPassCount | Should -Be 0
        }

        It 'AC-20 finishes an unsaved count once, without contacting Copilot' {
            (SendWithFailedCount).status | Should -Be 'RECORD_MISMATCH'
            (Sticky).passCount | Should -Be 0
            Counts | Should -BeFalse
            (Send -CheckOnly).status | Should -Be 'RECORD_MISMATCH'
            (Sticky).passCount | Should -Be 0
            $whatIf = InModuleScope Metra -Parameters @{ Plan = $script:Plan } {
                param($Plan) Invoke-MetraInspectCopilotPlan -Name Demo -Path $Plan -WhatIf -WarningAction SilentlyContinue
            }
            $whatIf.status | Should -Be 'WHATIF'
            (Sticky).passCount | Should -Be 0
            (Send).status | Should -Be 'PLAN_UNCHANGED'
            $script:Fake.Calls | Should -Be 1
            (Sticky).passCount | Should -Be 1
            Counts | Should -BeTrue
            [void](Send)
            (Sticky).passCount | Should -Be 1
        }

        It 'AC-20 refuses to finish a count when the record is <Case>' -ForEach @(
            @{ Case = 'incomplete'; Field = 'complete'; Value = $false }
            @{ Case = 'altered'; Field = 'verdict'; Value = 'blocked' }
            @{ Case = 'from another conversation'; Field = 'conversationId'; Value = 'two' }
        ) {
            [void](SendWithFailedCount)
            $record = Get-Content -LiteralPath (RecordPath) -Raw | ConvertFrom-Json
            $record.results[0].$Field = $Value
            if ($Field -eq 'conversationId') {
                $record.results[0].resultHash = InModuleScope Metra -Parameters @{ R = $record.results[0] } { param($R) Get-MetraPlanResultHash -Result $R }
            }
            $record | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (RecordPath)
            $repair = InModuleScope Metra -Parameters @{ Plan = $script:Plan } { param($Plan) Repair-MetraPlanPass -SlotKey Demo -PlanPath $Plan }
            $repair.Status | Should -Be 'refused'
            (Sticky).passCount | Should -Be 0
        }

        It 'refuses to finish a count when another run already moved the counter' {
            [void](SendWithFailedCount)
            SetSticky @{ ConversationUrl = $script:ChatBase + 'one'; PassCount = 1; LastPlanHash = 'c' * 64; Project = 'Demo' }
            $repair = InModuleScope Metra -Parameters @{ Plan = $script:Plan } { param($Plan) Repair-MetraPlanPass -SlotKey Demo -PlanPath $Plan }
            $repair.Status | Should -Be 'refused'
            $repair.Reason | Should -Be 'counter-moved'
        }

        It 'AC-26 marks the result stale when the <Case> changes during the reply' -ForEach @(
            @{ Case = 'head commit' }, @{ Case = 'plan' }, @{ Case = 'todo status' }
        ) {
            $fake = $script:Fake; $plan = $script:Plan; $case = $Case
            $fake.During = {
                switch ($case) {
                    'head commit' { $fake.Head = 'head-2' }
                    'plan' { [System.IO.File]::AppendAllText($plan, "more`n") }
                    'todo status' { [System.IO.File]::WriteAllText($plan, [System.IO.File]::ReadAllText($plan).Replace('status: pending', 'status: completed')) }
                }
            }.GetNewClosure()
            (Send).stale | Should -BeTrue
            @((Record).results)[-1].stale | Should -BeTrue
        }

        It 'AC-26 keeps the last completed result after a later failure' {
            [void](Send)
            $run = @((Record).results)[-1].runId
            EditPlan
            $script:Fake.Status = 'REPLY_TIMEOUT'; $script:Fake.Exit = 7
            [void](Send)
            @((Record).results)[-1].runId | Should -Be $run
            Counts | Should -BeTrue
        }

        It 'files a recovered reply once' {
            $script:Fake.Status = 'REPLY_TIMEOUT'; $script:Fake.Exit = 7
            [void](Send)
            $results = InModuleScope Metra -Parameters @{ Plan = $script:Plan; Chat = $script:ChatBase + 'one' } {
                param($Plan, $Chat)
                $request = Get-Content -LiteralPath (Join-Path $env:METRA_COPILOT_RUNTIME 'Demo.plan.request.json') -Raw | ConvertFrom-Json
                $state = [PSCustomObject]@{ status = 'REVIEW_READY'; verdict = 'approve'; chat = $Chat; reviewFile = (Join-Path $env:METRA_COPILOT_RUNTIME 'Demo-plan-review.md') }
                foreach ($i in 1..2) {
                    (Save-MetraCopilotPlanReview -SlotKey Demo -Request $request -State $state -Summary ([ordered]@{ project = 'Demo'; status = 'REVIEW_READY'; chat = $Chat; passCount = $null }) -WarningAction SilentlyContinue).status
                }
            }
            $results | Should -Be @('REVIEW_READY', 'ALREADY_RECORDED')
            (Sticky).passCount | Should -Be 1
        }

        It 'counts nothing when the readable copy cannot be filed, then files the same reply later' {
            $script:Fake.Status = 'REPLY_TIMEOUT'; $script:Fake.Exit = 7
            [void](Send)
            $got = InModuleScope Metra -Parameters @{ Chat = $script:ChatBase + 'one' } {
                param($Chat)
                $request = Get-Content -LiteralPath (Join-Path $env:METRA_COPILOT_RUNTIME 'Demo.plan.request.json') -Raw | ConvertFrom-Json
                $state = [PSCustomObject]@{ status = 'REVIEW_READY'; verdict = 'approve'; chat = $Chat; reviewFile = (Join-Path $env:METRA_COPILOT_RUNTIME 'Demo-plan-review.md') }
                $save = { (Save-MetraCopilotPlanReview -SlotKey Demo -Request $request -State $state -Summary ([ordered]@{ project = 'Demo'; status = 'REVIEW_READY'; chat = $Chat; passCount = $null }) -WarningAction SilentlyContinue).status }
                $real = (Get-MetraCopilotPlanReviewPaths -SlotKey Demo)
                Mock Get-MetraCopilotPlanReviewPaths { [PSCustomObject]@{ BodyPath = $real.BodyPath; MetaPath = (Join-Path $env:METRA_COPILOT_RUNTIME 'bad|name:?\meta.json') } }.GetNewClosure()
                & $save
                (Get-MetraCopilotPlanSticky -PlanPath $request.planPath).passCount
                Mock Get-MetraCopilotPlanReviewPaths { $real }.GetNewClosure()
                & $save
            }
            $got | Should -Be @('REVIEW_NOT_FILED', 0, 'REVIEW_READY')
            (Sticky).passCount | Should -Be 1
        }
    }

    Context 'step read-reply -PlanReview' {
        It 'counts a reply once when the saved request came from older code' {
            $hash = 'd' * 64
            $rt = $env:METRA_COPILOT_RUNTIME
            @{ planPath = $script:Plan; planHash = $hash } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $rt 'Demo.plan.request.json')
            $review = Join-Path $rt 'recovered.md'
            Set-Content -LiteralPath $review -Value "## Demo Plan Review`nplanHash: $hash`nverdict: approve"
            $chat = $script:ChatBase + 'one'
            $statuses = InModuleScope Metra -Parameters @{ Review = $review; Chat = $chat; Hash = $hash } {
                param($Review, $Chat, $Hash)
                Mock Invoke-MetraCopilotDriver {
                    @{ project = 'Demo'; mode = 'step'; status = 'REVIEW_READY'; verdict = 'approve'; reviewFile = $Review; chat = $Chat; contentHash = $Hash; planHash = $Hash } | ConvertTo-Json |
                        Set-Content -LiteralPath (Join-Path $env:METRA_COPILOT_RUNTIME 'Demo.plan.state.json')
                    @{ mode = 'step'; status = 'STEP_DONE'; action = 'read-reply' } | ConvertTo-Json |
                        Set-Content -LiteralPath (Join-Path $env:METRA_COPILOT_RUNTIME 'Demo.step.state.json')
                    0
                }.GetNewClosure()
                foreach ($i in 1..2) {
                    (Invoke-MetraInspectCopilotReview -Mode step -Action read-reply -Name Demo -PlanReview -WarningAction SilentlyContinue).review.status
                }
            }
            $statuses[1] | Should -Be 'ALREADY_RECORDED'
            @((Record).results)[0].stale | Should -BeTrue -Because 'the old request cannot prove what was sent'
            (Sticky).passCount | Should -Be 1
            @((Record).results).Count | Should -Be 1

            [System.IO.File]::WriteAllText((RecordPath), '{ broken')
            $damaged = InModuleScope Metra { Invoke-MetraInspectCopilotReview -Mode step -Action read-reply -Name Demo -PlanReview -WarningAction SilentlyContinue }
            $damaged.review.status | Should -Be 'RECORD_UNREADABLE'
            (Sticky).passCount | Should -Be 1
        }

        It 'refuses a damaged request without contacting Copilot: <Text>' -ForEach @(
            @{ Text = '{ broken' }, @{ Text = '{"planPath":"x","planHash":"short"}' }, @{ Text = '{}' }
        ) {
            Set-Content -LiteralPath (Join-Path $env:METRA_COPILOT_RUNTIME 'Demo.plan.request.json') -Value $Text
            InModuleScope Metra {
                Mock Invoke-MetraCopilotDriver { 0 }
                $r = Invoke-MetraInspectCopilotReview -Mode step -Action read-reply -Name Demo -PlanReview -WarningAction SilentlyContinue
                $r.review.status | Should -Be 'RECORD_UNREADABLE'
                Should -Invoke Invoke-MetraCopilotDriver -Times 0
            }
        }

        It 'does nothing under -WhatIf, for a plan or a code review' {
            @{ planPath = $script:Plan; planHash = 'd' * 64 } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $env:METRA_COPILOT_RUNTIME 'Demo.plan.request.json')
            InModuleScope Metra {
                Mock Invoke-MetraCopilotDriver { 0 }
                Mock Get-MetraInspectDiffContentHash { 'd' * 64 }
                Mock Save-MetraCopilotPlanReview { throw 'must not save' }
                Mock Complete-MetraCopilotDiffReview { throw 'must not import' }
                (Invoke-MetraInspectCopilotReview -Mode step -Action read-reply -Name Demo -PlanReview -WhatIf).status | Should -Be 'WHATIF'
                (Invoke-MetraInspectCopilotReview -Mode step -Action read-reply -Name Demo -WhatIf).status | Should -Be 'WHATIF'
                Should -Invoke Invoke-MetraCopilotDriver -Times 0
            }
        }
    }

    Context 'locks and damaged files' {
        It 'AC-23 returns BUSY for a second command on the same plan and counts one pass' {
            $plan = $script:Plan
            $seen = @{}
            $script:Fake.During = {
                $seen.Status = InModuleScope Metra -Parameters @{ Plan = $plan } {
                    param($Plan) (Invoke-MetraInspectCopilotPlan -Name Demo -Path $Plan -WarningAction SilentlyContinue).status
                }
            }.GetNewClosure()
            (Send).passCount | Should -Be 1
            $seen.Status | Should -Be 'BUSY'
            $script:Fake.Calls | Should -Be 1
            @((Record).results).Count | Should -Be 1
        }

        It 'is not blocked by a leftover lock file' {
            [void](Send)
            @(Get-ChildItem -LiteralPath (Join-Path $env:METRA_COPILOT_RUNTIME 'plan-locks')).Count | Should -BeGreaterThan 0
            EditPlan
            (Send).passCount | Should -Be 2
        }

        It 'previews with -WhatIf on first use instead of reporting BUSY' {
            $r = InModuleScope Metra -Parameters @{ Plan = $script:Plan } { param($Plan) Invoke-MetraInspectCopilotPlan -Name Demo -Path $Plan -WhatIf }
            $r.status | Should -Be 'WHATIF'
            $script:Fake.Calls | Should -Be 0
        }

        It 'refuses and keeps a store that is <Case>' -ForEach @(
            @{ Case = 'damaged'; Text = '{ "x": ' }
            @{ Case = 'empty'; Text = '' }
            @{ Case = 'from a newer version'; Text = '{ "schemaVersion": 99 }' }
        ) {
            $path = Join-Path $env:METRA_COPILOT_RUNTIME 'plan-sticky.json'
            [System.IO.File]::WriteAllText($path, $Text)
            (Send).status | Should -Be 'RECORD_UNREADABLE'
            $gate = InModuleScope Metra -Parameters @{ Plan = $script:Plan } { param($Plan) Test-MetraCopilotPlanSendReady -PlanPath $Plan -Project Demo }
            $gate.Ok | Should -BeFalse
            $gate.Status | Should -Be 'RECORD_UNREADABLE'
            $script:Fake.Calls | Should -Be 0
            [System.IO.File]::ReadAllText($path) | Should -BeExactly $Text
        }

        It 'refuses and keeps a damaged plan record' {
            [void](Send)
            EditPlan
            [System.IO.File]::WriteAllText((RecordPath), '{ broken')
            (Send).status | Should -Be 'RECORD_UNREADABLE'
            $script:Fake.Calls | Should -Be 1
            [System.IO.File]::ReadAllText((RecordPath)) | Should -BeExactly '{ broken'
        }
    }
}
