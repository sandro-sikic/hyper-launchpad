<#
.SYNOPSIS
    Builds "Hyper Launchpad.exe", the launcher with the app icon, in the repository root.
.DESCRIPTION
    A shortcut to a .bat file always shows the generic batch icon. The launcher is a tiny program (src\launcher\Launcher.cs)
    that has src\assets\icon.ico built in and starts src\HyperLaunchpad.ps1, so shortcuts, the taskbar and Explorer show the
    app icon. It is compiled with the C# compiler that ships with Windows (.NET Framework), nothing needs installing.
    The finished .exe is committed; run this only after changing Launcher.cs or the icon (src\tools\New-AppIcon.ps1).
.PARAMETER OutFile
    Where to write the launcher. Default: "Hyper Launchpad.exe" in the repository root.
#>
param([string]$OutFile = (Join-Path $PSScriptRoot '..\..\Hyper Launchpad.exe'))
$ErrorActionPreference = 'Stop'

$csc = @("$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe", "$env:WINDIR\Microsoft.NET\Framework\v4.0.30319\csc.exe") |
    Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
if (-not $csc) { throw 'The C# compiler (.NET Framework 4, csc.exe) was not found.' }

$source = Join-Path $PSScriptRoot '..\launcher\Launcher.cs'
$icon = Join-Path $PSScriptRoot '..\assets\icon.ico'
$out = [System.IO.Path]::GetFullPath($OutFile)
& $csc /nologo /target:winexe /optimize+ "/win32icon:$icon" "/out:$out" /reference:System.Windows.Forms.dll $source
if ($LASTEXITCODE -ne 0) { throw "csc.exe failed (exit code $LASTEXITCODE)." }
Write-Host "Built $out"
