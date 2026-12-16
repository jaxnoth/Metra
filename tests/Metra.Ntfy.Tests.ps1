#Requires -Version 7
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

Describe 'Metra ntfy operator reach' {
    BeforeAll {
        $metraRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
        Import-Module (Join-Path $metraRoot 'scripts\Metra.psd1') -Force
        $script:Sandbox = Join-Path $TestDrive 'ntfy-sandbox'
        New-Item -ItemType Directory -Path $script:Sandbox -Force | Out-Null
    }

    It 'init mints Metra-ops-* topic and status is ready' {
        $init = Initialize-MetraNtfyConfig -MetraRoot $script:Sandbox -Server 'https://ntfy.sh'
        $init.created | Should -BeTrue
        $init.topic | Should -Match '^Metra-ops-[a-f0-9]{32}$'
        Test-Path -LiteralPath $init.configPath | Should -BeTrue

        $status = Get-MetraNtfyStatus -MetraRoot $script:Sandbox
        $status.ready | Should -BeTrue
        $status.topicSet | Should -BeTrue

        $again = Initialize-MetraNtfyConfig -MetraRoot $script:Sandbox
        $again.created | Should -BeFalse
        $again.topic | Should -Be $init.topic
        $again.subscribeUrl | Should -Be ("https://ntfy.sh/{0}" -f $init.topic)
    }

    It 'status never returns the full topic or a subscribe URL' {
        # Rule: the topic is a secret, so ordinary status output shows only a masked form.
        $init = Invoke-MetraNtfyCommand -Subcommand init -MetraRoot $script:Sandbox
        $status = Get-MetraNtfyStatus -MetraRoot $script:Sandbox
        $status.topic | Should -Not -Be $init.topic
        $status.topic | Should -Match '^Metra-\.\.\.[a-f0-9]{4}$'
        $status.PSObject.Properties.Name | Should -Not -Contain 'subscribeUrl'
    }

    It 'init rejects invalid -Topic' {
        { Initialize-MetraNtfyConfig -MetraRoot $script:Sandbox -Topic 'bad topic' -Force } |
            Should -Throw
    }

    It 'init rejects a plain http server for a remote host' {
        # Rule: the topic travels in the URL, so a remote server must be https.
        { Initialize-MetraNtfyConfig -MetraRoot $script:Sandbox -Server 'http://ntfy.example.com' -Force } |
            Should -Throw -ExpectedMessage '*https*'
    }

    It 'server URL check accepts https and localhost http, rejects other http and credentials' {
        InModuleScope Metra {
            Test-MetraNtfyServerUrl -Server 'https://ntfy.sh' | Should -BeTrue
            Test-MetraNtfyServerUrl -Server 'http://localhost:8080' | Should -BeTrue
            Test-MetraNtfyServerUrl -Server 'http://127.0.0.1' | Should -BeTrue
            Test-MetraNtfyServerUrl -Server 'http://ntfy.example.com' | Should -BeFalse
            Test-MetraNtfyServerUrl -Server 'ftp://ntfy.example.com' | Should -BeFalse
            Test-MetraNtfyServerUrl -Server 'https://user:pw@ntfy.example.com' | Should -BeFalse
            # Rule: a query or fragment would change where "/topic" lands, so it is never accepted.
            Test-MetraNtfyServerUrl -Server 'https://ntfy.sh/?redirect=evil' | Should -BeFalse
            Test-MetraNtfyServerUrl -Server 'https://ntfy.sh/#fragment' | Should -BeFalse
            Test-MetraNtfyServerUrl -Server 'ntfy.sh' | Should -BeFalse
            Test-MetraNtfyServerUrl -Server '' | Should -BeFalse
        }
    }

    It 'topic mask hides the middle and never equals the topic' {
        InModuleScope Metra {
            $topic = 'Metra-ops-0123456789abcdef0123456789abcdef'
            $masked = Get-MetraNtfyMaskedTopic -Topic $topic
            $masked | Should -Not -Be $topic
            $masked | Should -Not -Match '0123456789abcdef0123'
            Get-MetraNtfyMaskedTopic -Topic 'bad topic' | Should -Be ''
        }
    }

    It 'send FailOpen skips when disabled and does not return the full topic' {
        $init = Invoke-MetraNtfyCommand -Subcommand init -MetraRoot $script:Sandbox
        $status = Get-MetraNtfyStatus -MetraRoot $script:Sandbox
        $cfgPath = [string]$status.configPath
        $raw = Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json
        $raw.enabled = $false
        ($raw | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath $cfgPath -Encoding utf8

        $disabled = Invoke-MetraNtfyCommand -Subcommand status -MetraRoot $script:Sandbox
        $disabled.enabled | Should -BeFalse
        $disabled.ready | Should -BeFalse

        $sent = Send-MetraNtfy -Message 'should skip' -MetraRoot $script:Sandbox -FailOpen
        $sent.ok | Should -BeFalse
        $sent.skipped | Should -BeTrue
        $sent.topic | Should -Not -Be $init.topic
        $sent.topic | Should -Match '^Metra-\.\.\.[a-f0-9]{4}$'
    }

    It 'a non-FailOpen send throws the sanitized reason, not the raw exception' {
        # Rule: the thrown message matches the FailOpen reason and never carries the raw topic.
        $sb = Join-Path $script:Sandbox 'throw-sanitized'
        $secretTail = 'secrettail0123456789abcd'
        $topic = "Metra-ops-$secretTail"
        # Port 1 on localhost is closed, so the POST fails locally without leaving the machine.
        Initialize-MetraNtfyConfig -MetraRoot $sb -Server 'http://127.0.0.1:1' -Topic $topic -Force | Out-Null

        $open = Send-MetraNtfy -Message 'x' -MetraRoot $sb -FailOpen -TimeoutSec 5
        $open.ok | Should -BeFalse
        $open.topic | Should -Not -Match $secretTail

        $thrown = try { Send-MetraNtfy -Message 'x' -MetraRoot $sb -TimeoutSec 5; '' } catch { $_.Exception.Message }
        $thrown | Should -Not -BeNullOrEmpty
        $thrown | Should -Be $open.reason
        $thrown | Should -Not -Match $secretTail
    }

    It 'send refuses a stored plain-http remote server' {
        $status = Get-MetraNtfyStatus -MetraRoot $script:Sandbox
        $cfgPath = [string]$status.configPath
        $raw = Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json
        $raw.enabled = $true
        $raw.server = 'http://ntfy.example.com'
        ($raw | ConvertTo-Json -Depth 4) | Set-Content -LiteralPath $cfgPath -Encoding utf8

        $sent = Send-MetraNtfy -Message 'should refuse' -MetraRoot $script:Sandbox -FailOpen
        $sent.ok | Should -BeFalse
        $sent.reason | Should -Match 'https'
    }
}
