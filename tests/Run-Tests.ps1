# Runs the unit tests with code coverage of the core logic (requires Pester 5+).
$cfg = New-PesterConfiguration
$cfg.Run.Path = $PSScriptRoot
$cfg.Run.Exit = $true
$cfg.Output.Verbosity = 'Normal'
$cfg.CodeCoverage.Enabled = $true
$cfg.CodeCoverage.Path = @(
    (Join-Path $PSScriptRoot '..' 'HyperVManager.Core.ps1'),
    (Join-Path $PSScriptRoot '..' 'HyperVManager.Platform.ps1'))
$cfg.CodeCoverage.CoveragePercentTarget = 100
Invoke-Pester -Configuration $cfg
