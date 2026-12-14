# Tests for the release: src\tools\Build-Release.ps1 and the workflow that runs it.
BeforeAll {
    $repo = (Resolve-Path (Join-Path $PSScriptRoot '..' '..')).Path
    $build = Join-Path $repo 'src\tools\Build-Release.ps1'
    $version = "$(Get-Content (Join-Path $repo 'VERSION') -Raw)".Trim()

    function Get-ZipEntries([string]$Zip) {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $z = [IO.Compression.ZipFile]::OpenRead($Zip)
        try { @($z.Entries | Where-Object { $_.Name } | ForEach-Object { $_.FullName.Replace('\', '/') }) } finally { $z.Dispose() }
    }

    # A small repository with what the build needs, to try what goes wrong
    function New-FakeRepo([string]$Version = '1.2.3', [switch]$NoVersion) {
        $r = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        foreach ($p in 'Hyper Launchpad.exe', 'Hyper Launchpad.bat', 'README.md', 'src\HyperLaunchpad.ps1', 'src\HyperLaunchpad.Core.ps1',
                       'src\HyperLaunchpad.Platform.ps1', 'src\HyperLaunchpad.UiLogic.ps1', 'src\ui\Ui.Base.ps1', 'src\assets\icon.ico',
                       'src\tools\Install-HyperLaunchpad.ps1', 'src\tools\Uninstall-HyperLaunchpad.ps1', 'src\guest\Helper.ps1', 'src\guest\Helper.bat') {
            $full = Join-Path $r $p
            New-Item -ItemType Directory (Split-Path -Parent $full) -Force | Out-Null
            Set-Content $full $p
        }
        if (-not $NoVersion) { Set-Content (Join-Path $r 'VERSION') $Version }
        $r
    }

    Mock Write-Host { }
}

Describe 'Build-Release (this repository)' {
    BeforeAll {
        $out = Join-Path $TestDrive 'dist'
        & $build -OutDir $out -Tag "v$version" | Out-Null
        $app = Get-ZipEntries (Join-Path $out 'hyper-launchpad.zip')
        $helper = Get-ZipEntries (Join-Path $out 'hyper-launchpad-helper.zip')
    }
    It 'makes the two zips and the sums' {
        foreach ($n in 'hyper-launchpad.zip', 'hyper-launchpad-helper.zip', 'SHA256SUMS.txt') { Test-Path (Join-Path $out $n) | Should -BeTrue }
    }
    It 'puts everything the installer copies in the app zip' {
        foreach ($p in 'Hyper Launchpad.exe', 'Hyper Launchpad.bat', 'README.md', 'VERSION', 'src/HyperLaunchpad.ps1', 'src/HyperLaunchpad.Core.ps1',
                       'src/HyperLaunchpad.Platform.ps1', 'src/HyperLaunchpad.UiLogic.ps1', 'src/ui/Ui.Base.ps1', 'src/ui/Ui.MainWindow.ps1',
                       'src/assets/icon.ico', 'src/tools/Install-HyperLaunchpad.ps1', 'src/tools/Uninstall-HyperLaunchpad.ps1') {
            $app | Should -Contain $p
        }
    }
    It 'leaves the tests, dev tools and the guest files out of the app zip' {
        @($app | Where-Object { $_ -like 'src/tests/*' -or $_ -like 'src/guest/*' -or $_ -like 'src/launcher/*' -or $_ -like '.git*' }).Count | Should -Be 0
        $app | Should -Not -Contain 'src/tools/Build-Release.ps1'
        $app | Should -Not -Contain 'config.json'
    }
    It 'puts the guest files at the top of the helper zip, with VERSION' {
        $helper | Should -Contain 'VERSION'
        foreach ($f in Get-ChildItem (Join-Path $repo 'src\guest') -File) { $helper | Should -Contain $f.Name }
        @($helper | Where-Object { $_ -like '*/*' }).Count | Should -Be 0
    }
    It 'has the helper starter the README install command runs' { $helper | Should -Contain 'Hyper Launchpad Helper.bat' }
    It 'writes the right SHA-256 of each zip' {
        $lines = Get-Content (Join-Path $out 'SHA256SUMS.txt')
        $lines.Count | Should -Be 2
        foreach ($l in $lines) {
            $hash, $name = $l -split '  ', 2
            $hash | Should -Match '^[0-9a-f]{64}$'
            $hash | Should -Be (Get-FileHash (Join-Path $out $name) -Algorithm SHA256).Hash.ToLowerInvariant()
        }
    }
    It 'stamps the VERSION of the repository into both zips' {
        foreach ($z in 'hyper-launchpad.zip', 'hyper-launchpad-helper.zip') {
            $x = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
            Expand-Archive (Join-Path $out $z) $x
            "$(Get-Content (Join-Path $x 'VERSION') -Raw)".Trim() | Should -Be $version
        }
    }
    It 'keeps Windows line endings in the .bat files' {
        $x = Join-Path $TestDrive 'bat'
        Expand-Archive (Join-Path $out 'hyper-launchpad-helper.zip') $x
        [IO.File]::ReadAllText((Join-Path $x 'Hyper Launchpad Helper.bat')) | Should -Match "`r`n"
    }
    It 'replaces the files of an earlier build' {
        Set-Content (Join-Path $out 'hyper-launchpad.zip') 'old'
        & $build -OutDir $out | Out-Null
        (Get-Item (Join-Path $out 'hyper-launchpad.zip')).Length | Should -BeGreaterThan 1000
    }
    It 'builds into dist in the repository by default' {
        $r = New-FakeRepo
        & $build -Root $r | Out-Null
        Test-Path (Join-Path $r 'dist\hyper-launchpad.zip') | Should -BeTrue
    }
}

Describe 'Build-Release (what goes wrong)' {
    It 'refuses a tag that does not match VERSION' {
        $r = New-FakeRepo '1.2.3'
        { & $build -Root $r -OutDir (Join-Path $r 'out') -Tag 'v1.2.4' } | Should -Throw '*does not match VERSION (1.2.3)*'
        Test-Path (Join-Path $r 'out') | Should -BeFalse
    }
    It 'refuses a tag without the v' {
        $r = New-FakeRepo '1.2.3'
        { & $build -Root $r -OutDir (Join-Path $r 'out') -Tag '1.2.3' } | Should -Throw '*does not match*'
    }
    It 'builds without a tag, and with the matching one' {
        $r = New-FakeRepo '1.2.3'
        & $build -Root $r -OutDir (Join-Path $r 'a') | Out-Null
        & $build -Root $r -OutDir (Join-Path $r 'b') -Tag 'v1.2.3' | Out-Null
        Get-ZipEntries (Join-Path $r 'b\hyper-launchpad-helper.zip') | Should -Be @('Helper.bat', 'Helper.ps1', 'VERSION')
    }
    It 'refuses a repository without VERSION' {
        $r = New-FakeRepo -NoVersion
        { & $build -Root $r -OutDir (Join-Path $r 'out') } | Should -Throw '*no VERSION file*'
    }
    It 'refuses a VERSION that is not a version' {
        foreach ($bad in '', 'v1.0.0', '1.0', 'next') {
            $r = New-FakeRepo $bad
            { & $build -Root $r -OutDir (Join-Path $r 'out') } | Should -Throw '*not a version*'
        }
    }
    It 'refuses to build when a file of the app is missing, and leaves no zip' {
        $r = New-FakeRepo
        Remove-Item (Join-Path $r 'src\HyperLaunchpad.Core.ps1')
        { & $build -Root $r -OutDir (Join-Path $r 'out') } | Should -Throw '*HyperLaunchpad.Core.ps1 is missing*'
        Test-Path (Join-Path $r 'out\hyper-launchpad.zip') | Should -BeFalse
    }
    It 'cleans up its staging folders, also after a failure' {
        $before = @(Get-ChildItem ([IO.Path]::GetTempPath()) -Filter 'hvm-release-*' -Directory).Count
        $r = New-FakeRepo
        & $build -Root $r -OutDir (Join-Path $r 'ok') | Out-Null
        Remove-Item (Join-Path $r 'README.md')
        { & $build -Root $r -OutDir (Join-Path $r 'bad') } | Should -Throw
        @(Get-ChildItem ([IO.Path]::GetTempPath()) -Filter 'hvm-release-*' -Directory).Count | Should -Be $before
    }
    It 'property: builds any valid version and stamps it' {
        $rng = New-Object Random 9
        for ($i = 0; $i -lt 5; $i++) {
            $v = '{0}.{1}.{2}' -f $rng.Next(0, 100), $rng.Next(0, 100), $rng.Next(0, 100)
            $r = New-FakeRepo $v
            & $build -Root $r -OutDir (Join-Path $r 'out') -Tag "v$v" | Out-Null
            $x = Join-Path $r 'x'; Expand-Archive (Join-Path $r 'out\hyper-launchpad.zip') $x
            "$(Get-Content (Join-Path $x 'VERSION') -Raw)".Trim() | Should -Be $v
        }
    }
}

Describe 'the release workflow' {
    BeforeAll { $yml = Get-Content (Join-Path $repo '.github\workflows\release.yml') -Raw }
    It 'runs for version tags only' {
        $yml | Should -Match "tags: \['v\*\.\*\.\*'\]"
        $yml | Should -Not -Match '(?m)^\s+branches:'
    }
    It 'checks the tag, runs the tests, then builds and publishes, in that order' {
        $steps = 'Check the tag matches VERSION', 'Run the tests', 'Build the release files', 'Publish the release'
        $at = $steps | ForEach-Object { $yml.IndexOf($_) }
        $at | Should -Not -Contain -1
        ($at | Sort-Object) | Should -Be $at
    }
    It 'uploads the files the README downloads' {
        foreach ($f in 'hyper-launchpad.zip', 'hyper-launchpad-helper.zip', 'SHA256SUMS.txt') { $yml | Should -Match "dist/$([regex]::Escape($f))" }
    }
    It 'reads the tag from the environment, not by pasting it into the script' {
        $yml | Should -Not -Match '\$\{\{\s*github\.ref'
        $yml | Should -Match 'GITHUB_REF_NAME'
    }
    It 'only asks for permission to write the release' {
        $yml | Should -Match '(?m)^permissions:\s*\r?\n\s+contents: write\s*$'
    }
    It 'does not use actions/checkout, which cannot fetch a SHA-256 repository' {
        $yml | Should -Not -Match '(?m)^\s*-?\s*uses:\s*actions/checkout'
    }
    It 'gets the code into a repository with the same object format as this one' {
        $format = (git -C $repo rev-parse --show-object-format).Trim()
        $yml | Should -Match "git init --object-format=$format"
    }
    It 'gets the code before the first step that needs it' {
        $yml.IndexOf('Get the code') | Should -BeGreaterThan -1
        $yml.IndexOf('Get the code') | Should -BeLessThan $yml.IndexOf('Check the tag matches VERSION')
    }
    It 'fetches only the tag being released, and stops when git fails' {
        $yml | Should -Match 'fetch --depth 1 origin "refs/tags/\$\(\$env:GITHUB_REF_NAME\)'
        ([regex]::Matches($yml, 'if \(\$LASTEXITCODE\) \{ throw')).Count | Should -BeGreaterOrEqual 2
    }
    It 'sends the token in a header, never in the remote URL' {
        $yml | Should -Match 'http\.extraheader="AUTHORIZATION: basic \$auth"'
        $yml | Should -Not -Match 'https://[^"\s]*@github\.com'
        $yml | Should -Not -Match 'x-access-token:\$\{\{'
    }
    It 'tells gh which repository to publish to' { $yml | Should -Match 'GH_REPO: \$\{\{ github\.repository \}\}' }
}

Describe 'the README install commands' {
    BeforeAll { $readme = Get-Content (Join-Path $repo 'README.md') -Raw }
    It 'download the release files, not the branch or a clone' {
        $readme | Should -Match 'releases/latest/download/hyper-launchpad\.zip'
        $readme | Should -Match 'releases/latest/download/hyper-launchpad-helper\.zip'
        $readme | Should -Not -Match 'git clone'
        $readme | Should -Not -Match 'archive/refs/heads'
    }
    It 'install the app with the protected installer' { $readme | Should -Match 'src\\tools\\Install-HyperLaunchpad\.ps1' }
}
