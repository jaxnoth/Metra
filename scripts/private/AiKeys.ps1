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

    # Markers are read nearest first: the folder itself, its git top level, then (for a linked
    # worktree) the main worktree. The marker is gitignored, so a linked worktree (for example
    # Homelab-hub next to Homelab) usually has none of its own and takes the main worktree's.
    # An explicit marker nearer the project always wins: a worktree's own hybrid or skip marker
    # stops the search (intended), so it never inherits the main checkout's work/personal
    # marker, and the key comes from the containing configured root instead. Unmarked or
    # invalid markers keep searching outward.
    if (Get-Command Read-MetraRootMarker -ErrorAction SilentlyContinue) {
        foreach ($markerDir in @(Get-MetraAiKeyMarkerCandidateDirs -Path $full)) {
            $marker = Read-MetraRootMarker -ProjectPath $markerDir
            if ($marker.Status -eq 'ok' -and $marker.Value -in @('work', 'personal')) { return $marker.Value }
            if ($marker.Status -eq 'ok') { break }
        }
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

function Get-MetraAiKeyLinkedWorktreeMainTop {
    <#
    .SYNOPSIS
        Returns the main worktree's top folder for a linked worktree, or $null when git's
        back-link does not check out (then that folder's .metra-root is not inherited).
    .DESCRIPTION
        A .git file can name any gitdir, so its target is trusted only when git's own links
        agree: <gitdir>/gitdir points back at this worktree's .git file, <gitdir>/commondir
        resolves to a folder named .git (its parent is the main worktree), and gitdir sits
        directly under <commondir>/worktrees. Git writes an absolute gitdir for linked
        worktrees, so an absolute path is fine; the back-link is what proves it.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$WorktreeTop,
        [Parameter(Mandatory)][string]$GitDir
    )

    $norm = {
        param([string]$p, [string]$base)
        if (-not [System.IO.Path]::IsPathRooted($p)) { $p = Join-Path $base $p }
        return [System.IO.Path]::GetFullPath($p).TrimEnd('\', '/')
    }
    $skip = {
        param([string]$why)
        Write-Warning "Not using the main worktree's .metra-root for '$WorktreeTop': $why. The containing root decides the key instead."
        return $null
    }

    $gitDir = & $norm $GitDir $WorktreeTop
    $backFile = Join-Path $gitDir 'gitdir'
    if (-not (Test-Path -LiteralPath $backFile -PathType Leaf)) {
        return (& $skip "its gitdir '$gitDir' has no gitdir back-link file")
    }
    $back = ([System.IO.File]::ReadAllText($backFile)).Trim()
    if ([string]::IsNullOrWhiteSpace($back)) { return (& $skip "the gitdir back-link in '$gitDir' is empty") }
    $backPath = & $norm $back $gitDir
    $ownDotGit = & $norm (Join-Path $WorktreeTop '.git') $WorktreeTop
    if (-not $backPath.Equals($ownDotGit, [StringComparison]::OrdinalIgnoreCase)) {
        return (& $skip "the gitdir back-link in '$gitDir' points at '$backPath', not this worktree")
    }

    $commonFile = Join-Path $gitDir 'commondir'
    if (-not (Test-Path -LiteralPath $commonFile -PathType Leaf)) {
        return (& $skip "its gitdir '$gitDir' has no commondir file")
    }
    $commonDir = & $norm (([System.IO.File]::ReadAllText($commonFile)).Trim()) $gitDir
    if ([System.IO.Path]::GetFileName($commonDir) -ne '.git' -or -not (Test-Path -LiteralPath $commonDir -PathType Container)) {
        return (& $skip "its commondir '$commonDir' is not a .git folder")
    }
    $worktreesDir = Join-Path $commonDir 'worktrees'
    $gitDirParent = [System.IO.Path]::GetDirectoryName($gitDir)
    if (-not $gitDirParent -or -not $gitDirParent.TrimEnd('\', '/').Equals($worktreesDir, [StringComparison]::OrdinalIgnoreCase)) {
        return (& $skip "its gitdir '$gitDir' is not under '$worktreesDir'")
    }
    return [System.IO.Path]::GetDirectoryName($commonDir)
}

function Get-MetraAiKeyMarkerCandidateDirs {
    <#
    .SYNOPSIS
        Folders whose .metra-root marker may classify Path, nearest first: Path itself, the git
        top level that contains it, and for a linked worktree the main worktree's top level.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $dirs = [System.Collections.Generic.List[string]]::new()
    $dirs.Add($Path)

    # Walk up to the first folder that holds .git (a directory, or a file in a linked worktree).
    $top = $null
    $cursor = $Path
    for ($i = 0; $i -lt 64 -and -not [string]::IsNullOrWhiteSpace($cursor); $i++) {
        if (Test-Path -LiteralPath (Join-Path $cursor '.git')) { $top = $cursor; break }
        $parent = [System.IO.Path]::GetDirectoryName($cursor)
        if ([string]::IsNullOrWhiteSpace($parent) -or $parent -eq $cursor) { break }
        $cursor = $parent
    }
    if (-not $top) { return $dirs.ToArray() }
    if (-not $top.Equals($Path, [StringComparison]::OrdinalIgnoreCase)) { $dirs.Add($top) }

    $dotGit = Join-Path $top '.git'
    if (Test-Path -LiteralPath $dotGit -PathType Leaf) {
        try {
            $line = ([System.IO.File]::ReadAllText($dotGit)).Trim()
            if ($line -match '^gitdir:\s*(.+)$') {
                $gitDir = $Matches[1].Trim()
                if (-not [System.IO.Path]::IsPathRooted($gitDir)) { $gitDir = Join-Path $top $gitDir }
                $gitDir = [System.IO.Path]::GetFullPath($gitDir).TrimEnd('\', '/')
                $mainTop = Get-MetraAiKeyLinkedWorktreeMainTop -WorktreeTop $top -GitDir $gitDir
                if ($mainTop -and -not $dirs.Contains($mainTop)) { $dirs.Add($mainTop) }
            }
        }
        catch {
            # Unreadable .git file: no main-worktree marker; the containing root decides.
        }
    }
    return $dirs.ToArray()
}

function Get-MetraAiKeyShapeProblem {
    <#
    .SYNOPSIS
        Returns why Key does not look like a key for Root, or $null when the shape is fine.
        Never includes any part of the key in the message.
    .DESCRIPTION
        Cursor keys (work, personal) are a short lowercase prefix, an underscore, then one or
        more underscore-separated hex groups, with no spaces or quotes. Claude keys start with
        sk-ant-. A failed paste (cut off, wrapped, carrying quotes, a label or a second line)
        fails here instead of being stored.
        The shape matches the keys Cursor issues today and a mismatch gives a clear message;
        widen it only if Cursor changes its key format.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [AllowNull()][AllowEmptyString()][string]$Key
    )

    if ([string]::IsNullOrEmpty($Key)) { return 'nothing was pasted' }
    if ($Key -match '[\r\n]') { return 'the paste holds more than one line' }
    if ($Key -match '\s') { return 'the paste holds spaces or tabs inside the key' }
    if ($Key -match '[''"`<>]') { return 'the paste holds quotes or brackets; paste the key alone' }
    if ($Key -match '[^\x21-\x7E]') { return 'the paste holds characters that never appear in a key' }
    if ($Root -eq 'claude') {
        if ($Key -notmatch '^sk-ant-[A-Za-z0-9_\-]{20,}$') { return 'a Claude key starts with sk-ant- followed by at least 20 letters, digits, - or _' }
        return $null
    }
    if ($Key.Length -lt 40) { return ('the paste is {0} characters; a Cursor key is at least 40, so it was probably cut off' -f $Key.Length) }
    if ($Key.Length -gt 256) { return 'the paste is longer than any Cursor key; paste the key alone' }
    if ($Key -cnotmatch '^[a-z]{2,10}_[0-9a-f]{16,}(?:_[0-9a-f]{16,})*$') {
        return 'a Cursor key is a short lowercase prefix, an underscore, then hex digits (0-9, a-f); this paste does not match'
    }
    return $null
}

function Resolve-MetraCursorKey {
    <#
    .SYNOPSIS
        The one resolver for Cursor keys: given a project path or root, returns that root's key.
    .DESCRIPTION
        Root comes from -Root, else from the project at -Path (Resolve-MetraAiKeyRootForPath:
        .metra-root marker, the main worktree's marker for a linked worktree, then the longest
        configured root that contains the path). The key is that root's stored key only
        (personal also reads the cursor-build loop key file). There is no fallback to the other
        root and none to the CURSOR_API_KEY environment variable, which Metra no longer reads.

        Ok is false, with Code and an operator Message, when: the project has no work or
        personal root (root_unresolved); the root has no key (key_missing); the stored key is
        not shaped like a Cursor key (key_shape); or the stored key is the same as the other
        root's key, so one of them was stored under the wrong profile (key_profile_mismatch).
        The key value never appears in Message.
    .OUTPUTS
        PSCustomObject: Ok, Root, Key, Code, Message.
    #>
    [CmdletBinding()]
    param(
        [string]$Path,
        [ValidateSet('', 'work', 'personal')]
        [string]$Root,
        [string]$Directory = (Get-MetraAiKeyDirectory)
    )

    $result = [PSCustomObject]@{ Ok = $false; Root = $null; Key = $null; Code = $null; Message = $null }

    $effective = $null
    if (-not [string]::IsNullOrWhiteSpace($Root)) { $effective = $Root.Trim().ToLowerInvariant() }
    elseif (-not [string]::IsNullOrWhiteSpace($Path)) { $effective = Resolve-MetraAiKeyRootForPath -Path $Path }
    if ([string]::IsNullOrWhiteSpace($effective)) {
        $where = if ([string]::IsNullOrWhiteSpace($Path)) { 'No project path was given' } else { "'$Path' is not under the work or personal root and has no work/personal .metra-root marker" }
        $result.Code = 'root_unresolved'
        $result.Message = ("{0}, so Metra cannot tell which Cursor key to use. Mark the project (.metra-root = work or personal) or move it under a configured root." -f $where)
        return $result
    }
    $result.Root = $effective

    $key = $null
    try { $key = Read-MetraAiKey -Root $effective -Directory $Directory } catch { $key = $null }
    $key = ([string]$key).Trim()
    if ([string]::IsNullOrWhiteSpace($key)) {
        $result.Code = 'key_missing'
        $result.Message = ("No Cursor key is stored for the {0} root. Store it with: .\metra.ps1 keys set -Root {0}" -f $effective)
        return $result
    }

    $shape = Get-MetraAiKeyShapeProblem -Root $effective -Key $key
    if ($shape) {
        $result.Code = 'key_shape'
        $result.Message = ("The stored {0} key does not look like a Cursor key ({1}). Store it again with: .\metra.ps1 keys set -Root {0} -Force" -f $effective, $shape)
        return $result
    }

    $other = if ($effective -eq 'work') { 'personal' } else { 'work' }
    $otherKey = $null
    try { $otherKey = Read-MetraAiKey -Root $other -Directory $Directory } catch { $otherKey = $null }
    if (-not [string]::IsNullOrWhiteSpace($otherKey) -and ([string]$otherKey).Trim() -ceq $key) {
        $result.Code = 'key_profile_mismatch'
        $result.Message = ("The work and personal roots hold the same Cursor key, so one was stored under the wrong profile. Store each root's own key: .\metra.ps1 keys set -Root work -Force, then -Root personal -Force")
        return $result
    }

    $result.Ok = $true
    $result.Key = $key
    return $result
}

function Read-MetraAiKeySecureInput {
    <#
    .SYNOPSIS
        One masked prompt. Separate so tests can mock the console.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Prompt)

    return (Read-Host -Prompt $Prompt -AsSecureString)
}

function Read-MetraAiKeyFromPrompt {
    <#
    .SYNOPSIS
        Asks for a root's key with a masked prompt, checks it, and asks again on a bad paste.
    .DESCRIPTION
        Never takes the key as an argument, so it stays out of shell history. Surrounding
        whitespace from the paste is dropped. A paste that fails Get-MetraAiKeyShapeProblem, or
        that equals the other Cursor root's stored key, is refused with the reason (never the
        value) and the prompt repeats, up to MaxAttempts. An empty paste, or a console that
        cannot prompt, stops without storing anything. Never throws for a bad paste.
    .OUTPUTS
        PSCustomObject: Ok, Secure (SecureString when Ok), Message.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Root,
        [ValidateRange(1, 20)][int]$MaxAttempts = 5,
        [string]$Directory = (Get-MetraAiKeyDirectory)
    )

    $other = switch ($Root) { 'work' { 'personal' } 'personal' { 'work' } default { $null } }
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        $prompt = "Paste the {0} key (input is hidden; press Enter on an empty line to stop)" -f $Root
        if ($attempt -gt 1) { $prompt = "Try again: paste the {0} key (attempt {1} of {2})" -f $Root, $attempt, $MaxAttempts }
        $secure = $null
        try {
            $secure = Read-MetraAiKeySecureInput -Prompt $prompt
        }
        catch {
            return [PSCustomObject]@{ Ok = $false; Secure = $null; Message = 'This console cannot show a hidden prompt, so nothing was stored. Run .\metra.ps1 keys set in an interactive PowerShell window.' }
        }
        if ($null -eq $secure -or $secure.Length -eq 0) {
            return [PSCustomObject]@{ Ok = $false; Secure = $null; Message = 'Nothing was pasted; no key was stored.' }
        }

        $plain = $null
        $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
        try { $plain = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr) }
        finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr) }
        $secure.Dispose()
        $plain = ([string]$plain).Trim()

        $problem = Get-MetraAiKeyShapeProblem -Root $Root -Key $plain
        if (-not $problem -and $other) {
            $otherKey = $null
            try { $otherKey = Read-MetraAiKey -Root $other -Directory $Directory } catch { $otherKey = $null }
            if (-not [string]::IsNullOrWhiteSpace($otherKey) -and ([string]$otherKey).Trim() -ceq $plain) {
                $problem = "that is the key already stored for the $other root; paste the $Root key"
            }
        }
        if ($problem) {
            $plain = $null
            Write-Warning ("That paste was not stored: {0}." -f $problem)
            continue
        }

        $clean = [System.Security.SecureString]::new()
        foreach ($ch in $plain.ToCharArray()) { $clean.AppendChar($ch) }
        $clean.MakeReadOnly()
        $plain = $null
        return [PSCustomObject]@{ Ok = $true; Secure = $clean; Message = $null }
    }
    return [PSCustomObject]@{ Ok = $false; Secure = $null; Message = ("No usable {0} key after {1} tries; nothing was stored. Copy the key again and re-run .\metra.ps1 keys set -Root {0}." -f $Root, $MaxAttempts) }
}

function Test-MetraAnyCursorKeyResolves {
    <#
    .SYNOPSIS
        True when the work or the personal root has a usable Cursor key (status probes only).
    #>
    [CmdletBinding()]
    param()

    foreach ($r in @('work', 'personal')) {
        if ((Resolve-MetraCursorKey -Root $r).Ok) { return $true }
    }
    return $false
}
