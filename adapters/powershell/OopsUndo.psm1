Set-StrictMode -Version Latest

. "$PSScriptRoot\Store.ps1"
. "$PSScriptRoot\Commands.ps1"
. "$PSScriptRoot\Undo.ps1"

Set-Alias -Name oops -Value Invoke-OopsUndo
Set-Alias -Name oops-log -Value Get-OopsHistory
Set-Alias -Name oops-clear -Value Clear-OopsStore

Export-ModuleMember -Function Remove-Item, Move-Item, Rename-Item, Invoke-OopsUndo, Get-OopsHistory, Get-OopsConfig, Set-OopsConfig, Clear-OopsStore -Alias oops, oops-log, oops-clear
