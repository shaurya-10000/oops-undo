Set-StrictMode -Version Latest

function Get-OopsHome {
    $root = Join-Path -Path $HOME -ChildPath ".oops"
    if (-not (Test-Path -LiteralPath $root)) {
        New-Item -ItemType Directory -Path $root -Force | Out-Null
    }
    return $root
}

function Get-OopsStoreRoot {
    $root = Join-Path -Path (Get-OopsHome) -ChildPath "snapshots"
    if (-not (Test-Path -LiteralPath $root)) {
        New-Item -ItemType Directory -Path $root -Force | Out-Null
    }
    return $root
}

function Get-OopsConfigPath {
    return (Join-Path -Path (Get-OopsHome) -ChildPath "config.json")
}

function Get-OopsConfig {
    $defaults = [ordered]@{
        MaxSnapshotMB = 256
        MaxSnapshots  = 50
        IgnoreNames   = @("node_modules", ".git", "bin", "obj", "venv", ".venv", "__pycache__")
    }

    $cfgPath = Get-OopsConfigPath
    if (-not (Test-Path -LiteralPath $cfgPath)) {
        return [PSCustomObject]$defaults
    }

    try {
        $raw = Get-Content -LiteralPath $cfgPath -Raw | ConvertFrom-Json
        $maxMb = if ($null -ne $raw.MaxSnapshotMB -and $raw.MaxSnapshotMB -gt 0) { [int]$raw.MaxSnapshotMB } else { $defaults.MaxSnapshotMB }
        $maxSnaps = if ($null -ne $raw.MaxSnapshots -and $raw.MaxSnapshots -gt 0) { [int]$raw.MaxSnapshots } else { $defaults.MaxSnapshots }
        $ignores = if ($null -ne $raw.IgnoreNames) { @($raw.IgnoreNames) } else { $defaults.IgnoreNames }

        return [PSCustomObject]@{
            MaxSnapshotMB = $maxMb
            MaxSnapshots  = $maxSnaps
            IgnoreNames   = $ignores
        }
    }
    catch {
        Write-Warning "[oops] Could not read config.json; using defaults."
        return [PSCustomObject]$defaults
    }
}

function Set-OopsConfig {
    [CmdletBinding()]
    param(
        [int]$MaxSnapshotMB,
        [int]$MaxSnapshots,
        [string[]]$IgnoreNames
    )

    $current = Get-OopsConfig
    $updated = [ordered]@{
        MaxSnapshotMB = if ($PSBoundParameters.ContainsKey('MaxSnapshotMB')) { [math]::Max(1, $MaxSnapshotMB) } else { $current.MaxSnapshotMB }
        MaxSnapshots  = if ($PSBoundParameters.ContainsKey('MaxSnapshots')) { [math]::Max(1, $MaxSnapshots) } else { $current.MaxSnapshots }
        IgnoreNames   = if ($PSBoundParameters.ContainsKey('IgnoreNames')) { @($IgnoreNames) } else { @($current.IgnoreNames) }
    }

    $updated | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath (Get-OopsConfigPath) -Encoding UTF8
    Invoke-OopsPruneStore
    Write-Host "[oops] Saved config -> MaxSnapshotMB=$($updated.MaxSnapshotMB), MaxSnapshots=$($updated.MaxSnapshots)" -ForegroundColor DarkGray
}

function Test-OopsIgnored {
    param([string]$TargetPath)

    $cfg = Get-OopsConfig
    if (-not $cfg.IgnoreNames -or @($cfg.IgnoreNames).Count -eq 0) { return $false }

    $parts = $TargetPath -split '[\\/]'
    foreach ($part in $parts) {
        if ($cfg.IgnoreNames -contains $part) {
            return $true
        }
    }
    return $false
}

function Get-OopsItemSizeBytes {
    param([string]$TargetPath)

    if (-not (Test-Path -LiteralPath $TargetPath)) { return 0L }
    $item = Get-Item -LiteralPath $TargetPath -Force -ErrorAction SilentlyContinue
    if (-not $item) { return 0L }
    if (-not $item.PSIsContainer) { return [int64]$item.Length }

    $sum = (Get-ChildItem -LiteralPath $TargetPath -Recurse -Force -File -ErrorAction SilentlyContinue |
        Measure-Object -Property Length -Sum).Sum
    if ($null -eq $sum) { return 0L }
    return [int64]$sum
}

function Invoke-OopsPruneStore {
    $cfg = Get-OopsConfig
    $root = Get-OopsStoreRoot
    $dirs = @(Get-ChildItem -Path $root -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending)
    if ($dirs.Count -le $cfg.MaxSnapshots) { return }

    foreach ($old in ($dirs | Select-Object -Skip $cfg.MaxSnapshots)) {
        Microsoft.PowerShell.Management\Remove-Item -LiteralPath $old.FullName -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function New-OopsSnapshot {
    param(
        [Parameter(Mandatory = $true)][string]$Action,
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [string]$DestinationPath,
        [switch]$CopyPayload
    )

    if (Test-OopsIgnored -TargetPath $SourcePath) {
        Write-Host "[oops] Skipping ignored path: $SourcePath" -ForegroundColor DarkGray
        return $null
    }

    $cfg = Get-OopsConfig
    $maxBytes = [int64]$cfg.MaxSnapshotMB * 1MB
    $snapId = "{0}_{1}" -f (Get-Date -Format "yyyyMMddTHHmmssfff"), ([guid]::NewGuid().ToString("N").Substring(0, 8))
    $snapDir = Join-Path -Path (Get-OopsStoreRoot) -ChildPath $snapId
    $payloadName = Split-Path -Leaf $SourcePath

    if ($CopyPayload) {
        $sizeBytes = Get-OopsItemSizeBytes -TargetPath $SourcePath
        if ($sizeBytes -gt $maxBytes) {
            $mb = [math]::Round($sizeBytes / 1MB, 1)
            Write-Warning "[oops] Skipping snapshot for '$SourcePath' (${mb} MB > $($cfg.MaxSnapshotMB) MB cap)."
            return $null
        }

        $payloadDir = Join-Path -Path $snapDir -ChildPath "payload"
        New-Item -ItemType Directory -Path $payloadDir -Force | Out-Null
        Copy-Item -LiteralPath $SourcePath -Destination (Join-Path $payloadDir $payloadName) -Recurse -Force
    }
    else {
        New-Item -ItemType Directory -Path $snapDir -Force | Out-Null
    }

    $manifest = [ordered]@{
        id               = $snapId
        action           = $Action
        created_at       = (Get-Date).ToString("o")
        original_path    = $SourcePath
        destination_path = $DestinationPath
        payload_name     = $payloadName
        is_directory     = (Test-Path -LiteralPath $SourcePath -PathType Container)
        has_payload      = [bool]$CopyPayload
    }

    $manifest | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $snapDir "manifest.json") -Encoding UTF8
    Invoke-OopsPruneStore
    return $snapId
}

function Remove-Item {
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param(
        [Parameter(Position = 0, ValueFromPipeline = $true, ValueFromPipelineByPropertyName = $true)]
        [Alias('LiteralPath', 'PSPath')]
        [string[]]$Path,

        [switch]$Recurse,
        [switch]$Force,
        [switch]$BypassOops
    )

    process {
        if (-not $Path) { return }

        foreach ($item in $Path) {
            $resolved = Resolve-Path -LiteralPath $item -ErrorAction SilentlyContinue
            if (-not $resolved) {
                Microsoft.PowerShell.Management\Remove-Item -LiteralPath $item -Recurse:$Recurse -Force:$Force -ErrorAction Continue
                continue
            }

            $srcPath = $resolved.Path
            $oopsRoot = Get-OopsHome
            if ($BypassOops -or ($srcPath.StartsWith($oopsRoot, [System.StringComparison]::OrdinalIgnoreCase))) {
                Microsoft.PowerShell.Management\Remove-Item -LiteralPath $srcPath -Recurse:$Recurse -Force:$Force
                continue
            }

            $snapId = New-OopsSnapshot -Action "delete" -SourcePath $srcPath -CopyPayload
            Microsoft.PowerShell.Management\Remove-Item -LiteralPath $srcPath -Recurse:$Recurse -Force:$Force
            if ($snapId) {
                Write-Host "[oops] Snapshotted $snapId -> use 'oops' to restore" -ForegroundColor DarkGray
            }
        }
    }
}

function Move-Item {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true, Position = 0, ValueFromPipeline = $true, ValueFromPipelineByPropertyName = $true)]
        [Alias('LiteralPath', 'PSPath')]
        [string[]]$Path,

        [Parameter(Position = 1)]
        [string]$Destination,

        [switch]$Force,
        [switch]$BypassOops
    )

    process {
        foreach ($item in $Path) {
            $resolved = Resolve-Path -LiteralPath $item -ErrorAction SilentlyContinue
            if (-not $resolved) {
                Microsoft.PowerShell.Management\Move-Item -LiteralPath $item -Destination $Destination -Force:$Force
                continue
            }

            $srcPath = $resolved.Path
            $destResolved = if (Test-Path -LiteralPath $Destination -PathType Container) {
                Join-Path -Path (Resolve-Path -LiteralPath $Destination).Path -ChildPath (Split-Path -Leaf $srcPath)
            }
            else {
                $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
            }

            Microsoft.PowerShell.Management\Move-Item -LiteralPath $srcPath -Destination $Destination -Force:$Force

            if (-not $BypassOops) {
                $snapId = New-OopsSnapshot -Action "move" -SourcePath $srcPath -DestinationPath $destResolved
                if ($snapId) {
                    Write-Host "[oops] Recorded move $snapId -> use 'oops' to undo" -ForegroundColor DarkGray
                }
            }
        }
    }
}

function Rename-Item {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true, Position = 0, ValueFromPipelineByPropertyName = $true)]
        [Alias('LiteralPath', 'PSPath')]
        [string]$Path,

        [Parameter(Mandatory = $true, Position = 1)]
        [string]$NewName,

        [switch]$Force,
        [switch]$BypassOops
    )

    process {
        $resolved = Resolve-Path -LiteralPath $Path -ErrorAction SilentlyContinue
        if (-not $resolved) {
            Microsoft.PowerShell.Management\Rename-Item -LiteralPath $Path -NewName $NewName -Force:$Force
            return
        }

        $srcPath = $resolved.Path
        $parent = Split-Path -Parent $srcPath
        $destPath = Join-Path -Path $parent -ChildPath $NewName

        Microsoft.PowerShell.Management\Rename-Item -LiteralPath $srcPath -NewName $NewName -Force:$Force

        if (-not $BypassOops) {
            $snapId = New-OopsSnapshot -Action "rename" -SourcePath $srcPath -DestinationPath $destPath
            if ($snapId) {
                Write-Host "[oops] Recorded rename $snapId -> use 'oops' to undo" -ForegroundColor DarkGray
            }
        }
    }
}

function Invoke-OopsUndo {
    [CmdletBinding()]
    param(
        [string]$Id,
        [int]$Count = 1,
        [switch]$Force
    )

    $root = Get-OopsStoreRoot
    $targets = if ($Id) {
        $item = Get-Item -LiteralPath (Join-Path -Path $root -ChildPath $Id) -ErrorAction SilentlyContinue
        if ($item) { @($item) } else { @() }
    }
    else {
        @(Get-ChildItem -Path $root -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First ([math]::Max(1, $Count)))
    }

    if ($targets.Count -eq 0) {
        Write-Warning "No snapshot found to undo."
        return
    }

    foreach ($snapDir in $targets) {
        $manifestPath = Join-Path $snapDir.FullName "manifest.json"
        if (-not (Test-Path -LiteralPath $manifestPath)) {
            Write-Warning "Snapshot '$($snapDir.Name)' is missing manifest.json."
            continue
        }

        $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
        $targetPath = $manifest.original_path
        $parentDir = Split-Path -Parent $targetPath

        if ((Test-Path -LiteralPath $targetPath) -and -not $Force) {
            Write-Warning "[oops] Target already exists: $targetPath. Re-run with -Force to overwrite."
            continue
        }

        if ($parentDir -and -not (Test-Path -LiteralPath $parentDir)) {
            New-Item -ItemType Directory -Path $parentDir -Force | Out-Null
        }

        if ($manifest.action -eq "delete" -and $manifest.has_payload) {
            $payloadPath = Join-Path -Path (Join-Path $snapDir.FullName "payload") -ChildPath $manifest.payload_name
            Copy-Item -LiteralPath $payloadPath -Destination $targetPath -Recurse -Force
            Write-Host "[oops] Restored $targetPath" -ForegroundColor Green
        }
        elseif ($manifest.action -in @("move", "rename") -and $manifest.destination_path) {
            if (-not (Test-Path -LiteralPath $manifest.destination_path)) {
                Write-Warning "Moved/renamed target no longer exists: $($manifest.destination_path)"
                continue
            }
            Microsoft.PowerShell.Management\Move-Item -LiteralPath $manifest.destination_path -Destination $targetPath -Force:$Force
            Write-Host "[oops] Reverted $($manifest.action) -> $targetPath" -ForegroundColor Green
        }
        else {
            Write-Warning "Snapshot '$($manifest.id)' has no reversible payload."
            continue
        }

        Microsoft.PowerShell.Management\Remove-Item -LiteralPath $snapDir.FullName -Recurse -Force
    }
}

function Get-OopsHistory {
    $root = Get-OopsStoreRoot
    Get-ChildItem -Path $root -Directory -ErrorAction SilentlyContinue |
        Sort-Object Name -Descending |
        ForEach-Object {
            $mPath = Join-Path $_.FullName "manifest.json"
            if (Test-Path -LiteralPath $mPath) {
                $m = Get-Content -LiteralPath $mPath -Raw | ConvertFrom-Json
                [PSCustomObject]@{
                    Id           = $m.id
                    Action       = $m.action
                    CreatedAt    = $m.created_at
                    OriginalPath = $m.original_path
                }
            }
        } | Format-Table -AutoSize
}

function Clear-OopsStore {
    [CmdletBinding()]
    param(
        [int]$OlderThanDays = 0
    )

    $root = Get-OopsStoreRoot
    $cutoff = (Get-Date).AddDays(-[math]::Max(0, $OlderThanDays))
    $dirs = @(Get-ChildItem -Path $root -Directory -ErrorAction SilentlyContinue)
    $removed = 0

    foreach ($dir in $dirs) {
        if ($OlderThanDays -eq 0 -or $dir.CreationTime -lt $cutoff) {
            Microsoft.PowerShell.Management\Remove-Item -LiteralPath $dir.FullName -Recurse -Force -ErrorAction SilentlyContinue
            $removed++
        }
    }

    Write-Host "[oops] Cleared $removed snapshot(s)." -ForegroundColor DarkGray
}

Set-Alias -Name oops -Value Invoke-OopsUndo
Set-Alias -Name oops-log -Value Get-OopsHistory
Set-Alias -Name oops-clear -Value Clear-OopsStore
Export-ModuleMember -Function Remove-Item, Move-Item, Rename-Item, Invoke-OopsUndo, Get-OopsHistory, Get-OopsConfig, Set-OopsConfig, Clear-OopsStore -Alias oops, oops-log, oops-clear
