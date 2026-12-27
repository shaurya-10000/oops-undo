BeforeAll {
    $script:OldHome = $env:OOPS_HOME
    Import-Module (Join-Path $PSScriptRoot "..\adapters\powershell\OopsUndo.psm1") -Force
}

Describe "OopsUndo" {
    BeforeEach {
        $script:Root = Join-Path ([IO.Path]::GetTempPath()) ("oops_" + [guid]::NewGuid().ToString("N"))
        $script:Work = Join-Path $Root "work"
        $env:OOPS_HOME = Join-Path $Root "store"
        New-Item -ItemType Directory -Path $Work -Force | Out-Null
        $script:File = Join-Path $Work "a.txt"
        "hello" | Set-Content -LiteralPath $File
    }

    AfterEach { Remove-Item -LiteralPath $Root -Recurse -Force -BypassOops }

    It "restores a deleted file" {
        Remove-Item -LiteralPath $File
        oops
        Get-Content -LiteralPath $File | Should -Be "hello"
    }

    It "supports wildcards" {
        Remove-Item (Join-Path $Work "*.txt")
        Test-Path -LiteralPath $File | Should -BeFalse
        oops
        Test-Path -LiteralPath $File | Should -BeTrue
    }

    It "keeps a file that is too large to back up" {
        Set-OopsConfig -MaxSnapshotMB 1
        [IO.File]::WriteAllBytes($File, [byte[]]::new(2MB))
        Remove-Item -LiteralPath $File -ErrorAction SilentlyContinue
        Test-Path -LiteralPath $File | Should -BeTrue
    }

    It "replaces a folder on forced undo" {
        $dir = Join-Path $Work "d"
        New-Item -ItemType Directory -Path $dir | Out-Null
        "1" | Set-Content -LiteralPath (Join-Path $dir "f")
        Remove-Item -LiteralPath $dir -Recurse
        New-Item -ItemType Directory -Path $dir | Out-Null
        oops -Force
        Test-Path -LiteralPath (Join-Path $dir "f") | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $dir "d") | Should -BeFalse
    }

    It "restores a file overwritten by a move" {
        $other = Join-Path $Work "b.txt"
        "old" | Set-Content -LiteralPath $other
        Move-Item -LiteralPath $File -Destination $other -Force
        oops
        Get-Content -LiteralPath $File | Should -Be "hello"
        Get-Content -LiteralPath $other | Should -Be "old"
    }

    It "reverts a rename" {
        Rename-Item -LiteralPath $File -NewName "new.txt"
        oops
        Test-Path -LiteralPath $File | Should -BeTrue
    }

    It "skips a damaged snapshot" {
        Remove-Item -LiteralPath $File
        $bad = New-Item -ItemType Directory -Path (Join-Path $env:OOPS_HOME "snapshots\99999999_bad")
        "{" | Set-Content -LiteralPath (Join-Path $bad.FullName "manifest.json")
        oops -WarningAction SilentlyContinue
        Test-Path -LiteralPath $File | Should -BeTrue
    }

    It "refuses to undo when the destination changed" {
        $other = Join-Path $Work "b.txt"
        Move-Item -LiteralPath $File -Destination $other
        "something else" | Set-Content -LiteralPath $other
        oops -ErrorAction SilentlyContinue
        Test-Path -LiteralPath $File | Should -BeFalse
        oops -Force
        Test-Path -LiteralPath $File | Should -BeTrue
    }

    It "does not record a failed move" {
        Move-Item -LiteralPath $File -Destination (Join-Path $Work "no\such\dir.txt") -ErrorAction SilentlyContinue
        @(Get-OopsHistory).Count | Should -Be 0
    }
}

AfterAll { $env:OOPS_HOME = $script:OldHome }
