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

    It 'root-scoped Cursor key lookup returns the stored key without touching the process env' {
        InModuleScope Metra -Parameters @{ Key = $script:FakeKey } {
            param($Key)
            Mock Read-MetraAiKey { $null } -ParameterFilter { $Root -eq 'personal' }
            Mock Read-MetraAiKey { $Key } -ParameterFilter { $Root -eq 'work' }
            $saved = $env:CURSOR_API_KEY
            try {
                $env:CURSOR_API_KEY = 'process-env-key'
                Get-MetraCursorApiKey -PreferUser -Root 'work' | Should -Be $Key
                $env:CURSOR_API_KEY | Should -Be 'process-env-key'
                # Missing requested root falls back to the other stored DPAPI root before env.
                Get-MetraCursorApiKey -PreferUser -Root 'personal' | Should -Be $Key
                $env:CURSOR_API_KEY | Should -Be 'process-env-key'
                { Get-MetraCursorApiKey -Root 'bank' } | Should -Throw
            }
            finally {
                $env:CURSOR_API_KEY = $saved
            }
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
