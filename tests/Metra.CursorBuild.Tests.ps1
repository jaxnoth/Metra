#Requires -Version 7
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

Describe 'Metra cursor-build CLI wrapper' {
    BeforeAll {
        $script:MetraRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
        function script:Get-MetraRoot { $script:MetraRoot }
        . (Join-Path $script:MetraRoot 'scripts\private\CursorBuild.ps1')
    }

    It 'resolves the driver under tools/cursor-build' {
        $path = Get-MetraCursorBuildDriverPath
        $path | Should -Match 'cursor_build\.py$'
        Test-Path -LiteralPath $path -PathType Leaf | Should -BeTrue
    }

    It 'requires a project' {
        { Invoke-MetraCursorBuildCli -Rest @() } | Should -Throw '*requires a project*'
    }

    It 'requires a build id when not probing' {
        { Invoke-MetraCursorBuildCli -Rest @('Wayside') } | Should -Throw '*requires a build id*'
    }

    It 'maps WhatIf to --dry-run and forwards project/id via a python shim' {
        $shim = Join-Path $TestDrive 'py-shim.ps1'
        $log = Join-Path $TestDrive 'argv.json'
        @'
param([Parameter(ValueFromRemainingArguments)]$ArgsRest)
$ArgsRest | ConvertTo-Json -Compress | Set-Content -LiteralPath $env:METRA_CURSOR_BUILD_ARGV_LOG -Encoding utf8
exit 0
'@ | Set-Content -LiteralPath $shim -Encoding utf8

        $pwsh = (Get-Command pwsh -ErrorAction Stop).Source
        $env:METRA_CURSOR_BUILD_PYTHON = $pwsh
        $env:METRA_CURSOR_BUILD_ARGV_LOG = $log
        try {
            # Invoke-MetraCursorBuildCli runs: & $python -I $driver @args
            # Point "python" at pwsh and pass -File shim as if it were -I - won't work.
            # Instead: wrap with a .cmd that calls pwsh -File shim.ps1
            # Strip python's -I <script> so the shim only sees runner argv (project/id/flags).
            $cmd = Join-Path $TestDrive 'python.cmd'
            @"
@echo off
setlocal EnableDelayedExpansion
set "OUT="
:loop
if "%~1"=="" goto run
if /I "%~1"=="-I" (
  shift
  shift
  goto loop
)
set "OUT=!OUT! %1"
shift
goto loop
:run
"$pwsh" -NoProfile -File "$shim" !OUT!
"@ | Set-Content -LiteralPath $cmd -Encoding ascii
            $env:METRA_CURSOR_BUILD_PYTHON = $cmd

            $r = Invoke-MetraCursorBuildCli -Project Wayside -Rest @('048') -WhatIf
            $r.ok | Should -BeTrue
            $r.status | Should -Be 'CHECK_OK'
            $r.id | Should -Be '048'
            Test-Path -LiteralPath $log | Should -BeTrue
            $raw = Get-Content -LiteralPath $log -Raw
            $raw | Should -Match 'Wayside'
            $raw | Should -Match '048'
            $raw | Should -Match '--dry-run'
        }
        finally {
            Remove-Item Env:\METRA_CURSOR_BUILD_PYTHON -ErrorAction SilentlyContinue
            Remove-Item Env:\METRA_CURSOR_BUILD_ARGV_LOG -ErrorAction SilentlyContinue
        }
    }
}
