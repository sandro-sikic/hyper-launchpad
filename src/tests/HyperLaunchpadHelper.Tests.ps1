# Tests for what the Hyper Launchpad Helper window uses from Enable-ParsecHeadless.ps1: the latest release, Parsec itself,
# signatures, versions and the status.
BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'guest' 'Enable-ParsecHeadless.ps1')

    function New-Release([string]$Tag = 'v0.46.0', $Assets) {
        if ($null -eq $Assets) {
            $Assets = @(
                [pscustomobject]@{ name = 'ParsecVDisplay-v0.46-setup.exe'; browser_download_url = "https://github.com/nomi-san/parsec-vdd/releases/download/$Tag/ParsecVDisplay-v0.46-setup.exe"; digest = $null },
                [pscustomobject]@{ name = 'ParsecVDisplay-v0.46-portable.zip'; browser_download_url = "https://github.com/nomi-san/parsec-vdd/releases/download/$Tag/ParsecVDisplay-v0.46-portable.zip"; digest = ('sha256:' + ('ab' * 32)) })
        }
        [pscustomobject]@{ tag_name = $Tag; assets = $Assets }
    }

    function New-Sig([string]$Status, [string]$Subject) {
        [pscustomobject]@{ Status = $Status; SignerCertificate = $(if ($Subject) { [pscustomobject]@{ Subject = $Subject } }) }
    }

    function New-Status([hashtable]$Over = @{}) {
        $s = [ordered]@{ VddVersion = [version]'0.45.1'; Driver = $true; Parsec = 'C:\Program Files\Parsec\parsecd.exe'; Task = $true; AutoSignIn = $true; User = 'PC\me'; Headless = $true }
        foreach ($k in $Over.Keys) { $s[$k] = $Over[$k] }
        [pscustomobject]$s
    }
}

Describe 'ConvertTo-PhVersion' {
    It 'reads a dotted version' { ConvertTo-PhVersion '0.45.1' | Should -Be ([version]'0.45.1') }
    It 'drops a leading v or V' {
        ConvertTo-PhVersion 'v0.46' | Should -Be ([version]'0.46')
        ConvertTo-PhVersion 'V1.2.3.4' | Should -Be ([version]'1.2.3.4')
    }
    It 'reads a single number as N.0' { ConvertTo-PhVersion '3' | Should -Be ([version]'3.0') }
    It 'ignores spaces and a new line (as in the .version file)' { ConvertTo-PhVersion "  0.45.1`r`n" | Should -Be ([version]'0.45.1') }
    It 'returns nothing for text that is not a version' {
        foreach ($bad in '', $null, 'latest', '1.x', 'v', '1..2', '-1.0') { ConvertTo-PhVersion $bad | Should -BeNullOrEmpty }
    }
    It 'property: compares like the numbers it is made of' {
        $rng = New-Object Random 11
        for ($i = 0; $i -lt 200; $i++) {
            $a = @($rng.Next(0, 50), $rng.Next(0, 50), $rng.Next(0, 50)); $b = @($rng.Next(0, 50), $rng.Next(0, 50), $rng.Next(0, 50))
            $va = ConvertTo-PhVersion ('v' + ($a -join '.')); $vb = ConvertTo-PhVersion ($b -join '.')
            $expected = [Math]::Sign(($a[0] * 10000 + $a[1] * 100 + $a[2]) - ($b[0] * 10000 + $b[1] * 100 + $b[2]))
            [Math]::Sign($va.CompareTo($vb)) | Should -Be $expected
            "$va" | Should -Be ($a -join '.')
        }
    }
}

Describe 'Get-PhInstalledVersion' {
    BeforeEach {
        $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory $dir | Out-Null
    }
    It 'reads the version file next to the app' {
        Set-Content (Join-Path $dir 'ParsecVDisplay.exe') 'app'; Set-Content (Join-Path $dir '.version') '0.45.1'
        Get-PhInstalledVersion $dir | Should -Be ([version]'0.45.1')
    }
    It 'uses the app name of the given dependency' {
        Set-Content (Join-Path $dir 'Other.exe') 'app'; Set-Content (Join-Path $dir '.version') '2'
        Get-PhInstalledVersion $dir ([pscustomobject]@{ AppExe = 'Other.exe' }) | Should -Be ([version]'2.0')
    }
    It 'returns nothing without the app' {
        Set-Content (Join-Path $dir '.version') '0.45.1'
        Get-PhInstalledVersion $dir | Should -BeNullOrEmpty
    }
    It 'returns nothing without the version file' {
        Set-Content (Join-Path $dir 'ParsecVDisplay.exe') 'app'
        Get-PhInstalledVersion $dir | Should -BeNullOrEmpty
    }
    It 'returns nothing for a broken version file' {
        Set-Content (Join-Path $dir 'ParsecVDisplay.exe') 'app'; Set-Content (Join-Path $dir '.version') 'garbage'
        Get-PhInstalledVersion $dir | Should -BeNullOrEmpty
    }
    It 'returns nothing for a folder that does not exist' { Get-PhInstalledVersion (Join-Path $TestDrive 'none') | Should -BeNullOrEmpty }
}

Describe 'Get-PhSubjectOrganization' {
    It 'reads a quoted organization with a comma' {
        Get-PhSubjectOrganization 'CN="Parsec Cloud, Inc.", O="Parsec Cloud, Inc.", L=New York, C=US' | Should -Be 'Parsec Cloud, Inc.'
    }
    It 'reads a plain organization' { Get-PhSubjectOrganization 'CN=Unity Technologies SF, O=Unity Technologies SF, L=San Francisco' | Should -Be 'Unity Technologies SF' }
    It 'reads it when it comes first or last' {
        Get-PhSubjectOrganization 'O=First, CN=x' | Should -Be 'First'
        Get-PhSubjectOrganization 'CN=x, O=Last' | Should -Be 'Last'
    }
    It 'does not take OU= for O=' { Get-PhSubjectOrganization 'CN=x, OU=Parsec Cloud, Inc.' | Should -BeNullOrEmpty }
    It 'unescapes doubled quotes' { Get-PhSubjectOrganization 'O="A ""B"" C", C=US' | Should -Be 'A "B" C' }
    It 'returns nothing without an organization' {
        Get-PhSubjectOrganization 'CN=x, C=US' | Should -BeNullOrEmpty
        Get-PhSubjectOrganization '' | Should -BeNullOrEmpty
        Get-PhSubjectOrganization $null | Should -BeNullOrEmpty
    }
    It 'does not let a look-alike CN pass as the organization' {
        Get-PhSubjectOrganization 'CN=O=Parsec Cloud, O=Evil Corp' | Should -Be 'Evil Corp'
    }
    It 'property: finds any organization name among other fields' {
        $rng = New-Object Random 5
        $chars = 'abcdefghijklmnopqrstuvwxyz ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.,-&'
        for ($i = 0; $i -lt 200; $i++) {
            $org = ('X' + (-join (1..($rng.Next(1, 25)) | ForEach-Object { $chars[$rng.Next($chars.Length)] }))).Trim()
            $quoted = '"' + $org.Replace('"', '""') + '"'
            Get-PhSubjectOrganization "CN=Name, O=$quoted, L=Town, C=US" | Should -Be $org
        }
    }
}

Describe 'Test-PhParsecSignature' {
    BeforeAll {
        $file = Join-Path $TestDrive 'setup.exe'; Set-Content $file 'x'
    }
    It 'accepts a valid Parsec Cloud signature (the driver setup)' {
        Mock Get-AuthenticodeSignature { New-Sig 'Valid' 'CN="Parsec Cloud, Inc.", O="Parsec Cloud, Inc.", C=US' }
        Test-PhParsecSignature $file | Should -BeTrue
    }
    It 'accepts a valid Unity signature (the Parsec installer)' {
        Mock Get-AuthenticodeSignature { New-Sig 'Valid' 'CN=Unity Technologies SF, O=Unity Technologies SF, C=US' }
        Test-PhParsecSignature $file | Should -BeTrue
    }
    It 'refuses a valid signature of another publisher' {
        Mock Get-AuthenticodeSignature { New-Sig 'Valid' 'CN=Microsoft Windows, O=Microsoft Corporation, C=US' }
        Test-PhParsecSignature $file | Should -BeFalse
    }
    It 'refuses a Parsec signature that is not valid' {
        foreach ($script:st in 'HashMismatch', 'NotTrusted', 'UnknownError') {
            Mock Get-AuthenticodeSignature { New-Sig $script:st 'O="Parsec Cloud, Inc."' }
            Test-PhParsecSignature $file | Should -BeFalse
        }
    }
    It 'refuses an unsigned file' {
        Mock Get-AuthenticodeSignature { New-Sig 'NotSigned' $null }
        Test-PhParsecSignature $file | Should -BeFalse
    }
    It 'refuses a publisher that only contains the name' {
        Mock Get-AuthenticodeSignature { New-Sig 'Valid' 'CN=x, O=Not Parsec Cloud, Inc. Really' }
        Test-PhParsecSignature $file | Should -BeFalse
    }
    It 'refuses a missing file or a folder without checking a signature' {
        Mock Get-AuthenticodeSignature { New-Sig 'Valid' 'O="Parsec Cloud, Inc."' }
        Test-PhParsecSignature (Join-Path $TestDrive 'none.exe') | Should -BeFalse
        Test-PhParsecSignature $TestDrive | Should -BeFalse
        Should -Invoke Get-AuthenticodeSignature -Times 0
    }
    It 'refuses a real unsigned file and a real file signed by someone else' {
        Test-PhParsecSignature $file | Should -BeFalse
        Test-PhParsecSignature (Join-Path $env:windir 'System32\reg.exe') | Should -BeFalse
    }
}

Describe 'Get-PhLatestDependency' {
    It 'builds a dependency from the latest release' {
        Mock Invoke-RestMethod { New-Release }
        $d = Get-PhLatestDependency
        $d.Version | Should -Be '0.46.0'
        $d.Url | Should -Be 'https://github.com/nomi-san/parsec-vdd/releases/download/v0.46.0/ParsecVDisplay-v0.46-portable.zip'
        $d.FileName | Should -Be 'ParsecVDisplay-v0.46-portable.zip'
        $d.Sha256 | Should -Be ('AB' * 32)
        $d.DriverSetup | Should -BeNullOrEmpty
        $d.AppExe | Should -Be 'ParsecVDisplay.exe'
    }
    It 'asks the GitHub API for the latest release' {
        Mock Invoke-RestMethod { New-Release }
        Get-PhLatestDependency | Out-Null
        Should -Invoke Invoke-RestMethod -ParameterFilter { $Uri -eq 'https://api.github.com/repos/nomi-san/parsec-vdd/releases/latest' -and $Headers['User-Agent'] }
    }
    It 'has no SHA-256 when GitHub publishes none or a malformed one' {
        foreach ($digest in $null, '', 'md5:abc', 'sha256:xyz') {
            $script:assets = @([pscustomobject]@{ name = 'a-portable.zip'; browser_download_url = 'https://github.com/nomi-san/parsec-vdd/releases/download/v1/a-portable.zip'; digest = $digest })
            Mock Invoke-RestMethod { New-Release 'v1' $script:assets }
            (Get-PhLatestDependency).Sha256 | Should -BeNullOrEmpty
        }
    }
    It 'fails when the release has no portable zip' {
        Mock Invoke-RestMethod { New-Release 'v1' @([pscustomobject]@{ name = 'setup.exe'; browser_download_url = 'https://github.com/nomi-san/parsec-vdd/releases/download/v1/setup.exe' }) }
        { Get-PhLatestDependency } | Should -Throw '*no portable zip*'
    }
    It 'fails when the release has no files at all' {
        Mock Invoke-RestMethod { [pscustomobject]@{ tag_name = 'v1'; assets = @() } }
        { Get-PhLatestDependency } | Should -Throw '*no portable zip*'
    }
    It 'refuses a download outside the repository releases' {
        foreach ($url in 'https://evil.example/x-portable.zip', 'http://github.com/nomi-san/parsec-vdd/releases/download/v1/x-portable.zip', 'https://github.com/someone/parsec-vdd/releases/download/v1/x-portable.zip') {
            $script:assets = @([pscustomobject]@{ name = 'x-portable.zip'; browser_download_url = $url })
            Mock Invoke-RestMethod { New-Release 'v1' $script:assets }
            { Get-PhLatestDependency } | Should -Throw '*somewhere unexpected*'
        }
    }
    It 'refuses a tag that is not a version' {
        Mock Invoke-RestMethod { New-Release 'nightly' }
        { Get-PhLatestDependency } | Should -Throw '*not a version*'
    }
    It 'passes a network error on' {
        Mock Invoke-RestMethod { throw 'rate limited' }
        { Get-PhLatestDependency } | Should -Throw '*rate limited*'
    }
}

Describe 'Find-PhDriverSetup' {
    BeforeEach {
        $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory $dir | Out-Null
    }
    It 'uses the name the dependency gives' { Find-PhDriverSetup $dir ([pscustomobject]@{ DriverSetup = 'x.exe' }) | Should -Be (Join-Path $dir 'x.exe') }
    It 'finds the only driver setup' {
        Set-Content (Join-Path $dir 'parsec-vdd-0.45.0.0.exe') 'd'
        Find-PhDriverSetup $dir ([pscustomobject]@{ DriverSetup = $null }) | Should -Be (Join-Path $dir 'parsec-vdd-0.45.0.0.exe')
    }
    It 'picks the newest of several by version, not by name' {
        foreach ($v in '0.9.0.0', '0.45.0.0', '0.10.0.0') { Set-Content (Join-Path $dir "parsec-vdd-$v.exe") 'd' }
        Find-PhDriverSetup $dir ([pscustomobject]@{ DriverSetup = '' }) | Should -Be (Join-Path $dir 'parsec-vdd-0.45.0.0.exe')
    }
    It 'ignores other programs' {
        Set-Content (Join-Path $dir 'ParsecVDisplay.exe') 'a'
        Find-PhDriverSetup $dir ([pscustomobject]@{}) | Should -Be (Join-Path $dir 'parsec-vdd-*.exe')
    }
    It 'returns a path that does not exist when there is none' {
        $p = Find-PhDriverSetup (Join-Path $TestDrive 'none') ([pscustomobject]@{})
        Test-Path -LiteralPath $p | Should -BeFalse
    }
}

Describe 'Get-PhParsecClient' {
    BeforeAll { $c = Get-PhParsecClient }
    It 'is the official Parsec download over HTTPS' { $c.Url | Should -Be 'https://builds.parsec.app/package/parsec-windows.exe' }
    It 'saves it under its own name' { $c.FileName | Should -Be 'parsec-windows.exe' }
    It 'is called Parsec' { $c.Name | Should -Be 'Parsec' }
    It 'downloads the file it names' { $c.Url | Should -BeLike "*/$($c.FileName)" }
    It 'returns a new object each time' { $a = Get-PhParsecClient; $a.Url = 'x'; (Get-PhParsecClient).Url | Should -Not -Be 'x' }
}

Describe 'Get-PhParsecClientPath' {
    BeforeEach {
        $saved = $env:ProgramFiles, $env:APPDATA
        $env:ProgramFiles = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $env:APPDATA = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    }
    AfterEach { $env:ProgramFiles, $env:APPDATA = $saved }
    It 'finds an install for all users' {
        New-Item -ItemType Directory "$env:ProgramFiles\Parsec" -Force | Out-Null; Set-Content "$env:ProgramFiles\Parsec\parsecd.exe" 'p'
        Get-PhParsecClientPath | Should -Be "$env:ProgramFiles\Parsec\parsecd.exe"
    }
    It 'finds an install for this user' {
        New-Item -ItemType Directory "$env:APPDATA\Parsec" -Force | Out-Null; Set-Content "$env:APPDATA\Parsec\parsecd.exe" 'p'
        Get-PhParsecClientPath | Should -Be "$env:APPDATA\Parsec\parsecd.exe"
    }
    It 'prefers the install for all users' {
        foreach ($d in "$env:ProgramFiles\Parsec", "$env:APPDATA\Parsec") { New-Item -ItemType Directory $d -Force | Out-Null; Set-Content "$d\parsecd.exe" 'p' }
        Get-PhParsecClientPath | Should -Be "$env:ProgramFiles\Parsec\parsecd.exe"
    }
    It 'returns nothing when Parsec is not installed' { Get-PhParsecClientPath | Should -BeNullOrEmpty }
    It 'returns nothing for a Parsec folder without parsecd.exe' {
        New-Item -ItemType Directory "$env:ProgramFiles\Parsec" -Force | Out-Null
        Get-PhParsecClientPath | Should -BeNullOrEmpty
    }
}

Describe 'Install-PhParsecClient' {
    BeforeEach {
        Mock Invoke-WebRequest { Set-Content -LiteralPath $OutFile -Value 'installer' }
        Mock Test-PhParsecSignature { $true }
        Mock Start-Process { [pscustomobject]@{ ExitCode = 0 } }
        Mock Write-Host { }
        $client = [pscustomobject]@{ Name = 'Parsec'; Url = 'https://example.invalid/p.exe'; FileName = 'p.exe' }
    }
    It 'downloads the official installer and runs it, waiting for it' {
        Install-PhParsecClient
        Should -Invoke Invoke-WebRequest -ParameterFilter { $Uri -eq 'https://builds.parsec.app/package/parsec-windows.exe' -and $OutFile -like '*parsec-windows.exe' }
        Should -Invoke Start-Process -Times 1 -ParameterFilter { $FilePath -like '*parsec-windows.exe' -and $Wait }
    }
    It 'checks the signature of the file it downloaded' {
        Install-PhParsecClient $client
        Should -Invoke Test-PhParsecSignature -ParameterFilter { $Path -like '*p.exe' }
    }
    It 'does not run an installer that is not signed by Parsec' {
        Mock Test-PhParsecSignature { $false }
        { Install-PhParsecClient $client } | Should -Throw '*not validly signed by Parsec*'
        Should -Invoke Start-Process -Times 0
    }
    It 'reports an installer that fails or is cancelled' {
        Mock Start-Process { [pscustomobject]@{ ExitCode = 1223 } }
        { Install-PhParsecClient $client } | Should -Throw '*exit code 1223*'
    }
    It 'passes a download error on' {
        Mock Invoke-WebRequest { throw 'offline' }
        { Install-PhParsecClient $client } | Should -Throw '*offline*'
        Should -Invoke Start-Process -Times 0
    }
    It 'removes the downloaded installer afterwards, also after a failure' {
        $before = @(Get-ChildItem ([IO.Path]::GetTempPath()) -Filter 'parsec-client-*' -Directory).Count
        Install-PhParsecClient $client
        Mock Test-PhParsecSignature { $false }
        { Install-PhParsecClient $client } | Should -Throw
        @(Get-ChildItem ([IO.Path]::GetTempPath()) -Filter 'parsec-client-*' -Directory).Count | Should -Be $before
    }
}

Describe 'Get-PhStatus' {
    BeforeEach {
        $script:PhWinlogonKey = 'TestRegistry:\Winlogon'
        New-Item -Path $script:PhWinlogonKey -Force | Out-Null
        Mock Get-PhInstalledVersion { [version]'0.45.1' }
        Mock Test-PhDriverInstalled { $true }
        Mock Get-PhParsecClientPath { 'C:\Program Files\Parsec\parsecd.exe' }
        Mock Get-ScheduledTask { [pscustomobject]@{ TaskName = $TaskName } }
        Mock Get-PhHyperVVideo { [pscustomobject]@{ ConfigManagerErrorCode = 22 } }
        Mock Get-PhVirtualDisplay { [pscustomobject]@{ Device = '\\.\DISPLAY2'; Width = 2560; Height = 1440; Hz = 60 } }
        Mock Get-PhSavedResolution { '2560x1440@60' }
    }
    It 'reports the mode of the virtual display and the saved resolution' {
        $s = Get-PhStatus
        $s.Display | Should -Be '2560x1440@60'
        $s.Resolution | Should -Be '2560x1440@60'
    }
    It 'reports no virtual display when there is none or it cannot be read' {
        Mock Get-PhVirtualDisplay { }
        (Get-PhStatus).Display | Should -BeNullOrEmpty
        Mock Get-PhVirtualDisplay { throw 'no access' }
        (Get-PhStatus).Display | Should -BeNullOrEmpty
    }
    It 'reports the state of the Hyper-V Video adapter' {
        (Get-PhStatus).HyperVVideo | Should -Be 'Off'
        Mock Get-PhHyperVVideo { [pscustomobject]@{ ConfigManagerErrorCode = 0 } }
        (Get-PhStatus).HyperVVideo | Should -Be 'On'
        Mock Get-PhHyperVVideo { }
        (Get-PhStatus).HyperVVideo | Should -BeNullOrEmpty
    }
    It 'is headless when the task is there and auto sign-in is on' {
        New-ItemProperty $script:PhWinlogonKey -Name AutoAdminLogon -Value '1' | Out-Null
        New-ItemProperty $script:PhWinlogonKey -Name DefaultUserName -Value 'me' | Out-Null
        New-ItemProperty $script:PhWinlogonKey -Name DefaultDomainName -Value 'PC' | Out-Null
        $s = Get-PhStatus 'C:\x' 'T'
        $s.Headless | Should -BeTrue; $s.User | Should -Be 'PC\me'
        $s.VddVersion | Should -Be ([version]'0.45.1'); $s.Driver | Should -BeTrue; $s.Parsec | Should -BeLike '*parsecd.exe'
        Should -Invoke Get-ScheduledTask -ParameterFilter { $TaskName -eq 'T' }
        Should -Invoke Get-PhInstalledVersion -ParameterFilter { $InstallDir -eq 'C:\x' }
    }
    It 'is not headless without the task' {
        Mock Get-ScheduledTask { }
        New-ItemProperty $script:PhWinlogonKey -Name AutoAdminLogon -Value '1' | Out-Null
        $s = Get-PhStatus
        $s.Headless | Should -BeFalse; $s.Task | Should -BeFalse; $s.AutoSignIn | Should -BeTrue
    }
    It 'is not headless when auto sign-in is off, and names no user' {
        New-ItemProperty $script:PhWinlogonKey -Name AutoAdminLogon -Value '0' | Out-Null
        New-ItemProperty $script:PhWinlogonKey -Name DefaultUserName -Value 'me' | Out-Null
        $s = Get-PhStatus
        $s.Headless | Should -BeFalse; $s.AutoSignIn | Should -BeFalse; $s.User | Should -BeNullOrEmpty
    }
    It 'shows a user without a domain' {
        New-ItemProperty $script:PhWinlogonKey -Name AutoAdminLogon -Value '1' | Out-Null
        New-ItemProperty $script:PhWinlogonKey -Name DefaultUserName -Value 'me' | Out-Null
        (Get-PhStatus).User | Should -Be 'me'
    }
    It 'uses the default folder and task name' {
        Get-PhStatus | Out-Null
        Should -Invoke Get-ScheduledTask -ParameterFilter { $TaskName -eq 'Parsec VDD (headless)' }
        Should -Invoke Get-PhInstalledVersion -ParameterFilter { $InstallDir -eq (Join-Path $env:ProgramFiles 'ParsecVDisplay') }
    }
    It 'works when nothing is set up and the Winlogon key cannot be read' {
        $script:PhWinlogonKey = 'TestRegistry:\Missing'
        Mock Get-ScheduledTask { }
        Mock Get-PhInstalledVersion { $null }
        Mock Test-PhDriverInstalled { $false }
        Mock Get-PhParsecClientPath { $null }
        $s = Get-PhStatus
        $s.Headless | Should -BeFalse; $s.VddVersion | Should -BeNullOrEmpty; $s.Driver | Should -BeFalse; $s.Parsec | Should -BeNullOrEmpty
    }
}

Describe 'Format-PhStatus' {
    It 'describes everything set up' {
        $t = Format-PhStatus (New-Status)
        $t.Vdd | Should -Be 'Version 0.45.1 installed, driver ready'
        $t.Parsec | Should -Be 'Installed'
        $t.Headless | Should -Be 'On: signs in PC\me and keeps the app running'
    }
    It 'describes nothing set up' {
        $t = Format-PhStatus (New-Status @{ VddVersion = $null; Driver = $false; Parsec = $null; Task = $false; AutoSignIn = $false; User = $null; Headless = $false })
        $t.Vdd | Should -Be 'App not installed, no driver'
        $t.Parsec | Should -Be 'Not installed'
        $t.Headless | Should -Be 'Off'
    }
    It 'tells the app and the driver apart' {
        (Format-PhStatus (New-Status @{ Driver = $false })).Vdd | Should -Be 'Version 0.45.1 installed, no driver'
        (Format-PhStatus (New-Status @{ VddVersion = $null })).Vdd | Should -Be 'App not installed, driver ready'
    }
    It 'says what is missing when headless mode is only partly there' {
        (Format-PhStatus (New-Status @{ Task = $false; Headless = $false })).Headless | Should -BeLike 'Off (auto sign-in is on, but the task is missing)'
        (Format-PhStatus (New-Status @{ AutoSignIn = $false; Headless = $false })).Headless | Should -BeLike 'Off (the task is there, but auto sign-in is off)'
    }
    It 'describes the virtual display and the Hyper-V Video adapter' {
        (Format-PhStatus (New-Status @{ Display = '2560x1440@60'; HyperVVideo = 'Off' })).Display | Should -Be 'Virtual display 2560x1440@60, Hyper-V Video off'
        (Format-PhStatus (New-Status @{ Display = $null; HyperVVideo = 'On' })).Display | Should -Be 'No virtual display, Hyper-V Video on'
    }
    It 'leaves out the Hyper-V Video adapter when there is none' {
        (Format-PhStatus (New-Status @{ Display = '1920x1080@60'; HyperVVideo = $null })).Display | Should -Be 'Virtual display 1920x1080@60'
        (Format-PhStatus (New-Status)).Display | Should -Be 'No virtual display'
    }
    It 'shows both a virtual display and an adapter that is on' {
        (Format-PhStatus (New-Status @{ Display = '3840x2160@144'; HyperVVideo = 'On' })).Display | Should -Be 'Virtual display 3840x2160@144, Hyper-V Video on'
    }
    It 'treats an unknown adapter state as no adapter' {
        (Format-PhStatus (New-Status @{ HyperVVideo = 'Weird' })).Display | Should -Be 'No virtual display'
    }
    It 'names no user when it is not known' { (Format-PhStatus (New-Status @{ User = $null })).Headless | Should -Be 'On: signs in the saved user and keeps the app running' }
    It 'starts with On only when headless mode is on (the window sets the switch from it)' {
        $rng = New-Object Random 3
        for ($i = 0; $i -lt 100; $i++) {
            $task = $rng.Next(2) -eq 1; $auto = $rng.Next(2) -eq 1
            $t = Format-PhStatus (New-Status @{ Task = $task; AutoSignIn = $auto; Headless = ($task -and $auto) })
            $t.Headless.StartsWith('On') | Should -Be ($task -and $auto)
        }
    }
}

Describe 'the Hyper Launchpad Helper window' {
    BeforeAll { $gui = Join-Path $PSScriptRoot '..' 'guest' 'HyperLaunchpadHelper.ps1' }
    It 'is plain ASCII, so Windows PowerShell 5.1 reads it right without a BOM' {
        @([IO.File]::ReadAllBytes($gui) | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }
    It 'has no syntax errors for Windows PowerShell' {
        $errors = $null
        [void][Management.Automation.Language.Parser]::ParseFile($gui, [ref]$null, [ref]$errors)
        $errors.Count | Should -Be 0
    }
    It 'builds its window in Windows PowerShell 5.1 (drawn to a file, nothing is changed)' {
        $png = Join-Path $TestDrive 'helper.png'
        & (Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe') -NoProfile -ExecutionPolicy Bypass -File $gui -Shot $png 2>&1 | Out-Null
        Test-Path -LiteralPath $png | Should -BeTrue
        (Get-Item -LiteralPath $png).Length | Should -BeGreaterThan 1000
    }
}
