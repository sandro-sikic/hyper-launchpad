#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Removes the copy of Hyper Launchpad that src\tools\Install-HyperLaunchpad.ps1 installed.

.PARAMETER InstallDir
    The program folder. Default: %ProgramFiles%\HyperLaunchpad.

.PARAMETER DataDir
    The settings folder. Default: %ProgramData%\HyperLaunchpad. It is only removed with -RemoveSettings.

.PARAMETER ShortcutDir
    Where the shortcut was made. Default: the all-users Start Menu.

.PARAMETER RemoveSettings
    Also delete config.json (your settings, connections and the GPU driver cache).

.PARAMETER RemoveCertificate
    Also remove the local certificate that signs Remote Desktop files from this PC's certificate stores.
#>
[CmdletBinding()]
param(
    [string]$InstallDir = (Join-Path $env:ProgramFiles 'HyperLaunchpad'),
    [string]$DataDir = (Join-Path $env:ProgramData 'HyperLaunchpad'),
    [string]$ShortcutDir = (Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs'),
    [switch]$RemoveSettings,
    [switch]$RemoveCertificate
)
$ErrorActionPreference = 'Stop'

if ($RemoveCertificate -and (Test-Path -LiteralPath (Join-Path $InstallDir 'src\HyperLaunchpad.Core.ps1'))) {
    . (Join-Path $InstallDir 'src\HyperLaunchpad.Platform.ps1')
    . (Join-Path $InstallDir 'src\HyperLaunchpad.Core.ps1')
    $n = Remove-HvmSigningCert
    Write-Host "Removed $n signing certificate(s)."
}
# The "Run at startup" task (Settings), when it starts the copy being removed
$task = Get-ScheduledTask -TaskName 'Hyper Launchpad' -ErrorAction SilentlyContinue
if ($task -and @($task.Actions | Where-Object { "$($_.Execute) $($_.Arguments)".IndexOf($InstallDir, [StringComparison]::OrdinalIgnoreCase) -ge 0 })) {
    Unregister-ScheduledTask -TaskName 'Hyper Launchpad' -Confirm:$false
    Write-Host 'Removed the Run at startup task.'
}
$link = Join-Path $ShortcutDir 'Hyper Launchpad.lnk'
if (Test-Path -LiteralPath $link) { Remove-Item -LiteralPath $link -Force; Write-Host "Removed $link" }
if (Test-Path -LiteralPath $InstallDir) { Remove-Item -LiteralPath $InstallDir -Recurse -Force; Write-Host "Removed $InstallDir" }
if ($RemoveSettings -and (Test-Path -LiteralPath $DataDir)) { Remove-Item -LiteralPath $DataDir -Recurse -Force; Write-Host "Removed $DataDir" }
elseif (Test-Path -LiteralPath $DataDir) { Write-Host "Kept your settings in $DataDir (use -RemoveSettings to delete them)." }
