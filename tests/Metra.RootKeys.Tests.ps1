#Requires -Version 7
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

Describe 'Metra root markers' {
    BeforeAll {
        $metraRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
        Import-Module (Join-Path $metraRoot 'scripts\Metra.psd1') -Force
    }

    It 'a folder with no marker file is unmarked, not work or personal' {
        $dir = Join-Path $TestDrive 'NoMarker'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        InModuleScope Metra -Parameters @{ Dir = $dir } {
            param($Dir)
            $marker = Read-MetraRootMarker -ProjectPath $Dir
            $marker.Status | Should -Be 'unmarked'
            $marker.Value | Should -BeNullOrEmpty
        }
    }

    It 'accepts work, personal, hybrid, and skip with stray whitespace or case' {
        $cases = @{ 'Work' = "work`r`n"; 'Personal' = "  personal  "; 'Meta' = "hybrid`n"; 'Skipped' = 'skip' }
        foreach ($name in $cases.Keys) {
            $dir = Join-Path $TestDrive $name
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
            [System.IO.File]::WriteAllText((Join-Path $dir '.metra-root'), $cases[$name])
        }
        InModuleScope Metra -Parameters @{ Base = $TestDrive } {
            param($Base)
            (Read-MetraRootMarker -ProjectPath (Join-Path $Base 'Work')).Value | Should -Be 'work'
            (Read-MetraRootMarker -ProjectPath (Join-Path $Base 'Personal')).Value | Should -Be 'personal'
            (Read-MetraRootMarker -ProjectPath (Join-Path $Base 'Meta')).Value | Should -Be 'hybrid'
            (Read-MetraRootMarker -ProjectPath (Join-Path $Base 'Skipped')).Value | Should -Be 'skip'
        }
    }

    It 'flags an unknown marker value as invalid rather than guessing a root' {
        $dir = Join-Path $TestDrive 'Typo'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $dir '.metra-root'), "persnal`n")
        InModuleScope Metra -Parameters @{ Dir = $dir } {
            param($Dir)
            $marker = Read-MetraRootMarker -ProjectPath $Dir
            $marker.Status | Should -Be 'invalid'
            $marker.Problem | Should -Match 'persnal'
        }
    }

    It 'treats an empty marker file as invalid' {
        $dir = Join-Path $TestDrive 'Empty'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $dir '.metra-root'), '')
        InModuleScope Metra -Parameters @{ Dir = $dir } {
            param($Dir)
            (Read-MetraRootMarker -ProjectPath $Dir).Status | Should -Be 'invalid'
        }
    }

    It 'audit lists every folder under a present root and skips missing roots and loose files' {
        $rootDir = Join-Path $TestDrive 'AuditRoot'
        New-Item -ItemType Directory -Path (Join-Path $rootDir 'Good') -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $rootDir 'Bare') -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $rootDir 'Odd') -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $rootDir 'Good\.metra-root'), "work`n")
        [System.IO.File]::WriteAllText((Join-Path $rootDir 'Odd\.metra-root'), "bogus`n")
        [System.IO.File]::WriteAllText((Join-Path $rootDir 'loose.txt'), 'not a folder')

        InModuleScope Metra -Parameters @{ RootDir = $rootDir; Missing = (Join-Path $TestDrive 'NotHere') } {
            param($RootDir, $Missing)
            $roots = @(
                [PSCustomObject]@{ Name = 'work'; Path = $RootDir; Exists = $true }
                [PSCustomObject]@{ Name = 'personal'; Path = $Missing; Exists = $false }
            )
            $rows = @(Get-MetraRootAuditRows -Roots $roots)
            $rows.Count | Should -Be 3
            ($rows | Where-Object Name -eq 'Good').Status | Should -Be 'ok'
            ($rows | Where-Object Name -eq 'Bare').Status | Should -Be 'unmarked'
            ($rows | Where-Object Name -eq 'Odd').Status | Should -Be 'invalid'
            @($rows | Where-Object FolderRoot -eq 'personal').Count | Should -Be 0
        }
    }

    It 'flags a work or personal marker that disagrees with the root the folder sits under' {
        $workDir = Join-Path $TestDrive 'MismatchWork'
        $personalDir = Join-Path $TestDrive 'MismatchPersonal'
        New-Item -ItemType Directory -Path (Join-Path $workDir 'Private') -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $workDir 'OnTheJob') -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $workDir 'Meta') -Force | Out-Null
        New-Item -ItemType Directory -Path (Join-Path $personalDir 'WorkOnPersonal') -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $workDir 'Private\.metra-root'), "personal`n")
        [System.IO.File]::WriteAllText((Join-Path $workDir 'OnTheJob\.metra-root'), "work`n")
        [System.IO.File]::WriteAllText((Join-Path $workDir 'Meta\.metra-root'), "hybrid`n")
        [System.IO.File]::WriteAllText((Join-Path $personalDir 'WorkOnPersonal\.metra-root'), "work`n")

        InModuleScope Metra -Parameters @{ WorkDir = $workDir; PersonalDir = $personalDir } {
            param($WorkDir, $PersonalDir)
            $roots = @(
                [PSCustomObject]@{ Name = 'work'; Path = $WorkDir; Exists = $true }
                [PSCustomObject]@{ Name = 'personal'; Path = $PersonalDir; Exists = $true }
            )
            $rows = @(Get-MetraRootAuditRows -Roots $roots)
            ($rows | Where-Object Name -eq 'Private').RootMismatch | Should -BeTrue
            ($rows | Where-Object Name -eq 'OnTheJob').RootMismatch | Should -BeFalse
            ($rows | Where-Object Name -eq 'Meta').RootMismatch | Should -BeFalse
            ($rows | Where-Object Name -eq 'WorkOnPersonal').RootMismatch | Should -BeTrue
        }
    }
}

Describe 'Metra AI key store' {
    BeforeAll {
        $metraRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
        Import-Module (Join-Path $metraRoot 'scripts\Metra.psd1') -Force
        $script:FakeKey = 'fake-test-key-0123456789abcdef'
    }

    It 'round-trips a key through DPAPI and never writes it as plaintext' {
        $dir = Join-Path $TestDrive 'roundtrip'
        InModuleScope Metra -Parameters @{ Dir = $dir; Key = $script:FakeKey } {
            param($Dir, $Key)
            $secure = ConvertTo-SecureString -String $Key -AsPlainText -Force
            $path = Save-MetraAiKey -Root 'work' -Secure $secure -Directory $Dir
            Test-Path -LiteralPath $path | Should -BeTrue
            (Get-Content -LiteralPath $path -Raw) | Should -Not -Match ([regex]::Escape($Key))
            Read-MetraAiKey -Root 'work' -Directory $Dir | Should -Be $Key
        }
    }

    It 'status reports stored and readable without ever returning the key' {
        $dir = Join-Path $TestDrive 'status'
        InModuleScope Metra -Parameters @{ Dir = $dir; Key = $script:FakeKey } {
            param($Dir, $Key)
            $secure = ConvertTo-SecureString -String $Key -AsPlainText -Force
            $null = Save-MetraAiKey -Root 'personal' -Secure $secure -Directory $Dir
            $rows = @(Get-MetraAiKeyStatusRows -Directory $Dir)
            ($rows | Where-Object Root -eq 'personal').Stored | Should -BeTrue
            ($rows | Where-Object Root -eq 'personal').Readable | Should -BeTrue
            ($rows | Where-Object Root -eq 'work').Stored | Should -BeFalse
            ($rows | ConvertTo-Json -Depth 4) | Should -Not -Match ([regex]::Escape($Key))
        }
    }

    It 'rejects an empty key and an unknown root without writing anything' {
        $dir = Join-Path $TestDrive 'rejects'
        InModuleScope Metra -Parameters @{ Dir = $dir } {
            param($Dir)
            $empty = [System.Security.SecureString]::new()
            { Save-MetraAiKey -Root 'work' -Secure $empty -Directory $Dir } | Should -Throw -ExpectedMessage '*empty*'
            $good = ConvertTo-SecureString -String 'x' -AsPlainText -Force
            { Save-MetraAiKey -Root 'bank' -Secure $good -Directory $Dir } | Should -Throw -ExpectedMessage '*Unknown key root*'
            Test-Path -LiteralPath (Join-Path $Dir 'work.dpapi') | Should -BeFalse
        }
    }

    It 'remove deletes a stored key and reports nothing to remove the second time' {
        $dir = Join-Path $TestDrive 'remove'
        InModuleScope Metra -Parameters @{ Dir = $dir; Key = $script:FakeKey } {
            param($Dir, $Key)
            $secure = ConvertTo-SecureString -String $Key -AsPlainText -Force
            $null = Save-MetraAiKey -Root 'claude' -Secure $secure -Directory $Dir
            Remove-MetraAiKeyFile -Root 'claude' -Directory $Dir | Should -BeTrue
            Remove-MetraAiKeyFile -Root 'claude' -Directory $Dir | Should -BeFalse
            Read-MetraAiKey -Root 'claude' -Directory $Dir | Should -BeNullOrEmpty
        }
    }

    It 'set refuses to overwrite an existing key without -Force and never prompts' {
        $dir = Join-Path $TestDrive 'overwrite'
        InModuleScope Metra -Parameters @{ Dir = $dir; Key = $script:FakeKey } {
            param($Dir, $Key)
            Mock Get-MetraAiKeyDirectory { $Dir }
            Mock Read-Host { throw 'should not prompt when a key already exists' }
            $secure = ConvertTo-SecureString -String $Key -AsPlainText -Force
            $null = Save-MetraAiKey -Root 'work' -Secure $secure -Directory $Dir
            { Invoke-MetraKeysCommand -Subcommand set -Root 'work' } | Should -Throw -ExpectedMessage '*-Force*'
            Should -Invoke Read-Host -Times 0
        }
    }

    It 'resolves the key root from marker, then longest containing root, and accepts file paths' {
        $workRoot = Join-Path $TestDrive 'rk-work'
        $personalRoot = Join-Path $workRoot 'nested-personal'
        foreach ($d in 'Marked', 'Hybrid', 'Plain') { New-Item -ItemType Directory -Path (Join-Path $workRoot $d) -Force | Out-Null }
        New-Item -ItemType Directory -Path (Join-Path $personalRoot 'Game') -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $workRoot 'Marked\.metra-root'), "personal`n")
        [System.IO.File]::WriteAllText((Join-Path $workRoot 'Hybrid\.metra-root'), "hybrid`n")
        [System.IO.File]::WriteAllText((Join-Path $workRoot 'Plain\file.ps1'), '#')

        InModuleScope Metra -Parameters @{ WorkRoot = $workRoot; PersonalRoot = $personalRoot; Outside = (Join-Path $TestDrive 'elsewhere') } {
            param($WorkRoot, $PersonalRoot, $Outside)
            Mock Get-MetraRoots {
                @(
                    [PSCustomObject]@{ Name = 'work'; Path = $WorkRoot; Exists = $true }
                    [PSCustomObject]@{ Name = 'personal'; Path = $PersonalRoot; Exists = $true }
                )
            }
            Resolve-MetraAiKeyRootForPath -Path (Join-Path $WorkRoot 'Marked') | Should -Be 'personal'
            Resolve-MetraAiKeyRootForPath -Path (Join-Path $WorkRoot 'Hybrid') | Should -Be 'work'
            Resolve-MetraAiKeyRootForPath -Path (Join-Path $WorkRoot 'Plain\file.ps1') | Should -Be 'work'
            Resolve-MetraAiKeyRootForPath -Path (Join-Path $PersonalRoot 'Game') | Should -Be 'personal'
            Resolve-MetraAiKeyRootForPath -Path $Outside | Should -BeNullOrEmpty
            Resolve-MetraAiKeyRootForPath -Path '' | Should -BeNullOrEmpty
        }
    }

    It 'root-scoped Cursor key lookup returns only that root key and never reads CURSOR_API_KEY' {
        $workKey = 'test_' + ('0123456789abcdef' * 3)
        InModuleScope Metra -Parameters @{ StoredWorkKey = $workKey } {
            param($StoredWorkKey)
            $Key = $StoredWorkKey
            Mock Read-MetraAiKey { $null } -ParameterFilter { $Root -eq 'personal' }
            Mock Read-MetraAiKey { $StoredWorkKey } -ParameterFilter { $Root -eq 'work' }
            $saved = $env:CURSOR_API_KEY
            try {
                $env:CURSOR_API_KEY = 'test_' + ('fedcba9876543210' * 3)
                Get-MetraCursorApiKey -Root 'work' | Should -Be $Key
                # No cross-root fallback and no env fallback: a missing personal key is $null.
                Get-MetraCursorApiKey -Root 'personal' | Should -BeNullOrEmpty
                # Without a root or a path there is no environment lookup at all.
                Get-MetraCursorApiKey | Should -BeNullOrEmpty
                $env:CURSOR_API_KEY | Should -Be ('test_' + ('fedcba9876543210' * 3))
                { Get-MetraCursorApiKey -Root 'bank' } | Should -Throw
            }
            finally {
                if ($null -eq $saved) { Remove-Item Env:CURSOR_API_KEY -ErrorAction SilentlyContinue } else { $env:CURSOR_API_KEY = $saved }
            }
        }
    }

    It 'Resolve-MetraCursorKey reports missing, malformed, and wrong-profile keys without the value' {
        $good = 'test_' + ('0123456789abcdef' * 3)
        InModuleScope Metra -Parameters @{ Good = $good } {
            param($Good)
            Mock Read-MetraAiKey { $null }
            $r = Resolve-MetraCursorKey -Root 'work'
            $r.Ok | Should -BeFalse
            $r.Code | Should -Be 'key_missing'
            $r.Message | Should -Match 'keys set -Root work'

            Mock Read-MetraAiKey { 'not a key at all' } -ParameterFilter { $Root -eq 'work' }
            $r = Resolve-MetraCursorKey -Root 'work'
            $r.Code | Should -Be 'key_shape'
            $r.Message | Should -Not -Match 'not a key at all'

            # Filtered mocks outrank default ones, so give both roots the same key explicitly.
            Mock Read-MetraAiKey { $Good } -ParameterFilter { $Root -eq 'work' }
            Mock Read-MetraAiKey { $Good } -ParameterFilter { $Root -eq 'personal' }
            $r = Resolve-MetraCursorKey -Root 'personal'
            $r.Ok | Should -BeFalse
            $r.Code | Should -Be 'key_profile_mismatch'
            $r.Message | Should -Not -Match $Good

            $r = Resolve-MetraCursorKey
            $r.Code | Should -Be 'root_unresolved'
        }
    }

    It 'Resolve-MetraCursorKey uses the project root and refuses a project outside both roots' {
        $workRoot = Join-Path $TestDrive 'rck-work'
        $proj = Join-Path $workRoot 'Proj'
        $mine = Join-Path $workRoot 'Mine'
        New-Item -ItemType Directory -Path $proj, $mine -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $mine '.metra-root'), 'personal')
        $workKey = 'test_' + ('0123456789abcdef' * 3)
        $personalKey = 'test_' + ('fedcba9876543210' * 3)
        InModuleScope Metra -Parameters @{ WorkRoot = $workRoot; Proj = $proj; Mine = $mine; WorkKey = $workKey; PersonalKey = $personalKey; Outside = (Join-Path $TestDrive 'nowhere') } {
            param($WorkRoot, $Proj, $Mine, $WorkKey, $PersonalKey, $Outside)
            Mock Get-MetraRoots { @([PSCustomObject]@{ Name = 'work'; Path = $WorkRoot; Exists = $true }) }
            Mock Read-MetraAiKey { $WorkKey } -ParameterFilter { $Root -eq 'work' }
            Mock Read-MetraAiKey { $PersonalKey } -ParameterFilter { $Root -eq 'personal' }
            $w = Resolve-MetraCursorKey -Path $Proj
            $w.Root | Should -Be 'work'
            $w.Key | Should -Be $WorkKey
            $p = Resolve-MetraCursorKey -Path $Mine
            $p.Root | Should -Be 'personal'
            $p.Key | Should -Be $PersonalKey
            $o = Resolve-MetraCursorKey -Path $Outside
            $o.Ok | Should -BeFalse
            $o.Code | Should -Be 'root_unresolved'
        }
    }

    It 'a linked git worktree without a marker takes the main worktree marker' {
        $workRoot = Join-Path $TestDrive 'wt-work'
        $main = Join-Path $workRoot 'Homeish'
        $linked = Join-Path $workRoot 'Homeish-hub'
        $gitWt = Join-Path $main '.git\worktrees\Homeish-hub'
        New-Item -ItemType Directory -Path $gitWt, $linked -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $main '.metra-root'), 'personal')
        [System.IO.File]::WriteAllText((Join-Path $gitWt 'commondir'), "../..`n")
        [System.IO.File]::WriteAllText((Join-Path $gitWt 'gitdir'), "$((Join-Path $linked '.git') -replace '\\', '/')`n")
        [System.IO.File]::WriteAllText((Join-Path $linked '.git'), "gitdir: $($gitWt -replace '\\', '/')`n")
        New-Item -ItemType Directory -Path (Join-Path $linked 'sub') -Force | Out-Null
        InModuleScope Metra -Parameters @{ WorkRoot = $workRoot; Linked = $linked } {
            param($WorkRoot, $Linked)
            Mock Get-MetraRoots { @([PSCustomObject]@{ Name = 'work'; Path = $WorkRoot; Exists = $true }) }
            Resolve-MetraAiKeyRootForPath -Path $Linked | Should -Be 'personal'
            Resolve-MetraAiKeyRootForPath -Path (Join-Path $Linked 'sub') | Should -Be 'personal'
        }
    }

    It 'a linked worktree with its own <Own> marker does not inherit the main worktree marker' -ForEach @(
        @{ Own = 'hybrid' }
        @{ Own = 'skip' }
    ) {
        $workRoot = Join-Path $TestDrive "wt-own-$Own"
        $main = Join-Path $workRoot 'Ownish'
        $linked = Join-Path $workRoot 'Ownish-hub'
        $gitWt = Join-Path $main '.git\worktrees\Ownish-hub'
        New-Item -ItemType Directory -Path $gitWt, $linked -Force | Out-Null
        # Main checkout says work; the containing configured root is personal.
        [System.IO.File]::WriteAllText((Join-Path $main '.metra-root'), 'work')
        [System.IO.File]::WriteAllText((Join-Path $gitWt 'commondir'), "../..`n")
        [System.IO.File]::WriteAllText((Join-Path $gitWt 'gitdir'), "$((Join-Path $linked '.git') -replace '\\', '/')`n")
        [System.IO.File]::WriteAllText((Join-Path $linked '.git'), "gitdir: $($gitWt -replace '\\', '/')`n")
        [System.IO.File]::WriteAllText((Join-Path $linked '.metra-root'), $Own)
        InModuleScope Metra -Parameters @{ WorkRoot = $workRoot; Linked = $linked; Main = $main } {
            param($WorkRoot, $Linked, $Main)
            Mock Get-MetraRoots { @([PSCustomObject]@{ Name = 'personal'; Path = $WorkRoot; Exists = $true }) }
            # The worktree's own marker wins: the main checkout's 'work' is not inherited, and
            # the containing root (personal) decides.
            Resolve-MetraAiKeyRootForPath -Path $Linked | Should -Be 'personal'
            # Control: the main checkout itself still reads its own work marker.
            Resolve-MetraAiKeyRootForPath -Path $Main | Should -Be 'work'
        }
    }

    It 'a real git worktree add inherits the main worktree marker' {
        $workRoot = Join-Path $TestDrive 'wt-real'
        $main = Join-Path $workRoot 'Realish'
        $linked = Join-Path $workRoot 'Realish-hub'
        New-Item -ItemType Directory -Path $main -Force | Out-Null
        & git -C $main init -q 2>&1 | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $main 'readme.txt'), 'x')
        & git -C $main add readme.txt 2>&1 | Out-Null
        & git -C $main -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -q -m init 2>&1 | Out-Null
        & git -C $main worktree add -q $linked 2>&1 | Out-Null
        Test-Path -LiteralPath (Join-Path $linked '.git') -PathType Leaf | Should -BeTrue
        [System.IO.File]::WriteAllText((Join-Path $main '.metra-root'), 'personal')
        InModuleScope Metra -Parameters @{ WorkRoot = $workRoot; Linked = $linked } {
            param($WorkRoot, $Linked)
            Mock Get-MetraRoots { @([PSCustomObject]@{ Name = 'work'; Path = $WorkRoot; Exists = $true }) }
            Resolve-MetraAiKeyRootForPath -Path $Linked -WarningVariable w -WarningAction SilentlyContinue | Should -Be 'personal'
            $w | Should -BeNullOrEmpty
        }
    }

    It 'a forged .git file pointing at another repo worktrees entry does not inherit its marker' {
        $workRoot = Join-Path $TestDrive 'wt-forged'
        $victim = Join-Path $workRoot 'Victim'
        $realLinked = Join-Path $workRoot 'Victim-hub'
        $forger = Join-Path $workRoot 'Forger'
        $gitWt = Join-Path $victim '.git\worktrees\Victim-hub'
        New-Item -ItemType Directory -Path $gitWt, $realLinked, $forger -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $victim '.metra-root'), 'personal')
        [System.IO.File]::WriteAllText((Join-Path $gitWt 'commondir'), "../..`n")
        [System.IO.File]::WriteAllText((Join-Path $gitWt 'gitdir'), "$((Join-Path $realLinked '.git') -replace '\\', '/')`n")
        [System.IO.File]::WriteAllText((Join-Path $realLinked '.git'), "gitdir: $($gitWt -replace '\\', '/')`n")
        [System.IO.File]::WriteAllText((Join-Path $forger '.git'), "gitdir: $($gitWt -replace '\\', '/')`n")
        InModuleScope Metra -Parameters @{ WorkRoot = $workRoot; Forger = $forger; RealLinked = $realLinked } {
            param($WorkRoot, $Forger, $RealLinked)
            Mock Get-MetraRoots { @([PSCustomObject]@{ Name = 'work'; Path = $WorkRoot; Exists = $true }) }
            Resolve-MetraAiKeyRootForPath -Path $Forger -WarningVariable w -WarningAction SilentlyContinue | Should -Be 'work'
            ($w -join ' ') | Should -Match 'back-link'
            ($w -join ' ') | Should -Match 'not this worktree'
            Resolve-MetraAiKeyRootForPath -Path $RealLinked -WarningAction SilentlyContinue | Should -Be 'personal'
        }
    }

    It 'a gitdir with no back-link file does not inherit the main worktree marker' {
        $workRoot = Join-Path $TestDrive 'wt-noback'
        $main = Join-Path $workRoot 'Nobackish'
        $linked = Join-Path $workRoot 'Nobackish-hub'
        $gitWt = Join-Path $main '.git\worktrees\Nobackish-hub'
        New-Item -ItemType Directory -Path $gitWt, $linked -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $main '.metra-root'), 'personal')
        [System.IO.File]::WriteAllText((Join-Path $gitWt 'commondir'), "../..`n")
        [System.IO.File]::WriteAllText((Join-Path $linked '.git'), "gitdir: $($gitWt -replace '\\', '/')`n")
        InModuleScope Metra -Parameters @{ WorkRoot = $workRoot; Linked = $linked } {
            param($WorkRoot, $Linked)
            Mock Get-MetraRoots { @([PSCustomObject]@{ Name = 'work'; Path = $WorkRoot; Exists = $true }) }
            Resolve-MetraAiKeyRootForPath -Path $Linked -WarningVariable w -WarningAction SilentlyContinue | Should -Be 'work'
            ($w -join ' ') | Should -Match 'no gitdir back-link file'
        }
    }

    It 'shape check accepts Cursor and Claude key shapes and names the problem with a bad paste' {
        InModuleScope Metra {
            Get-MetraAiKeyShapeProblem -Root 'work' -Key ('test_' + ('0123456789abcdef' * 4)) | Should -BeNullOrEmpty
            Get-MetraAiKeyShapeProblem -Root 'personal' -Key ('abcd_' + ('0123456789abcdef' * 2) + '_' + ('0123456789abcdef' * 4)) | Should -BeNullOrEmpty
            Get-MetraAiKeyShapeProblem -Root 'claude' -Key ('sk-ant-' + ('a' * 30)) | Should -BeNullOrEmpty
            Get-MetraAiKeyShapeProblem -Root 'work' -Key '' | Should -Match 'nothing'
            Get-MetraAiKeyShapeProblem -Root 'work' -Key 'test_0123' | Should -Match 'cut off'
            Get-MetraAiKeyShapeProblem -Root 'work' -Key ('"test_' + ('0123456789abcdef' * 3) + '"') | Should -Match 'quotes'
            Get-MetraAiKeyShapeProblem -Root 'work' -Key ("test_" + ('0123456789abcdef' * 3) + "`nsecond") | Should -Match 'more than one line'
            Get-MetraAiKeyShapeProblem -Root 'work' -Key ('KEY: test_' + ('0123456789abcdef' * 3)) | Should -Match 'spaces'
            Get-MetraAiKeyShapeProblem -Root 'work' -Key ('Test_' + ('0123456789ABCDEF' * 3)) | Should -Match 'hex'
        }
    }

    It 'keys set prompt asks again after a bad paste and stores the good one' {
        $dir = Join-Path $TestDrive 'prompt-retry'
        $good = 'test_' + ('0123456789abcdef' * 3)
        InModuleScope Metra -Parameters @{ Dir = $dir; Good = $good } {
            param($Dir, $Good)
            $script:pasteQueue = [System.Collections.Generic.Queue[string]]::new()
            $script:pasteQueue.Enqueue('test_01234')            # cut off
            $script:pasteQueue.Enqueue("  'oops'  ")            # quoted junk
            $script:pasteQueue.Enqueue("  $Good`r`n")           # good, with paste whitespace
            Mock Read-MetraAiKeySecureInput { ConvertTo-SecureString -String $script:pasteQueue.Dequeue() -AsPlainText -Force }
            Mock Write-Warning { }
            $entry = Read-MetraAiKeyFromPrompt -Root 'work' -Directory $Dir
            $entry.Ok | Should -BeTrue
            Should -Invoke Read-MetraAiKeySecureInput -Times 3 -Exactly
            Should -Invoke Write-Warning -Times 2 -Exactly
            $null = Save-MetraAiKey -Root 'work' -Secure $entry.Secure -Directory $Dir
            Read-MetraAiKey -Root 'work' -Directory $Dir | Should -Be $Good
        }
    }

    It 'keys set reminds to run ask key clear only when a User CURSOR_API_KEY is still set (<Case>)' -ForEach @(
        @{ Case = 'legacy set'; Legacy = $true }
        @{ Case = 'none'; Legacy = $false }
    ) {
        $dir = Join-Path $TestDrive "keys-set-reminder-$Legacy"
        InModuleScope Metra -Parameters @{ Dir = $dir; Key = $script:FakeKey; Legacy = $Legacy } {
            param($Dir, $Key, $Legacy)
            Mock Get-MetraAiKeyDirectory { $Dir }
            $script:keyForPrompt = $Key
            $script:legacyStub = $Legacy
            Mock Read-MetraAiKeyFromPrompt { [PSCustomObject]@{ Ok = $true; Secure = (ConvertTo-SecureString -String $script:keyForPrompt -AsPlainText -Force); Message = '' } }
            Mock Test-MetraLegacyCursorEnvPresent { $script:legacyStub } -ParameterFilter { $Scope -eq 'User' }
            Mock Test-MetraLegacyCursorEnvPresent { $false }
            $script:hostLines = @()
            Mock Write-Host { $script:hostLines += [string]$Object }
            $null = Invoke-MetraKeysCommand -Subcommand set -Root 'work'
            Test-Path -LiteralPath (Join-Path $Dir 'work.dpapi') | Should -BeTrue
            $all = $script:hostLines -join "`n"
            $all | Should -Match 'Stored the work key'
            if ($Legacy) {
                $all | Should -Match 'legacy User-scope CURSOR_API_KEY is still set'
                $all | Should -Match ([regex]::Escape('.\metra.ps1 ask key clear'))
            }
            else {
                $all | Should -Not -Match 'ask key clear'
            }
            $all | Should -Not -Match ([regex]::Escape($Key))
            Should -Invoke Test-MetraLegacyCursorEnvPresent -Times 1 -Exactly -ParameterFilter { $Scope -eq 'User' }
        }
    }

    It 'keys set prompt never throws: it stops on empty paste, unusable console, or too many bad pastes' {
        $dir = Join-Path $TestDrive 'prompt-stop'
        InModuleScope Metra -Parameters @{ Dir = $dir } {
            param($Dir)
            Mock Write-Warning { }
            Mock Read-MetraAiKeySecureInput { [System.Security.SecureString]::new() }
            $e = Read-MetraAiKeyFromPrompt -Root 'work' -Directory $Dir
            $e.Ok | Should -BeFalse
            $e.Message | Should -Match 'Nothing was pasted'

            Mock Read-MetraAiKeySecureInput { throw 'no console' }
            $e = Read-MetraAiKeyFromPrompt -Root 'work' -Directory $Dir
            $e.Ok | Should -BeFalse
            $e.Message | Should -Match 'interactive'

            Mock Read-MetraAiKeySecureInput { ConvertTo-SecureString -String 'bad paste' -AsPlainText -Force }
            $e = Read-MetraAiKeyFromPrompt -Root 'work' -Directory $Dir -MaxAttempts 3
            $e.Ok | Should -BeFalse
            $e.Message | Should -Match 'after 3 tries'
            # 1 (empty) + 1 (no console) + 3 (bad pastes) across this test.
            Should -Invoke Read-MetraAiKeySecureInput -Times 5 -Exactly
        }
    }

    It 'keys set prompt refuses the key already stored for the other root' {
        $dir = Join-Path $TestDrive 'prompt-cross'
        $personalKey = 'test_' + ('fedcba9876543210' * 3)
        $workKey = 'test_' + ('0123456789abcdef' * 3)
        InModuleScope Metra -Parameters @{ Dir = $dir; PersonalKey = $personalKey; WorkKey = $workKey } {
            param($Dir, $PersonalKey, $WorkKey)
            $null = Save-MetraAiKey -Root 'personal' -Secure (ConvertTo-SecureString -String $PersonalKey -AsPlainText -Force) -Directory $Dir
            $script:pasteQueue = [System.Collections.Generic.Queue[string]]::new()
            $script:pasteQueue.Enqueue($PersonalKey)
            $script:pasteQueue.Enqueue($WorkKey)
            Mock Read-MetraAiKeySecureInput { ConvertTo-SecureString -String $script:pasteQueue.Dequeue() -AsPlainText -Force }
            Mock Write-Warning { } -ParameterFilter { $Message -match 'personal root' }
            $e = Read-MetraAiKeyFromPrompt -Root 'work' -Directory $Dir
            $e.Ok | Should -BeTrue
            Should -Invoke Write-Warning -Times 1 -Exactly -ParameterFilter { $Message -match 'personal root' }
        }
    }

    It 'ask key set never takes a key value from the command line' {
        InModuleScope Metra {
            Mock Invoke-MetraKeysCommand { 'prompted' }
            $r = Invoke-MetraAskEngineCommand -Subcommand key -ArgsRest @('set', ('test_' + ('0123456789abcdef' * 3)))
            $r.status | Should -Be 'refused'
            $r.message | Should -Match 'never on the command line'
            $r.message | Should -Not -Match '0123456789abcdef'
            Should -Invoke Invoke-MetraKeysCommand -Times 0
            Invoke-MetraAskEngineCommand -Subcommand key -ArgsRest @('set', 'personal') | Should -Be 'prompted'
            Should -Invoke Invoke-MetraKeysCommand -Times 1 -ParameterFilter { $Root -eq 'personal' -and $Subcommand -eq 'set' }
        }
    }

    It 'ask key set refuses any argument beyond the root: <Label>' -ForEach @(
        @{ Label = 'set work <value>'; Argv = @('set', 'work', ('test_' + ('0123456789abcdef' * 3))) }
        @{ Label = 'set personal <value> -Force'; Argv = @('set', 'personal', ('abcd_' + ('0123456789abcdef' * 2)), '-Force') }
        @{ Label = 'set -Root work <value>'; Argv = @('set', '-Root', 'work', ('test_' + ('0123456789abcdef' * 3))) }
        @{ Label = 'set work -Force <value>'; Argv = @('set', 'work', '-Force', ('test_' + ('0123456789abcdef' * 3))) }
        @{ Label = 'set work personal'; Argv = @('set', 'work', 'personal') }
    ) {
        InModuleScope Metra -Parameters @{ Argv = $Argv } {
            param($Argv)
            Mock Invoke-MetraKeysCommand { 'prompted' }
            $r = Invoke-MetraAskEngineCommand -Subcommand key -ArgsRest $Argv
            $r.status | Should -Be 'refused'
            $r.message | Should -Match 'only ever entered at the hidden prompt'
            $r.message | Should -Match 'keys set -Root work'
            $r.message | Should -Not -Match '0123456789abcdef'
            Should -Invoke Invoke-MetraKeysCommand -Times 0
        }
    }

    It 'ask key set accepts only <root> [-Force] and -Root <root> [-Force]' {
        InModuleScope Metra {
            Mock Invoke-MetraKeysCommand { 'prompted' }
            Invoke-MetraAskEngineCommand -Subcommand key -ArgsRest @('set', 'work') | Should -Be 'prompted'
            Invoke-MetraAskEngineCommand -Subcommand key -ArgsRest @('set', 'personal', '-Force') | Should -Be 'prompted'
            Invoke-MetraAskEngineCommand -Subcommand key -ArgsRest @('set', '-Root', 'work', '-Force') | Should -Be 'prompted'
            Invoke-MetraAskEngineCommand -Subcommand key -ArgsRest @('set', '-Force', '-Root', 'personal') | Should -Be 'prompted'
            Should -Invoke Invoke-MetraKeysCommand -Times 2 -Exactly -ParameterFilter { $Root -eq 'work' -and $Subcommand -eq 'set' }
            Should -Invoke Invoke-MetraKeysCommand -Times 2 -Exactly -ParameterFilter { $Root -eq 'personal' -and $Subcommand -eq 'set' }
            Should -Invoke Invoke-MetraKeysCommand -Times 3 -Exactly -ParameterFilter { $Force }
            (Invoke-MetraAskEngineCommand -Subcommand key -ArgsRest @('set')).message | Should -Match 'Say which root'
        }
    }

    It 'personal read falls back to the loop key file when no DPAPI key is stored' {
        $dir = Join-Path $TestDrive 'loop-fallback-dpapi'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $profileRoot = Join-Path $TestDrive 'loop-fallback-profile'
        $loopDir = Join-Path $profileRoot '.keys'
        New-Item -ItemType Directory -Path $loopDir -Force | Out-Null
        $loopKey = 'fake-loop-key-0123456789abcdef'
        [System.IO.File]::WriteAllText((Join-Path $loopDir 'cursor-loop-key.txt'), "  $loopKey`r`n")
        InModuleScope Metra -Parameters @{ Dir = $dir; ProfileRoot = $profileRoot; LoopKey = $loopKey; Key = $script:FakeKey } {
            param($Dir, $ProfileRoot, $LoopKey, $Key)
            $savedProfile = $env:USERPROFILE
            try {
                $env:USERPROFILE = $ProfileRoot
                Read-MetraAiKey -Root 'personal' -Directory $Dir | Should -Be $LoopKey
                # The loop file is the personal key only; other roots never read it.
                Read-MetraAiKey -Root 'work' -Directory $Dir | Should -BeNullOrEmpty
                # A stored DPAPI key wins over the loop file.
                $secure = ConvertTo-SecureString -String $Key -AsPlainText -Force
                $null = Save-MetraAiKey -Root 'personal' -Secure $secure -Directory $Dir
                Read-MetraAiKey -Root 'personal' -Directory $Dir | Should -Be $Key
                $row = Get-MetraAiKeyStatusRows -Directory $Dir | Where-Object Root -eq 'personal'
                $row.Source | Should -Be 'dpapi'
            }
            finally {
                $env:USERPROFILE = $savedProfile
            }
        }
    }

    It 'status reports loop-key-file source for personal when only the fallback resolves' {
        $dir = Join-Path $TestDrive 'loop-status-dpapi'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $profileRoot = Join-Path $TestDrive 'loop-status-profile'
        $loopDir = Join-Path $profileRoot '.keys'
        New-Item -ItemType Directory -Path $loopDir -Force | Out-Null
        [System.IO.File]::WriteAllText((Join-Path $loopDir 'cursor-loop-key.txt'), "fake-loop-key-0123456789abcdef`n")
        InModuleScope Metra -Parameters @{ Dir = $dir; ProfileRoot = $profileRoot } {
            param($Dir, $ProfileRoot)
            $savedProfile = $env:USERPROFILE
            try {
                $env:USERPROFILE = $ProfileRoot
                $rows = @(Get-MetraAiKeyStatusRows -Directory $Dir)
                $personal = $rows | Where-Object Root -eq 'personal'
                $personal.Stored | Should -BeFalse
                $personal.Readable | Should -BeTrue
                $personal.Source | Should -Be 'loop-key-file'
                $personal.ResolvedPath | Should -Be (Join-Path $ProfileRoot '.keys\cursor-loop-key.txt')
                $personal.PSObject.Properties.Name | Should -Contain 'Warning'
                $work = $rows | Where-Object Root -eq 'work'
                $work.Stored | Should -BeFalse
                $work.Readable | Should -BeFalse
                $work.Source | Should -BeNullOrEmpty
                $work.ResolvedPath | Should -BeNullOrEmpty
            }
            finally {
                $env:USERPROFILE = $savedProfile
            }
        }
    }

    It 'remove requires -Force' {
        $dir = Join-Path $TestDrive 'remove-force'
        InModuleScope Metra -Parameters @{ Dir = $dir; Key = $script:FakeKey } {
            param($Dir, $Key)
            Mock Get-MetraAiKeyDirectory { $Dir }
            $secure = ConvertTo-SecureString -String $Key -AsPlainText -Force
            $null = Save-MetraAiKey -Root 'work' -Secure $secure -Directory $Dir
            { Invoke-MetraKeysCommand -Subcommand remove -Root 'work' } | Should -Throw -ExpectedMessage '*-Force*'
            Test-Path -LiteralPath (Join-Path $Dir 'work.dpapi') | Should -BeTrue
        }
    }
}

Describe 'Legacy Cursor key surfaces report honestly' {
    BeforeAll {
        $metraRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
        Import-Module (Join-Path $metraRoot 'scripts\Metra.psd1') -Force
    }
    BeforeEach {
        # Never read the real User or Machine environment in these tests.
        Mock Test-MetraLegacyCursorEnvPresent -ModuleName Metra { $false }
    }

    It 'ask key status and clear warn about a Machine-scope CURSOR_API_KEY without its value' {
        InModuleScope Metra {
            Mock Test-MetraLegacyCursorEnvPresent { $true } -ParameterFilter { $Scope -eq 'Machine' }
            Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $true; Root = $Root; Key = 'not-shown'; Code = $null; Message = $null } }
            Mock Clear-MetraLegacyCursorEnv { $true }
            Mock Restart-MetraAskSidecarAfterKeyChange { [PSCustomObject]@{ sidecarRestarted = $true; sidecarRestartWarning = $null; deskRestarted = $null; deskRestartWarning = $null } }
            Mock Write-Warning { }

            $st = Invoke-MetraAskEngineCommand -Subcommand key -ArgsRest @('status')
            $st.legacyMachineEnv | Should -BeTrue
            $st.legacyUserEnv | Should -BeFalse
            $st.machineEnvWarning | Should -Match ([regex]::Escape("[Environment]::SetEnvironmentVariable('CURSOR_API_KEY',`$null,'Machine')"))
            $st.machineEnvWarning | Should -Match 'elevated PowerShell'
            ($st | ConvertTo-Json -Depth 6) | Should -Not -Match 'not-shown'

            $c = Invoke-MetraAskEngineCommand -Subcommand key -ArgsRest @('clear')
            $c.status | Should -Be 'cleared'
            $c.legacyMachineEnv | Should -BeTrue
            $c.machineEnvWarning | Should -Match 'elevated PowerShell'
            Should -Invoke Write-Warning -Times 2 -Exactly -ParameterFilter { $Message -match 'Machine-scope CURSOR_API_KEY' }
        }
    }

    It 'ask key status shows no Machine warning when none is set' {
        InModuleScope Metra {
            Mock Resolve-MetraCursorKey { [PSCustomObject]@{ Ok = $false; Root = $Root; Key = $null; Code = 'key_missing'; Message = 'x' } }
            $st = Invoke-MetraAskEngineCommand -Subcommand key -ArgsRest @('status')
            $st.legacyMachineEnv | Should -BeFalse
            $st.PSObject.Properties.Name | Should -Not -Contain 'machineEnvWarning'
        }
    }

    It 'settings save with a Cursor key is not ok and points to keys set' {
        InModuleScope Metra {
            Mock Get-MetraSettingsPortfolio { [PSCustomObject]@{} }
            Mock Restart-MetraAskSidecarAfterKeyChange { throw 'no restart for a refused key' }
            $r = Save-MetraSettingsPortfolio -CursorApiKey ('test_' + ('0123456789abcdef' * 3))
            $r.ok | Should -BeFalse
            $r.cursorKeyOk | Should -BeFalse
            $r.cursorKeyStatus | Should -Be 'refused'
            $r.cursorKeyMessage | Should -Match 'keys set -Root work\|personal'
            $r.cursorKeyMessage | Should -Match 'not set up'
            ($r | ConvertTo-Json -Depth 6) | Should -Not -Match '0123456789abcdef0123'
        }
    }

    It 'Set-MetraCursorApiKey takes no credential and only refuses without -Clear' {
        InModuleScope Metra {
            $cmd = Get-Command Set-MetraCursorApiKey
            $cmd.Parameters.Keys | Should -Not -Contain 'ApiKey'
            Mock Clear-MetraLegacyCursorEnv { throw 'a refusal never clears' }
            Mock Restart-MetraAskSidecarAfterKeyChange { throw 'a refusal never restarts' }
            $r = Set-MetraCursorApiKey
            $r.status | Should -Be 'refused'
            $r.message | Should -Match 'keys set -Root work'
            { Set-MetraCursorApiKey -ApiKey ('test_' + ('0123456789abcdef' * 3)) } | Should -Throw
        }
    }

    It 'settings save treats an unknown key status as not ok' {
        InModuleScope Metra {
            Mock Get-MetraSettingsPortfolio { [PSCustomObject]@{} }
            Mock Set-MetraCursorApiKey { [PSCustomObject]@{ status = 'something-new' } }
            $r = Save-MetraSettingsPortfolio -ClearCursorApiKey
            $r.ok | Should -BeFalse
            $r.cursorKeyOk | Should -BeFalse
            $r.cursorKeyMessage | Should -Match 'did not complete'
        }
    }

    It 'clear reports a failed Ask recycle in ask key clear and the settings save' {
        InModuleScope Metra {
            Mock Restart-MetraAskSidecarAfterKeyChange { [PSCustomObject]@{ sidecarRestarted = $false; sidecarRestartWarning = 'sidecar did not answer'; deskRestarted = $null; deskRestartWarning = $null } }
            Mock Stop-MetraAskEngine { }
            Mock Start-MetraAskEngine { [PSCustomObject]@{ available = $false } }
            Mock Write-Warning { }
            Mock Get-MetraSettingsPortfolio { [PSCustomObject]@{} }
            # Never touch the real User environment in a test.
            Mock Clear-MetraLegacyCursorEnv { $true }
            try {
                $c = Set-MetraCursorApiKey -Clear -Confirm:$false
                $c.status | Should -Be 'cleared'
                $c.sidecarRestarted | Should -BeFalse
                $c.sidecarRestartWarning | Should -Match 'sidecar did not answer'
                $c.sidecarRestartWarning | Should -Match 'ask engine restart'
                Should -Invoke Start-MetraAskEngine -Times 1 -Exactly
                Should -Invoke Write-Warning -Times 1

                $s = Save-MetraSettingsPortfolio -ClearCursorApiKey
                $s.ok | Should -BeFalse
                $s.cursorKeyStatus | Should -Be 'cleared'
                $s.sidecarRestarted | Should -BeFalse
                $s.sidecarRestartWarning | Should -Match 'sidecar did not answer'
                $s.cursorKeyMessage | Should -Match 'Ask recycle failed'
            }
            finally { }
        }
    }

    It 'clear recovers when the second start succeeds' {
        InModuleScope Metra {
            Mock Restart-MetraAskSidecarAfterKeyChange { [PSCustomObject]@{ sidecarRestarted = $false; sidecarRestartWarning = $null; deskRestarted = $null; deskRestartWarning = $null } }
            Mock Stop-MetraAskEngine { }
            Mock Start-MetraAskEngine { [PSCustomObject]@{ available = $true } }
            Mock Clear-MetraLegacyCursorEnv { $false }
            try {
                $c = Set-MetraCursorApiKey -Clear -Confirm:$false
                $c.sidecarRestarted | Should -BeTrue
                $c.sidecarRestartWarning | Should -Match 'Recovered on a second start'
            }
            finally { }
        }
    }
}
