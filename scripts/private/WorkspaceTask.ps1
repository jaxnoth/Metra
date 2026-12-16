# Daily Task Scheduler refresh of Metra.code-workspace (recent-first order; honors mountRecentOnly).

$script:MetraWorkspaceTaskName = 'MetraWorkspaceRefresh'

function Get-MetraWorkspaceTaskName {
    return $script:MetraWorkspaceTaskName
}

function Get-MetraWorkspaceTaskLogPath {
    $base = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Metra'
    return (Join-Path $base 'workspace-refresh.log')
}

function Test-MetraProcessElevated {
    <#
    .SYNOPSIS
        True when this PowerShell session runs elevated (as Administrator).
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    # Scheduled tasks are Windows-only; elsewhere there is nothing to elevate for.
    if (-not ($IsWindows -or $env:OS -eq 'Windows_NT')) { return $false }
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $principal = [System.Security.Principal.WindowsPrincipal]::new($identity)
        return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    }
    finally {
        $identity.Dispose()
    }
}

function ConvertFrom-MetraWorkspaceTaskInstallArgs {
    <#
    .SYNOPSIS
        Parses the optional arguments of `workspace task install`: [HH:mm] [Auto|S4U|Interactive], in either order.
    .DESCRIPTION
        Each kind may appear at most once. A second time or a second logon type is an error rather
        than a silent override, so a requested security context (S4U) cannot be replaced unnoticed.
        Anything that is neither a time nor a logon type is rejected.
        Returns a hashtable with At and/or LogonType for Install-MetraWorkspaceTask.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [AllowEmptyCollection()]
        [string[]]$Arguments = @()
    )

    $parsed = @{}
    foreach ($arg in @($Arguments)) {
        $value = [string]$arg
        if ($value -match '^(?i:Auto|S4U|Interactive)$') {
            if ($parsed.ContainsKey('LogonType')) {
                throw ("workspace task install: logon type given twice ('{0}' and '{1}'). Pass one of Auto, S4U, Interactive." -f $parsed.LogonType, $value)
            }
            $parsed.LogonType = $value
        }
        elseif ($value -match '^\d{1,2}:\d{2}$') {
            if ($parsed.ContainsKey('At')) {
                throw ("workspace task install: time given twice ('{0}' and '{1}'). Pass one HH:mm time." -f $parsed.At, $value)
            }
            $parsed.At = $value
        }
        else {
            throw ("workspace task install: unexpected argument '{0}'. Usage: workspace task install [HH:mm] [Auto|S4U|Interactive] -Confirm" -f $value)
        }
    }
    return $parsed
}

function Get-MetraWorkspaceTaskStatus {
    <#
    .SYNOPSIS
        Reports whether the daily MetraWorkspaceRefresh task is registered, and its last run.
    #>
    [CmdletBinding()]
    param()

    $name = Get-MetraWorkspaceTaskName
    $task = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
    if (-not $task) {
        return [PSCustomObject]@{
            Installed = $false
            TaskName  = $name
            LogPath   = Get-MetraWorkspaceTaskLogPath
        }
    }
    $info = Get-ScheduledTaskInfo -TaskName $name -ErrorAction SilentlyContinue
    $trigger = @($task.Triggers) | Select-Object -First 1
    $at = $null
    if ($trigger -and $trigger.StartBoundary) {
        $at = ([datetime]$trigger.StartBoundary).ToString('HH:mm')
    }
    return [PSCustomObject]@{
        Installed      = $true
        TaskName       = $name
        State          = [string]$task.State
        DailyAt        = $at
        LogonType      = $(if ($task.PSObject.Properties['Principal'] -and $task.Principal) { [string]$task.Principal.LogonType } else { $null })
        LastRunTime    = $(if ($info) { $info.LastRunTime } else { $null })
        LastTaskResult = $(if ($info) { $info.LastTaskResult } else { $null })
        NextRunTime    = $(if ($info) { $info.NextRunTime } else { $null })
        LogPath        = Get-MetraWorkspaceTaskLogPath
    }
}

function Install-MetraWorkspaceTask {
    <#
    .SYNOPSIS
        Registers MetraWorkspaceRefresh: runs `metra.ps1 workspace` once a day for this user.
    .DESCRIPTION
        The action starts pwsh directly. It does not launch through `conhost.exe --headless`:
        endpoint security (CrowdStrike Falcon) flags hidden PowerShell started that way.

        -LogonType S4U ("run whether the user is signed in or not", no stored password) runs
        in the background session with no window at all. Registering it needs an elevated
        PowerShell. S4U has no network credentials and no access to EFS-encrypted files or
        anything else that needs the user's password, so it suits workspace roots on local
        disks; roots on network shares are not reachable from it. Check that every configured
        root is readable under the task (run it once and read the log) before relying on it.
        -LogonType Interactive runs only while the user is signed in, also with no stored
        password; the console window is hidden but can flash briefly.
        -LogonType Auto (default) picks S4U when elevated and Interactive otherwise.

        StartWhenAvailable catches up a missed run at the next opportunity, such as sign-in.
        Output of the last run goes to %LOCALAPPDATA%\Metra\workspace-refresh.log.
        The run rewrites Metra.code-workspace only when its content changes, which is when
        Cursor reloads an open window, so pick a time the workspace is usually idle.
        It uses the live metra.config.json workspace section (recentFirst, mountRecentOnly,
        exclude, alwaysInclude), so a slim mount stays slim after each daily refresh.
        Independent of MetraHost cadence (Yarn/Loom), which this does not enable.
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param(
        [string]$MetraRoot = (Get-MetraRoot),
        [ValidatePattern('^\d{1,2}:\d{2}$')]
        [string]$At = '03:00',
        [ValidateSet('Auto', 'S4U', 'Interactive')]
        [string]$LogonType = 'Auto',
        [switch]$Force
    )

    $elevated = Test-MetraProcessElevated
    $logon = switch ($LogonType) {
        'Auto' { if ($elevated) { 'S4U' } else { 'Interactive' } }
        default { $LogonType }
    }
    if ($logon -eq 'S4U' -and -not $elevated) {
        throw 'LogonType S4U needs an elevated PowerShell (Run as Administrator) to register. Run it elevated, or use -LogonType Interactive.'
    }

    $hour, $minute = @($At -split ':' | ForEach-Object { [int]$_ })
    if ($hour -gt 23 -or $minute -gt 59) {
        throw "Invalid -At time '$At'. Use HH:mm (24-hour)."
    }
    $time = [datetime]::Today.AddHours($hour).AddMinutes($minute)

    # The task runs with its own working directory, so a relative root would resolve against
    # the wrong folder at 03:00. Resolve it against this session's location now.
    $MetraRoot = $PSCmdlet.SessionState.Path.GetUnresolvedProviderPathFromPSPath($MetraRoot)

    $name = Get-MetraWorkspaceTaskName
    $script = Join-Path $MetraRoot 'metra.ps1'
    if (-not (Test-Path -LiteralPath $script -PathType Leaf)) {
        throw "metra.ps1 not found under $MetraRoot"
    }

    $existing = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
    # A preview always reports what it would do, even when the task already exists.
    if ($existing -and -not $Force -and -not $WhatIfPreference) {
        return Get-MetraWorkspaceTaskStatus
    }

    $verb = if ($existing) { 'Replace' } else { 'Register' }
    if (-not $PSCmdlet.ShouldProcess($name, "$verb daily Scheduled Task at $At ($logon logon)")) {
        return [PSCustomObject]@{
            Installed = [bool]$existing
            TaskName  = $name
            WhatIf    = $true
            LogonType = $logon
            Message   = ("WhatIf: would {0} {1} daily at {2} ({3} logon) running metra.ps1 workspace.{4}" -f $verb.ToLowerInvariant(), $name, $At, $logon, $(if ($existing -and -not $Force) { ' Add -Force to replace the existing task.' } else { '' }))
        }
    }

    $pwshCmd = Get-Command pwsh -ErrorAction SilentlyContinue
    if (-not $pwshCmd) { $pwshCmd = Get-Command powershell -ErrorAction SilentlyContinue }
    if (-not $pwshCmd -or [string]::IsNullOrWhiteSpace($pwshCmd.Source)) {
        throw 'pwsh or Windows PowerShell required to register MetraWorkspaceRefresh.'
    }
    $pwsh = [string]$pwshCmd.Source

    $log = Get-MetraWorkspaceTaskLogPath
    $logDir = Split-Path -Parent $log
    if (-not (Test-Path -LiteralPath $logDir)) {
        [void][System.IO.Directory]::CreateDirectory($logDir)
    }

    $quote = { param($s) "'" + ([string]$s -replace "'", "''") + "'" }
    $command = "& {0} workspace *> {1}" -f (& $quote $script), (& $quote $log)
    $pwshArgs = '-NoProfile -NonInteractive -WindowStyle Hidden -Command "{0}"' -f $command

    # pwsh is the executable itself, never wrapped in `conhost.exe --headless` (see .DESCRIPTION).
    $action = New-ScheduledTaskAction -Execute $pwsh -Argument $pwshArgs -WorkingDirectory $MetraRoot

    $trigger = New-ScheduledTaskTrigger -Daily -At $time
    $settings = New-ScheduledTaskSettingsSet `
        -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries `
        -StartWhenAvailable `
        -MultipleInstances IgnoreNew `
        -ExecutionTimeLimit (New-TimeSpan -Minutes 15)
    $user = if ($env:USERDOMAIN) { "$env:USERDOMAIN\$env:USERNAME" } else { $env:USERNAME }
    $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType $logon -RunLevel Limited

    Register-ScheduledTask `
        -TaskName $name `
        -Action $action `
        -Trigger $trigger `
        -Settings $settings `
        -Principal $principal `
        -Description 'Metra: daily refresh of Metra.code-workspace (recent-first; honors workspace.mountRecentOnly / exclude). Rewrites only on change.' `
        -Force | Out-Null

    return Get-MetraWorkspaceTaskStatus
}

function Uninstall-MetraWorkspaceTask {
    <#
    .SYNOPSIS
        Removes the MetraWorkspaceRefresh scheduled task.
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param()

    $name = Get-MetraWorkspaceTaskName
    $existing = Get-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
    if (-not $existing) {
        return [PSCustomObject]@{ Removed = $false; TaskName = $name; Message = 'Not installed.' }
    }
    if (-not $PSCmdlet.ShouldProcess($name, 'Unregister Scheduled Task')) {
        return [PSCustomObject]@{ Removed = $false; TaskName = $name; WhatIf = $true }
    }
    Unregister-ScheduledTask -TaskName $name -Confirm:$false
    return [PSCustomObject]@{ Removed = $true; TaskName = $name }
}
