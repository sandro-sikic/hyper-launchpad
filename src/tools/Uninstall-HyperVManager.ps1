#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Removes the copy of Hyper-V Manager that src\tools\Install-HyperVManager.ps1 installed.

.PARAMETER InstallDir
    The program folder. Default: %ProgramFiles%\HyperVManager.

.PARAMETER DataDir
    The settings folder. Default: %ProgramData%\HyperVManager. It is only removed with -RemoveSettings.

.PARAMETER ShortcutDir
    Where the shortcut was made. Default: the all-users Start Menu.

.PARAMETER RemoveSettings
    Also delete config.json (your settings, connections and the GPU driver cache).

.PARAMETER RemoveCertificate
    Also remove the local certificate that signs Remote Desktop files from this PC's certificate stores.
#>
[CmdletBinding()]
param(
    [string]$InstallDir = (Join-Path $env:ProgramFiles 'HyperVManager'),
    [string]$DataDir = (Join-Path $env:ProgramData 'HyperVManager'),
    [string]$ShortcutDir = (Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs'),
    [switch]$RemoveSettings,
    [switch]$RemoveCertificate
)
$ErrorActionPreference = 'Stop'

if ($RemoveCertificate -and (Test-Path -LiteralPath (Join-Path $InstallDir 'src\HyperVManager.Core.ps1'))) {
    . (Join-Path $InstallDir 'src\HyperVManager.Platform.ps1')
    . (Join-Path $InstallDir 'src\HyperVManager.Core.ps1')
    $n = Remove-HvmSigningCert
    Write-Host "Removed $n signing certificate(s)."
}
$link = Join-Path $ShortcutDir 'Hyper-V Manager.lnk'
if (Test-Path -LiteralPath $link) { Remove-Item -LiteralPath $link -Force; Write-Host "Removed $link" }
if (Test-Path -LiteralPath $InstallDir) { Remove-Item -LiteralPath $InstallDir -Recurse -Force; Write-Host "Removed $InstallDir" }
if ($RemoveSettings -and (Test-Path -LiteralPath $DataDir)) { Remove-Item -LiteralPath $DataDir -Recurse -Force; Write-Host "Removed $DataDir" }
elseif (Test-Path -LiteralPath $DataDir) { Write-Host "Kept your settings in $DataDir (use -RemoveSettings to delete them)." }
