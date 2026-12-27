Describe "OopsUndo" {
    BeforeEach {
        Import-Module (Join-Path $PSScriptRoot "..\adapters\powershell\OopsUndo.psm1") -Force
        $script:TestRoot = Join-Path $env:TEMP ("oops_test_" + [guid]::NewGuid().ToString("N"))
        New-Item -ItemType Directory -Path $script:TestRoot -Force | Out-Null
    }

    AfterEach {
        if (Test-Path -LiteralPath $script:TestRoot) {
            Remove-Item -LiteralPath $script:TestRoot -Recurse -Force -BypassOops
        }
    }

    It "restores a deleted file with oops" {
        $file = Join-Path $script:TestRoot "notes.txt"
        "hello" | Set-Content -LiteralPath $file
        Remove-Item -LiteralPath $file

        (Test-Path -LiteralPath $file) | Should Be $false
        oops
        (Test-Path -LiteralPath $file) | Should Be $true
        (Get-Content -LiteralPath $file -Raw).Trim() | Should Be "hello"

        Remove-Item -LiteralPath $file -BypassOops
    }

    It "reverts a move with oops" {
        $src = Join-Path $script:TestRoot "src.txt"
        $destDir = Join-Path $script:TestRoot "sub"
        New-Item -ItemType Directory -Path $destDir -Force | Out-Null
        "move-me" | Set-Content -LiteralPath $src

        Move-Item -LiteralPath $src -Destination $destDir
        (Test-Path -LiteralPath $src) | Should Be $false
        (Test-Path -LiteralPath (Join-Path $destDir "src.txt")) | Should Be $true

        oops
        (Test-Path -LiteralPath $src) | Should Be $true
        (Test-Path -LiteralPath (Join-Path $destDir "src.txt")) | Should Be $false
    }

    It "reverts a rename with oops" {
        $file = Join-Path $script:TestRoot "old.txt"
        "v1" | Set-Content -LiteralPath $file
        Rename-Item -LiteralPath $file -NewName "new.txt"

        oops
        (Test-Path -LiteralPath $file) | Should Be $true
        (Test-Path -LiteralPath (Join-Path $script:TestRoot "new.txt")) | Should Be $false
        Remove-Item -LiteralPath $file -BypassOops
    }

    It "bypasses snapshots when -BypassOops is passed" {
        $file = Join-Path $script:TestRoot "temp.txt"
        "gone" | Set-Content -LiteralPath $file
        Remove-Item -LiteralPath $file -BypassOops

        (Test-Path -LiteralPath $file) | Should Be $false
    }
}
