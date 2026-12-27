Set-StrictMode -Version Latest

$script:OopsMaxSnapshotBytes = 256MB
$script:OopsMaxSnapshots     = 50

function Get-OopsStoreRoot {
    $root = Join-Path -Path $HOME -ChildPath ".oops\snapshots"
    if (-not (Test-Path -LiteralPath $root)) {
        New-Item -ItemType Directory -Path $root -Force | Out-Null
    }
    return $root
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
    $root = Get-OopsStoreRoot
    $dirs = @(Get-ChildItem -Path $root -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending)
    if ($dirs.Count -le $script:OopsMaxSnapshots) { return }

    foreach ($old in ($dirs | Select-Object -Skip $script:OopsMaxSnapshots)) {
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

    $snapId = "{0}_{1}" -f (Get-Date -Format "yyyyMMddTHHmmssfff"), ([guid]::NewGuid().ToString("N").Substring(0, 8))
    $snapDir = Join-Path -Path (Get-OopsStoreRoot) -ChildPath $snapId
    $payloadName = Split-Path -Leaf $SourcePath

    if ($CopyPayload) {
        $sizeBytes = Get-OopsItemSizeBytes -TargetPath $SourcePath
        if ($sizeBytes -gt $script:OopsMaxSnapshotBytes) {
            $mb = [math]::Round($sizeBytes / 1MB, 1)
            $limitMb = [math]::Round($script:OopsMaxSnapshotBytes / 1MB, 0)
            Write-Warning "[oops] Skipping snapshot for '$SourcePath' (${mb} MB > ${limitMb} MB cap)."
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
            $oopsRoot = Join-Path -Path $HOME -ChildPath ".oops"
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
        [string]$Id
    )

    $root = Get-OopsStoreRoot
    $snapDir = if ($Id) {
        Get-Item -LiteralPath (Join-Path -Path $root -ChildPath $Id) -ErrorAction SilentlyContinue
    }
    else {
        Get-ChildItem -Path $root -Directory -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
    }

    if (-not $snapDir -or -not (Test-Path -LiteralPath (Join-Path $snapDir.FullName "manifest.json"))) {
        Write-Warning "No snapshot found to undo."
        return
    }

    $manifest = Get-Content -LiteralPath (Join-Path $snapDir.FullName "manifest.json") -Raw | ConvertFrom-Json
    $targetPath = $manifest.original_path
    $parentDir = Split-Path -Parent $targetPath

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
            return
        }
        Microsoft.PowerShell.Management\Move-Item -LiteralPath $manifest.destination_path -Destination $targetPath -Force
        Write-Host "[oops] Reverted $($manifest.action) -> $targetPath" -ForegroundColor Green
    }
    else {
        Write-Warning "Snapshot '$($manifest.id)' has no reversible payload."
        return
    }

    Remove-Item -LiteralPath $snapDir.FullName -Recurse -Force -BypassOops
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

function Set-OopsConfig {
    [CmdletBinding()]
    param(
        [int]$MaxSnapshotMB,
        [int]$MaxSnapshots
    )

    if ($PSBoundParameters.ContainsKey('MaxSnapshotMB')) {
        $script:OopsMaxSnapshotBytes = [int64]$MaxSnapshotMB * 1MB
    }
    if ($PSBoundParameters.ContainsKey('MaxSnapshots')) {
        $script:OopsMaxSnapshots = [math]::Max(1, $MaxSnapshots)
        Invoke-OopsPruneStore
    }
}

Set-Alias -Name oops -Value Invoke-OopsUndo
Set-Alias -Name oops-log -Value Get-OopsHistory
Export-ModuleMember -Function Remove-Item, Move-Item, Rename-Item, Invoke-OopsUndo, Get-OopsHistory, Set-OopsConfig -Alias oops, oops-log

