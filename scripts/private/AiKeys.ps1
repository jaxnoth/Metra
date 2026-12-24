# AI key store - one DPAPI-encrypted file per registry root under %LOCALAPPDATA%\Metra\keys.
# Keys are encrypted for the current Windows user on this machine. Nothing here writes a
# plaintext key to disk, and status output never includes the key value. Reading the personal
# root falls back to the cursor-build loop key file (%USERPROFILE%\.keys\cursor-loop-key.txt)
# when no DPAPI file is stored; nothing here writes that file.

$script:MetraAiKeyRoots = @('work', 'personal', 'claude')

function Get-MetraAiKeyDirectory {
    [CmdletBinding()]
    param()

    $base = $env:LOCALAPPDATA
    if ([string]::IsNullOrWhiteSpace($base)) {
        $base = [Environment]::GetFolderPath('LocalApplicationData')
    }
    return (Join-Path $base 'Metra\keys')
}

function Get-MetraPersonalLoopKeyPath {
    [CmdletBinding()]
    param()

    $homeDir = $env:USERPROFILE
    if ([string]::IsNullOrWhiteSpace($homeDir)) {
        $homeDir = [Environment]::GetFolderPath('UserProfile')
    }
    if ([string]::IsNullOrWhiteSpace($homeDir)) { return $null }
    return (Join-Path $homeDir '.keys\cursor-loop-key.txt')
}

function Test-MetraAiKeyRootName {
    [CmdletBinding()]
    param(
        [string]$Root
    )

    return ($script:MetraAiKeyRoots -contains $Root)
}

function Get-MetraAiKeyFilePath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [string]$Directory = (Get-MetraAiKeyDirectory)
    )

    if (-not (Test-MetraAiKeyRootName -Root $Root)) {
        throw ("Unknown key root '{0}'. Use one of: {1}" -f $Root, ($script:MetraAiKeyRoots -join ', '))
    }
    return (Join-Path $Directory ("{0}.dpapi" -f $Root))
}

function Save-MetraAiKey {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][securestring]$Secure,
        [string]$Directory = (Get-MetraAiKeyDirectory)
    )

    $path = Get-MetraAiKeyFilePath -Root $Root -Directory $Directory
    if ($Secure.Length -eq 0) {
        throw 'The key is empty; nothing was stored.'
    }

    if (-not (Test-Path -LiteralPath $Directory)) {
        New-Item -ItemType Directory -Path $Directory -Force | Out-Null
    }

    # ConvertFrom-SecureString without -Key uses DPAPI (current user, this machine).
    $encrypted = ConvertFrom-SecureString -SecureString $Secure
    $temp = "$path.tmp"
    $utf8 = [System.Text.UTF8Encoding]::new($false)
    [System.IO.File]::WriteAllText($temp, $encrypted, $utf8)
    Move-Item -LiteralPath $temp -Destination $path -Force
    return $path
}

function Read-MetraAiKey {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [string]$Directory = (Get-MetraAiKeyDirectory)
    )

    $path = Get-MetraAiKeyFilePath -Root $Root -Directory $Directory
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        # Personal-only fallback (matches cursor-build): the canonical loop key file under the
        # user profile, used only when no DPAPI file is stored. No caller-supplied path.
        $fallbackPath = Get-MetraPersonalLoopKeyPath
        if ($Root -eq 'personal' -and -not [string]::IsNullOrWhiteSpace($fallbackPath) -and (Test-Path -LiteralPath $fallbackPath -PathType Leaf)) {
            try {
                $raw = [System.IO.File]::ReadAllText($fallbackPath)
                if ($raw.Length -gt 0 -and $raw[0] -eq [char]0xFEFF) { $raw = $raw.Substring(1) }
                $raw = $raw.Trim()
                if (-not [string]::IsNullOrWhiteSpace($raw)) { return $raw }
            }
            catch {
                return $null
            }
        }
        return $null
    }

    $encrypted = [System.IO.File]::ReadAllText($path).Trim()
    $secure = ConvertTo-SecureString -String $encrypted
    $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
    try {
        return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
    }
    finally {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
}

function Test-MetraLoopKeyFileAclBroad {
    [CmdletBinding()]
    param([string]$Path)

    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    try {
        $acl = Get-Acl -LiteralPath $Path
        $broadIds = @('S-1-1-0', 'S-1-5-11', 'S-1-5-32-545')
        foreach ($rule in @($acl.Access)) {
            if ($rule.AccessControlType -ne [System.Security.AccessControl.AccessControlType]::Allow) { continue }
            $identity = [string]$rule.IdentityReference
            $sid = ''
            try { $sid = $rule.IdentityReference.Translate([System.Security.Principal.SecurityIdentifier]).Value } catch { $sid = $identity }
            if ($sid -in $broadIds -or $identity -in @('Everyone', 'BUILTIN\Users', 'NT AUTHORITY\Authenticated Users')) { return $true }
        }
    }
    catch {
        return $false
    }
    return $false
}

function Get-MetraAiKeyStatusRows {
    [CmdletBinding()]
    param(
        [string]$Directory = (Get-MetraAiKeyDirectory)
    )

    foreach ($root in $script:MetraAiKeyRoots) {
        $path = Get-MetraAiKeyFilePath -Root $root -Directory $Directory
        $stored = Test-Path -LiteralPath $path -PathType Leaf
        $readable = $false
        $updated = $null
        $source = $null
        if ($stored) {
            $updated = (Get-Item -LiteralPath $path).LastWriteTime
            $source = 'dpapi'
        }
        try {
            # Read only to prove a key resolves for this user; the value is discarded here.
            # For personal this includes the loop-key file fallback when no DPAPI file is stored.
            $probe = Read-MetraAiKey -Root $root -Directory $Directory
            $readable = -not [string]::IsNullOrEmpty($probe)
            $probe = $null
        }
        catch {
            $readable = $false
        }
        if (-not $stored -and $readable) { $source = 'loop-key-file' }
        # ResolvedPath is the file the key actually came from. Path always names the DPAPI
        # leaf, which does not exist when Source is 'loop-key-file'.
        $resolvedPath = $null
        if ($source -eq 'loop-key-file') { $resolvedPath = Get-MetraPersonalLoopKeyPath }
        elseif ($stored) { $resolvedPath = $path }
        $warning = $null
        if ($source -eq 'loop-key-file' -and (Test-MetraLoopKeyFileAclBroad -Path $resolvedPath)) {
            $warning = 'loop-key-file grants access beyond the current user; restrict its ACL to the current user.'
        }

        [PSCustomObject]@{
            Root         = $root
            Stored       = [bool]$stored
            Readable     = [bool]$readable
            Updated      = $updated
            Path         = $path
            Source       = $source
            ResolvedPath = $resolvedPath
            Warning      = $warning
        }
    }
}

function Remove-MetraAiKeyFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [string]$Directory = (Get-MetraAiKeyDirectory)
    )

    $path = Get-MetraAiKeyFilePath -Root $Root -Directory $Directory
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        return $false
    }
    Remove-Item -LiteralPath $path -Force
    return $true
}

function Resolve-MetraAiKeyRootForPath {
    [CmdletBinding()]
    param(
        [string]$Path
    )

    if ([string]::IsNullOrWhiteSpace($Path)) { return $null }
    try {
        $full = [System.IO.Path]::GetFullPath($Path.Trim())
    }
    catch {
        return $null
    }

    if (Test-Path -LiteralPath $full -PathType Leaf) {
        $full = [System.IO.Path]::GetDirectoryName($full)
    }

    # hybrid / skip / unmarked / invalid markers fall through to the containing root.
    if (Get-Command Read-MetraRootMarker -ErrorAction SilentlyContinue) {
        $marker = Read-MetraRootMarker -ProjectPath $full
        if ($marker.Status -eq 'ok' -and $marker.Value -in @('work', 'personal')) { return $marker.Value }
    }

    if (Get-Command Get-MetraRoots -ErrorAction SilentlyContinue) {
        $bestRoot = $null
        $bestLen = -1
        foreach ($r in @(Get-MetraRoots -IncludeMissing)) {
            $rName = ([string]$r.Name).Trim().ToLowerInvariant()
            $rPath = [string]$r.Path
            if ([string]::IsNullOrWhiteSpace($rPath) -or $rName -notin @('work', 'personal')) { continue }
            try {
                $rFull = [System.IO.Path]::GetFullPath($rPath).TrimEnd('\', '/')
            }
            catch {
                continue
            }
            if (
                $full.Equals($rFull, [StringComparison]::OrdinalIgnoreCase) -or
                $full.StartsWith($rFull + [System.IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)
            ) {
                if ($rFull.Length -gt $bestLen) {
                    $bestLen = $rFull.Length
                    $bestRoot = $rName
                }
            }
        }
        if ($bestRoot) { return $bestRoot }
    }

    return $null
}
