#Requires -Version 5.1
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Installs Hyper Launchpad where only administrators can change it.

.DESCRIPTION
    Hyper Launchpad runs as administrator, so everything it loads and runs (its scripts, config.json and the
    pre-launch scripts in it) runs as administrator too. In a folder your normal user account can write to, any
    program running as you could change those files and get its code run as administrator.

    This script copies the program to Program Files, and keeps the settings (config.json) in
    %ProgramData%\HyperLaunchpad. Both folders are made writable by administrators only; everybody else can only
    read them. An installed copy finds its settings there by itself.

    Run it from an elevated PowerShell:  .\src\tools\Install-HyperLaunchpad.ps1
    Undo it with src\tools\Uninstall-HyperLaunchpad.ps1.

.PARAMETER InstallDir
    Where the program goes. Default: %ProgramFiles%\HyperLaunchpad. (The settings only move to ProgramData when this
    is under Program Files.)

.PARAMETER DataDir
    Where config.json goes. Default: %ProgramData%\HyperLaunchpad.

.PARAMETER ShortcutDir
    Where the "Hyper Launchpad" shortcut is made. Default: the all-users Start Menu. Use -NoShortcut for none.

.PARAMETER NoShortcut
    Do not create the shortcut.
#>
[CmdletBinding()]
param(
    [string]$InstallDir = (Join-Path $env:ProgramFiles 'HyperLaunchpad'),
    [string]$DataDir = (Join-Path $env:ProgramData 'HyperLaunchpad'),
    [string]$ShortcutDir = (Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs'),
    [switch]$NoShortcut
)
$ErrorActionPreference = 'Stop'

$source = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)      # the repo root: this script is in src\tools
if ((Resolve-Path -LiteralPath $source).Path.TrimEnd('\') -eq $InstallDir.TrimEnd('\')) { throw 'The install folder is the folder this script runs from. Run it from a copy of the program.' }

# Makes a folder writable by SYSTEM and administrators only (everybody else may read), owned by administrators.
# The permissions are set on the folder itself and the files in it inherit them. The SIDs make this work on any
# Windows language: 18 = SYSTEM, 544 = Administrators, 545 = Users.
function Protect-Folder([string]$Path) {
    $sid = { param($s) New-Object System.Security.Principal.SecurityIdentifier($s) }
    $acl = New-Object System.Security.AccessControl.DirectorySecurity
    $acl.SetOwner((& $sid "S-1-5-32-544"))
    $acl.SetAccessRuleProtection($true, $false)              # nothing inherited from the parent folder
    $inherit = [System.Security.AccessControl.InheritanceFlags]"ContainerInherit, ObjectInherit"
    foreach ($grant in @(@("S-1-5-18", "FullControl"), @("S-1-5-32-544", "FullControl"), @("S-1-5-32-545", "ReadAndExecute"))) {
        $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule((& $sid $grant[0]), $grant[1], $inherit, "None", "Allow")))
    }
    Set-Acl -LiteralPath $Path -AclObject $acl
    # files made by your account are owned by it, and an owner can always change the permissions: hand them over too
    foreach ($item in Get-ChildItem -LiteralPath $Path -Recurse -Force) {
        $own = Get-Acl -LiteralPath $item.FullName
        $own.SetOwner((& $sid 'S-1-5-32-544'))
        Set-Acl -LiteralPath $item.FullName -AclObject $own
    }
}

$runtime = @('Hyper Launchpad.exe', 'Hyper Launchpad.bat', 'README.md')                  # the program itself is the src folder, without its tests and tools
$srcFiles = @('HyperLaunchpad.ps1', 'HyperLaunchpad.Core.ps1', 'HyperLaunchpad.Platform.ps1', 'HyperLaunchpad.UiLogic.ps1')
Write-Host "Installing to $InstallDir ..."
if (Test-Path -LiteralPath $InstallDir) { Remove-Item -LiteralPath $InstallDir -Recurse -Force }
New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
foreach ($f in $runtime) { if (Test-Path -LiteralPath (Join-Path $source $f)) { Copy-Item -LiteralPath (Join-Path $source $f) -Destination $InstallDir -Force } }
New-Item -ItemType Directory -Path (Join-Path $InstallDir 'src') -Force | Out-Null
foreach ($f in $srcFiles) { Copy-Item -LiteralPath (Join-Path $source "src\$f") -Destination (Join-Path $InstallDir 'src') -Force }
foreach ($d in 'ui', 'assets') { Copy-Item -LiteralPath (Join-Path $source "src\$d") -Destination (Join-Path $InstallDir "src\$d") -Recurse -Force }
Protect-Folder $InstallDir

# The settings: kept apart from the program, in a folder only administrators can write to
New-Item -ItemType Directory -Path $DataDir -Force | Out-Null
$config = Join-Path $DataDir 'config.json'
$oldConfig = Join-Path $source 'config.json'
if (-not (Test-Path -LiteralPath $config) -and (Test-Path -LiteralPath $oldConfig)) {
    Copy-Item -LiteralPath $oldConfig -Destination $config
    Write-Host "Copied your settings from $oldConfig"
}
Protect-Folder $DataDir

# Pre-launch scripts that anybody can still change would undo the point of all this: say which ones
. (Join-Path $InstallDir 'src\HyperLaunchpad.Platform.ps1')
. (Join-Path $InstallDir 'src\HyperLaunchpad.Core.ps1')
if (Test-Path -LiteralPath $config) {
    foreach ($vm in (Read-HvmConfigFile $config).Vms) {
        if ($vm.PreLaunchScript -and (Test-Path -LiteralPath $vm.PreLaunchScript) -and -not (Test-HvmPathProtected $vm.PreLaunchScript)) {
            Write-Warning "The pre-launch script of '$($vm.Name)' can be changed without administrator rights: $($vm.PreLaunchScript). Move it to a folder only administrators can write to, then turn on 'Only run protected pre-launch scripts' in Settings."
        }
    }
}

if (-not $NoShortcut) {
    New-Item -ItemType Directory -Path $ShortcutDir -Force | Out-Null
    $shell = New-Object -ComObject WScript.Shell
    $link = $shell.CreateShortcut((Join-Path $ShortcutDir 'Hyper Launchpad.lnk'))
    $link.TargetPath = Join-Path $InstallDir $(if (Test-Path -LiteralPath (Join-Path $InstallDir 'Hyper Launchpad.exe')) { 'Hyper Launchpad.exe' } else { 'Hyper Launchpad.bat' })
    $link.WorkingDirectory = $InstallDir
    $link.Description = 'Hyper Launchpad'
    $link.IconLocation = (Join-Path $InstallDir 'src\assets\icon.ico') + ',0'
    $link.Save()
    Write-Host "Shortcut: $(Join-Path $ShortcutDir 'Hyper Launchpad.lnk')"
}

Write-Host ''
Write-Host "Installed. Program: $InstallDir   Settings: $config"
Write-Host 'The old copy can be deleted once you have started the installed one.'
