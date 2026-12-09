# Ops Host bridge: detached browser-open launch must keep argv boundaries (MetraRoot with spaces).

BeforeDiscovery {
    $script:NotWindows = -not ($IsWindows -or $PSVersionTable.PSEdition -eq 'Desktop')
}

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\scripts\Metra.psd1') -Force

    if ($IsWindows -or $PSVersionTable.PSEdition -eq 'Desktop') {
        if (-not ('MetraTests.ArgvParser' -as [type])) {
            Add-Type -Namespace MetraTests -Name ArgvParser -MemberDefinition @'
[System.Runtime.InteropServices.DllImport("shell32.dll", SetLastError = true, CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
private static extern System.IntPtr CommandLineToArgvW(string lpCmdLine, out int pNumArgs);

[System.Runtime.InteropServices.DllImport("kernel32.dll")]
private static extern System.IntPtr LocalFree(System.IntPtr hMem);

public static string[] Split(string commandLine)
{
    int count;
    System.IntPtr argv = CommandLineToArgvW(commandLine, out count);
    if (argv == System.IntPtr.Zero) { throw new System.ComponentModel.Win32Exception(); }
    try
    {
        string[] result = new string[count];
        for (int i = 0; i < count; i++)
        {
            System.IntPtr p = System.Runtime.InteropServices.Marshal.ReadIntPtr(argv, i * System.IntPtr.Size);
            result[i] = System.Runtime.InteropServices.Marshal.PtrToStringUni(p);
        }
        return result;
    }
    finally { LocalFree(argv); }
}
'@
        }
    }

    function Split-TestArgumentString {
        param([string]$ArgumentString)
        # argv[0] uses program-name rules; parse behind a fixed dummy exe and drop it.
        $all = [MetraTests.ArgvParser]::Split('child.exe ' + $ArgumentString)
        return @($all | Select-Object -Skip 1)
    }
}

Describe 'ConvertTo-MetraWindowsArgumentString' -Skip:$script:NotWindows {
    It 'round-trips <Name> through CommandLineToArgvW' -ForEach @(
        @{ Name = 'path with spaces'; Value = 'C:\Program Files\Metra Root' }
        @{ Name = 'trailing backslash'; Value = 'C:\Metra Root\' }
        @{ Name = 'drive root'; Value = 'C:\' }
        @{ Name = 'embedded quote'; Value = 'C:\odd "name"\root' }
        @{ Name = 'backslashes before quote'; Value = 'a\\"b c' }
        @{ Name = 'apostrophe and dollar'; Value = "C:\Users\o'neil\`$metra root" }
        @{ Name = 'empty string'; Value = '' }
        @{ Name = 'plain token'; Value = '-NoProfile' }
    ) {
        $argv = @('-MetraRoot', $Value, 'tail')
        $line = InModuleScope Metra -Parameters @{ A = $argv } {
            param($A)
            ConvertTo-MetraWindowsArgumentString -ArgumentList $A
        }
        $parsed = Split-TestArgumentString $line
        $parsed.Count | Should -Be 3
        $parsed[0] | Should -BeExactly '-MetraRoot'
        $parsed[1] | Should -BeExactly $Value
        $parsed[2] | Should -BeExactly 'tail'
    }
}

Describe 'Start-MetraOpsHostBrowserOpen' -Skip:$script:NotWindows {
    It 'passes one quoted argument string that keeps a MetraRoot with spaces intact' {
        $root = 'C:\Program Files\Metra Root With Spaces'
        $bridge = 'C:\Program Files\Metra Root With Spaces\scripts\bootstrap\Invoke-MetraOpsHostBridge.ps1'

        $captured = InModuleScope Metra -Parameters @{ Root = $root; Bridge = $bridge } {
            param($Root, $Bridge)
            $script:CapturedStart = $null
            Mock Start-Process {
                $script:CapturedStart = [pscustomobject]@{
                    FilePath         = $FilePath
                    ArgumentList     = $ArgumentList
                    WorkingDirectory = $WorkingDirectory
                    WindowStyle      = $WindowStyle
                }
            }
            Start-MetraOpsHostBrowserOpen -ShellExe 'C:\Program Files\PowerShell\7\pwsh.exe' -BridgeScript $Bridge -Port 8765 -MetraRoot $Root
            Should -Invoke Start-Process -Times 1 -Exactly
            $script:CapturedStart
        }

        # A single string: Start-Process passes it through verbatim instead of space-joining an array.
        @($captured.ArgumentList).Count | Should -Be 1
        $captured.WorkingDirectory | Should -BeExactly $root
        [string]$captured.WindowStyle | Should -Be 'Hidden'

        $parsed = Split-TestArgumentString ([string]$captured.ArgumentList)
        $fileIdx = [array]::IndexOf($parsed, '-File')
        $rootIdx = [array]::IndexOf($parsed, '-MetraRoot')
        $fileIdx | Should -BeGreaterOrEqual 0
        $rootIdx | Should -BeGreaterOrEqual 0
        $parsed[$fileIdx + 1] | Should -BeExactly $bridge
        $parsed[$rootIdx + 1] | Should -BeExactly $root
        # MetraRoot is the last pair: no stray fragments of a split path after it.
        $rootIdx | Should -Be ($parsed.Count - 2)
        $parsed[[array]::IndexOf($parsed, '-Action') + 1] | Should -BeExactly 'open-browser'
    }

    It 'delivers the full MetraRoot to a real child PowerShell' {
        $root = Join-Path $TestDrive 'Metra Root With Spaces'
        $scriptDir = Join-Path $TestDrive 'bridge dir'
        New-Item -ItemType Directory -Path $root, $scriptDir -Force | Out-Null
        $outFile = Join-Path $TestDrive 'child-args.json'
        $probe = Join-Path $scriptDir 'Probe Bridge.ps1'
        # Same parameter surface the real bridge binds for open-browser.
        Set-Content -LiteralPath $probe -Encoding ascii -Value @"
param([string]`$Action, [int]`$Port, [string]`$MetraRoot)
[pscustomobject]@{ Action = `$Action; Port = `$Port; MetraRoot = `$MetraRoot; Extra = @(`$args) } |
    ConvertTo-Json -Compress | Set-Content -LiteralPath '$($outFile -replace "'", "''")' -Encoding utf8
"@
        $shellExe = (Get-Process -Id $PID).Path

        InModuleScope Metra -Parameters @{ Exe = $shellExe; Probe = $probe; Root = $root } {
            param($Exe, $Probe, $Root)
            Start-MetraOpsHostBrowserOpen -ShellExe $Exe -BridgeScript $Probe -Port 8765 -MetraRoot $Root
        }

        $deadline = [DateTime]::UtcNow.AddSeconds(60)
        while (-not (Test-Path -LiteralPath $outFile) -and [DateTime]::UtcNow -lt $deadline) {
            Start-Sleep -Milliseconds 200
        }
        Test-Path -LiteralPath $outFile | Should -BeTrue -Because 'the detached child should run the bridge script'
        Start-Sleep -Milliseconds 200

        $got = Get-Content -LiteralPath $outFile -Raw | ConvertFrom-Json
        $got.Action | Should -BeExactly 'open-browser'
        $got.Port | Should -Be 8765
        $got.MetraRoot | Should -BeExactly $root
        @($got.Extra).Count | Should -Be 0
    }
}

Describe 'Ops Host bridge browser launch wiring' {
    It 'routes host-bootstrap browser open through the quoting launcher' {
        $bridge = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\scripts\bootstrap\Invoke-MetraOpsHostBridge.ps1') -Raw
        $bridge | Should -Match 'Start-MetraOpsHostBrowserOpen'
        # Regression: an argv array handed to Start-Process is space-joined unquoted.
        $bridge | Should -Not -Match 'Start-Process\s[^\r\n]*-ArgumentList\s+\$openArgs'
    }
}
