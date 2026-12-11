# Daily Task Scheduler refresh of Metra.code-workspace (recent-first folder order).

$script:MetraWorkspaceTaskName = 'MetraWorkspaceRefresh'

function Get-MetraWorkspaceTaskName {
    return $script:MetraWorkspaceTaskName
}

function Get-MetraWorkspaceTaskLogPath {
    $base = Join-Path ([Environment]::GetFolderPath('LocalApplicationData')) 'Metra'
    return (Join-Path $base 'workspace-refresh.log')
}

function Test-MetraConhostHeadlessSupported {
    <#
    .SYNOPSIS
        True on Windows 11 / Server 2025 and later (build 22000+), where conhost --headless is used.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    return ([System.Environment]::OSVersion.Version.Build -ge 22000)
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
        Interactive logon type: runs only while the user is signed in and stores no password.
        StartWhenAvailable catches up a missed run at the next opportunity, such as sign-in.
        Output of the last run goes to %LOCALAPPDATA%\Metra\workspace-refresh.log.
        The run rewrites Metra.code-workspace only when its content changes, which is when
        Cursor reloads an open window, so pick a time the workspace is usually idle.
        Independent of MetraHost cadence (Yarn/Loom), which this does not enable.
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param(
        [string]$MetraRoot = (Get-MetraRoot),
        [ValidatePattern('^\d{1,2}:\d{2}$')]
        [string]$At = '03:00',
        [switch]$Force
    )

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
    if (-not $PSCmdlet.ShouldProcess($name, "$verb daily Scheduled Task at $At")) {
        return [PSCustomObject]@{
            Installed = [bool]$existing
            TaskName  = $name
            WhatIf    = $true
            Message   = ("WhatIf: would {0} {1} daily at {2} running metra.ps1 workspace.{3}" -f $verb.ToLowerInvariant(), $name, $At, $(if ($existing -and -not $Force) { ' Add -Force to replace the existing task.' } else { '' }))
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

    # conhost --headless keeps an Interactive task from flashing a console window. It runs the
    # command line that follows (verified 2026-12-11 on Windows 11: pwsh ran, exit 0). Older
    # Windows falls back to pwsh -WindowStyle Hidden, which may flash briefly.
    $conhost = Join-Path $env:SystemRoot 'System32\conhost.exe'
    if ((Test-MetraConhostHeadlessSupported) -and (Test-Path -LiteralPath $conhost -PathType Leaf)) {
        $action = New-ScheduledTaskAction -Execute $conhost -Argument ('--headless "{0}" {1}' -f $pwsh, $pwshArgs) -WorkingDirectory $MetraRoot
    }
    else {
        $action = New-ScheduledTaskAction -Execute $pwsh -Argument $pwshArgs -WorkingDirectory $MetraRoot
    }

    $trigger = New-ScheduledTaskTrigger -Daily -At $time
    $settings = New-ScheduledTaskSettingsSet `
        -AllowStartIfOnBatteries `
        -DontStopIfGoingOnBatteries `
        -StartWhenAvailable `
        -MultipleInstances IgnoreNew `
        -ExecutionTimeLimit (New-TimeSpan -Minutes 15)
    $user = if ($env:USERDOMAIN) { "$env:USERDOMAIN\$env:USERNAME" } else { $env:USERNAME }
    $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited

    Register-ScheduledTask `
        -TaskName $name `
        -Action $action `
        -Trigger $trigger `
        -Settings $settings `
        -Principal $principal `
        -Description 'Metra: daily refresh of Metra.code-workspace (recent-first folder order). Rewrites only on change.' `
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
