# Requires Pester 5+. Run via:
# pwsh -NoProfile -Command "Invoke-Pester -Path .\tests\Metra.AskEngine.Tests.ps1"

BeforeAll {
    $metraRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
    Import-Module (Join-Path $metraRoot 'scripts\Metra.psd1') -Force
}

Describe 'Ask engine settings' {
    It 'normalizes gpt4all engine to none' {
        InModuleScope Metra -Parameters @{ Drive = $TestDrive } {
            $root = Join-Path $Drive 'ask-gpt4all'
            New-Item -ItemType Directory -Path $root -Force | Out-Null
            @{ ask = @{ enabled = $true; engine = 'gpt4all' } } |
                ConvertTo-Json -Depth 6 |
                Set-Content -LiteralPath (Join-Path $root 'metra.config.json') -Encoding UTF8
            $s = Get-MetraAskSettings -MetraRoot $root
            $s.engine | Should -Be 'none'
        }
    }

    It 'defaults cursor model to composer-2.5 when omitted' {
        InModuleScope Metra -Parameters @{ Drive = $TestDrive } {
            $root = Join-Path $Drive 'ask-cursor-default'
            New-Item -ItemType Directory -Path $root -Force | Out-Null
            @{
                ask = @{
                    enabled = $true
                    engine  = 'cursor'
                    cursor  = @{ port = 7381 }
                }
            } | ConvertTo-Json -Depth 6 |
                Set-Content -LiteralPath (Join-Path $root 'metra.config.json') -Encoding UTF8
            $s = Get-MetraAskSettings -MetraRoot $root
            $s.cursorModel | Should -Be 'composer-2.5'
            $s.model | Should -Be 'composer-2.5'
        }
    }

    It 'aliases composer-2.5-fast to composer-2.5' {
        InModuleScope Metra -Parameters @{ Drive = $TestDrive } {
            $root = Join-Path $Drive 'ask-composer-fast'
            New-Item -ItemType Directory -Path $root -Force | Out-Null
            @{
                ask = @{
                    enabled = $true
                    engine  = 'cursor'
                    cursor  = @{ model = 'composer-2.5-fast'; port = 7381 }
                }
            } | ConvertTo-Json -Depth 6 |
                Set-Content -LiteralPath (Join-Path $root 'metra.config.json') -Encoding UTF8
            $s = Get-MetraAskSettings -MetraRoot $root
            $s.cursorModel | Should -Be 'composer-2.5'
            $s.model | Should -Be 'composer-2.5'
        }
    }

    It 'normalizes cursor auto-cost to auto-smart/cost' {
        InModuleScope Metra -Parameters @{ Drive = $TestDrive } {
            $root = Join-Path $Drive 'ask-auto-cost'
            New-Item -ItemType Directory -Path $root -Force | Out-Null
            @{
                ask = @{
                    enabled = $true
                    engine  = 'cursor'
                    cursor  = @{ model = 'auto-cost'; port = 7381 }
                }
            } | ConvertTo-Json -Depth 6 |
                Set-Content -LiteralPath (Join-Path $root 'metra.config.json') -Encoding UTF8
            $s = Get-MetraAskSettings -MetraRoot $root
            $s.cursorModel | Should -Be 'auto-smart'
            $s.cursorOptimizeFor | Should -Be 'cost'
            $s.model | Should -Be 'auto-smart/cost'
        }
    }

    It 'defaults ollama model to medium pin when model omitted' {
        InModuleScope Metra -Parameters @{ Drive = $TestDrive } {
            $root = Join-Path $Drive 'ask-ollama-pin'
            New-Item -ItemType Directory -Path $root -Force | Out-Null
            $pins = Get-MetraAskModelPinTable
            @{
                ask = @{
                    enabled = $true
                    engine  = 'ollama'
                    ollama  = @{ sizeBand = 'medium' }
                }
            } | ConvertTo-Json -Depth 6 |
                Set-Content -LiteralPath (Join-Path $root 'metra.config.json') -Encoding UTF8
            $s = Get-MetraAskSettings -MetraRoot $root
            $s.ollamaModel | Should -Be ([string]$pins['medium'])
        }
    }

    It 'enterpriseConfigured requires baseUrl and model' {
        InModuleScope Metra -Parameters @{ Drive = $TestDrive } {
            $root = Join-Path $Drive 'ask-ent'
            New-Item -ItemType Directory -Path $root -Force | Out-Null
            @{
                ask = @{
                    enabled    = $true
                    engine     = 'enterprise'
                    enterprise = @{ baseUrl = 'https://llm.example' }
                }
            } | ConvertTo-Json -Depth 6 |
                Set-Content -LiteralPath (Join-Path $root 'metra.config.json') -Encoding UTF8
            $s = Get-MetraAskSettings -MetraRoot $root
            $s.enterpriseConfigured | Should -BeFalse

            @{
                ask = @{
                    enabled    = $true
                    engine     = 'enterprise'
                    enterprise = @{ baseUrl = 'https://llm.example'; model = 'gpt-4o' }
                }
            } | ConvertTo-Json -Depth 6 |
                Set-Content -LiteralPath (Join-Path $root 'metra.config.json') -Encoding UTF8
            $s2 = Get-MetraAskSettings -MetraRoot $root
            $s2.enterpriseConfigured | Should -BeTrue
        }
    }

    It 'Save-MetraAskConfigPatch shallow-merges and preserves nested ask objects' {
        InModuleScope Metra -Parameters @{ Drive = $TestDrive } {
            $root = Join-Path $Drive 'ask-patch'
            New-Item -ItemType Directory -Path $root -Force | Out-Null
            @{
                ask = @{
                    enabled = $true
                    engine  = 'ollama'
                    ollama  = @{ baseUrl = 'http://127.0.0.1:11434'; model = 'keep-me' }
                }
            } | ConvertTo-Json -Depth 6 |
                Set-Content -LiteralPath (Join-Path $root 'metra.config.json') -Encoding UTF8

            Save-MetraAskConfigPatch -MetraRoot $root -Patch @{ engine = 'cursor' }
            $cfg = Get-Content -Raw -LiteralPath (Join-Path $root 'metra.config.json') | ConvertFrom-Json
            $cfg.ask.engine | Should -Be 'cursor'
            $cfg.ask.ollama.model | Should -Be 'keep-me'
        }
    }
}

Describe 'Ask engine capability' {
    It 'disabled engine returns selected=false available=false' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{
                    enabled = $false
                    engine  = 'ollama'
                    model   = 'x'
                    cursorPort = 7381
                    ollamaSizeBand = 'medium'
                    enterpriseConfigured = $false
                }
            }
            $cap = Get-MetraAskCapability
            $cap.selected | Should -BeFalse
            $cap.available | Should -BeFalse
            $cap.reason | Should -Be 'disabled'
        }
    }

    It 'cursor missing node returns node_missing' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{
                    enabled = $true
                    engine  = 'cursor'
                    model   = 'auto-smart/cost'
                    cursorPort = 7381
                    ollamaSizeBand = 'medium'
                    enterpriseConfigured = $false
                }
            }
            Mock Test-MetraCursorInstall { $true }
            Mock Test-MetraAnyCursorKeyResolves { $true }; Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $true; Root = 'work'; Key = 'fake'; Code = $null; Message = $null } }
            Mock Get-MetraAskNodePath { '' }
            Mock Get-MetraAskCursorSidecarPath { 'C:\fake\server.mjs' }
            Mock Test-MetraAskCursorSidecarDeps { $true }
            $cap = Get-MetraAskCapability
            $cap.selected | Should -BeTrue
            $cap.available | Should -BeFalse
            $cap.reason | Should -Be 'node_missing'
        }
    }

    It 'cursor missing key returns key_missing' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{
                    enabled = $true
                    engine  = 'cursor'
                    model   = 'auto-smart/cost'
                    cursorPort = 7381
                    ollamaSizeBand = 'medium'
                    enterpriseConfigured = $false
                }
            }
            Mock Test-MetraCursorInstall { $true }
            Mock Test-MetraAnyCursorKeyResolves { $false }; Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $false; Root = 'work'; Key = $null; Code = 'key_missing'; Message = 'No Cursor key is stored for the work root. Store it with: .\metra.ps1 keys set -Root work' } }
            Mock Get-MetraAskNodePath { 'C:\fake\node.exe' }
            Mock Get-MetraAskCursorSidecarPath { 'C:\fake\server.mjs' }
            Mock Test-MetraAskCursorSidecarDeps { $true }
            $cap = Get-MetraAskCapability
            $cap.reason | Should -Be 'key_missing'
            $cap.available | Should -BeFalse
        }
    }

    It 'ollama runtime missing returns runtime_missing' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{
                    enabled = $true
                    engine  = 'ollama'
                    model   = 'qwen2.5:7b'
                    ollamaBaseUrl = 'http://127.0.0.1:11434'
                    ollamaModel = 'qwen2.5:7b'
                    cursorPort = 7381
                    ollamaSizeBand = 'medium'
                    enterpriseConfigured = $false
                }
            }
            Mock Test-MetraCursorInstall { $false }
            Mock Test-MetraAnyCursorKeyResolves { $false }; Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $false; Root = 'work'; Key = $null; Code = 'key_missing'; Message = 'No Cursor key is stored for the work root. Store it with: .\metra.ps1 keys set -Root work' } }
            Mock Get-MetraAskNodePath { '' }
            Mock Get-MetraAskCursorSidecarPath { $null }
            Mock Test-MetraAskCursorSidecarDeps { $false }
            Mock Test-MetraAskOpenAICompatHealth { $false }
            $cap = Get-MetraAskCapability
            $cap.reason | Should -Be 'runtime_missing'
        }
    }

    It 'ollama model missing returns model_missing' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{
                    enabled = $true
                    engine  = 'ollama'
                    model   = 'missing:tag'
                    ollamaBaseUrl = 'http://127.0.0.1:11434'
                    ollamaModel = 'missing:tag'
                    cursorPort = 7381
                    ollamaSizeBand = 'medium'
                    enterpriseConfigured = $false
                }
            }
            Mock Test-MetraCursorInstall { $false }
            Mock Test-MetraAnyCursorKeyResolves { $false }; Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $false; Root = 'work'; Key = $null; Code = 'key_missing'; Message = 'No Cursor key is stored for the work root. Store it with: .\metra.ps1 keys set -Root work' } }
            Mock Get-MetraAskNodePath { '' }
            Mock Get-MetraAskCursorSidecarPath { $null }
            Mock Test-MetraAskCursorSidecarDeps { $false }
            Mock Test-MetraAskOpenAICompatHealth { $true }
            Mock Test-MetraAskOllamaModelPresent { $false }
            $cap = Get-MetraAskCapability
            $cap.reason | Should -Be 'model_missing'
        }
    }

    It 'enterprise missing base/model returns enterprise_unconfigured' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{
                    enabled = $true
                    engine  = 'enterprise'
                    model   = ''
                    cursorPort = 7381
                    ollamaSizeBand = 'medium'
                    enterpriseConfigured = $false
                    enterpriseRequireApiKey = $false
                    enterpriseApiKeyEnv = 'METRA_ASK_ENTERPRISE_KEY'
                }
            }
            Mock Test-MetraCursorInstall { $false }
            Mock Test-MetraAnyCursorKeyResolves { $false }; Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $false; Root = 'work'; Key = $null; Code = 'key_missing'; Message = 'No Cursor key is stored for the work root. Store it with: .\metra.ps1 keys set -Root work' } }
            Mock Get-MetraAskNodePath { '' }
            Mock Get-MetraAskCursorSidecarPath { $null }
            Mock Test-MetraAskCursorSidecarDeps { $false }
            $cap = Get-MetraAskCapability
            $cap.reason | Should -Be 'enterprise_unconfigured'
        }
    }

    It 'enterprise requireApiKey without key returns enterprise_key_missing' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{
                    enabled = $true
                    engine  = 'enterprise'
                    model   = 'gpt-4o'
                    enterpriseBaseUrl = 'https://llm.example'
                    enterpriseModel = 'gpt-4o'
                    cursorPort = 7381
                    ollamaSizeBand = 'medium'
                    enterpriseConfigured = $true
                    enterpriseRequireApiKey = $true
                    enterpriseApiKeyEnv = 'METRA_ASK_ENTERPRISE_KEY_TEST'
                }
            }
            Mock Test-MetraCursorInstall { $false }
            Mock Test-MetraAnyCursorKeyResolves { $false }; Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $false; Root = 'work'; Key = $null; Code = 'key_missing'; Message = 'No Cursor key is stored for the work root. Store it with: .\metra.ps1 keys set -Root work' } }
            Mock Get-MetraAskNodePath { '' }
            Mock Get-MetraAskCursorSidecarPath { $null }
            Mock Test-MetraAskCursorSidecarDeps { $false }
            Mock Get-MetraAskEnterpriseApiKey { $null }
            $cap = Get-MetraAskCapability
            $cap.reason | Should -Be 'enterprise_key_missing'
            $cap.enterpriseKeyPresent | Should -BeFalse
            $cap.available | Should -BeFalse
        }
    }
}

Describe 'Ask engine invoke' {
    It 'prompt secret refusal never calls engine' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{ enabled = $true; engine = 'ollama'; model = 'x' }
            }
            Mock Invoke-MetraAskSecretsScrubText {
                [PSCustomObject]@{
                    Refuse = $true; Reason = 'pem_private_key'; Notice = 'blocked'
                    Matched = $true; Text = ''; Kinds = @('pem')
                }
            }
            Mock Invoke-MetraAskOpenAICompatComplete { throw 'should not call openai compat' }
            Mock Invoke-RestMethod { throw 'should not call rest' }
            $r = Invoke-MetraAskEngine -Prompt 'secret' -Cwd (Get-MetraRoot)
            $r.secretsRefuse | Should -BeTrue
            $r.error | Should -Be 'secrets_refuse'
        }
    }

    It 'image + non-cursor returns image_vision_unsupported' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{ enabled = $true; engine = 'ollama'; model = 'qwen' }
            }
            Mock Invoke-MetraAskSecretsScrubText {
                [PSCustomObject]@{
                    Refuse = $false; Reason = $null; Notice = $null
                    Matched = $false; Text = 'hi'; Kinds = @()
                }
            }
            Mock Invoke-MetraAskSecretsScrubObject {
                [PSCustomObject]@{
                    Refuse = $false; Reason = $null; Notice = $null
                    Matched = $false; Value = @{}; Kinds = @()
                }
            }
            Mock Invoke-MetraAskOpenAICompatComplete { throw 'should not call openai compat' }
            $img = [PSCustomObject]@{ id = 'img1'; fileName = 'a.png'; path = 'C:\q\a.png' }
            $r = Invoke-MetraAskEngine -Prompt 'hi' -Cwd (Get-MetraRoot) -Images @($img)
            $r.error | Should -Be 'image_vision_unsupported'
            $r.status | Should -Be 'degraded'
        }
    }

    It 'root-scoped cursor call with no resolvable key returns key_missing without posting' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{ enabled = $true; engine = 'cursor'; model = ''; cursorPort = 7399; cursorModel = ''; cursorOptimizeFor = 'cost' }
            }
            Mock Invoke-MetraAskSecretsScrubText {
                [PSCustomObject]@{
                    Refuse = $false; Reason = $null; Notice = $null
                    Matched = $false; Text = 'hi'; Kinds = @()
                }
            }
            Mock Invoke-MetraAskSecretsScrubObject {
                [PSCustomObject]@{
                    Refuse = $false; Reason = $null; Notice = $null
                    Matched = $false; Value = @{}; Kinds = @()
                }
            }
            Mock Start-MetraAskCursorSidecar { $true }
            Mock Test-MetraAnyCursorKeyResolves { $false }; Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $false; Root = 'work'; Key = $null; Code = 'key_missing'; Message = 'No Cursor key is stored for the work root. Store it with: .\metra.ps1 keys set -Root work' } }
            Mock Invoke-RestMethod { throw 'should not post without a root key' }
            $r = Invoke-MetraAskEngine -Prompt 'hi' -Cwd (Get-MetraRoot) -KeyRoot 'work'
            $r.ok | Should -BeFalse
            $r.errorCode | Should -Be 'key_missing'
            $r.retryClass | Should -Be 'credential'
            $r.message | Should -Match 'keys set -Root work'
            Should -Invoke Invoke-RestMethod -Times 0
            Should -Invoke Start-MetraAskCursorSidecar -Times 0
        }
    }

    It 'cursor <Code> on the personal key retries once with the work root key (stored key, warning names the root)' -ForEach @(
        @{ Code = 'cursor_usage_limit' }
        @{ Code = 'cursor_billing_limit' }
    ) {
        InModuleScope Metra -Parameters @{ Code = $Code } {
            param($Code)
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{ enabled = $true; engine = 'cursor'; model = ''; cursorPort = 7399; cursorModel = ''; cursorOptimizeFor = 'cost' }
            }
            Mock Invoke-MetraAskSecretsScrubText {
                [PSCustomObject]@{ Refuse = $false; Reason = $null; Notice = $null; Matched = $false; Text = 'hi'; Kinds = @() }
            }
            Mock Invoke-MetraAskSecretsScrubObject {
                [PSCustomObject]@{ Refuse = $false; Reason = $null; Notice = $null; Matched = $false; Value = @{}; Kinds = @() }
            }
            Mock Start-MetraAskCursorSidecar { $true }
            Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $true; Root = 'personal'; Key = 'personal-key'; Code = $null; Message = $null } } -ParameterFilter { $Root -eq 'personal' }
            Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $true; Root = 'work'; Key = 'work-key'; Code = $null; Message = $null } } -ParameterFilter { $Root -eq 'work' }
            Mock Read-MetraAiKey { throw 'retry must go through Resolve-MetraCursorKey' }
            $script:askKeys = @()
            $script:retryCode = $Code
            Mock Invoke-RestMethod {
                param($Uri, $Method, $Body, $ContentType, $TimeoutSec, $Headers)
                $script:askKeys += [string]$Headers['X-Metra-Api-Key']
                if ($script:askKeys.Count -eq 1) { return [PSCustomObject]@{ status = 'error'; message = 'refused'; errorCode = $script:retryCode } }
                return [PSCustomObject]@{ status = 'finished'; message = 'done on the other key' }
            }
            $env:CURSOR_API_KEY_TEST_GUARD = $env:CURSOR_API_KEY
            try {
                $env:CURSOR_API_KEY = 'env-key-must-not-be-used'
                $r = Invoke-MetraAskEngine -Prompt 'hi' -Cwd (Get-MetraRoot) -KeyRoot 'personal' -SessionId 'sess-retry' -WarningVariable warn -WarningAction SilentlyContinue
            }
            finally {
                if ($null -eq $env:CURSOR_API_KEY_TEST_GUARD) { Remove-Item Env:\CURSOR_API_KEY -ErrorAction SilentlyContinue } else { $env:CURSOR_API_KEY = $env:CURSOR_API_KEY_TEST_GUARD }
                Remove-Item Env:\CURSOR_API_KEY_TEST_GUARD -ErrorAction SilentlyContinue
            }
            $r.ok | Should -BeTrue
            @($script:askKeys) | Should -Be @('personal-key', 'work-key')
            Should -Invoke Invoke-RestMethod -Times 2 -Exactly
            Should -Invoke Resolve-MetraCursorKey -Times 1 -Exactly -ParameterFilter { $Root -eq 'work' }
            Should -Invoke Read-MetraAiKey -Times 0
            $r.keyRoot | Should -Be 'work'
            $r.keyRetry.attempted | Should -BeTrue
            $r.keyRetry.fromRoot | Should -Be 'personal'
            $r.keyRetry.toRoot | Should -Be 'work'
            $r.keyRetry.firstError | Should -Be $Code
            $warnText = ($warn | ForEach-Object { [string]$_ }) -join ' '
            $warnText | Should -Match "personal key hit $Code"
            $warnText | Should -Match "work root's key"
            $warnText | Should -Not -Match 'work-key|personal-key|env-key'
        }
    }

    It 'cursor <Code> on the work key retries once with the personal root key' -ForEach @(
        @{ Code = 'cursor_usage_limit' }
        @{ Code = 'cursor_billing_limit' }
    ) {
        InModuleScope Metra -Parameters @{ Code = $Code } {
            param($Code)
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{ enabled = $true; engine = 'cursor'; model = ''; cursorPort = 7399; cursorModel = ''; cursorOptimizeFor = 'cost' }
            }
            Mock Invoke-MetraAskSecretsScrubText {
                [PSCustomObject]@{ Refuse = $false; Reason = $null; Notice = $null; Matched = $false; Text = 'hi'; Kinds = @() }
            }
            Mock Invoke-MetraAskSecretsScrubObject {
                [PSCustomObject]@{ Refuse = $false; Reason = $null; Notice = $null; Matched = $false; Value = @{}; Kinds = @() }
            }
            Mock Start-MetraAskCursorSidecar { $true }
            Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $true; Root = 'work'; Key = 'work-key'; Code = $null; Message = $null } } -ParameterFilter { $Root -eq 'work' }
            Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $true; Root = 'personal'; Key = 'personal-key'; Code = $null; Message = $null } } -ParameterFilter { $Root -eq 'personal' }
            $script:askKeys = @()
            $script:retryCode = $Code
            Mock Invoke-RestMethod {
                param($Uri, $Method, $Body, $ContentType, $TimeoutSec, $Headers)
                $script:askKeys += [string]$Headers['X-Metra-Api-Key']
                if ($script:askKeys.Count -eq 1) { return [PSCustomObject]@{ status = 'error'; message = 'refused'; errorCode = $script:retryCode } }
                return [PSCustomObject]@{ status = 'finished'; message = 'done on the personal key' }
            }
            $r = Invoke-MetraAskEngine -Prompt 'hi' -Cwd (Get-MetraRoot) -KeyRoot 'work' -WarningVariable warn -WarningAction SilentlyContinue
            $r.ok | Should -BeTrue
            @($script:askKeys) | Should -Be @('work-key', 'personal-key')
            Should -Invoke Invoke-RestMethod -Times 2 -Exactly
            Should -Invoke Resolve-MetraCursorKey -Times 1 -Exactly -ParameterFilter { $Root -eq 'personal' }
            $r.keyRoot | Should -Be 'personal'
            $r.keyRetry.fromRoot | Should -Be 'work'
            $r.keyRetry.toRoot | Should -Be 'personal'
            (($warn | ForEach-Object { [string]$_ }) -join ' ') | Should -Match "work key hit $Code.*personal root's key"
        }
    }

    It 'failure message after a failed retry says both roots were tried and uses keyHint (<Code>)' -ForEach @(
        @{ Code = 'cursor_usage_limit' }
        @{ Code = 'cursor_billing_limit' }
        @{ Code = 'cursor_auth_error' }
    ) {
        InModuleScope Metra -Parameters @{ Code = $Code } {
            param($Code)
            $res = [PSCustomObject]@{
                ok = $false; errorCode = $Code; message = 'x'; errorDetail = 'refused'; keyRoot = 'work'
                keyHint = 'The personal key hit X and the one retry with the work key also failed. HINT-MARKER .\metra.ps1 keys set -Root work -Force'
                keyRetry = [PSCustomObject]@{ attempted = $true; fromRoot = 'personal'; toRoot = 'work'; firstError = $Code }
            }
            $m = Get-MetraAskEngineFailureMessage -EngineResult $res
            $m | Should -Match 'Both roots were tried: the personal key failed first, and the one retry with the work root''s stored key also failed'
            $m | Should -Match 'never uses env or CURSOR_API_KEY'
            $m | Should -Match 'HINT-MARKER'
            $m | Should -Not -Match 'does not switch'
            $m | Should -Not -Match ([regex]::Escape('work|personal'))
        }
    }

    It 'failure message when the retry was skipped says why and names the failing root (<Code>)' -ForEach @(
        @{ Code = 'cursor_usage_limit' }
        @{ Code = 'cursor_billing_limit' }
    ) {
        InModuleScope Metra -Parameters @{ Code = $Code } {
            param($Code)
            $res = [PSCustomObject]@{
                ok = $false; errorCode = $Code; message = 'x'; errorDetail = 'refused'; keyRoot = 'personal'
                keyHint = 'HINT-SKIP .\metra.ps1 keys set -Root personal -Force'
                keyRetry = [PSCustomObject]@{ attempted = $false; fromRoot = 'personal'; toRoot = $null; firstError = $Code }
            }
            $m = Get-MetraAskEngineFailureMessage -EngineResult $res
            $m | Should -Match 'retries once with the other root''s stored key on this error, but skipped it: the work root has no usable stored key, or it is the same key'
            $m | Should -Match 'HINT-SKIP'
            $m | Should -Match ([regex]::Escape('keys set -Root personal -Force'))
            $m | Should -Not -Match 'Both roots were tried'
        }
    }

    It 'failure message for cursor_auth_error with an unattempted legacy keyRetry still says it did not switch' {
        InModuleScope Metra {
            $res = [PSCustomObject]@{
                ok = $false; errorCode = 'cursor_auth_error'; message = 'x'; errorDetail = 'refused'; keyRoot = 'personal'
                keyHint = 'HINT-AUTH .\metra.ps1 keys set -Root personal -Force'
                keyRetry = [PSCustomObject]@{ attempted = $false; fromRoot = 'personal'; toRoot = $null; firstError = 'cursor_auth_error' }
            }
            $m = Get-MetraAskEngineFailureMessage -EngineResult $res
            $m | Should -Match 'did not switch to the other root''s key: that happens only when a key is out of usage or billing'
            $m | Should -Match 'HINT-AUTH'
            $m | Should -Not -Match 'retries once with the other root'
        }
    }

    It 'failure message with no retry record describes the one-time retry and the fallback fix' {
        InModuleScope Metra {
            $m = Get-MetraAskEngineFailureMessage -EngineResult ([PSCustomObject]@{ ok = $false; errorCode = 'cursor_usage_limit'; message = 'x'; errorDetail = 'quota'; keyRoot = 'work' })
            $m | Should -Match 'retries the request once with the other root''s stored key \(never env or CURSOR_API_KEY\)'
            $m | Should -Match ([regex]::Escape('keys set -Root work -Force'))
            $m | Should -Match 'ask recommend'
        }
    }

    It 'never retries more than once: when the work retry also fails, it stops and names both roots' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{ enabled = $true; engine = 'cursor'; model = ''; cursorPort = 7399; cursorModel = ''; cursorOptimizeFor = 'cost' }
            }
            Mock Invoke-MetraAskSecretsScrubText {
                [PSCustomObject]@{ Refuse = $false; Reason = $null; Notice = $null; Matched = $false; Text = 'hi'; Kinds = @() }
            }
            Mock Invoke-MetraAskSecretsScrubObject {
                [PSCustomObject]@{ Refuse = $false; Reason = $null; Notice = $null; Matched = $false; Value = @{}; Kinds = @() }
            }
            Mock Start-MetraAskCursorSidecar { $true }
            Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $true; Root = 'personal'; Key = 'personal-key'; Code = $null; Message = $null } } -ParameterFilter { $Root -eq 'personal' }
            Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $true; Root = 'work'; Key = 'work-key'; Code = $null; Message = $null } } -ParameterFilter { $Root -eq 'work' }
            $script:askKeys = @()
            Mock Invoke-RestMethod {
                param($Uri, $Method, $Body, $ContentType, $TimeoutSec, $Headers)
                $script:askKeys += [string]$Headers['X-Metra-Api-Key']
                return [PSCustomObject]@{ status = 'error'; message = 'refused'; errorCode = 'cursor_usage_limit' }
            }
            $r = Invoke-MetraAskEngine -Prompt 'hi' -Cwd (Get-MetraRoot) -KeyRoot 'personal' -WarningAction SilentlyContinue
            $r.ok | Should -BeFalse
            $r.errorCode | Should -Be 'cursor_usage_limit'
            @($script:askKeys) | Should -Be @('personal-key', 'work-key')
            Should -Invoke Invoke-RestMethod -Times 2 -Exactly
            $r.keyRoot | Should -Be 'work'
            $r.keyHint | Should -Match 'personal key hit cursor_usage_limit and the one retry with the work key also failed'
            $r.keyHint | Should -Match 'keys set -Root work -Force'
        }
    }

    It 'cursor <Code> does not retry when the other root has <Case>, and names the failing root' -ForEach @(
        @{ Code = 'cursor_usage_limit'; Case = 'no stored key'; Other = 'missing' }
        @{ Code = 'cursor_billing_limit'; Case = 'no stored key'; Other = 'missing' }
        @{ Code = 'cursor_billing_limit'; Case = 'the same key'; Other = 'same' }
        @{ Code = 'cursor_usage_limit'; Case = 'the same key'; Other = 'same' }
    ) {
        InModuleScope Metra -Parameters @{ Code = $Code; Other = $Other } {
            param($Code, $Other)
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{ enabled = $true; engine = 'cursor'; model = ''; cursorPort = 7399; cursorModel = ''; cursorOptimizeFor = 'cost' }
            }
            Mock Invoke-MetraAskSecretsScrubText {
                [PSCustomObject]@{ Refuse = $false; Reason = $null; Notice = $null; Matched = $false; Text = 'hi'; Kinds = @() }
            }
            Mock Invoke-MetraAskSecretsScrubObject {
                [PSCustomObject]@{ Refuse = $false; Reason = $null; Notice = $null; Matched = $false; Value = @{}; Kinds = @() }
            }
            Mock Start-MetraAskCursorSidecar { $true }
            Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $true; Root = 'personal'; Key = 'personal-key'; Code = $null; Message = $null } } -ParameterFilter { $Root -eq 'personal' }
            if ($Other -eq 'missing') {
                Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $false; Root = 'work'; Key = $null; Code = 'key_missing'; Message = 'No Cursor key is stored for the work root.' } } -ParameterFilter { $Root -eq 'work' }
            }
            else {
                Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $true; Root = 'work'; Key = 'personal-key'; Code = $null; Message = $null } } -ParameterFilter { $Root -eq 'work' }
            }
            $script:askKeys = @()
            $script:retryCode = $Code
            Mock Invoke-RestMethod {
                param($Uri, $Method, $Body, $ContentType, $TimeoutSec, $Headers)
                $script:askKeys += [string]$Headers['X-Metra-Api-Key']
                return [PSCustomObject]@{ status = 'error'; message = 'refused'; errorCode = $script:retryCode }
            }
            $r = Invoke-MetraAskEngine -Prompt 'hi' -Cwd (Get-MetraRoot) -KeyRoot 'personal' -WarningVariable warn -WarningAction SilentlyContinue
            $r.ok | Should -BeFalse
            $r.errorCode | Should -Be $Code
            @($script:askKeys) | Should -Be @('personal-key')
            Should -Invoke Invoke-RestMethod -Times 1 -Exactly
            $r.keyRetry.attempted | Should -BeFalse
            $r.keyRoot | Should -Be 'personal'
            $r.keyHint | Should -Match 'keys set -Root personal -Force'
            @($warn).Count | Should -Be 0
            (Get-MetraAskEngineFailureMessage -EngineResult $r) | Should -Match 'Root personal'
        }
    }

    It 'a refused <Root> key never switches to the other root' -ForEach @(@{ Root = 'work' }, @{ Root = 'personal' }) {
        InModuleScope Metra -Parameters @{ KeyRoot = $Root } {
            param($KeyRoot)
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{ enabled = $true; engine = 'cursor'; model = ''; cursorPort = 7399; cursorModel = ''; cursorOptimizeFor = 'cost' }
            }
            Mock Start-MetraAskCursorSidecar { $true }
            Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $true; Root = $Root; Key = "$Root-key"; Code = $null; Message = $null } }
            $script:askKeys = @()
            Mock Invoke-RestMethod {
                param($Uri, $Method, $Body, $ContentType, $TimeoutSec, $Headers)
                $script:askKeys += [string]$Headers['X-Metra-Api-Key']
                return [PSCustomObject]@{ status = 'error'; message = 'refused'; errorCode = 'cursor_auth_error' }
            }
            $r = Invoke-MetraAskEngine -Prompt 'hi' -Cwd (Get-MetraRoot) -KeyRoot $KeyRoot -WarningVariable warn -WarningAction SilentlyContinue
            $r.errorCode | Should -Be 'cursor_auth_error'
            @($script:askKeys) | Should -Be @("$KeyRoot-key")
            $r.keyRoot | Should -Be $KeyRoot
            Get-MetraProp -Object $r -Name 'keyRetry' -Default $null | Should -BeNullOrEmpty
            @($warn).Count | Should -Be 0
            $m = Get-MetraAskEngineFailureMessage -EngineResult $r
            $m | Should -Match 'did not switch to the other root'
            $m | Should -Match 'ask engine restart'
            $m | Should -Match "keys set -Root $KeyRoot -Force"
        }
    }

    It 'a plain missing project key never falls back to the other root' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{ enabled = $true; engine = 'cursor'; model = ''; cursorPort = 7399; cursorModel = ''; cursorOptimizeFor = 'cost' }
            }
            Mock Invoke-MetraAskSecretsScrubText {
                [PSCustomObject]@{ Refuse = $false; Reason = $null; Notice = $null; Matched = $false; Text = 'hi'; Kinds = @() }
            }
            Mock Invoke-MetraAskSecretsScrubObject {
                [PSCustomObject]@{ Refuse = $false; Reason = $null; Notice = $null; Matched = $false; Value = @{}; Kinds = @() }
            }
            Mock Start-MetraAskCursorSidecar { $true }
            Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $false; Root = 'personal'; Key = $null; Code = 'key_missing'; Message = 'No Cursor key is stored for the personal root.' } } -ParameterFilter { $Root -eq 'personal' }
            Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $true; Root = 'work'; Key = 'work-key'; Code = $null; Message = $null } } -ParameterFilter { $Root -eq 'work' }
            Mock Invoke-RestMethod { throw 'should not post without the project key' }
            $r = Invoke-MetraAskEngine -Prompt 'hi' -Cwd (Get-MetraRoot) -KeyRoot 'personal'
            $r.errorCode | Should -Be 'key_missing'
            Should -Invoke Invoke-RestMethod -Times 0
            Should -Invoke Resolve-MetraCursorKey -Times 0 -ParameterFilter { $Root -eq 'work' }
        }
    }

    It 'failure message never prints keys set -Root work|personal (<Code>)' -ForEach @(
        @{ Code = 'cursor_auth_error' }
        @{ Code = 'cursor_usage_limit' }
        @{ Code = 'cursor_billing_limit' }
    ) {
        InModuleScope Metra -Parameters @{ Code = $Code } {
            param($Code)
            $known = Get-MetraAskEngineFailureMessage -EngineResult ([PSCustomObject]@{ ok = $false; errorCode = $Code; message = 'x'; errorDetail = 'refused'; keyRoot = 'personal' })
            $known | Should -Match ([regex]::Escape('keys set -Root personal -Force'))
            $known | Should -Not -Match 'Root work'
            $known | Should -Not -Match ([regex]::Escape('work|personal'))
            $unknown = Get-MetraAskEngineFailureMessage -EngineResult ([PSCustomObject]@{ ok = $false; errorCode = $Code; message = 'x'; errorDetail = 'refused' })
            $unknown | Should -Match ([regex]::Escape('keys set -Root work -Force'))
            $unknown | Should -Match ([regex]::Escape('keys set -Root personal -Force'))
            $unknown | Should -Not -Match ([regex]::Escape('work|personal'))
        }
    }

    It 'work and personal projects each send only their own key to the shared sidecar' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{ enabled = $true; engine = 'cursor'; model = ''; cursorPort = 7399; cursorModel = ''; cursorOptimizeFor = 'cost' }
            }
            Mock Invoke-MetraAskSecretsScrubText {
                [PSCustomObject]@{ Refuse = $false; Reason = $null; Notice = $null; Matched = $false; Text = 'hi'; Kinds = @() }
            }
            Mock Invoke-MetraAskSecretsScrubObject {
                [PSCustomObject]@{ Refuse = $false; Reason = $null; Notice = $null; Matched = $false; Value = @{}; Kinds = @() }
            }
            Mock Start-MetraAskCursorSidecar { $true }
            Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $true; Root = 'work'; Key = 'work-key'; Code = $null; Message = $null } } -ParameterFilter { $Path -eq 'C:\proj\work-thing' }
            Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $true; Root = 'personal'; Key = 'personal-key'; Code = $null; Message = $null } } -ParameterFilter { $Path -eq 'C:\proj\home-thing' }
            $script:askKeys = @()
            Mock Invoke-RestMethod {
                param($Uri, $Method, $Body, $ContentType, $TimeoutSec, $Headers)
                $script:askKeys += [string]$Headers['X-Metra-Api-Key']
                return [PSCustomObject]@{ status = 'finished'; message = 'done' }
            }
            (Invoke-MetraAskEngine -Prompt 'hi' -Cwd 'C:\proj\work-thing').ok | Should -BeTrue
            (Invoke-MetraAskEngine -Prompt 'hi' -Cwd 'C:\proj\home-thing').ok | Should -BeTrue
            @($script:askKeys) | Should -Be @('work-key', 'personal-key')
        }
    }

    It 'cursor call for a project outside both roots stops with root_unresolved' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{ enabled = $true; engine = 'cursor'; model = ''; cursorPort = 7399; cursorModel = ''; cursorOptimizeFor = 'cost' }
            }
            Mock Invoke-MetraAskSecretsScrubText {
                [PSCustomObject]@{ Refuse = $false; Reason = $null; Notice = $null; Matched = $false; Text = 'hi'; Kinds = @() }
            }
            Mock Invoke-MetraAskSecretsScrubObject {
                [PSCustomObject]@{ Refuse = $false; Reason = $null; Notice = $null; Matched = $false; Value = @{}; Kinds = @() }
            }
            Mock Start-MetraAskCursorSidecar { $true }
            Mock Resolve-MetraAiKeyRootForPath { $null }
            Mock Invoke-RestMethod { throw 'should not post' }
            $r = Invoke-MetraAskEngine -Prompt 'hi' -Cwd 'C:\nowhere\thing'
            $r.errorCode | Should -Be 'root_unresolved'
            $r.error | Should -Be 'key_missing'
            $r.keyProblem | Should -Be 'root_unresolved'
            $r.retryClass | Should -Be 'credential'
            (Test-MetraAskCredentialFailure -EngineResult $r) | Should -BeTrue
            Should -Invoke Invoke-RestMethod -Times 0
        }
    }

    It 'cursor model unavailable does not retry with the other root key' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{ enabled = $true; engine = 'cursor'; model = ''; cursorPort = 7399; cursorModel = ''; cursorOptimizeFor = 'cost' }
            }
            Mock Invoke-MetraAskSecretsScrubText {
                [PSCustomObject]@{ Refuse = $false; Reason = $null; Notice = $null; Matched = $false; Text = 'hi'; Kinds = @() }
            }
            Mock Invoke-MetraAskSecretsScrubObject {
                [PSCustomObject]@{ Refuse = $false; Reason = $null; Notice = $null; Matched = $false; Value = @{}; Kinds = @() }
            }
            Mock Start-MetraAskCursorSidecar { $true }
            Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $true; Root = 'work'; Key = 'work-key'; Code = $null; Message = $null } }
            Mock Read-MetraAiKey { 'personal-key' }
            Mock Invoke-RestMethod {
                param($Uri, $Method, $Body, $ContentType, $TimeoutSec, $Headers)
                return [PSCustomObject]@{ status = 'error'; message = 'model unavailable'; errorCode = 'cursor_model_unavailable' }
            }
            $r = Invoke-MetraAskEngine -Prompt 'hi' -Cwd (Get-MetraRoot) -KeyRoot 'work'
            $r.ok | Should -BeFalse
            $r.errorCode | Should -Be 'cursor_model_unavailable'
            Should -Invoke Invoke-RestMethod -Times 1
            Should -Invoke Read-MetraAiKey -Times 0
        }
    }

    It 'unsupported engine returns safe error result' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{ enabled = $true; engine = 'weird'; model = '' }
            }
            Mock Invoke-MetraAskSecretsScrubText {
                [PSCustomObject]@{
                    Refuse = $false; Reason = $null; Notice = $null
                    Matched = $false; Text = 'hi'; Kinds = @()
                }
            }
            Mock Invoke-MetraAskSecretsScrubObject {
                [PSCustomObject]@{
                    Refuse = $false; Reason = $null; Notice = $null
                    Matched = $false; Value = @{}; Kinds = @()
                }
            }
            $r = Invoke-MetraAskEngine -Prompt 'hi' -Cwd (Get-MetraRoot)
            $r.error | Should -Be 'engine_unsupported:weird'
            $r.ok | Should -BeFalse
        }
    }

    It 'raw exception messages become engine_request_failed' {
        InModuleScope Metra {
            $safe = ConvertTo-MetraAskEngineSafeError -ErrorMessage 'The remote server returned an error: (401) Unauthorized at https://internal-gw.corp/v1'
            $safe.Code | Should -Be 'engine_request_failed'
            $safe.Message | Should -Be 'Ask engine request failed.'
        }
    }
}

Describe 'Ask engine lifecycle and routing' {
    It 'stop ignores missing pid file' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{ cursorPort = 17999; engine = 'cursor' }
            }
            Mock Get-MetraAskEnginePidFile { Join-Path $env:TEMP ('metra-ask-missing-pid-' + [guid]::NewGuid().ToString('N') + '.pid') }
            { Stop-MetraAskEngine -Port 17999 } | Should -Not -Throw
        }
    }

    It 'stop does not kill current process from stale pid file' {
        $pidPath = Join-Path $TestDrive ('metra-ask-self-pid.pid')
        Set-Content -LiteralPath $pidPath -Value $PID -Encoding ASCII
        InModuleScope Metra -Parameters @{ PidPath = $pidPath } {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{ cursorPort = 17998; engine = 'cursor' }
            }
            Mock Get-MetraAskEnginePidFile { $PidPath }
            { Stop-MetraAskEngine -Port 17998 } | Should -Not -Throw
            (Test-Path -LiteralPath $PidPath) | Should -BeFalse
        }
    }

    It 'Test-MetraAskCursorSidecarProcessId rejects own PID' {
        InModuleScope Metra {
            Test-MetraAskCursorSidecarProcessId -ProcessId $PID | Should -BeFalse
        }
    }

    It 'Test-MetraAskCursorSidecarProcessId fails closed when CommandLine is unavailable' {
        InModuleScope Metra {
            Mock Get-Process { [PSCustomObject]@{ ProcessName = 'node' } }
            Mock Get-CimInstance { return $null }
            Test-MetraAskCursorSidecarProcessId -ProcessId 4242 | Should -BeFalse
        }
    }

    It 'Stop-MetraAskEngine -WhatIf does not stop orphan port listeners or remove PID file' {
        InModuleScope Metra {
            $pidFile = Join-Path $env:TEMP ("ask-engine-" + [guid]::NewGuid().ToString('n') + '.pid')
            Set-Content -LiteralPath $pidFile -Value '4242' -Encoding ASCII
            Mock Get-MetraAskEnginePidFile { $pidFile }
            Mock Get-MetraAskSettings { [PSCustomObject]@{ engine = 'cursor'; cursorPort = 7381 } }
            Mock Get-MetraAskCursorSidecarListenerProcessIds { return @(4242) }
            Mock Test-MetraAskCursorSidecarProcessId { param($ProcessId) $ProcessId -eq 4242 }
            Mock Stop-Process { throw 'Stop-Process should not run under WhatIf' }
            try {
                { Stop-MetraAskEngine -IncludePortListeners -WhatIf } | Should -Not -Throw
                Should -Invoke Stop-Process -Times 0
                Test-Path -LiteralPath $pidFile | Should -BeTrue
            }
            finally {
                Remove-Item -LiteralPath $pidFile -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'Get-MetraAskRouteCwd matches project names case-insensitively' {
        $projPath = Join-Path $TestDrive 'TicketTrackerProj'
        New-Item -ItemType Directory -Path $projPath -Force | Out-Null
        InModuleScope Metra -Parameters @{ ProjPath = $projPath } {
            Mock Get-MetraProjects {
                @([PSCustomObject]@{ Name = 'TicketTracker'; Path = $ProjPath })
            }
            $cwd = Get-MetraAskRouteCwd -Where 'tickettracker' -MetraRoot 'C:\Projects\_meta'
            $cwd | Should -Be $ProjPath
        }
    }

    It 'cursor selected + healthy start does not Start-Process' {
        InModuleScope Metra {
            Mock Get-MetraAskCapability {
                [PSCustomObject]@{
                    selected = $true
                    available = $true
                    engine = 'cursor'
                    reason = 'ok'
                }
            }
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{
                    engine = 'cursor'; cursorPort = 7381
                    cursorModel = 'auto-smart'; cursorOptimizeFor = 'cost'
                }
            }
            Mock Invoke-MetraAskCursorSidecarEnsure { $true }
            Mock Start-Process { throw 'Start-Process should not run when Ensure is mocked' }
            $cap = Start-MetraAskEngine
            $cap.available | Should -BeTrue
            Should -Invoke Invoke-MetraAskCursorSidecarEnsure -Times 1
            Should -Invoke Start-Process -Times 0
        }
    }

    It 'Initialize-MetraAskEngineSpawnLogs rotates non-empty stderr to .1' {
        $drive = $TestDrive
        InModuleScope Metra -Parameters @{ Drive = $drive } {
            $dir = Join-Path $Drive 'ask-log-rotate'
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            $err = Join-Path $dir 'ask-engine-17381.err.log'
            $out = Join-Path $dir 'ask-engine-17381.out.log'
            Set-Content -LiteralPath $err -Value "EADDRINUSE prior" -Encoding utf8
            # Truly empty stdout (Set-Content '' still writes a newline / BOM on Windows).
            [System.IO.File]::WriteAllBytes($out, [byte[]]@())
            Mock Get-MetraAskEngineLogPath {
                param($Port, $Stream)
                if ($Stream -eq 'stdout') { return $out }
                return $err
            }
            Initialize-MetraAskEngineSpawnLogs -Port 17381
            (Test-Path -LiteralPath "$err.1") | Should -BeTrue
            (Get-Content -LiteralPath "$err.1" -Raw) | Should -Match 'EADDRINUSE'
            (Test-Path -LiteralPath $err) | Should -BeFalse
            (Test-Path -LiteralPath "$out.1") | Should -BeFalse
            (Test-Path -LiteralPath $out) | Should -BeTrue
        }
    }

    It 'Sync-MetraAskEnginePidFile writes the live listener PID' {
        $pidFile = Join-Path $TestDrive 'ask-engine-sync.pid'
        Set-Content -LiteralPath $pidFile -Value '111' -Encoding ASCII
        InModuleScope Metra -Parameters @{ PidFile = $pidFile } {
            Mock Get-MetraAskEnginePidFile { $PidFile }
            Mock Get-MetraAskCursorSidecarListenerProcessIds { return @(26164) }
            $chosen = Sync-MetraAskEnginePidFile -Port 7381
            $chosen | Should -Be 26164
            (Get-Content -LiteralPath $PidFile -Raw).Trim() | Should -Be '26164'
        }
    }

    It 'Clear-MetraAskEngineStalePidFile removes dead recorded PID' {
        $pidFile = Join-Path $TestDrive 'ask-engine-stale.pid'
        Set-Content -LiteralPath $pidFile -Value '55496' -Encoding ASCII
        InModuleScope Metra -Parameters @{ PidFile = $pidFile } {
            Mock Get-MetraAskEnginePidFile { $PidFile }
            Mock Get-Process { $null }
            Clear-MetraAskEngineStalePidFile -Port 7381
            (Test-Path -LiteralPath $PidFile) | Should -BeFalse
        }
    }

    It 'Ensure adopts healthy port without Start-Process and syncs PID' {
        InModuleScope Metra {
            Mock Test-MetraAskCursorPortHealth { $true }
            Mock Sync-MetraAskEnginePidFile { return 26164 }
            Mock Start-Process { throw 'Start-Process should not run when port is healthy' }
            $ok = Invoke-MetraAskCursorSidecarEnsure -CursorPort 7381
            $ok | Should -BeTrue
            Should -Invoke Sync-MetraAskEnginePidFile -Times 1
            Should -Invoke Start-Process -Times 0
        }
    }

    It 'Ensure does not write PID before health when spawn stays unhealthy' {
        $pidFile = Join-Path $TestDrive 'ask-engine-no-premature-pid.pid'
        $drive = $TestDrive
        if (Test-Path -LiteralPath $pidFile) { Remove-Item -LiteralPath $pidFile -Force }
        InModuleScope Metra -Parameters @{ PidFile = $pidFile; Drive = $drive } {
            Mock Test-MetraAskCursorPortHealth { $false }
            Mock Wait-MetraAskCursorPortHealth { $false }
            Mock Get-MetraAskCursorSidecarListenerProcessIds { return @() }
            Mock Get-MetraAskCursorForeignListenerProcessIds { return @() }
            Mock Get-MetraAskNodePath { 'C:\fake\node.exe' }
            Mock Get-MetraAskCursorSidecarPath { 'C:\fake\server.mjs' }
            Mock Test-MetraAnyCursorKeyResolves { $true }; Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $true; Root = 'work'; Key = 'test-key'; Code = $null; Message = $null } }
            Mock Test-MetraAskCursorSidecarDeps { $true }
            Mock Clear-MetraAskEngineStalePidFile { }
            Mock Initialize-MetraAskEngineSpawnLogs { }
            Mock Get-MetraAskEngineLogPath {
                param($Port, $Stream)
                Join-Path $Drive ("spawn-$Stream.log")
            }
            Mock Get-MetraAskEnginePidFile { $PidFile }
            Mock Write-MetraAskEnginePidFile { throw 'PID must not be written before health' }
            Mock Sync-MetraAskEnginePidFile { return $null }
            Mock Start-Process {
                [PSCustomObject]@{ Id = 99901; HasExited = $true }
            }
            Mock Test-MetraAskCursorSidecarProcessId { $false }
            $ok = Invoke-MetraAskCursorSidecarEnsure -CursorPort 17382
            $ok | Should -BeFalse
            Should -Invoke Write-MetraAskEnginePidFile -Times 0
            (Test-Path -LiteralPath $PidFile) | Should -BeFalse
        }
    }

    It 'Ensure adopts when spawn loses the port race to an existing Metra listener' {
        $drive = $TestDrive
        InModuleScope Metra -Parameters @{ Drive = $drive } {
            Mock Test-MetraAskCursorPortHealth { $false }
            Mock Wait-MetraAskCursorPortHealth {
                param($Port, $TimeoutSec)
                # First wait (after spawn) fails; second wait (adopt) succeeds.
                if ($TimeoutSec -le 5) { return $true }
                return $false
            }
            $script:ListenerPhase = 0
            Mock Get-MetraAskCursorSidecarListenerProcessIds {
                $script:ListenerPhase++
                if ($script:ListenerPhase -le 1) { return @() }
                return @(26164)
            }
            Mock Get-MetraAskCursorForeignListenerProcessIds { return @() }
            Mock Get-MetraAskNodePath { 'C:\fake\node.exe' }
            Mock Get-MetraAskCursorSidecarPath { 'C:\fake\server.mjs' }
            Mock Test-MetraAnyCursorKeyResolves { $true }; Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $true; Root = 'work'; Key = 'test-key'; Code = $null; Message = $null } }
            Mock Test-MetraAskCursorSidecarDeps { $true }
            Mock Clear-MetraAskEngineStalePidFile { }
            Mock Initialize-MetraAskEngineSpawnLogs { }
            Mock Get-MetraAskEngineLogPath { Join-Path $Drive 'race.log' }
            Mock Sync-MetraAskEnginePidFile { return 26164 }
            Mock Start-Process {
                [PSCustomObject]@{ Id = 55496; HasExited = $true }
            }
            Mock Test-MetraAskCursorSidecarProcessId { param($ProcessId) $ProcessId -eq 26164 }
            Mock Stop-Process { throw 'Stop-Process should not run for exited loser' }
            $ok = Invoke-MetraAskCursorSidecarEnsure -CursorPort 17383
            $ok | Should -BeTrue
            Should -Invoke Sync-MetraAskEnginePidFile -Times 1
        }
    }

    It 'restart stops then starts the sidecar' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings { [PSCustomObject]@{ engine = 'cursor'; cursorPort = 7381 } }
            # Desk down path: sidecar stop/start (not Restart-MetraOpsDesk).
            Mock Test-MetraOpsDeskResponding { $false }
            Mock Resolve-MetraOpsDeskBinding { [PSCustomObject]@{ Port = 7380 } }
            Mock Stop-MetraAskEngine { param($IncludePortListeners) $script:AskRestartStopped = $true; $script:AskRestartIncludePort = [bool]$IncludePortListeners }
            Mock Test-MetraAskEngineHealth { $false }
            Mock Get-MetraAskEngineRecordedProcessId { return $null }
            Mock Start-MetraAskEngine {
                $script:AskRestartStarted = $true
                return [PSCustomObject]@{ available = $true; engine = 'cursor'; reason = 'ok' }
            }
            $script:AskRestartStopped = $false
            $script:AskRestartStarted = $false
            $script:AskRestartIncludePort = $false
            $cap = Restart-MetraAskEngine -Confirm:$false
            $script:AskRestartStopped | Should -BeTrue
            $script:AskRestartIncludePort | Should -BeTrue
            $script:AskRestartStarted | Should -BeTrue
            $cap.available | Should -BeTrue
        }
    }

    It 'restart with desk up recycles Ops desk instead of orphan sidecar stop/start' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings { [PSCustomObject]@{ engine = 'cursor'; cursorPort = 7381 } }
            Mock Resolve-MetraOpsDeskBinding { [PSCustomObject]@{ Port = 7380 } }
            Mock Test-MetraOpsDeskResponding { $true }
            Mock Restart-MetraOpsDesk {
                $script:AskRestartDeskRecycled = $true
                return [PSCustomObject]@{ restarted = $true; childPid = 4242; port = 7380 }
            }
            Mock Get-MetraAskCapability {
                return [PSCustomObject]@{ available = $true; engine = 'cursor'; reason = 'ok' }
            }
            Mock Stop-MetraAskEngine { throw 'Stop-MetraAskEngine should not run when desk recycle owns Ask' }
            Mock Start-MetraAskEngine { throw 'Start-MetraAskEngine should not run when desk recycle owns Ask' }
            $script:AskRestartDeskRecycled = $false
            $cap = Restart-MetraAskEngine -Confirm:$false
            $script:AskRestartDeskRecycled | Should -BeTrue
            $cap.available | Should -BeTrue
        }
    }

    It 'restart -SidecarOnly with desk up stops/starts sidecar and does not recycle Ops desk' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings { [PSCustomObject]@{ engine = 'cursor'; cursorPort = 7381 } }
            Mock Resolve-MetraOpsDeskBinding { [PSCustomObject]@{ Port = 7380 } }
            Mock Test-MetraOpsDeskResponding { $true }
            Mock Restart-MetraOpsDesk { throw 'Restart-MetraOpsDesk should not run for -SidecarOnly' }
            Mock Stop-MetraAskEngine { param($IncludePortListeners) $script:AskRestartStopped = $true; $script:AskRestartIncludePort = [bool]$IncludePortListeners }
            Mock Test-MetraAskEngineHealth { $false }
            Mock Get-MetraAskEngineRecordedProcessId { return $null }
            Mock Start-MetraAskEngine {
                $script:AskRestartStarted = $true
                return [PSCustomObject]@{ available = $true; engine = 'cursor'; reason = 'ok' }
            }
            $script:AskRestartStopped = $false
            $script:AskRestartStarted = $false
            $script:AskRestartIncludePort = $false
            $cap = Restart-MetraAskEngine -SidecarOnly -Confirm:$false
            $script:AskRestartStopped | Should -BeTrue
            $script:AskRestartIncludePort | Should -BeTrue
            $script:AskRestartStarted | Should -BeTrue
            $cap.available | Should -BeTrue
            Should -Invoke Restart-MetraOpsDesk -Times 0
        }
    }

    It 'cursor_auth_error is a credential failure and is not sidecar-restartable' {
        InModuleScope Metra {
            $authFail = [PSCustomObject]@{
                ok            = $false
                status        = 'error'
                error         = 'engine_request_failed'
                errorCode     = 'cursor_auth_error'
                errorDetail   = 'Authentication error If you are logged in, try logging out and back in.'
                retryClass    = 'model_error'
                message       = 'The Ask engine run failed: Authentication error If you are logged in, try logging out and back in.'
                secretsRefuse = $false
            }
            (Test-MetraAskCredentialFailure -EngineResult $authFail) | Should -BeTrue
            (Test-MetraAskSidecarRestartableFailure -EngineResult $authFail) | Should -BeFalse
        }
    }

    It 'publishes the resolver code <Code> as errorCode and treats it as a credential failure' -ForEach @(
        @{ Code = 'key_missing' }
        @{ Code = 'key_shape' }
        @{ Code = 'key_profile_mismatch' }
        @{ Code = 'root_unresolved' }
    ) {
        InModuleScope Metra -Parameters @{ Code = $Code } {
            param($Code)
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{ enabled = $true; engine = 'cursor'; model = ''; cursorPort = 7399; cursorModel = ''; cursorOptimizeFor = 'cost' }
            }
            Mock Invoke-MetraAskSecretsScrubText {
                [PSCustomObject]@{ Refuse = $false; Reason = $null; Notice = $null; Matched = $false; Text = 'hi'; Kinds = @() }
            }
            Mock Invoke-MetraAskSecretsScrubObject {
                [PSCustomObject]@{ Refuse = $false; Reason = $null; Notice = $null; Matched = $false; Value = @{}; Kinds = @() }
            }
            Mock Start-MetraAskCursorSidecar { throw 'should not start for a key failure' }
            Mock Invoke-RestMethod { throw 'should not post' }
            $script:testCode = $Code
            Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $false; Root = 'work'; Key = $null; Code = $script:testCode; Message = "problem $script:testCode" } }
            $r = Invoke-MetraAskEngine -Prompt 'hi' -Cwd 'C:\proj\thing'
            $r.errorCode | Should -Be $Code
            $r.keyProblem | Should -Be $Code
            $r.retryClass | Should -Be 'credential'
            $r.message | Should -Be "problem $Code"
            (Test-MetraAskCredentialFailure -EngineResult $r) | Should -BeTrue
            (Test-MetraAskSidecarRestartableFailure -EngineResult $r) | Should -BeFalse
            # The code alone (no keyProblem, no message wording) is enough.
            (Test-MetraAskCredentialFailure -EngineResult ([PSCustomObject]@{ ok = $false; errorCode = $Code })) | Should -BeTrue
            Should -Invoke Invoke-RestMethod -Times 0
        }
    }

    It 'auth wording without errorCode is still not sidecar-restartable' {
        InModuleScope Metra {
            $authFail = [PSCustomObject]@{
                ok            = $false
                status        = 'error'
                error         = 'engine_request_failed'
                errorCode     = ''
                errorDetail   = 'Authentication error If you are logged in, try logging out and back in.'
                retryClass    = 'model_error'
                message       = 'Authentication error If you are logged in, try logging out and back in.'
                secretsRefuse = $false
            }
            (Test-MetraAskCredentialFailure -EngineResult $authFail) | Should -BeTrue
            (Test-MetraAskSidecarRestartableFailure -EngineResult $authFail) | Should -BeFalse
        }
    }

    It 'Stop-MetraAskEngine can stop orphan port listeners when PID file is missing' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings { [PSCustomObject]@{ engine = 'cursor'; cursorPort = 7381 } }
            Mock Get-MetraAskCursorSidecarListenerProcessIds { return @(4242) }
            Mock Test-MetraAskCursorSidecarProcessId { param($ProcessId) $ProcessId -eq 4242 }
            Mock Stop-Process { param($Id) $script:AskStoppedPid = $Id }
            $script:AskStoppedPid = $null
            Stop-MetraAskEngine -IncludePortListeners
            $script:AskStoppedPid | Should -Be 4242
        }
    }

    It 'restart is a no-op when Ask engine is not cursor' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings { [PSCustomObject]@{ engine = 'ollama'; cursorPort = 7381 } }
            Mock Get-MetraAskCapability { [PSCustomObject]@{ available = $true; engine = 'ollama'; reason = 'ok' } }
            Mock Stop-MetraAskEngine { throw 'Stop-MetraAskEngine should not run for non-cursor restart' }
            Mock Start-MetraAskEngine { throw 'Start-MetraAskEngine should not run for non-cursor restart' }
            $cap = Restart-MetraAskEngine -Confirm:$false
            $cap.engine | Should -Be 'ollama'
            Should -Invoke Stop-MetraAskEngine -Times 0
            Should -Invoke Start-MetraAskEngine -Times 0
        }
    }

    It 'ask engine restart routes through Invoke-MetraAskEngineCommand' {
        InModuleScope Metra {
            Mock Restart-MetraAskEngine {
                return [PSCustomObject]@{ available = $true; engine = 'cursor'; reason = 'ok' }
            }
            $r = Invoke-MetraAskEngineCommand -Subcommand 'engine' -ArgsRest @('restart')
            $r.available | Should -BeTrue
            Should -Invoke Restart-MetraAskEngine -Times 1
        }
    }

    It 'ask engine restart -SidecarOnly forwards switch to Restart-MetraAskEngine' {
        InModuleScope Metra {
            $script:GotSidecarOnly = $false
            Mock Restart-MetraAskEngine {
                param($SidecarOnly)
                $script:GotSidecarOnly = [bool]$SidecarOnly
                return [PSCustomObject]@{ available = $true; engine = 'cursor'; reason = 'ok' }
            }
            $r = Invoke-MetraAskEngineCommand -Subcommand 'engine' -ArgsRest @('restart', '-SidecarOnly', '-Confirm:$false')
            $r.available | Should -BeTrue
            $script:GotSidecarOnly | Should -BeTrue
            Should -Invoke Restart-MetraAskEngine -Times 1
        }
    }

    It 'ask engine restart -WhatIf forwards ShouldProcess without stopping the sidecar' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{
                    enabled = $true; engine = 'cursor'; model = 'composer-2.5'
                    cursorPort = 7381; cursorModel = 'composer-2.5'; cursorOptimizeFor = 'cost'
                    ollamaBaseUrl = 'http://127.0.0.1:11434'; ollamaModel = 'qwen'; ollamaSizeBand = 'medium'
                    enterpriseBaseUrl = ''; enterpriseModel = ''; enterpriseApiKeyEnv = 'X'; enterpriseRequireApiKey = $false
                    enterpriseConfigured = $false; llamacppBaseUrl = 'http://127.0.0.1:8080'; llamacppModel = 'x'
                    metraRoot = (Get-MetraRoot)
                }
            }
            Mock Stop-MetraAskEngine { throw 'Stop-MetraAskEngine should not run under WhatIf' }
            Mock Start-MetraAskEngine { throw 'Start-MetraAskEngine should not run under WhatIf' }
            Mock Get-MetraAskCapability { [PSCustomObject]@{ available = $true; reason = 'ok' } }
            $r = Invoke-MetraAskEngineCommand -Subcommand 'engine' -ArgsRest @('restart') -WhatIf
            $r.reason | Should -Be 'restart_cancelled'
            $r.available | Should -BeFalse
            Should -Invoke Stop-MetraAskEngine -Times 0
            Should -Invoke Start-MetraAskEngine -Times 0
        }
    }
}

Describe 'Ask cursor response conversion' {
    It 'maps sidecar status error to ok false' {
        InModuleScope Metra {
            $settings = [PSCustomObject]@{ engine = 'cursor'; model = 'composer-2.5' }
            $response = [PSCustomObject]@{
                status  = 'error'
                message = 'The Ask engine run failed. Try again, or use Classify for routing only.'
                engine  = 'cursor'
                model   = 'composer-2.5'
                sessionId = 's1'
            }
            $promptScrub = [PSCustomObject]@{ Matched = $false; Text = 'test'; Notice = $null; Kinds = @() }
            $ctxScrub = [PSCustomObject]@{ Matched = $false; Notice = $null; Kinds = @() }
            $r = Convert-MetraAskCursorResponse -Response $response -Settings $settings -SessionId 's1' -PromptScrub $promptScrub -CtxScrub $ctxScrub
            $r.ok | Should -BeFalse
            $r.status | Should -Be 'error'
            $r.error | Should -Be 'engine_request_failed'
            $r.message | Should -Match 'Ask engine run failed'
        }
    }

    It 'maps sidecar status finished to ok true' {
        InModuleScope Metra {
            $settings = [PSCustomObject]@{ engine = 'cursor'; model = 'composer-2.5' }
            $response = [PSCustomObject]@{
                status  = 'finished'
                message = '{"findings":[]}'
                engine  = 'cursor'
                model   = 'composer-2.5'
                sessionId = 's1'
            }
            $promptScrub = [PSCustomObject]@{ Matched = $false; Text = 'test'; Notice = $null; Kinds = @(); Refuse = $false }
            $ctxScrub = [PSCustomObject]@{ Matched = $false; Notice = $null; Kinds = @(); Refuse = $false }
            Mock Invoke-MetraAskSecretsScrubText { param($Text) [PSCustomObject]@{ Text = $Text; Matched = $false; Notice = $null; Kinds = @(); Refuse = $false; Reason = $null } }
            $r = Convert-MetraAskCursorResponse -Response $response -Settings $settings -SessionId 's1' -PromptScrub $promptScrub -CtxScrub $ctxScrub
            $r.ok | Should -BeTrue
            $r.status | Should -Be 'finished'
        }
    }

    It 'refuses when output scrub detects private-key material on finished status' {
        InModuleScope Metra {
            $settings = [PSCustomObject]@{ engine = 'cursor'; model = 'composer-2.5' }
            $response = [PSCustomObject]@{
                status    = 'finished'
                message   = '-----BEGIN PRIVATE KEY-----'
                engine    = 'cursor'
                model     = 'composer-2.5'
                sessionId = 's1'
            }
            $promptScrub = [PSCustomObject]@{ Matched = $false; Text = 'test'; Notice = $null; Kinds = @(); Refuse = $false }
            $ctxScrub = [PSCustomObject]@{ Matched = $false; Notice = $null; Kinds = @(); Refuse = $false }
            Mock Invoke-MetraAskSecretsScrubText {
                param($Text)
                if ($Text -match 'PRIVATE KEY') {
                    return [PSCustomObject]@{
                        Text   = ''
                        Matched = $true
                        Notice = 'blocked output key'
                        Kinds  = @('pem_private_key')
                        Refuse = $true
                        Reason = 'pem_private_key'
                    }
                }
                return [PSCustomObject]@{ Text = $Text; Matched = $false; Notice = $null; Kinds = @(); Refuse = $false; Reason = $null }
            }
            $r = Convert-MetraAskCursorResponse -Response $response -Settings $settings -SessionId 's1' -PromptScrub $promptScrub -CtxScrub $ctxScrub
            $r.ok | Should -BeFalse
            $r.status | Should -Be 'refused'
            $r.error | Should -Be 'secrets_refuse'
        }
    }

    It 'maps missing sidecar status to ok false' {
        InModuleScope Metra {
            $settings = [PSCustomObject]@{ engine = 'cursor'; model = 'composer-2.5' }
            $response = [PSCustomObject]@{
                message = 'partial payload'
                engine  = 'cursor'
                model   = 'composer-2.5'
                sessionId = 's1'
            }
            $promptScrub = [PSCustomObject]@{ Matched = $false; Text = 'test'; Notice = $null; Kinds = @() }
            $ctxScrub = [PSCustomObject]@{ Matched = $false; Notice = $null; Kinds = @() }
            $r = Convert-MetraAskCursorResponse -Response $response -Settings $settings -SessionId 's1' -PromptScrub $promptScrub -CtxScrub $ctxScrub
            $r.ok | Should -BeFalse
            $r.status | Should -Be 'unknown'
            $r.error | Should -Be 'engine_request_failed'
        }
    }
}

Describe 'Ask engine selection overrides' {
It 'Engine Model overrides do not mutate Get-MetraAskSettings and pass ollama model' {
        InModuleScope Metra {
            $base = [PSCustomObject]@{
                enabled = $true; engine = 'ollama'; model = 'qwen2.5:7b'
                cursorPort = 7381; cursorModel = 'composer-2.5'; cursorOptimizeFor = 'cost'
                ollamaBaseUrl = 'http://127.0.0.1:11434'; ollamaModel = 'qwen2.5:7b'; ollamaSizeBand = 'medium'
                enterpriseBaseUrl = ''; enterpriseModel = ''; enterpriseApiKeyEnv = 'X'; enterpriseRequireApiKey = $false
                enterpriseConfigured = $false; llamacppBaseUrl = 'http://127.0.0.1:8080'; llamacppModel = 'x'
                metraRoot = (Get-MetraRoot)
            }
            Mock Get-MetraAskSettings { $base }
            Mock Invoke-MetraAskSecretsScrubText {
                [PSCustomObject]@{ Refuse = $false; Reason = $null; Notice = $null; Matched = $false; Text = 'hi'; Kinds = @() }
            }
            Mock Invoke-MetraAskSecretsScrubObject {
                [PSCustomObject]@{ Refuse = $false; Reason = $null; Notice = $null; Matched = $false; Value = @{}; Kinds = @() }
            }
            $captured = $null
            Mock Invoke-MetraAskOpenAICompatComplete {
                param($Settings)
                $script:captured = $Settings
                [PSCustomObject]@{ ok = $true; message = '{}'; engine = $Settings.engine; model = $Settings.model; status = 'finished' }
            }
            $r = Invoke-MetraAskEngine -Prompt 'hi' -Cwd (Get-MetraRoot) -Engine ollama -Model 'inspect-pin:7b'
            $r.ok | Should -BeTrue
            $script:captured.engine | Should -Be 'ollama'
            $script:captured.model | Should -Be 'inspect-pin:7b'
            $base.engine | Should -Be 'ollama'
            $base.ollamaModel | Should -Be 'qwen2.5:7b'
        }
    }

    It 'omitted Engine Model uses ask settings unchanged' {
        InModuleScope Metra {
            Mock Get-MetraAskSettings {
                [PSCustomObject]@{
                    enabled = $true; engine = 'ollama'; model = 'qwen2.5:7b'
                    cursorPort = 7381; cursorModel = 'composer-2.5'; cursorOptimizeFor = 'cost'
                    ollamaBaseUrl = 'http://127.0.0.1:11434'; ollamaModel = 'qwen2.5:7b'; ollamaSizeBand = 'medium'
                    enterpriseBaseUrl = ''; enterpriseModel = ''; enterpriseApiKeyEnv = 'X'; enterpriseRequireApiKey = $false
                    enterpriseConfigured = $false; llamacppBaseUrl = 'http://127.0.0.1:8080'; llamacppModel = 'x'
                    metraRoot = (Get-MetraRoot)
                }
            }
            Mock Invoke-MetraAskSecretsScrubText {
                [PSCustomObject]@{ Refuse = $false; Reason = $null; Notice = $null; Matched = $false; Text = 'hi'; Kinds = @() }
            }
            Mock Invoke-MetraAskSecretsScrubObject {
                [PSCustomObject]@{ Refuse = $false; Reason = $null; Notice = $null; Matched = $false; Value = @{}; Kinds = @() }
            }
            $captured = $null
            Mock Invoke-MetraAskOpenAICompatComplete {
                param($Settings)
                $script:captured = $Settings
                [PSCustomObject]@{ ok = $true; message = 'ok'; engine = $Settings.engine; model = $Settings.model; status = 'finished' }
            }
            $null = Invoke-MetraAskEngine -Prompt 'hi' -Cwd (Get-MetraRoot)
            $script:captured.engine | Should -Be 'ollama'
            $script:captured.model | Should -Be 'qwen2.5:7b'
        }
    }
}

Describe 'Ask cursor health response and opaque recovery' {
    It 'Test-MetraAskCursorHealthResponseOk requires Boolean true' {
        InModuleScope Metra {
            (Test-MetraAskCursorHealthResponseOk -Response ([PSCustomObject]@{ ok = $true })) | Should -BeTrue
            (Test-MetraAskCursorHealthResponseOk -Response ([PSCustomObject]@{ ok = $false })) | Should -BeFalse
            (Test-MetraAskCursorHealthResponseOk -Response ([PSCustomObject]@{ ok = 'false' })) | Should -BeFalse
            (Test-MetraAskCursorHealthResponseOk -Response ([PSCustomObject]@{ ok = 'true' })) | Should -BeFalse
            (Test-MetraAskCursorHealthResponseOk -Response ([PSCustomObject]@{})) | Should -BeFalse
            (Test-MetraAskCursorHealthResponseOk -Response $null) | Should -BeFalse
        }
    }

    It 'Convert-MetraAskCursorResponse surfaces retryClass and errorDetail' {
        InModuleScope Metra {
            $settings = [PSCustomObject]@{ engine = 'cursor'; model = 'auto-smart/cost' }
            $response = [PSCustomObject]@{
                status      = 'error'
                message     = 'The Ask engine run failed.'
                engine      = 'cursor'
                model       = 'auto-smart/cost'
                sessionId   = 's1'
                errorCode   = 'cursor_sdk_run_error'
                errorDetail = ''
                retryClass  = 'opaque_sdk_failure'
            }
            $promptScrub = [PSCustomObject]@{ Matched = $false; Text = 'test'; Notice = $null; Kinds = @() }
            $ctxScrub = [PSCustomObject]@{ Matched = $false; Notice = $null; Kinds = @() }
            Mock Invoke-MetraAskSecretsScrubText { param($Text) [PSCustomObject]@{ Text = $Text; Matched = $false; Notice = $null; Kinds = @(); Refuse = $false } }
            $r = Convert-MetraAskCursorResponse -Response $response -Settings $settings -SessionId 's1' -PromptScrub $promptScrub -CtxScrub $ctxScrub
            $r.ok | Should -BeFalse
            $r.retryClass | Should -Be 'opaque_sdk_failure'
            $r.errorDetail | Should -Be ''
            (Test-MetraAskOpaqueSdkFailure -EngineResult $r) | Should -BeTrue
        }
    }

    It 'Test-MetraAskOpaqueSdkFailure is false for nonempty diagnostic' {
        InModuleScope Metra {
            $r = [PSCustomObject]@{
                ok          = $false
                status      = 'error'
                error       = 'engine_request_failed'
                errorDetail = 'rate limited'
                retryClass  = 'sdk_run_error'
                secretsRefuse = $false
            }
            (Test-MetraAskOpaqueSdkFailure -EngineResult $r) | Should -BeFalse
        }
    }

    It 'Ensure recycles owned unhealthy listener (Stop then Start-Process)' {
        InModuleScope Metra {
            Mock Test-MetraAskCursorPortHealth { $false }
            $script:waitPhase = 0
            Mock Wait-MetraAskCursorPortHealth {
                $script:waitPhase++
                # First wait (owned unhealthy probe) fails; later wait after spawn succeeds.
                return ($script:waitPhase -ge 2)
            }
            Mock Get-MetraAskCursorSidecarListenerProcessIds {
                if (-not $script:ensureListenerPhase) { $script:ensureListenerPhase = 0 }
                $script:ensureListenerPhase++
                if ($script:ensureListenerPhase -eq 1) { return @(4242) }
                return @()
            }
            Mock Get-MetraAskCursorForeignListenerProcessIds { return @() }
            Mock Stop-MetraAskEngine { $script:stopped = $true }
            Mock Get-MetraAskNodePath { 'C:\fake\node.exe' }
            Mock Get-MetraAskCursorSidecarPath { 'C:\fake\server.mjs' }
            Mock Test-MetraAnyCursorKeyResolves { $true }; Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $true; Root = 'work'; Key = 'test-key'; Code = $null; Message = $null } }
            Mock Test-MetraAskCursorSidecarDeps { $true }
            Mock Clear-MetraAskEngineStalePidFile { }
            Mock Initialize-MetraAskEngineSpawnLogs { }
            Mock Get-MetraAskEngineLogPath { 'C:\fake\log' }
            Mock Sync-MetraAskEnginePidFile { return 99001 }
            Mock Write-MetraAskEnginePidFile { }
            Mock Test-MetraAskCursorSidecarProcessId { param($ProcessId) $ProcessId -eq 99001 }
            Mock Start-Process {
                $script:started = $true
                [PSCustomObject]@{ Id = 99001; HasExited = $false }
            }
            $script:stopped = $false
            $script:started = $false
            $script:ensureListenerPhase = 0
            $ok = Invoke-MetraAskCursorSidecarEnsure -CursorPort 17390
            $ok | Should -BeTrue
            $script:stopped | Should -BeTrue
            $script:started | Should -BeTrue
        }
    }

    It 'Ensure fails closed on foreign listener without Stop' {
        InModuleScope Metra {
            Mock Test-MetraAskCursorPortHealth { $false }
            Mock Get-MetraAskCursorSidecarListenerProcessIds { return @() }
            Mock Get-MetraAskCursorForeignListenerProcessIds { return @(5555) }
            Mock Stop-MetraAskEngine { throw 'should not stop foreign' }
            Mock Start-Process { throw 'should not spawn' }
            $ok = Invoke-MetraAskCursorSidecarEnsure -CursorPort 17391
            $ok | Should -BeFalse
            Should -Invoke Stop-MetraAskEngine -Times 0
            Should -Invoke Start-Process -Times 0
        }
    }

    It 'Ensure recycle then foreign occupant does not spawn' {
        InModuleScope Metra {
            Mock Test-MetraAskCursorPortHealth { $false }
            Mock Wait-MetraAskCursorPortHealth { $false }
            Mock Get-MetraAskCursorSidecarListenerProcessIds {
                if (-not $script:recycleForeignPhase) { $script:recycleForeignPhase = 0 }
                $script:recycleForeignPhase++
                if ($script:recycleForeignPhase -eq 1) { return @(4242) }
                return @()
            }
            Mock Get-MetraAskCursorForeignListenerProcessIds { return @(7777) }
            Mock Stop-MetraAskEngine { $script:stopped = $true }
            Mock Start-Process { throw 'should not spawn after foreign' }
            Mock Get-MetraAskEngineLogPath { 'C:\fake\log' }
            $script:stopped = $false
            $script:recycleForeignPhase = 0
            $ok = Invoke-MetraAskCursorSidecarEnsure -CursorPort 17392
            $ok | Should -BeFalse
            $script:stopped | Should -BeTrue
            Should -Invoke Start-Process -Times 0
        }
    }

    It 'opaque recovery tolerates null Context under StrictMode' {
        InModuleScope Metra {
            Set-StrictMode -Version Latest
            $failed = [PSCustomObject]@{
                ok            = $false
                status        = 'error'
                error         = 'engine_request_failed'
                errorDetail   = ''
                retryClass    = 'opaque_sdk_failure'
                message       = 'opaque'
                secretsRefuse = $false
            }
            Mock Get-MetraAskCursorSidecarGeneration {
                [PSCustomObject]@{ ProcessId = 1; StartTimeUtc = 't'; Token = '1|t' }
            }
            Mock Invoke-MetraAskCursorSingleFlightRestart {
                [PSCustomObject]@{
                    restarted = $true; skipped = $false; reason = 'restart_ok'; ok = $true
                    capability = [PSCustomObject]@{ available = $true; engineHealthy = $true }
                }
            }
            Mock Invoke-MetraAskEngine {
                [PSCustomObject]@{ ok = $true; message = 'recovered'; status = 'finished' }
            }
            $recovery = Invoke-MetraAskCursorOpaqueRecovery -EngineResult $failed `
                -Prompt 'x' -Cwd 'C:\Projects\_meta' -Context $null
            $recovery.attempted | Should -BeTrue
            $recovery.result.ok | Should -BeTrue
        }
    }

    It 'opaque recovery restarts once and retries once' {
        InModuleScope Metra {
            $failed = [PSCustomObject]@{
                ok          = $false
                status      = 'error'
                error       = 'engine_request_failed'
                errorDetail = ''
                retryClass  = 'opaque_sdk_failure'
                message     = 'opaque'
                secretsRefuse = $false
            }
            Mock Get-MetraAskCursorSidecarGeneration {
                [PSCustomObject]@{ ProcessId = 1; StartTimeUtc = 't'; Token = '1|t' }
            }
            Mock Invoke-MetraAskCursorSingleFlightRestart {
                [PSCustomObject]@{
                    restarted = $true; skipped = $false; reason = 'restart_ok'; ok = $true
                    capability = [PSCustomObject]@{ available = $true; engineHealthy = $true }
                }
            }
            $invokeCount = 0
            Mock Invoke-MetraAskEngine {
                $script:invokeCount++
                [PSCustomObject]@{ ok = $true; status = 'finished'; message = 'recovered'; error = $null }
            }
            $script:invokeCount = 0
            $r = Invoke-MetraAskCursorOpaqueRecovery -EngineResult $failed -Prompt 'ping' -Cwd (Get-MetraRoot) -Context @{}
            $r.attempted | Should -BeTrue
            $r.result.ok | Should -BeTrue
            Should -Invoke Invoke-MetraAskCursorSingleFlightRestart -Times 1
            $script:invokeCount | Should -Be 1
        }
    }

    It 'non-opaque failure does not attempt recovery' {
        InModuleScope Metra {
            $failed = [PSCustomObject]@{
                ok = $false; status = 'error'; error = 'engine_request_failed'
                errorDetail = 'quota exhausted'; retryClass = 'sdk_run_error'; secretsRefuse = $false
            }
            Mock Invoke-MetraAskCursorSingleFlightRestart { throw 'should not restart' }
            Mock Invoke-MetraAskEngine { throw 'should not retry' }
            $r = Invoke-MetraAskCursorOpaqueRecovery -EngineResult $failed -Prompt 'ping' -Cwd (Get-MetraRoot)
            $r.attempted | Should -BeFalse
            $r.result.errorDetail | Should -Be 'quota exhausted'
        }
    }

    It 'cursor_auth_error does not fall through opaque recovery into a sidecar restart' {
        InModuleScope Metra {
            $authFail = [PSCustomObject]@{
                ok            = $false
                status        = 'error'
                error         = 'engine_request_failed'
                errorCode     = 'cursor_auth_error'
                errorDetail   = 'Authentication error If you are logged in, try logging out and back in.'
                retryClass    = 'model_error'
                message       = 'The Ask engine run failed: Authentication error If you are logged in, try logging out and back in.'
                secretsRefuse = $false
            }
            Mock Invoke-MetraAskCursorSingleFlightRestart { throw 'opaque recovery must not restart on auth' }
            Mock Restart-MetraAskEngine { throw 'Restart-MetraAskEngine must not run on auth' }
            Mock Invoke-MetraAskEngine { throw 'opaque recovery must not retry Ask on auth' }
            $r = Invoke-MetraAskCursorOpaqueRecovery -EngineResult $authFail -Prompt 'ping' -Cwd (Get-MetraRoot)
            $r.attempted | Should -BeFalse
            $r.result.errorCode | Should -Be 'cursor_auth_error'
            Should -Invoke Invoke-MetraAskCursorSingleFlightRestart -Times 0
            Should -Invoke Restart-MetraAskEngine -Times 0
        }
    }

    It 'ask_timeout / transport_timeout is sidecar-restartable' {
        InModuleScope Metra {
            $timeoutFail = [PSCustomObject]@{
                ok            = $false
                status        = 'error'
                error         = 'ask_timeout'
                errorCode     = 'ask_timeout'
                errorDetail   = 'Ask complete timed out after 300s'
                retryClass    = 'transport_timeout'
                message       = 'The Ask engine run failed: Ask complete timed out after 300s'
                secretsRefuse = $false
            }
            (Test-MetraAskCredentialFailure -EngineResult $timeoutFail) | Should -BeFalse
            (Test-MetraAskSidecarRestartableFailure -EngineResult $timeoutFail) | Should -BeTrue
        }
    }

    It 'ask_timeout with cancelSucceeded is soft-retry only (not blunt-restartable)' {
        InModuleScope Metra {
            $cleared = [PSCustomObject]@{
                ok              = $false
                status          = 'error'
                error           = 'ask_timeout'
                errorCode       = 'ask_timeout'
                errorDetail     = 'Ask complete timed out after 300s'
                retryClass      = 'transport_timeout'
                cancelAttempted = $true
                cancelSucceeded = $true
                cancelDetail    = 'wait_settled_after_cancel'
                message         = 'The Ask engine run failed: Ask complete timed out after 300s'
                secretsRefuse   = $false
            }
            (Test-MetraAskTimeoutCancelCleared -EngineResult $cleared) | Should -BeTrue
            (Test-MetraAskSidecarRestartableFailure -EngineResult $cleared) | Should -BeFalse
        }
    }

    It 'opaque recovery soft-retries cancel-cleared timeout without sidecar restart' {
        InModuleScope Metra {
            $cleared = [PSCustomObject]@{
                ok              = $false
                status          = 'error'
                errorCode       = 'ask_timeout'
                retryClass      = 'transport_timeout'
                cancelSucceeded = $true
                message         = 'timed out'
                secretsRefuse   = $false
            }
            Mock Invoke-MetraAskEngine {
                return [PSCustomObject]@{ ok = $true; message = 'pong'; engine = 'cursor' }
            }
            Mock Invoke-MetraAskCursorSingleFlightRestart { throw 'cancel-cleared must not recycle sidecar' }
            Mock Restart-MetraAskEngine { throw 'cancel-cleared must not Restart-MetraAskEngine' }
            $r = Invoke-MetraAskCursorOpaqueRecovery -EngineResult $cleared -Prompt 'ping' -Cwd (Get-MetraRoot)
            $r.attempted | Should -BeTrue
            $r.result.ok | Should -BeTrue
            $r.restart.skipped | Should -BeTrue
            $r.restart.reason | Should -Be 'cancel_cleared'
            Should -Invoke Invoke-MetraAskCursorSingleFlightRestart -Times 0
        }
    }

    It 'New-MetraAskEngineErrorResult maps HTTP timeout text to ask_timeout' {
        InModuleScope Metra {
            $settings = [PSCustomObject]@{ engine = 'cursor'; model = 'auto-smart/cost' }
            $scrub = [PSCustomObject]@{ Matched = $false; Notice = $null; Kinds = @(); Text = 'x' }
            $r = New-MetraAskEngineErrorResult -Settings $settings -SessionId 's1' `
                -ErrorMessage 'The operation has timed out.' -PromptScrub $scrub -CtxScrub $scrub
            $r.ok | Should -BeFalse
            $r.errorCode | Should -Be 'ask_timeout'
            $r.retryClass | Should -Be 'transport_timeout'
            (Test-MetraAskSidecarRestartableFailure -EngineResult $r) | Should -BeTrue
        }
    }

    It 'cursor sidecar wraps primary and fallback sendAndWait with ask_timeout' {
        $serverPath = Join-Path (Get-MetraRoot) 'engines\cursor\server.mjs'
        Test-Path -LiteralPath $serverPath | Should -BeTrue
        $src = Get-Content -LiteralPath $serverPath -Raw
        $src | Should -Match 'withTimeout\('
        $src | Should -Match "phase:\s*'wait-timeout'|timeoutErrorPayload\(waitErr,\s*'wait-timeout'\)"
        $src | Should -Match "fallback-wait-timeout"
        $src | Should -Match 'body\.timeoutSec|timeoutSec'
        $src | Should -Match 'tryCancelRunAfterTimeout'
        $src | Should -Match 'cancelSucceeded'
        $src | Should -Match '\.cancel\('
    }
}
