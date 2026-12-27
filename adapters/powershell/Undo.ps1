function Restore-OopsEntry($Entry, [bool]$Force) {
    $dir = Join-Path (Get-OopsStoreRoot) $Entry.id
    $original = $Entry.original_path
    $payload = Join-Path (Join-Path $dir "payload") $Entry.payload_name
    $moved = $Entry.action -in "move", "rename"

    if ($Entry.has_payload -and -not (Test-Path -LiteralPath $payload)) { throw "Backup is missing." }
    if ($moved -and -not (Test-Path -LiteralPath $Entry.destination_path)) { throw "'$($Entry.destination_path)' no longer exists." }
    if ($moved -and -not $Force -and $Entry.PSObject.Properties["fingerprint"] -and $Entry.fingerprint -ne (Get-OopsFingerprint $Entry.destination_path)) {
        throw "'$($Entry.destination_path)' changed since it was moved. Use -Force to undo anyway."
    }

    if ($Entry.action -eq "rename" -and $original -eq $Entry.destination_path) {
        Microsoft.PowerShell.Management\Rename-Item -LiteralPath $Entry.destination_path -NewName (Split-Path -Leaf $original) -Force -ErrorAction Stop
        return
    }

    $aside = $null
    if (Test-Path -LiteralPath $original) {
        if (-not $Force) { throw "'$original' already exists. Use -Force to overwrite." }
        $aside = "$original.oops-old-$([guid]::NewGuid().ToString('N'))"
        Microsoft.PowerShell.Management\Move-Item -LiteralPath $original -Destination $aside -Force -ErrorAction Stop
    }

    try {
        [IO.Directory]::CreateDirectory((Split-Path -Parent $original)) | Out-Null
        if ($moved) {
            Microsoft.PowerShell.Management\Move-Item -LiteralPath $Entry.destination_path -Destination $original -Force -ErrorAction Stop
            if ($Entry.has_payload) { Copy-Item -LiteralPath $payload -Destination $Entry.destination_path -Recurse -Force -ErrorAction Stop }
        }
        else {
            $staging = "$original.oops-new-$([guid]::NewGuid().ToString('N'))"
            try {
                Copy-Item -LiteralPath $payload -Destination $staging -Recurse -Force -ErrorAction Stop
                Microsoft.PowerShell.Management\Move-Item -LiteralPath $staging -Destination $original -ErrorAction Stop
            }
            finally {
                if (Test-Path -LiteralPath $staging) { Microsoft.PowerShell.Management\Remove-Item -LiteralPath $staging -Recurse -Force }
            }
        }
    }
    catch {
        if ($aside) {
            if (-not $moved -and (Test-Path -LiteralPath $original)) { Microsoft.PowerShell.Management\Remove-Item -LiteralPath $original -Recurse -Force }
            if (-not (Test-Path -LiteralPath $original)) { Microsoft.PowerShell.Management\Move-Item -LiteralPath $aside -Destination $original -Force }
        }
        throw
    }
    if ($aside) { Microsoft.PowerShell.Management\Remove-Item -LiteralPath $aside -Recurse -Force }
}

function Invoke-OopsUndo {
    [CmdletBinding()]
    param([string]$Id, [ValidateRange(1, 10000)][int]$Count = 1, [switch]$Force)

    $entries = @(Get-OopsManifests)
    $targets = @(if ($Id) { $entries | Where-Object id -eq $Id } else { $entries | Select-Object -First $Count })
    if ($targets.Count -eq 0) { Write-Warning "[oops] Nothing to undo."; return }

    foreach ($entry in $targets) {
        try { Restore-OopsEntry $entry $Force.IsPresent }
        catch { Write-Error "[oops] Undo failed: $($_.Exception.Message)"; break }
        Remove-OopsSnapshot $entry.id
        Write-Host "[oops] Undid $($entry.action): $($entry.original_path)" -ForegroundColor Green
    }
}

function Get-OopsHistory {
    Get-OopsManifests | ForEach-Object {
        [PSCustomObject]@{ Id = $_.id; Action = $_.action; CreatedAt = $_.created_at; OriginalPath = $_.original_path }
    }
}

function Clear-OopsStore {
    [CmdletBinding(SupportsShouldProcess)]
    param([ValidateRange(0, 36500)][int]$OlderThanDays = 0)

    $cutoff = (Get-Date).AddDays(-$OlderThanDays)
    foreach ($dir in Get-ChildItem -LiteralPath (Get-OopsStoreRoot) -Directory) {
        if ($dir.CreationTime -le $cutoff -and $PSCmdlet.ShouldProcess($dir.Name, "Delete snapshot")) { Remove-OopsSnapshot $dir.Name }
    }
}
