#Requires -Version 5.1
<#
.SYNOPSIS
    Builds the release files: the app for the host, the helper for a VM, and their SHA-256 sums.

.DESCRIPTION
    The release workflow (.github/workflows/release.yml) runs this after the tests pass, for a tag like v1.0.0 that
    matches the VERSION file. The file names stay the same in every release, so a download link to the latest release
    (https://github.com/sandro-sikic/hyper-launchpad/releases/latest/download/<file>) always works:

      hyper-launchpad.zip         the app: the launchers, README, VERSION and src without its tests and dev tools.
                                 Install it with src\tools\Install-HyperLaunchpad.ps1 from inside the zip.
      hyper-launchpad-helper.zip  the Hyper Launchpad Helper for a VM: the files of src\guest and VERSION, at the top.
      SHA256SUMS.txt             "<sha256>  <file>" for each zip.

.PARAMETER OutDir
    Where the files go (made if missing; files of the same name are replaced). Default: dist in the repository.

.PARAMETER Tag
    The tag being released. When given, it must be v + the VERSION file, or nothing is built.

.PARAMETER Root
    The repository to build from. Default: the one this script is in.
#>
[CmdletBinding()]
param(
    [string]$OutDir,
    [string]$Tag,
    [string]$Root
)
$ErrorActionPreference = 'Stop'

$repo = if ($Root) { $Root } else { Split-Path -Parent (Split-Path -Parent $PSScriptRoot) }        # this script is in src\tools
if (-not $OutDir) { $OutDir = Join-Path $repo 'dist' }
$versionFile = Join-Path $repo 'VERSION'
if (-not (Test-Path -LiteralPath $versionFile -PathType Leaf)) { throw "There is no VERSION file in $repo." }
$version = "$(Get-Content -LiteralPath $versionFile -Raw)".Trim()
if ($version -notmatch '^\d+\.\d+\.\d+(-[0-9A-Za-z.]+)?$') { throw "VERSION holds '$version', which is not a version like 1.0.0." }
if ($Tag -and $Tag -ne "v$version") { throw "The tag $Tag does not match VERSION ($version). Change VERSION, commit it, and tag that commit v$version." }

# What goes in each zip: a path in the repository -> its path in the zip
$app = [ordered]@{
    'Hyper Launchpad.exe'                   = 'Hyper Launchpad.exe'
    'Hyper Launchpad.bat'                   = 'Hyper Launchpad.bat'
    'README.md'                             = 'README.md'
    'VERSION'                               = 'VERSION'
    'src\HyperLaunchpad.ps1'                 = 'src\HyperLaunchpad.ps1'
    'src\HyperLaunchpad.Core.ps1'            = 'src\HyperLaunchpad.Core.ps1'
    'src\HyperLaunchpad.Platform.ps1'        = 'src\HyperLaunchpad.Platform.ps1'
    'src\HyperLaunchpad.UiLogic.ps1'         = 'src\HyperLaunchpad.UiLogic.ps1'
    'src\ui'                                = 'src\ui'
    'src\assets'                            = 'src\assets'
    'src\tools\Install-HyperLaunchpad.ps1'   = 'src\tools\Install-HyperLaunchpad.ps1'
    'src\tools\Uninstall-HyperLaunchpad.ps1' = 'src\tools\Uninstall-HyperLaunchpad.ps1'
}
$helper = [ordered]@{ 'VERSION' = 'VERSION' }
foreach ($f in Get-ChildItem -LiteralPath (Join-Path $repo 'src\guest') -File) { $helper["src\guest\$($f.Name)"] = $f.Name }

function New-ReleaseZip([string]$Name, $Files) {
    $stage = Join-Path ([IO.Path]::GetTempPath()) ('hvm-release-' + [guid]::NewGuid().ToString('N'))
    try {
        foreach ($from in $Files.Keys) {
            $src = Join-Path $repo $from
            if (-not (Test-Path -LiteralPath $src)) { throw "$from is missing, so $Name was not built." }
            $dest = Join-Path $stage $Files[$from]
            New-Item -ItemType Directory -Path (Split-Path -Parent $dest) -Force | Out-Null
            Copy-Item -LiteralPath $src -Destination $dest -Recurse -Force
        }
        $zip = Join-Path $OutDir $Name
        if (Test-Path -LiteralPath $zip) { Remove-Item -LiteralPath $zip -Force }
        Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zip
        $zip
    } finally {
        Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
    }
}

New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$zips = @(
    (New-ReleaseZip 'hyper-launchpad.zip' $app),
    (New-ReleaseZip 'hyper-launchpad-helper.zip' $helper)
)
$sums = foreach ($z in $zips) { '{0}  {1}' -f (Get-FileHash -LiteralPath $z -Algorithm SHA256).Hash.ToLowerInvariant(), (Split-Path -Leaf $z) }
Set-Content -LiteralPath (Join-Path $OutDir 'SHA256SUMS.txt') -Value $sums -Encoding Ascii
Write-Host "Built Hyper Launchpad $version in $OutDir"
Get-ChildItem -LiteralPath $OutDir -File | Where-Object Name -in 'hyper-launchpad.zip', 'hyper-launchpad-helper.zip', 'SHA256SUMS.txt'
