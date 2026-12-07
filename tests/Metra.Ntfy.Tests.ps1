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
        $status.topic | Should -Be $init.topic
        $status.subscribeUrl | Should -Be ("https://ntfy.sh/{0}" -f $init.topic)

        $again = Initialize-MetraNtfyConfig -MetraRoot $script:Sandbox
        $again.created | Should -BeFalse
        $again.topic | Should -Be $init.topic
    }

    It 'init rejects invalid -Topic' {
        { Initialize-MetraNtfyConfig -MetraRoot $script:Sandbox -Topic 'bad topic' -Force } |
            Should -Throw
    }

    It 'send FailOpen skips when disabled' {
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
    }
}
