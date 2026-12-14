#Requires -Version 7.0
# Runs the unit tests with code coverage of the core and the window logic. Needs PowerShell 7 (pwsh) and Pester 5+;
# the tests use features that Windows PowerShell 5.1 and the Pester 3 that ships with Windows do not have.
$pester = Get-Module -ListAvailable Pester | Where-Object { $_.Version -ge [version]'5.0' } | Sort-Object Version -Descending | Select-Object -First 1
if (-not $pester) {
    $found = (Get-Module -ListAvailable Pester | ForEach-Object { "$($_.Version)" }) -join ', '
    throw "Pester 5 or newer is needed (found: $(if ($found) { $found } else { 'none' })). Install it with:  Install-Module Pester -MinimumVersion 5.0 -Scope CurrentUser -SkipPublisherCheck"
}
Import-Module $pester

$cfg = New-PesterConfiguration
$cfg.Run.Path = $PSScriptRoot
$cfg.Run.Exit = $true
$cfg.Output.Verbosity = 'Normal'
$cfg.CodeCoverage.Enabled = $true
$cfg.CodeCoverage.Path = @(
    (Join-Path $PSScriptRoot '..' 'HyperLaunchpad.Core.ps1'),
    (Join-Path $PSScriptRoot '..' 'HyperLaunchpad.Platform.ps1'),
    (Join-Path $PSScriptRoot '..' 'HyperLaunchpad.UiLogic.ps1'),
    (Join-Path $PSScriptRoot '..' 'guest' 'Enable-ParsecHeadless.ps1'),
    (Join-Path $PSScriptRoot '..' 'tools' 'Build-Release.ps1'))
$cfg.CodeCoverage.CoveragePercentTarget = 100
Invoke-Pester -Configuration $cfg
