function Invoke-MetraRootCommand {
    <#
    .SYNOPSIS
        Audits the .metra-root classification marker on every folder under the configured roots.
    .DESCRIPTION
        Lists each directory directly under each root that exists on this machine and reports
        its marker: ok (work, personal, hybrid, or skip), unmarked (no .metra-root file), or
        invalid (unreadable, empty, or an unknown value). The marker classifies a project.
        RootMismatch is true when a work or personal marker disagrees with the configured root
        the folder sits under. Read-only.
    .PARAMETER Subcommand
        Only audit is supported today.
    .EXAMPLE
        Invoke-MetraRootCommand -Subcommand audit
    .EXAMPLE
        Invoke-MetraRootCommand | Where-Object Status -ne 'ok'
    .OUTPUTS
        PSCustomObject per folder with Name, FolderRoot, Marker, Status, RootMismatch, Problem, and Path.
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [ValidateSet('audit')]
        [string]$Subcommand = 'audit'
    )

    $roots = @(Get-MetraRoots -IncludeMissing)
    return (Get-MetraRootAuditRows -Roots $roots)
}

function Invoke-MetraKeysCommand {
    <#
    .SYNOPSIS
        Stores, checks, or removes the AI keys used per registry root.
    .DESCRIPTION
        Keys are encrypted with DPAPI for the current Windows user and stored under
        %LOCALAPPDATA%\Metra\keys, one file per root (work, personal, claude). status shows
        whether each root has a key and whether it opens for this user; it never prints the
        key. For personal, a missing DPAPI key resolves from %USERPROFILE%\.keys\cursor-loop-key.txt
        (the cursor-build loop key) and status reports Source 'loop-key-file'; that file is plaintext, so restrict its ACL to the current user. set prompts for the key with hidden input (never as an argument), checks its shape,
        refuses the other root's key, and asks again on a bad paste; it refuses to overwrite an
        existing key unless -Force is given. Cursor callers use only the project's own root key
        (Resolve-MetraCursorKey); there is no fallback to the other root or to CURSOR_API_KEY. remove deletes a stored key and requires -Force.
    .PARAMETER Subcommand
        status, set, or remove.
    .PARAMETER Root
        Key root: work, personal, or claude. Required for set and remove.
    .PARAMETER Force
        Allows set to replace an existing key, and allows remove to delete one.
    .EXAMPLE
        Invoke-MetraKeysCommand -Subcommand status
    .EXAMPLE
        Invoke-MetraKeysCommand -Subcommand set -Root work
    .EXAMPLE
        Invoke-MetraKeysCommand -Subcommand remove -Root claude -Force
    .OUTPUTS
        PSCustomObject per key root with Root, Stored, Readable, Updated, Path, Source
        ('dpapi', 'loop-key-file', or $null when no key resolves), ResolvedPath (the file
        the key actually came from; $null when no key resolves), and Warning (set when the
        loop-key file ACL grants access beyond the current user).
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('status', 'set', 'remove')]
        [string]$Subcommand,

        [string]$Root,

        [switch]$Force
    )

    if ($Subcommand -eq 'status') {
        return @(Get-MetraAiKeyStatusRows)
    }

    if ([string]::IsNullOrWhiteSpace($Root) -or -not (Test-MetraAiKeyRootName -Root $Root)) {
        throw ("-Root is required for {0} and must be one of: {1}" -f $Subcommand, ($script:MetraAiKeyRoots -join ', '))
    }

    $existing = @(Get-MetraAiKeyStatusRows | Where-Object { $_.Root -eq $Root -and $_.Stored })

    if ($Subcommand -eq 'set') {
        if ($existing.Count -gt 0 -and -not $Force) {
            throw ("A key is already stored for '{0}'. Use -Force to replace it." -f $Root)
        }
        # Masked prompt only: the key is never an argument, so it stays out of shell history.
        # A bad paste (cut off, quoted, wrong profile) is refused and the prompt asks again.
        $entry = Read-MetraAiKeyFromPrompt -Root $Root
        if (-not $entry.Ok) {
            Write-Warning $entry.Message
            return @(Get-MetraAiKeyStatusRows | Where-Object { $_.Root -eq $Root })
        }
        try {
            $null = Save-MetraAiKey -Root $Root -Secure $entry.Secure
        }
        finally {
            $entry.Secure.Dispose()
        }
        if ($Root -in @('work', 'personal')) {
            Write-Host ("Stored the {0} key. Projects on the {0} root use it; the CURSOR_API_KEY environment variable is not read." -f $Root)
            # Migration reminder (no value shown): an old User-scope variable is unused but
            # other tools may still spend it.
            if (Test-MetraLegacyCursorEnvPresent -Scope 'User') {
                Write-Host 'Reminder: a legacy User-scope CURSOR_API_KEY is still set. Metra does not read it, but other tools may spend it. Remove it with: .\metra.ps1 ask key clear'
            }
        }
        return @(Get-MetraAiKeyStatusRows | Where-Object { $_.Root -eq $Root })
    }

    if (-not $Force) {
        throw ("remove deletes the stored key for '{0}'. Re-run with -Force to confirm." -f $Root)
    }
    $null = Remove-MetraAiKeyFile -Root $Root
    return @(Get-MetraAiKeyStatusRows | Where-Object { $_.Root -eq $Root })
}
