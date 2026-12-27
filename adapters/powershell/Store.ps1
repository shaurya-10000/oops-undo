function Get-OopsHome {
    $root = if ($env:OOPS_HOME) { $env:OOPS_HOME } else { Join-Path $HOME ".oops" }
    [IO.Directory]::CreateDirectory($root) | Out-Null
    return [IO.Path]::GetFullPath($root)
}

function Get-OopsStoreRoot {
    $root = Join-Path (Get-OopsHome) "snapshots"
    [IO.Directory]::CreateDirectory($root) | Out-Null
    return $root
}

function Get-OopsConfig {
    $config = [ordered]@{
        MaxSnapshotMB = 256
        MaxSnapshots  = 50
        IgnoreNames   = @("node_modules", ".git", "bin", "obj", "venv", ".venv", "__pycache__")
    }
    $path = Join-Path (Get-OopsHome) "config.json"
    if (Test-Path -LiteralPath $path) {
        try {
            $raw = Get-Content -LiteralPath $path -Raw | ConvertFrom-Json
            foreach ($key in @($config.Keys)) {
                $prop = $raw.PSObject.Properties[$key]
                if (-not $prop -or $null -eq $prop.Value) { continue }
                if ($key -eq "IgnoreNames") { $config[$key] = @($prop.Value) }
                elseif ("$($prop.Value)" -match '^[1-9]\d{0,5}$') { $config[$key] = [int]$prop.Value }
                else { Write-Warning "[oops] Invalid $key in config.json; using the default." }
            }
        }
        catch { Write-Warning "[oops] Invalid config.json; using defaults." }
    }
    return [PSCustomObject]$config
}

function Set-OopsConfig {
    [CmdletBinding()]
    param(
        [ValidateRange(1, 102400)][int]$MaxSnapshotMB,
        [ValidateRange(1, 10000)][int]$MaxSnapshots,
        [string[]]$IgnoreNames
    )
    $config = Get-OopsConfig
    foreach ($key in $PSBoundParameters.Keys) {
        if ($config.PSObject.Properties[$key]) { $config.$key = $PSBoundParameters[$key] }
    }
    $config | ConvertTo-Json | Set-Content -LiteralPath (Join-Path (Get-OopsHome) "config.json") -Encoding UTF8
}

function Get-OopsSize([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if (-not $item.PSIsContainer) { return [int64]$item.Length }
    $total = [int64]0
    foreach ($file in Get-ChildItem -LiteralPath $Path -Recurse -Force -File -ErrorAction Stop) { $total += $file.Length }
    return $total
}

# Throws if the payload cannot be saved in full. Callers must not destroy anything when it throws.
function New-OopsSnapshot {
    param([string]$Action, [string]$Source, [string]$Destination, [string]$PayloadSource)

    if ($PayloadSource) {
        $config = Get-OopsConfig
        $item = Get-Item -LiteralPath $PayloadSource -Force -ErrorAction Stop
        $ignored = $PayloadSource -split '[\\/]' | Where-Object { $config.IgnoreNames -contains $_ }
        if ($ignored) { throw "'$PayloadSource' is on the ignore list." }

        $links = @($item)
        if ($item.PSIsContainer) { $links += @(Get-ChildItem -LiteralPath $PayloadSource -Recurse -Force -ErrorAction Stop) }
        if ($links | Where-Object { $_.LinkType -in "SymbolicLink", "Junction" }) { throw "'$PayloadSource' is or contains a link." }

        $sep = [IO.Path]::DirectorySeparatorChar
        if ((Get-OopsHome).StartsWith($PayloadSource.TrimEnd($sep) + $sep, [StringComparison]::OrdinalIgnoreCase)) {
            throw "'$PayloadSource' contains the snapshot store."
        }

        $size = Get-OopsSize $PayloadSource
        if ($size -gt [int64]$config.MaxSnapshotMB * 1MB) { throw "'$PayloadSource' exceeds $($config.MaxSnapshotMB) MB." }
    }

    $id = "{0}_{1}" -f (Get-Date -Format "yyyyMMddTHHmmssffffff"), [guid]::NewGuid().ToString("N").Substring(0, 8)
    $dir = Join-Path (Get-OopsStoreRoot) $id
    $name = Split-Path -Leaf $(if ($PayloadSource) { $PayloadSource } else { $Source })

    try {
        New-Item -ItemType Directory -Path (Join-Path $dir "payload") -Force -ErrorAction Stop -WhatIf:$false | Out-Null
        $isDirectory = Test-Path -LiteralPath $Source -PathType Container
        if ($PayloadSource) {
            $copy = Join-Path (Join-Path $dir "payload") $name
            Copy-Item -LiteralPath $PayloadSource -Destination $copy -Recurse -Force -ErrorAction Stop
            if ((Get-OopsSize $copy) -ne $size) { throw "Backup of '$PayloadSource' is incomplete." }
        }
        # Written last: a folder without a manifest is never treated as a snapshot.
        [ordered]@{
            id               = $id
            action           = $Action
            created_at       = (Get-Date).ToString("o")
            original_path    = $Source
            destination_path = $Destination
            payload_name     = $name
            is_directory     = $isDirectory
            has_payload      = [bool]$PayloadSource
        } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $dir "manifest.tmp") -Encoding UTF8 -ErrorAction Stop
        [IO.File]::Move((Join-Path $dir "manifest.tmp"), (Join-Path $dir "manifest.json"))
    }
    catch {
        Remove-OopsSnapshot $id
        throw
    }

    Limit-OopsStore
    return $id
}

function Get-OopsFingerprint([string]$Path) {
    $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
    if ($item.PSIsContainer) { return "dir:$($item.CreationTimeUtc.Ticks)" }
    return "file:$($item.Length):$($item.LastWriteTimeUtc.Ticks)"
}

function Set-OopsFingerprint([string]$Id, [string]$Path) {
    try {
        $dir = Join-Path (Get-OopsStoreRoot) $Id
        $manifest = Join-Path $dir "manifest.json"
        $temp = Join-Path $dir "manifest.tmp"
        $entry = Get-Content -LiteralPath $manifest -Raw -ErrorAction Stop | ConvertFrom-Json
        $entry | Add-Member -NotePropertyName fingerprint -NotePropertyValue (Get-OopsFingerprint $Path) -Force
        $entry | ConvertTo-Json | Set-Content -LiteralPath $temp -Encoding UTF8 -ErrorAction Stop
        Microsoft.PowerShell.Management\Move-Item -LiteralPath $temp -Destination $manifest -Force -ErrorAction Stop
    }
    catch { Write-Warning "[oops] Could not fingerprint '$Path': $($_.Exception.Message)" }
}

function Remove-OopsSnapshot([string]$Id) {
    $dir = Join-Path (Get-OopsStoreRoot) $Id
    if (Test-Path -LiteralPath $dir) { Microsoft.PowerShell.Management\Remove-Item -LiteralPath $dir -Recurse -Force }
}

function Get-OopsManifests {
    foreach ($dir in Get-ChildItem -LiteralPath (Get-OopsStoreRoot) -Directory | Sort-Object Name -Descending) {
        $path = Join-Path $dir.FullName "manifest.json"
        if (-not (Test-Path -LiteralPath $path)) { continue }
        $entry = $null
        try {
            $parsed = Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json -ErrorAction Stop
            if ($parsed.id -eq $dir.Name -and $parsed.action -and $parsed.original_path) { $entry = $parsed }
        }
        catch { Write-Verbose $_.Exception.Message }
        if ($entry) { $entry } else { Write-Warning "[oops] Skipping damaged snapshot $($dir.Name)." }
    }
}

function Limit-OopsStore {
    $max = (Get-OopsConfig).MaxSnapshots
    foreach ($old in @(Get-OopsManifests) | Select-Object -Skip $max) { Remove-OopsSnapshot $old.id }
}
