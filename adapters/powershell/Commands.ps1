function Resolve-OopsTarget([string[]]$Values, [bool]$Literal) {
    foreach ($value in $Values) {
        if ($Literal) { Resolve-Path -LiteralPath $value } else { Resolve-Path -Path $value }
    }
}

function Remove-Item {
    [CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = "Path")]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName, ParameterSetName = "Path")]
        [string[]]$Path,
        [Parameter(Mandatory, ValueFromPipelineByPropertyName, ParameterSetName = "Literal")]
        [Alias("PSPath")][string[]]$LiteralPath,
        [switch]$Recurse,
        [switch]$Force,
        [switch]$BypassOops
    )
    process {
        $literal = $PSCmdlet.ParameterSetName -eq "Literal"
        foreach ($target in Resolve-OopsTarget $(if ($literal) { $LiteralPath } else { $Path }) $literal) {
            $isFile = $target.Provider.Name -eq "FileSystem"
            $full = if ($isFile) { $target.ProviderPath } else { $target.Path }
            if (-not $PSCmdlet.ShouldProcess($full, "Remove")) { continue }

            $id = $null
            $inStore = $isFile -and $full.StartsWith((Get-OopsHome) + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)
            if ($isFile -and -not $BypassOops -and -not $inStore) {
                if (-not $Recurse -and (Test-Path -LiteralPath $full -PathType Container) -and (Get-ChildItem -LiteralPath $full -Force | Select-Object -First 1)) {
                    Write-Error "[oops] '$full' is not empty. Use -Recurse."
                    continue
                }
                try { $id = New-OopsSnapshot -Action "delete" -Source $full -PayloadSource $full }
                catch {
                    Write-Error "[oops] NOT deleted: $($_.Exception.Message) Use -BypassOops to delete without a backup."
                    continue
                }
            }

            Microsoft.PowerShell.Management\Remove-Item -LiteralPath $full -Recurse:$Recurse -Force:$Force -Confirm:$false

            if ($id -and (Test-Path -LiteralPath $full -PathType Leaf)) { Remove-OopsSnapshot $id }
            elseif ($id) { Write-Host "[oops] Snapshotted $id" -ForegroundColor DarkGray }
        }
    }
}

function Move-Item {
    [CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = "Path")]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName, ParameterSetName = "Path")]
        [string[]]$Path,
        [Parameter(Mandatory, ValueFromPipelineByPropertyName, ParameterSetName = "Literal")]
        [Alias("PSPath")][string[]]$LiteralPath,
        [Parameter(Position = 1)][string]$Destination = ".",
        [switch]$Force,
        [switch]$BypassOops
    )
    process {
        $literal = $PSCmdlet.ParameterSetName -eq "Literal"
        foreach ($target in Resolve-OopsTarget $(if ($literal) { $LiteralPath } else { $Path }) $literal) {
            if ($target.Provider.Name -ne "FileSystem") {
                Microsoft.PowerShell.Management\Move-Item -LiteralPath $target.Path -Destination $Destination -Force:$Force
                continue
            }
            $source = $target.ProviderPath
            $final = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
            if (Test-Path -LiteralPath $final -PathType Container) { $final = Join-Path $final (Split-Path -Leaf $source) }
            if (-not $PSCmdlet.ShouldProcess("$source -> $final", "Move")) { continue }

            $id = $null
            try {
                if (-not $BypassOops) {
                    $overwritten = if ($Force -and $source -ne $final -and (Test-Path -LiteralPath $final -PathType Leaf)) { $final }
                    $id = New-OopsSnapshot -Action "move" -Source $source -Destination $final -PayloadSource $overwritten
                }
                Microsoft.PowerShell.Management\Move-Item -LiteralPath $source -Destination $Destination -Force:$Force -Confirm:$false -ErrorAction Stop
                if ($id) { Set-OopsFingerprint $id $final }
            }
            catch {
                # Keep the backup if the source is gone, because something did change.
                if ($id -and (Test-Path -LiteralPath $source)) { Remove-OopsSnapshot $id }
                Write-Error "[oops] Move failed: $($_.Exception.Message)"
            }
        }
    }
}

function Rename-Item {
    [CmdletBinding(SupportsShouldProcess, DefaultParameterSetName = "Path")]
    param(
        [Parameter(Mandatory, Position = 0, ValueFromPipeline, ValueFromPipelineByPropertyName, ParameterSetName = "Path")]
        [string]$Path,
        [Parameter(Mandatory, ValueFromPipelineByPropertyName, ParameterSetName = "Literal")]
        [Alias("PSPath")][string]$LiteralPath,
        [Parameter(Mandatory, Position = 1)][string]$NewName,
        [switch]$Force,
        [switch]$BypassOops
    )
    process {
        $literal = $PSCmdlet.ParameterSetName -eq "Literal"
        $target = Resolve-OopsTarget $(if ($literal) { $LiteralPath } else { $Path }) $literal | Select-Object -First 1
        if (-not $target) { return }
        $isFile = $target.Provider.Name -eq "FileSystem"
        $source = if ($isFile) { $target.ProviderPath } else { $target.Path }
        if (-not $PSCmdlet.ShouldProcess($source, "Rename to $NewName")) { return }

        $id = $null
        try {
            if ($isFile -and -not $BypassOops) {
                $final = Join-Path (Split-Path -Parent $source) $NewName
                $id = New-OopsSnapshot -Action "rename" -Source $source -Destination $final
            }
            Microsoft.PowerShell.Management\Rename-Item -LiteralPath $source -NewName $NewName -Force:$Force -Confirm:$false -ErrorAction Stop
            if ($id) { Set-OopsFingerprint $id $final }
        }
        catch {
            if ($id) { Remove-OopsSnapshot $id }
            Write-Error "[oops] Rename failed: $($_.Exception.Message)"
        }
    }
}
