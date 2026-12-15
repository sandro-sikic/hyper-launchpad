# Tests for what the Hyper Launchpad Helper window uses from Enable-ParsecHeadless.ps1: Parsec itself, signatures,
# versions and the status.
BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'guest' 'Enable-ParsecHeadless.ps1')

    function New-Sig([string]$Status, [string]$Subject) {
        [pscustomobject]@{ Status = $Status; SignerCertificate = $(if ($Subject) { [pscustomobject]@{ Subject = $Subject } }) }
    }

    function New-Status([hashtable]$Over = @{}) {
        $s = [ordered]@{ Parsec = 'C:\Program Files\Parsec\parsecd.exe'; Version = [version]'1.4.1'; Service = 'Running'; Driver = $true
            Display = [pscustomobject]@{ Width = 1920; Height = 1080; Hz = 60; Primary = $true }; HyperVVideo = 'On'; Legacy = $false
            Speakers = (New-Speakers) }
        foreach ($k in $Over.Keys) { $s[$k] = $Over[$k] }
        [pscustomobject]$s
    }

    # The speakers part of the status: $Cable 'default', 'other' (installed, not the default) or $null
    function New-Speakers([bool]$Driver = $true, [AllowNull()][string]$Cable = 'default', [AllowNull()][string]$Default = 'Speakers (Steam Streaming Speakers)') {
        $c = if ($Cable) { [pscustomobject]@{ Id = 'c'; Name = 'CABLE Input (VB-Audio Virtual Cable)'; IsDefault = ($Cable -eq 'default') } }
        $d = if ($Cable -eq 'default') { $c } elseif ($Default) { [pscustomobject]@{ Id = 'd'; Name = $Default; IsDefault = $true } }
        [pscustomobject]@{ Driver = $Driver; Cable = $c; Default = $d }
    }
}

Describe 'ConvertTo-PhVersion' {
    It 'reads a dotted version' { ConvertTo-PhVersion '1.4.1' | Should -Be ([version]'1.4.1') }
    It 'drops a leading v or V' {
        ConvertTo-PhVersion 'v0.46' | Should -Be ([version]'0.46')
        ConvertTo-PhVersion 'V1.2.3.4' | Should -Be ([version]'1.2.3.4')
    }
    It 'reads a single number as N.0' { ConvertTo-PhVersion '3' | Should -Be ([version]'3.0') }
    It 'ignores spaces and a new line' { ConvertTo-PhVersion "  1.4.1`r`n" | Should -Be ([version]'1.4.1') }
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
    It 'accepts a valid Parsec Cloud signature' {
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
        Mock Get-PhInstall { [pscustomobject]@{ Version = [version]'1.4.1'; Dir = 'C:\x'; Uninstaller = 'C:\x\unins000.exe' } }
        Mock Get-PhServiceState { 'Running' }
        Mock Test-PhDriverInstalled { $true }
        Mock Get-PhParsecClientPath { 'C:\Program Files\Parsec\parsecd.exe' }
        Mock Get-PhVirtualDisplay { [pscustomobject]@{ Device = '\\.\DISPLAY2'; Width = 2560; Height = 1440; Hz = 60; Primary = $true } }
        Mock Get-PhHyperVVideo { [pscustomobject]@{ ConfigManagerErrorCode = 0 } }
        Mock Get-PhLegacyTasks { @() }
        Mock Get-PhSpeakers { [pscustomobject]@{ Driver = $true; Cable = [pscustomobject]@{ Name = 'CABLE Input'; IsDefault = $true }; Default = $null } }
    }
    It 'reports the virtual speakers' {
        $s = Get-PhStatus
        $s.Speakers.Driver | Should -BeTrue
        $s.Speakers.Cable.Name | Should -Be 'CABLE Input'
        Should -Invoke Get-PhSpeakers -Times 1
    }
    It 'reports everything set up' {
        $s = Get-PhStatus
        $s.Parsec | Should -BeLike '*parsecd.exe'; $s.Version | Should -Be ([version]'1.4.1'); $s.Service | Should -Be 'Running'
        $s.Driver | Should -BeTrue; $s.Display.Width | Should -Be 2560; $s.HyperVVideo | Should -Be 'On'; $s.Legacy | Should -BeFalse
    }
    It 'reports nothing set up' {
        Mock Get-PhInstall { }; Mock Get-PhServiceState { }; Mock Test-PhDriverInstalled { $false }; Mock Get-PhParsecClientPath { }
        Mock Get-PhVirtualDisplay { }; Mock Get-PhHyperVVideo { }
        $s = Get-PhStatus
        $s.Version | Should -BeNullOrEmpty; $s.Service | Should -BeNullOrEmpty; $s.Driver | Should -BeFalse
        $s.Display | Should -BeNullOrEmpty; $s.HyperVVideo | Should -BeNullOrEmpty; $s.Parsec | Should -BeNullOrEmpty
    }
    It 'reports no display when it cannot be read' {
        Mock Get-PhVirtualDisplay { throw 'no access' }
        (Get-PhStatus).Display | Should -BeNullOrEmpty
    }
    It 'reports the old setup when its tasks are there' {
        Mock Get-PhLegacyTasks { @('Parsec VDD (headless)') }
        (Get-PhStatus).Legacy | Should -BeTrue
    }
    It 'reports a stopped service and Hyper-V Video that is off' {
        Mock Get-PhServiceState { 'Stopped' }
        Mock Get-PhHyperVVideo { [pscustomobject]@{ ConfigManagerErrorCode = 22 } }
        $s = Get-PhStatus
        $s.Service | Should -Be 'Stopped'; $s.HyperVVideo | Should -Be 'Off'
    }
}

Describe 'Format-PhStatus' {
    It 'describes everything set up' {
        $t = Format-PhStatus (New-Status)
        $t.Parsec | Should -Be 'Installed'
        $t.VirtualDisplay | Should -Be 'On: ParsecVDA - Always Connected 1.4.1 is running'
        $t.Display | Should -Be 'Virtual display 1920x1080@60 (main), Hyper-V Video on'
    }
    It 'describes nothing set up' {
        $t = Format-PhStatus (New-Status @{ Parsec = $null; Version = $null; Service = $null; Driver = $false; Display = $null; HyperVVideo = $null })
        $t.Parsec | Should -Be 'Not installed'
        $t.VirtualDisplay | Should -Be 'Off'
        $t.Display | Should -Be 'No virtual display, no driver'
    }
    It 'says when the service is not running or missing' {
        (Format-PhStatus (New-Status @{ Service = 'Stopped' })).VirtualDisplay | Should -Be 'Off: ParsecVDA - Always Connected is installed, but its service is stopped'
        (Format-PhStatus (New-Status @{ Service = $null })).VirtualDisplay | Should -Be 'Off: ParsecVDA - Always Connected is installed, but its service is missing'
    }
    It 'leaves out a version it does not know' { (Format-PhStatus (New-Status @{ Version = $null })).VirtualDisplay | Should -Be 'On: ParsecVDA - Always Connected is running' }
    It 'mentions the old setup when it is still there' {
        (Format-PhStatus (New-Status @{ Legacy = $true; Service = $null; Version = $null })).VirtualDisplay | Should -Be 'Off (the old auto sign-in setup is still there)'
    }
    It 'says when the virtual display is not the main display' {
        $d = [pscustomobject]@{ Width = 3840; Height = 2160; Hz = 144; Primary = $false }
        (Format-PhStatus (New-Status @{ Display = $d; HyperVVideo = 'Off' })).Display | Should -Be 'Virtual display 3840x2160@144 (not the main display), Hyper-V Video off'
    }
    It 'describes a driver without a display, and no Hyper-V Video' {
        (Format-PhStatus (New-Status @{ Display = $null; HyperVVideo = $null })).Display | Should -Be 'No virtual display, driver ready'
        (Format-PhStatus (New-Status @{ HyperVVideo = 'Weird' })).Display | Should -Be 'Virtual display 1920x1080@60 (main)'
    }
    It 'describes speakers that are the default playback device, with nothing to do' {
        $t = Format-PhStatus (New-Status)
        $t.Speakers | Should -Be 'Installed, the default playback device'
        $t.SpeakersAction | Should -BeNullOrEmpty
    }
    It 'names the default playback device when the cable is not it, and offers to make it the default' {
        $t = Format-PhStatus (New-Status @{ Speakers = (New-Speakers -Cable 'other') })
        $t.Speakers | Should -Be 'Installed, but not the default playback device (that is Speakers (Steam Streaming Speakers))'
        $t.SpeakersAction | Should -Be 'default'
        (Format-PhStatus (New-Status @{ Speakers = (New-Speakers -Cable 'other' -Default $null) })).Speakers | Should -Be 'Installed, but not the default playback device'
    }
    It 'asks for a restart when the driver is there but its device is not' {
        $t = Format-PhStatus (New-Status @{ Speakers = (New-Speakers -Cable $null) })
        $t.Speakers | Should -Be 'Installed: restart the VM, then click Make default'
        $t.SpeakersAction | Should -Be 'default'
    }
    It 'offers to install the speakers when they are not there' {
        foreach ($sp in (New-Speakers -Driver $false -Cable $null), $null) {
            $t = Format-PhStatus (New-Status @{ Speakers = $sp })
            $t.Speakers | Should -Be 'Not installed'
            $t.SpeakersAction | Should -Be 'install'
        }
    }
    It 'property: the speakers action is install, default or nothing, exactly by the state' {
        $rng = New-Object Random 8
        for ($i = 0; $i -lt 100; $i++) {
            $driver = [bool]$rng.Next(2); $cable = @('default', 'other', $null)[$rng.Next(3)]
            $a = (Format-PhStatus (New-Status @{ Speakers = (New-Speakers -Driver $driver -Cable $cable) })).SpeakersAction
            $expected = if ($cable -eq 'default') { $null } elseif ($cable -or $driver) { 'default' } else { 'install' }
            "$a" | Should -Be "$expected"
        }
    }
    It 'property: VirtualDisplay starts with On exactly when the service runs (the window sets the switch from it)' {
        $rng = New-Object Random 3
        $states = @('Running', 'Stopped', 'Paused', 'StartPending', $null)
        for ($i = 0; $i -lt 100; $i++) {
            $state = $states[$rng.Next($states.Count)]
            $t = Format-PhStatus (New-Status @{ Service = $state; Legacy = [bool]$rng.Next(2); Version = $(if ($rng.Next(2)) { [version]'1.4.1' }) })
            $t.VirtualDisplay.StartsWith('On') | Should -Be ($state -eq 'Running')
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
