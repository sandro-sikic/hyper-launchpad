BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'guest' 'Enable-ParsecHeadless.ps1')

    # A fake of the native helper: records the secrets it is given and answers ValidateLogon with $Valid.
    function New-FakeNative([bool]$Valid = $true) {
        $n = [pscustomobject]@{ Secrets = @{}; Valid = $Valid; Checked = $null }
        Add-Member -InputObject $n -MemberType ScriptMethod -Name StoreSecret -Value { param($k, $v) $this.Secrets[$k] = $v }
        Add-Member -InputObject $n -MemberType ScriptMethod -Name ValidateLogon -Value { param($u, $d, $p) $this.Checked = @($u, $d, $p); $this.Valid }
        $n
    }

    function New-Cred([string]$User, [string]$Password = 'pw') {
        New-Object pscredential($User, (ConvertTo-SecureString $Password -AsPlainText -Force))
    }

    # A zip like the release: the app and the driver setup. Returns a dependency that points at it.
    function New-FakeRelease([string]$Dir) {
        $content = Join-Path $Dir 'content'
        New-Item -ItemType Directory -Path $content -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $content 'ParsecVDisplay.exe') -Value 'app'
        Set-Content -LiteralPath (Join-Path $content 'parsec-vdd-0.45.0.0.exe') -Value 'driver'
        $zip = Join-Path $Dir 'release.zip'
        Compress-Archive -Path (Join-Path $content '*') -DestinationPath $zip -Force
        $d = Get-PhDependency
        $d.Url = 'https://example.invalid/release.zip'
        $d.Sha256 = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
        $script:releaseZip = $zip
        $d
    }

    function Get-RegValue([string]$Key, [string]$Name) { (Get-ItemProperty -LiteralPath $Key -ErrorAction SilentlyContinue).$Name }
}

Describe 'Get-PhDependency' {
    BeforeAll { $d = Get-PhDependency }
    It 'pins the version and its download' {
        $d.Version | Should -Be '0.45.1'
        $d.Url | Should -BeLike "https://github.com/nomi-san/parsec-vdd/releases/download/v$($d.Version)/*"
    }
    It 'downloads the file it names' { $d.Url | Should -BeLike "*/$($d.FileName)" }
    It 'has a 64-digit hex SHA-256' { $d.Sha256 | Should -Match '^[0-9A-F]{64}$' }
    It 'names the app and the driver setup inside the zip' {
        $d.AppExe | Should -Be 'ParsecVDisplay.exe'
        $d.DriverSetup | Should -Match '^parsec-vdd-[\d.]+\.exe$'
    }
    It 'uses the driver hardware id and the app settings key' {
        $d.HardwareId | Should -Be 'Root\Parsec\VDA'
        $d.SettingsKey | Should -Be 'SOFTWARE\ParsecVDisplay'
    }
    It 'returns a new object each time, so changing one does not change the pin' {
        $a = Get-PhDependency; $a.Sha256 = 'x'
        (Get-PhDependency).Sha256 | Should -Not -Be 'x'
    }
}

Describe 'Test-PhSha256' {
    BeforeAll {
        $file = Join-Path $TestDrive 'f.bin'
        Set-Content -LiteralPath $file -Value 'hello' -NoNewline
        $hash = (Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash
    }
    It 'accepts the right hash' { Test-PhSha256 $file $hash | Should -BeTrue }
    It 'ignores case and spaces around the hash' { Test-PhSha256 $file "  $($hash.ToLowerInvariant()) " | Should -BeTrue }
    It 'refuses another hash' { Test-PhSha256 $file ('0' * 64) | Should -BeFalse }
    It 'refuses an empty or missing hash' {
        Test-PhSha256 $file '' | Should -BeFalse
        Test-PhSha256 $file $null | Should -BeFalse
    }
    It 'refuses a missing file' { Test-PhSha256 (Join-Path $TestDrive 'none.bin') $hash | Should -BeFalse }
    It 'refuses a folder' { Test-PhSha256 $TestDrive $hash | Should -BeFalse }
    It 'property: matches its own hash and no other, for random contents' {
        $rng = New-Object Random 4242
        for ($i = 0; $i -lt 50; $i++) {
            $bytes = New-Object byte[] ($rng.Next(0, 300)); $rng.NextBytes($bytes)
            $p = Join-Path $TestDrive "r$i.bin"; [IO.File]::WriteAllBytes($p, $bytes)
            $h = (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash
            Test-PhSha256 $p $h | Should -BeTrue
            $flipped = ($h.Substring(0, 63) + $(if ($h[63] -eq 'A') { 'B' } else { 'A' }))
            Test-PhSha256 $p $flipped | Should -BeFalse
        }
    }
}

Describe 'Test-PhAdmin' {
    It 'returns a boolean' { Test-PhAdmin | Should -BeOfType [bool] }
    It 'agrees with the Administrators role of the current token' {
        $p = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
        Test-PhAdmin | Should -Be $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    }
    It 'gives the same answer every time' { Test-PhAdmin | Should -Be (Test-PhAdmin) }
    It 'returns a single value' { @(Test-PhAdmin).Count | Should -Be 1 }
    It 'does not throw' { { Test-PhAdmin } | Should -Not -Throw }
}

Describe 'Get-PhNative' {
    BeforeAll { $n = Get-PhNative }
    It 'compiles the helper type' { 'ParsecHeadless.Native' -as [type] | Should -Not -BeNullOrEmpty }
    It 'returns an object with StoreSecret and ValidateLogon' {
        $n.GetType().FullName | Should -Be 'ParsecHeadless.Native'
        ($n | Get-Member -Name StoreSecret, ValidateLogon).Count | Should -Be 2
    }
    It 'reuses the type when called again' { (Get-PhNative).GetType() | Should -Be $n.GetType() }
    It 'refuses a wrong password' { $n.ValidateLogon('no-such-user-' + [guid]::NewGuid().ToString('N').Substring(0, 8), '.', 'x') | Should -BeFalse }
    It 'refuses an unknown domain' { $n.ValidateLogon('someone', 'NO-SUCH-DOMAIN-XYZ', 'x') | Should -BeFalse }
    It 'stores and deletes a secret as administrator, and is refused otherwise' {
        $name = 'ParsecHeadlessTest'
        if (Test-PhAdmin) {
            { $n.StoreSecret($name, 'secret'); $n.StoreSecret($name, $null) } | Should -Not -Throw
        } else {
            { $n.StoreSecret($name, 'secret') } | Should -Throw
        }
    }
    It 'deleting a secret that is not there is not an error (as administrator)' {
        if (Test-PhAdmin) { { $n.StoreSecret('ParsecHeadlessMissing' + [guid]::NewGuid().ToString('N'), $null) } | Should -Not -Throw }
        else { { $n.StoreSecret('ParsecHeadlessMissing', $null) } | Should -Throw }
    }
}

Describe 'Split-PhUserName' {
    It 'makes a bare name an account of this computer' {
        $a = Split-PhUserName 'alice' 'PC1'
        $a.Domain | Should -Be 'PC1'; $a.User | Should -Be 'alice'
    }
    It 'reads .\user as this computer' { (Split-PhUserName '.\me' 'PC1').Domain | Should -Be 'PC1' }
    It 'keeps DOMAIN\user' {
        $a = Split-PhUserName 'CORP\me' 'PC1'
        $a.Domain | Should -Be 'CORP'; $a.User | Should -Be 'me'
    }
    It 'makes an e-mail a Microsoft account' {
        $a = Split-PhUserName 'me@outlook.com' 'PC1'
        $a.Domain | Should -Be 'MicrosoftAccount'; $a.User | Should -Be 'me@outlook.com'
    }
    It 'trims spaces' { (Split-PhUserName '  me  ' 'PC1').User | Should -Be 'me' }
    It 'uses this computer name by default' { (Split-PhUserName 'me').Domain | Should -Be $env:COMPUTERNAME }
    It 'refuses an empty name' {
        { Split-PhUserName '' } | Should -Throw '*user name is needed*'
        { Split-PhUserName '   ' } | Should -Throw '*user name is needed*'
        { Split-PhUserName $null } | Should -Throw '*user name is needed*'
    }
    It 'refuses a missing domain or user part' {
        { Split-PhUserName '\me' } | Should -Throw '*not a valid user name*'
        { Split-PhUserName 'CORP\' } | Should -Throw '*not a valid user name*'
    }
    It 'refuses more than one backslash' { { Split-PhUserName 'a\b\c' } | Should -Throw '*not a valid user name*' }
    It 'refuses characters a Windows user name cannot have' {
        foreach ($bad in 'me*', 'a:b', 'x|y', 'q?', 'a"b', 'a/b', 'a<b') { { Split-PhUserName $bad 'PC' } | Should -Throw '*cannot have*' }
    }
    It 'property: DOMAIN\user always splits back into the same parts' {
        $rng = New-Object Random 7
        $chars = 'abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_. '
        function RandName { -join (1..($rng.Next(1, 16)) | ForEach-Object { $chars[$rng.Next($chars.Length)] }) }
        for ($i = 0; $i -lt 200; $i++) {
            $d = (RandName).Trim('. ') + 'D'; $u = 'U' + (RandName).Trim()
            $a = Split-PhUserName "$d\$u" 'PC'
            "$($a.Domain)\$($a.User)" | Should -Be "$d\$u"
            (Split-PhUserName $u 'PC').Domain | Should -Be 'PC'
        }
    }
}

Describe 'Resolve-PhAccount' {
    It 'finds the current user' {
        $me = [Security.Principal.WindowsIdentity]::GetCurrent()
        $domain, $user = $me.Name.Split('\', 2)
        $r = Resolve-PhAccount $domain $user
        $r.Sid | Should -Be $me.User.Value
        $r.Name | Should -Be $me.Name
    }
    It 'finds a well-known account by its local name' {
        $admins = (New-Object Security.Principal.SecurityIdentifier('S-1-5-32-544')).Translate([Security.Principal.NTAccount]).Value
        $d, $u = $admins.Split('\', 2)
        (Resolve-PhAccount $d $u).Sid | Should -Be 'S-1-5-32-544'
    }
    It 'returns a SID string and a DOMAIN\name' {
        $domain, $user = [Security.Principal.WindowsIdentity]::GetCurrent().Name.Split('\', 2)
        $r = Resolve-PhAccount $domain $user
        $r.Sid | Should -Match '^S-1-'
        $r.Name | Should -Match '\\'
    }
    It 'refuses an unknown user' { { Resolve-PhAccount $env:COMPUTERNAME ('nobody-' + [guid]::NewGuid().ToString('N').Substring(0, 10)) } | Should -Throw '*was not found*' }
    It 'refuses an unknown domain' { { Resolve-PhAccount 'NO-SUCH-DOMAIN-XYZ' 'me' } | Should -Throw '*was not found*' }
    It 'refuses an empty user' { { Resolve-PhAccount $env:COMPUTERNAME '' } | Should -Throw }
}

Describe 'Test-PhDriverInstalled' {
    It 'is true when a device has the Parsec hardware id' {
        Mock Get-PnpDevice { [pscustomobject]@{ HardwareID = @('Root\Parsec\VDA', 'x'); FriendlyName = 'Display' } }
        Test-PhDriverInstalled | Should -BeTrue
    }
    It 'is true when the device has the Parsec name' {
        Mock Get-PnpDevice { [pscustomobject]@{ HardwareID = $null; FriendlyName = 'Parsec Virtual Display Adapter' } }
        Test-PhDriverInstalled | Should -BeTrue
    }
    It 'is false for other display adapters' {
        Mock Get-PnpDevice { [pscustomobject]@{ HardwareID = @('PCI\VEN_8086'); FriendlyName = 'Intel(R) UHD Graphics 630' }; [pscustomobject]@{ HardwareID = @('VMBUS\x'); FriendlyName = 'Microsoft Hyper-V Video' } }
        Test-PhDriverInstalled | Should -BeFalse
    }
    It 'is false when there is no display device' {
        Mock Get-PnpDevice { }
        Test-PhDriverInstalled | Should -BeFalse
    }
    It 'asks only for display devices' {
        Mock Get-PnpDevice { }
        Test-PhDriverInstalled | Out-Null
        Should -Invoke Get-PnpDevice -ParameterFilter { $Class -eq 'Display' }
    }
    It 'returns a single boolean when several match' {
        Mock Get-PnpDevice { 1..3 | ForEach-Object { [pscustomobject]@{ HardwareID = @('Root\Parsec\VDA'); FriendlyName = '' } } }
        $r = @(Test-PhDriverInstalled)
        $r.Count | Should -Be 1; $r[0] | Should -BeOfType [bool]
    }
}

Describe 'Get-PhHyperVVideo' {
    BeforeAll {
        function New-Dev([string]$Name, $Ids, [int]$Code = 0) { [pscustomobject]@{ FriendlyName = $Name; HardwareID = $Ids; ConfigManagerErrorCode = $Code; InstanceId = "ID\$Name" } }
    }
    It 'finds the adapter by its Hyper-V synthetic video hardware id' {
        Mock Get-PnpDevice { New-Dev 'Renamed' @('VMBUS\{da0a7802-e377-4aac-8e77-0558eb1073f8}', 'x') }
        (Get-PhHyperVVideo).FriendlyName | Should -Be 'Renamed'
    }
    It 'finds the adapter by its name' {
        Mock Get-PnpDevice { New-Dev 'Microsoft Hyper-V Video' $null }
        (Get-PhHyperVVideo).FriendlyName | Should -Be 'Microsoft Hyper-V Video'
    }
    It 'picks it out among other display adapters' {
        Mock Get-PnpDevice { New-Dev 'Intel(R) UHD Graphics 630' @('PCI\VEN_8086'); New-Dev 'Parsec Virtual Display Adapter' @('Root\Parsec\VDA'); New-Dev 'Microsoft Hyper-V Video' @('VMBUS\{DA0A7802-E377-4AAC-8E77-0558EB1073F8}') }
        (Get-PhHyperVVideo).FriendlyName | Should -Be 'Microsoft Hyper-V Video'
    }
    It 'returns nothing on a computer without it' {
        Mock Get-PnpDevice { New-Dev 'Intel(R) UHD Graphics 630' @('PCI\VEN_8086'); New-Dev 'Hyper-V Video lookalike' @('VMBUS\{00000000-0000-0000-0000-000000000000}') }
        Get-PhHyperVVideo | Should -BeNullOrEmpty
    }
    It 'returns nothing when there is no display device' {
        Mock Get-PnpDevice { }
        Get-PhHyperVVideo | Should -BeNullOrEmpty
    }
    It 'asks only for present display devices' {
        Mock Get-PnpDevice { }
        Get-PhHyperVVideo | Out-Null
        Should -Invoke Get-PnpDevice -ParameterFilter { $Class -eq 'Display' -and $PresentOnly }
    }
    It 'returns a single device when several match' {
        Mock Get-PnpDevice { New-Dev 'Microsoft Hyper-V Video' $null; New-Dev 'Microsoft Hyper-V Video' $null }
        @(Get-PhHyperVVideo).Count | Should -Be 1
    }
}

Describe 'Get-PhHyperVVideoState' {
    It 'is On for a working adapter' { Get-PhHyperVVideoState ([pscustomobject]@{ ConfigManagerErrorCode = 0 }) | Should -Be 'On' }
    It 'is Off for an adapter turned off in Device Manager (code 22)' { Get-PhHyperVVideoState ([pscustomobject]@{ ConfigManagerErrorCode = 22 }) | Should -Be 'Off' }
    It 'reads the code by its name too' { Get-PhHyperVVideoState ([pscustomobject]@{ ConfigManagerErrorCode = 'CM_PROB_DISABLED' }) | Should -Be 'Off' }
    It 'is On for an adapter with another problem (it is not turned off)' { Get-PhHyperVVideoState ([pscustomobject]@{ ConfigManagerErrorCode = 43 }) | Should -Be 'On' }
    It 'is nothing without an adapter' {
        Get-PhHyperVVideoState $null | Should -BeNullOrEmpty
        Get-PhHyperVVideoState '' | Should -BeNullOrEmpty
    }
    It 'property: Off exactly for code 22, On for every other code' {
        $rng = New-Object Random 22
        for ($i = 0; $i -lt 200; $i++) {
            $code = if ($i % 4 -eq 0) { 22 } else { $rng.Next(0, 60) }
            Get-PhHyperVVideoState ([pscustomobject]@{ ConfigManagerErrorCode = $code }) | Should -Be $(if ($code -eq 22) { 'Off' } else { 'On' })
        }
    }
}

Describe 'Set-PhHyperVVideo' {
    BeforeEach {
        Mock Enable-PnpDevice { }
        Mock Disable-PnpDevice { }
    }
    It 'turns a working adapter off' {
        Mock Get-PhHyperVVideo { [pscustomobject]@{ InstanceId = 'VMBUS\X'; ConfigManagerErrorCode = 0 } }
        Set-PhHyperVVideo $false | Should -Be 'Off'
        Should -Invoke Disable-PnpDevice -Times 1 -ParameterFilter { $InstanceId -eq 'VMBUS\X' -and -not $Confirm }
        Should -Invoke Enable-PnpDevice -Times 0
    }
    It 'turns an adapter that is off back on' {
        Mock Get-PhHyperVVideo { [pscustomobject]@{ InstanceId = 'VMBUS\X'; ConfigManagerErrorCode = 22 } }
        Set-PhHyperVVideo $true | Should -Be 'On'
        Should -Invoke Enable-PnpDevice -Times 1 -ParameterFilter { $InstanceId -eq 'VMBUS\X' -and -not $Confirm }
        Should -Invoke Disable-PnpDevice -Times 0
    }
    It 'leaves an adapter that is already as wanted' {
        Mock Get-PhHyperVVideo { [pscustomobject]@{ InstanceId = 'VMBUS\X'; ConfigManagerErrorCode = 22 } }
        Set-PhHyperVVideo $false | Should -Be 'Off'
        Mock Get-PhHyperVVideo { [pscustomobject]@{ InstanceId = 'VMBUS\X'; ConfigManagerErrorCode = 0 } }
        Set-PhHyperVVideo $true | Should -Be 'On'
        Should -Invoke Enable-PnpDevice -Times 0
        Should -Invoke Disable-PnpDevice -Times 0
    }
    It 'does nothing and returns nothing without the adapter' {
        Mock Get-PhHyperVVideo { }
        Set-PhHyperVVideo $false | Should -BeNullOrEmpty
        Set-PhHyperVVideo $true | Should -BeNullOrEmpty
        Should -Invoke Disable-PnpDevice -Times 0
    }
    It 'fails when Windows refuses to change it' {
        Mock Get-PhHyperVVideo { [pscustomobject]@{ InstanceId = 'VMBUS\X'; ConfigManagerErrorCode = 0 } }
        Mock Disable-PnpDevice { throw 'Access is denied' }
        { Set-PhHyperVVideo $false } | Should -Throw '*denied*'
    }
    It 'property: always ends in the state asked for' {
        $rng = New-Object Random 9
        for ($i = 0; $i -lt 100; $i++) {
            $script:code = if ($rng.Next(2)) { 22 } else { 0 }; $want = [bool]$rng.Next(2)
            Mock Get-PhHyperVVideo { [pscustomobject]@{ InstanceId = 'VMBUS\X'; ConfigManagerErrorCode = $script:code } }
            Set-PhHyperVVideo $want | Should -Be $(if ($want) { 'On' } else { 'Off' })
        }
    }
}

Describe 'Get-PhDisplayModes' {
    BeforeAll { $modes = @(Get-PhDisplayModes) }
    It 'has the 27 resolutions of the driver, from 4096x2160 down to 1280x720' {
        $modes.Count | Should -Be 27
        "$($modes[0].Width)x$($modes[0].Height)" | Should -Be '4096x2160'
        "$($modes[-1].Width)x$($modes[-1].Height)" | Should -Be '1280x720'
    }
    It 'offers every refresh rate the driver has for 1920x1080 and 2560x1440' {
        foreach ($r in '1920x1080', '2560x1440') {
            ($modes | Where-Object { "$($_.Width)x$($_.Height)" -eq $r }).Rates | Should -Be @(24, 30, 60, 144, 240)
        }
    }
    It 'offers only 60 Hz where the driver has nothing else' {
        ($modes | Where-Object { $_.Width -eq 2880 -and $_.Height -eq 1800 }).Rates | Should -Be @(60)
    }
    It 'names the common resolutions' {
        ($modes | Where-Object { $_.Width -eq 3840 -and $_.Height -eq 2160 }).Name | Should -Be '4K UHD'
        ($modes | Where-Object { $_.Width -eq 1366 }).Name | Should -Be ''
    }
    It 'has every resolution once, from the widest down' {
        @($modes | ForEach-Object { "$($_.Width)x$($_.Height)" } | Select-Object -Unique).Count | Should -Be $modes.Count
        for ($i = 1; $i -lt $modes.Count; $i++) { $modes[$i].Width | Should -BeLessOrEqual $modes[$i - 1].Width }
    }
    It 'property: every mode has 60 Hz and only rates from 24 to 240, in order' {
        foreach ($m in $modes) {
            $m.Rates | Should -Contain 60
            $m.Rates | ForEach-Object { $_ | Should -BeIn @(24, 30, 60, 144, 240) }
            ($m.Rates -join ',') | Should -Be ((@($m.Rates) | Sort-Object) -join ',')
            $m.Width | Should -BeGreaterThan $m.Height
        }
    }
}

Describe 'ConvertTo-PhDisplayMode and Format-PhDisplayMode' {
    It 'reads a mode' {
        $m = ConvertTo-PhDisplayMode '2560x1440@144'
        $m.Width | Should -Be 2560; $m.Height | Should -Be 1440; $m.Hz | Should -Be 144
    }
    It 'reads spaces and an upper-case X' { Format-PhDisplayMode (ConvertTo-PhDisplayMode ' 3840 X 2160 @ 60 ') | Should -Be '3840x2160@60' }
    It 'reads the smallest and the largest mode' {
        (ConvertTo-PhDisplayMode '1280x720@240').Hz | Should -Be 240
        (ConvertTo-PhDisplayMode '4096x2160@24').Width | Should -Be 4096
    }
    It 'refuses text that is not a mode' {
        foreach ($bad in '', $null, '1920x1080', '1920*1080@60', 'x@60', '1920x1080@', 'axb@c', '1920x1080@60Hz', '-1920x1080@60', '1920x1080@60@60') {
            { ConvertTo-PhDisplayMode $bad } | Should -Throw '*is not a resolution*'
        }
    }
    It 'refuses a resolution the driver does not have' {
        { ConvertTo-PhDisplayMode '1024x768@60' } | Should -Throw '*has no 1024x768 resolution*'
        { ConvertTo-PhDisplayMode '1080x1920@60' } | Should -Throw '*has no 1080x1920*'
    }
    It 'refuses a refresh rate the resolution does not have, and names the ones it has' {
        { ConvertTo-PhDisplayMode '1920x1080@75' } | Should -Throw '*only at 24, 30, 60, 144, 240 Hz, not 75 Hz*'
        { ConvertTo-PhDisplayMode '2880x1800@144' } | Should -Throw '*only at 60 Hz*'
        { ConvertTo-PhDisplayMode '1280x720@24' } | Should -Throw '*not 24 Hz*'
    }
    It 'formats a mode' { Format-PhDisplayMode ([pscustomobject]@{ Width = 1920; Height = 1080; Hz = 60 }) | Should -Be '1920x1080@60' }
    It 'the default is a mode the driver has' { Format-PhDisplayMode (ConvertTo-PhDisplayMode (Get-PhDefaultResolution)) | Should -Be '1920x1080@60' }
    It 'property: every mode of the driver formats and reads back to itself' {
        foreach ($m in Get-PhDisplayModes) {
            foreach ($hz in $m.Rates) {
                $text = Format-PhDisplayMode ([pscustomobject]@{ Width = $m.Width; Height = $m.Height; Hz = $hz })
                Format-PhDisplayMode (ConvertTo-PhDisplayMode $text) | Should -Be $text
            }
        }
    }
    It 'property: random modes are read exactly when the driver has them' {
        $rng = New-Object Random 31
        $known = @{}; foreach ($m in Get-PhDisplayModes) { foreach ($hz in $m.Rates) { $known["$($m.Width)x$($m.Height)@$hz"] = $true } }
        $widths = @(1280, 1920, 2560, 3840, 1024, 4096, 2880); $heights = @(720, 1080, 1440, 2160, 768, 1800, 1600); $rates = @(24, 30, 50, 60, 75, 144, 165, 240)
        for ($i = 0; $i -lt 300; $i++) {
            $text = '{0}x{1}@{2}' -f $widths[$rng.Next($widths.Count)], $heights[$rng.Next($heights.Count)], $rates[$rng.Next($rates.Count)]
            if ($known[$text]) { Format-PhDisplayMode (ConvertTo-PhDisplayMode $text) | Should -Be $text }
            else { { ConvertTo-PhDisplayMode $text } | Should -Throw '*Parsec virtual display has*' }
        }
    }
}

Describe 'Get-PhSavedResolution and Set-PhSavedResolution' {
    BeforeEach { $script:PhSettingsKey = "TestRegistry:\$([guid]::NewGuid().ToString('N'))\ParsecVdd" }
    It 'saves a resolution, creating the key, and reads it back' {
        Set-PhSavedResolution '2560x1440@60' | Should -Be '2560x1440@60'
        Get-PhSavedResolution | Should -Be '2560x1440@60'
        (Get-Item $script:PhSettingsKey).GetValueKind('Resolution') | Should -Be 'String'
    }
    It 'saves it in its usual spelling' {
        Set-PhSavedResolution ' 3840 X 2160 @ 144 ' | Should -Be '3840x2160@144'
        Get-PhSavedResolution | Should -Be '3840x2160@144'
    }
    It 'replaces a saved one' {
        Set-PhSavedResolution '1920x1080@60' | Out-Null
        Set-PhSavedResolution '1280x720@60' | Out-Null
        Get-PhSavedResolution | Should -Be '1280x720@60'
    }
    It 'refuses to save a resolution the driver does not have, and keeps the old one' {
        Set-PhSavedResolution '1920x1080@60' | Out-Null
        { Set-PhSavedResolution '1920x1080@75' } | Should -Throw
        Get-PhSavedResolution | Should -Be '1920x1080@60'
    }
    It 'reads nothing when none is saved' { Get-PhSavedResolution | Should -BeNullOrEmpty }
    It 'reads nothing for a saved value that is not valid' {
        New-Item -Path $script:PhSettingsKey -Force | New-ItemProperty -Name Resolution -Value 'garbage' | Out-Null
        Get-PhSavedResolution | Should -BeNullOrEmpty
    }
}

Describe 'Get-PhScreen' {
    BeforeAll { $s = Get-PhScreen }
    It 'compiles the helper type' { $s.GetType().FullName | Should -Be 'ParsecHeadless.Screen' }
    It 'has Find, GetMode and SetMode' { ($s | Get-Member -Name Find, GetMode, SetMode).Count | Should -Be 3 }
    It 'reuses the type when called again' { (Get-PhScreen).GetType() | Should -Be $s.GetType() }
    It 'finds no display for a monitor that is not there' { $s.Find('NOSUCHMONITOR-' + [guid]::NewGuid().ToString('N')) | Should -BeNullOrEmpty }
    It 'reads no mode and sets none for a display that is not there' {
        $s.GetMode('\\.\NOSUCHDISPLAY99') | Should -BeNullOrEmpty
        $s.SetMode('\\.\NOSUCHDISPLAY99', 1920, 1080, 60) | Should -Be -1
    }
    It 'reads a display of this session as width, height and rate (an empty id finds any monitor)' {
        $d = $s.Find('')
        if ($d) {
            $d | Should -Match '^\\\\\.\\DISPLAY\d+$'
            $m = $s.GetMode($d)
            $m.Count | Should -Be 3; $m[0] | Should -BeGreaterThan 0; $m[1] | Should -BeGreaterThan 0
        } else { $s.Find('PSCCDD0') | Should -BeNullOrEmpty }
    }
}

Describe 'Get-PhVirtualDisplay' {
    BeforeAll {
        function New-FakeScreen($Device, $Mode) {
            $f = [pscustomobject]@{ Device = $Device; Mode = $Mode; Asked = $null }
            Add-Member -InputObject $f -MemberType ScriptMethod -Name Find -Value { param($id) $this.Asked = $id; $this.Device }
            Add-Member -InputObject $f -MemberType ScriptMethod -Name GetMode -Value { param($d) $this.Mode }
            $f
        }
    }
    It 'returns the display and its mode' {
        $d = Get-PhVirtualDisplay (New-FakeScreen '\\.\DISPLAY3' @(2560, 1440, 60))
        $d.Device | Should -Be '\\.\DISPLAY3'
        Format-PhDisplayMode $d | Should -Be '2560x1440@60'
    }
    It 'looks for the Parsec monitor' {
        $f = New-FakeScreen $null $null
        Get-PhVirtualDisplay $f | Out-Null
        $f.Asked | Should -Be 'PSCCDD0'
    }
    It 'returns nothing without a virtual display' { Get-PhVirtualDisplay (New-FakeScreen $null @(1, 2, 3)) | Should -BeNullOrEmpty }
    It 'returns nothing when its mode cannot be read' { Get-PhVirtualDisplay (New-FakeScreen '\\.\DISPLAY3' $null) | Should -BeNullOrEmpty }
    It 'uses the real screen when none is given' {
        Mock Get-PhScreen { New-FakeScreen '\\.\DISPLAY9' @(1920, 1080, 60) }
        (Get-PhVirtualDisplay).Device | Should -Be '\\.\DISPLAY9'
        Should -Invoke Get-PhScreen -Times 1
    }
}

Describe 'Invoke-PhApplyResolution and Update-PhResolution' {
    BeforeAll {
        # A fake screen whose virtual display appears after $After lookups; records the modes set on it.
        function New-FakeScreen([int]$After = 0, $Mode = @(1920, 1080, 60), [int]$Code = 0) {
            $f = [pscustomobject]@{ Calls = 0; After = $After; Mode = $Mode; Code = $Code; Set = @() }
            Add-Member -InputObject $f -MemberType ScriptMethod -Name Find -Value { param($id) $this.Calls++; if ($this.Calls -gt $this.After) { '\\.\DISPLAY2' } }
            Add-Member -InputObject $f -MemberType ScriptMethod -Name GetMode -Value { param($d) $this.Mode }
            Add-Member -InputObject $f -MemberType ScriptMethod -Name SetMode -Value { param($d, $w, $h, $hz) $this.Set += , @($d, $w, $h, $hz); $this.Code }
            $f
        }
    }
    BeforeEach {
        $script:PhSettingsKey = "TestRegistry:\$([guid]::NewGuid().ToString('N'))\ParsecVdd"
        Set-PhSavedResolution '2560x1440@144' | Out-Null
        $script:clock = [datetime]'2026-01-01'
        Mock Get-Date { $script:clock }
        Mock Start-Sleep { $script:clock = $script:clock.AddSeconds($Seconds) }
        Mock Write-Host { }
        Mock Write-Warning { }
    }
    It 'sets the saved resolution on the virtual display' {
        $f = New-FakeScreen
        Invoke-PhApplyResolution $f | Should -BeTrue
        $f.Set.Count | Should -Be 1
        $f.Set[0] | Should -Be @('\\.\DISPLAY2', 2560, 1440, 144)
    }
    It 'waits for the virtual display to appear' {
        $f = New-FakeScreen -After 5
        Invoke-PhApplyResolution $f 60 | Should -BeTrue
        Should -Invoke Start-Sleep -Times 5 -Exactly
        $f.Set.Count | Should -Be 1
    }
    It 'gives up when the display does not appear in time' {
        $f = New-FakeScreen -After 1000
        Invoke-PhApplyResolution $f 10 | Should -BeFalse
        Should -Invoke Start-Sleep -Times 10 -Exactly
        $f.Set.Count | Should -Be 0
        Should -Invoke Write-Warning -ParameterFilter { $Message -like '*no Parsec virtual display*' }
    }
    It 'does not wait with a time limit of 0' {
        Invoke-PhApplyResolution (New-FakeScreen -After 1) 0 | Should -BeFalse
        Should -Invoke Start-Sleep -Times 0
    }
    It 'leaves a display that already has the resolution' {
        $f = New-FakeScreen -Mode @(2560, 1440, 144)
        Invoke-PhApplyResolution $f | Should -BeTrue
        $f.Set.Count | Should -Be 0
    }
    It 'reports a mode Windows refuses' {
        Invoke-PhApplyResolution (New-FakeScreen -Code -2) | Should -BeFalse
        Should -Invoke Write-Warning -ParameterFilter { $Message -like '*did not set 2560x1440@144*code -2*' }
    }
    It 'does nothing when no resolution is saved' {
        $script:PhSettingsKey = 'TestRegistry:\Nothing'
        $f = New-FakeScreen
        Invoke-PhApplyResolution $f | Should -BeFalse
        $f.Calls | Should -Be 0
    }
    It 'uses the real screen when none is given' {
        Mock Get-PhScreen { New-FakeScreen -Mode @(2560, 1440, 144) }
        Invoke-PhApplyResolution | Should -BeTrue
        Should -Invoke Get-PhScreen -Times 1
    }
    It 'Update-PhResolution saves the new resolution and sets it now, without waiting' {
        $f = New-FakeScreen
        Update-PhResolution '3840x2160@60' $f
        Get-PhSavedResolution | Should -Be '3840x2160@60'
        $f.Set[0] | Should -Be @('\\.\DISPLAY2', 3840, 2160, 60)
        Should -Invoke Start-Sleep -Times 0
    }
    It 'Update-PhResolution saves it even without a virtual display now' {
        Update-PhResolution '1280x720@60' (New-FakeScreen -After 1)
        Get-PhSavedResolution | Should -Be '1280x720@60'
        Should -Invoke Write-Warning -ParameterFilter { $Message -like '*next sign-in*' }
    }
    It 'Update-PhResolution refuses a resolution the driver does not have and keeps the saved one' {
        $f = New-FakeScreen
        { Update-PhResolution '1920x1080@75' $f } | Should -Throw
        Get-PhSavedResolution | Should -Be '2560x1440@144'
        $f.Set.Count | Should -Be 0
    }
    It 'property: always ends with the saved resolution on the display when it appears in time' {
        $rng = New-Object Random 77
        $all = foreach ($m in Get-PhDisplayModes) { foreach ($hz in $m.Rates) { "$($m.Width)x$($m.Height)@$hz" } }
        for ($i = 0; $i -lt 40; $i++) {
            $want = $all[$rng.Next($all.Count)]; $after = $rng.Next(0, 8); $limit = $rng.Next(0, 10)
            Set-PhSavedResolution $want | Out-Null
            $f = New-FakeScreen -After $after -Mode @(1, 1, 1)
            $ok = Invoke-PhApplyResolution $f $limit
            $ok | Should -Be ($after -le $limit)
            if ($ok) { ('{1}x{2}@{3}' -f $f.Set[0]) | Should -Be $want }
        }
    }
}

Describe 'Save-PhScriptCopy' {
    BeforeEach { $saved = $script:PhSelf }
    AfterEach { $script:PhSelf = $saved }
    It 'saves the text of this script next to the app' {
        $p = Save-PhScriptCopy $TestDrive
        $p | Should -Be (Join-Path $TestDrive 'Enable-ParsecHeadless.ps1')
        Get-Content -LiteralPath $p -Raw | Should -Be $script:PhSelf
    }
    It 'saves the whole script, which can run the resolution task' {
        $text = Get-Content -LiteralPath (Save-PhScriptCopy $TestDrive) -Raw
        $text | Should -BeLike '*function Invoke-PhApplyResolution*'
        $text | Should -BeLike '*Invoke-PhMain @PSBoundParameters*'
        $text.Trim() | Should -Be (Get-Content (Join-Path $PSScriptRoot '..' 'guest' 'Enable-ParsecHeadless.ps1') -Raw).Trim()
    }
    It 'saves it as plain ASCII' {
        $p = Save-PhScriptCopy $TestDrive
        @([IO.File]::ReadAllBytes($p) | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }
    It 'replaces an older copy' {
        Set-Content (Join-Path $TestDrive 'Enable-ParsecHeadless.ps1') 'old'
        Get-Content (Save-PhScriptCopy $TestDrive) -Raw | Should -Not -Be "old`r`n"
    }
    It 'fails when the text of the script is not known' {
        $script:PhSelf = ''
        { Save-PhScriptCopy $TestDrive } | Should -Throw '*not known*'
    }
    It 'fails for a folder that does not exist' { { Save-PhScriptCopy (Join-Path $TestDrive 'none') } | Should -Throw }
}

Describe 'Install-PhParsecVdd' {
    BeforeEach {
        $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $dir | Out-Null
        $dep = New-FakeRelease $dir
        $install = Join-Path $dir 'app'
        Mock Invoke-WebRequest { Copy-Item -LiteralPath $script:releaseZip -Destination $OutFile }
        Mock Start-Process { [pscustomobject]@{ ExitCode = 0 } }
        Mock Test-PhParsecSignature { $true }
        Mock Write-Host { }
        Mock Write-Warning { }
    }
    It 'downloads, checks, unpacks the app and installs the missing driver' {
        $script:drv = 0
        Mock Test-PhDriverInstalled { ($script:drv++) -gt 0 }
        $exe = Install-PhParsecVdd $install $dep
        $exe | Should -Be (Join-Path $install 'ParsecVDisplay.exe')
        Test-Path $exe | Should -BeTrue
        Get-Content (Join-Path $install '.version') | Should -Be '0.45.1'
        Should -Invoke Start-Process -Times 1 -ParameterFilter { $FilePath -like '*parsec-vdd-0.45.0.0.exe' -and $ArgumentList -contains '/S' }
    }
    It 'does nothing when this version and the driver are already there' {
        Mock Test-PhDriverInstalled { $true }
        Install-PhParsecVdd $install $dep | Out-Null
        Install-PhParsecVdd $install $dep | Should -Be (Join-Path $install 'ParsecVDisplay.exe')
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly
        Should -Invoke Start-Process -Times 0
    }
    It 'updates an older version' {
        Mock Test-PhDriverInstalled { $true }
        New-Item -ItemType Directory $install | Out-Null
        Set-Content (Join-Path $install 'ParsecVDisplay.exe') 'old'; Set-Content (Join-Path $install '.version') '0.41'
        Install-PhParsecVdd $install $dep | Out-Null
        Get-Content (Join-Path $install 'ParsecVDisplay.exe') | Should -Be 'app'
        Get-Content (Join-Path $install '.version') | Should -Be '0.45.1'
    }
    It 'refuses a download that does not match the pin, and installs nothing' {
        Mock Test-PhDriverInstalled { $false }
        $dep.Sha256 = '0' * 64
        { Install-PhParsecVdd $install $dep } | Should -Throw '*does not match its expected SHA-256*'
        Test-Path $install | Should -BeFalse
        Should -Invoke Start-Process -Times 0
    }
    It 'removes its download folder even when the download fails' {
        Mock Test-PhDriverInstalled { $false }
        Mock Invoke-WebRequest { throw 'offline' }
        $before = @(Get-ChildItem ([IO.Path]::GetTempPath()) -Filter 'parsec-vdd-*' -Directory).Count
        { Install-PhParsecVdd $install $dep } | Should -Throw '*offline*'
        @(Get-ChildItem ([IO.Path]::GetTempPath()) -Filter 'parsec-vdd-*' -Directory).Count | Should -Be $before
    }
    It 'uses the pinned release when no dependency is given' {
        Mock Test-PhDriverInstalled { $false }
        Mock Invoke-WebRequest { Set-Content -LiteralPath $OutFile -Value 'not the release' }
        { Install-PhParsecVdd $install } | Should -Throw "*$((Get-PhDependency).Url)*expected SHA-256*"
        Should -Invoke Invoke-WebRequest -ParameterFilter { $Uri -eq (Get-PhDependency).Url }
    }
    It 'stops a running app before replacing it' {
        Mock Test-PhDriverInstalled { $true }
        Mock Get-Process { [pscustomobject]@{ Name = 'ParsecVDisplay' } } -ParameterFilter { $Name -eq 'ParsecVDisplay' }
        Mock Stop-Process { }
        Install-PhParsecVdd $install $dep | Out-Null
        Should -Invoke Stop-Process -Times 1
    }
    It 'fails when the driver setup fails' {
        Mock Test-PhDriverInstalled { $false }
        Mock Start-Process { [pscustomobject]@{ ExitCode = 2 } }
        { Install-PhParsecVdd $install $dep } | Should -Throw '*exit code 2*'
    }
    It 'fails when the driver is still missing after its setup' {
        Mock Test-PhDriverInstalled { $false }
        { Install-PhParsecVdd $install $dep } | Should -Throw '*adapter was not found*'
    }
    It 'does not replace a newer version with an older one' {
        Mock Test-PhDriverInstalled { $true }
        New-Item -ItemType Directory $install | Out-Null
        Set-Content (Join-Path $install 'ParsecVDisplay.exe') 'newer'; Set-Content (Join-Path $install '.version') '0.46'
        Install-PhParsecVdd $install $dep | Out-Null
        Get-Content (Join-Path $install 'ParsecVDisplay.exe') | Should -Be 'newer'
        Should -Invoke Invoke-WebRequest -Times 0
    }
    It 'installs over an app without a version file' {
        Mock Test-PhDriverInstalled { $true }
        New-Item -ItemType Directory $install | Out-Null
        Set-Content (Join-Path $install 'ParsecVDisplay.exe') 'unknown'
        Install-PhParsecVdd $install $dep | Out-Null
        Get-Content (Join-Path $install 'ParsecVDisplay.exe') | Should -Be 'app'
    }
    It 'installs without a checksum when none is known, and warns' {
        Mock Test-PhDriverInstalled { $true }
        $dep.Sha256 = $null
        Install-PhParsecVdd $install $dep | Out-Null
        Get-Content (Join-Path $install '.version') | Should -Be '0.45.1'
        Should -Invoke Write-Warning -Times 1 -ParameterFilter { $Message -like '*publishes no SHA-256*' }
    }
    It 'finds the driver setup in the zip when the dependency does not name it' {
        $script:drv = 0
        Mock Test-PhDriverInstalled { ($script:drv++) -gt 0 }
        $dep.DriverSetup = $null
        Install-PhParsecVdd $install $dep | Out-Null
        Should -Invoke Start-Process -Times 1 -ParameterFilter { $FilePath -eq (Join-Path $install 'parsec-vdd-0.45.0.0.exe') }
    }
    It 'refuses to run a driver setup that is not signed by Parsec' {
        Mock Test-PhDriverInstalled { $false }
        Mock Test-PhParsecSignature { $false }
        { Install-PhParsecVdd $install $dep } | Should -Throw '*not validly signed by Parsec*'
        Should -Invoke Start-Process -Times 0
    }
    It 'fails when the driver setup is missing from the install folder' {
        Mock Test-PhDriverInstalled { $false }
        New-Item -ItemType Directory $install | Out-Null
        Set-Content (Join-Path $install 'ParsecVDisplay.exe') 'app'; Set-Content (Join-Path $install '.version') '0.45.1'
        { Install-PhParsecVdd $install $dep } | Should -Throw '*driver setup*is missing*'
    }
}

Describe 'registry changes' {
    BeforeEach {
        $script:PhWinlogonKey = 'TestRegistry:\Winlogon'
        $script:PhPasswordLessKey = 'TestRegistry:\PasswordLess\Device'
        $script:PhProfileListKey = 'TestRegistry:\ProfileList'
        $script:PhUsersRoot = 'TestRegistry:\Users'
        foreach ($k in $script:PhWinlogonKey, $script:PhUsersRoot, $script:PhProfileListKey) { New-Item -Path $k -Force | Out-Null }
    }

    Context 'Set-PhPasswordLess' {
        It 'creates the key and allows password sign-in with 0' {
            Set-PhPasswordLess 0
            Get-RegValue $script:PhPasswordLessKey 'DevicePasswordLessBuildVersion' | Should -Be 0
        }
        It 'sets 2 back' {
            Set-PhPasswordLess 0; Set-PhPasswordLess 2
            Get-RegValue $script:PhPasswordLessKey 'DevicePasswordLessBuildVersion' | Should -Be 2
        }
        It 'writes a DWORD' {
            Set-PhPasswordLess 0
            (Get-Item $script:PhPasswordLessKey).GetValueKind('DevicePasswordLessBuildVersion') | Should -Be 'DWord'
        }
        It 'keeps the other values of an existing key' {
            New-Item -Path $script:PhPasswordLessKey -Force | Out-Null
            New-ItemProperty -Path $script:PhPasswordLessKey -Name Other -Value 5 | Out-Null
            Set-PhPasswordLess 0
            Get-RegValue $script:PhPasswordLessKey 'Other' | Should -Be 5
        }
        It 'refuses other values' {
            { Set-PhPasswordLess 1 } | Should -Throw
            { Set-PhPasswordLess -1 } | Should -Throw
        }
    }

    Context 'Enable-PhAutoSignIn and Disable-PhAutoSignIn' {
        It 'turns auto sign-in on with the secret, not a plain-text password' {
            $n = New-FakeNative
            Enable-PhAutoSignIn ([pscustomobject]@{ Domain = 'PC'; User = 'me' }) 'p@ss' $n
            Get-RegValue $script:PhWinlogonKey 'AutoAdminLogon' | Should -Be '1'
            Get-RegValue $script:PhWinlogonKey 'DefaultUserName' | Should -Be 'me'
            Get-RegValue $script:PhWinlogonKey 'DefaultDomainName' | Should -Be 'PC'
            Get-RegValue $script:PhWinlogonKey 'DefaultPassword' | Should -BeNullOrEmpty
            $n.Secrets['DefaultPassword'] | Should -Be 'p@ss'
        }
        It 'removes an old plain-text password and the sign-in count' {
            New-ItemProperty -Path $script:PhWinlogonKey -Name DefaultPassword -Value 'old' | Out-Null
            New-ItemProperty -Path $script:PhWinlogonKey -Name AutoLogonCount -Value 1 -PropertyType DWord | Out-Null
            Enable-PhAutoSignIn ([pscustomobject]@{ Domain = 'PC'; User = 'me' }) 'x' (New-FakeNative)
            $p = Get-ItemProperty $script:PhWinlogonKey
            $p.PSObject.Properties.Name | Should -Not -Contain 'DefaultPassword'
            $p.PSObject.Properties.Name | Should -Not -Contain 'AutoLogonCount'
        }
        It 'stores an empty password as an empty secret' {
            $n = New-FakeNative
            Enable-PhAutoSignIn ([pscustomobject]@{ Domain = 'MicrosoftAccount'; User = 'me@outlook.com' }) '' $n
            $n.Secrets['DefaultPassword'] | Should -Be ''
            Get-RegValue $script:PhWinlogonKey 'DefaultDomainName' | Should -Be 'MicrosoftAccount'
        }
        It 'changes nothing in the registry when the secret cannot be stored' {
            $n = New-FakeNative
            Add-Member -InputObject $n -MemberType ScriptMethod -Name StoreSecret -Value { throw 'Access is denied' } -Force
            { Enable-PhAutoSignIn ([pscustomobject]@{ Domain = 'PC'; User = 'me' }) 'x' $n } | Should -Throw '*denied*'
            Get-RegValue $script:PhWinlogonKey 'AutoAdminLogon' | Should -BeNullOrEmpty
        }
        It 'turns it off, deletes the secret and any plain-text password' {
            $n = New-FakeNative
            Enable-PhAutoSignIn ([pscustomobject]@{ Domain = 'PC'; User = 'me' }) 'x' $n
            New-ItemProperty -Path $script:PhWinlogonKey -Name DefaultPassword -Value 'old' | Out-Null
            Disable-PhAutoSignIn $n
            Get-RegValue $script:PhWinlogonKey 'AutoAdminLogon' | Should -Be '0'
            $n.Secrets.ContainsKey('DefaultPassword') | Should -BeTrue
            $n.Secrets['DefaultPassword'] | Should -BeNullOrEmpty
            (Get-ItemProperty $script:PhWinlogonKey).PSObject.Properties.Name | Should -Not -Contain 'DefaultPassword'
        }
        It 'turning it off when it was never on is fine' {
            { Disable-PhAutoSignIn (New-FakeNative) } | Should -Not -Throw
            Get-RegValue $script:PhWinlogonKey 'AutoAdminLogon' | Should -Be '0'
        }
    }

    Context 'Remove-PhWinlogonValues' {
        It 'removes the named values that exist and leaves the rest' {
            New-ItemProperty -Path $script:PhWinlogonKey -Name A -Value 1 | Out-Null
            New-ItemProperty -Path $script:PhWinlogonKey -Name B -Value 2 | Out-Null
            Remove-PhWinlogonValues @('A', 'Missing')
            $names = (Get-ItemProperty $script:PhWinlogonKey).PSObject.Properties.Name
            $names | Should -Not -Contain 'A'; $names | Should -Contain 'B'
        }
        It 'removes a value that is an empty string' {
            New-ItemProperty -Path $script:PhWinlogonKey -Name E -Value '' | Out-Null
            Remove-PhWinlogonValues @('E')
            (Get-ItemProperty $script:PhWinlogonKey).PSObject.Properties.Name | Should -Not -Contain 'E'
        }
        It 'does nothing for an empty list' { { Remove-PhWinlogonValues @() } | Should -Not -Throw }
        It 'does nothing when none exist' { { Remove-PhWinlogonValues @('X', 'Y') } | Should -Not -Throw }
        It 'fails when the key is missing' {
            $script:PhWinlogonKey = 'TestRegistry:\NoSuchKey'
            { Remove-PhWinlogonValues @('A') } | Should -Throw
        }
    }

    Context 'Get-PhProfilePath' {
        It 'reads the profile folder of a SID' {
            New-Item -Path "$script:PhProfileListKey\S-1-5-21-1" -Force | New-ItemProperty -Name ProfileImagePath -Value 'C:\Users\me' | Out-Null
            Get-PhProfilePath 'S-1-5-21-1' | Should -Be 'C:\Users\me'
        }
        It 'expands environment variables in it' {
            New-Item -Path "$script:PhProfileListKey\S-1-5-21-2" -Force | New-ItemProperty -Name ProfileImagePath -Value '%SystemDrive%\Users\me' -PropertyType ExpandString | Out-Null
            Get-PhProfilePath 'S-1-5-21-2' | Should -Be "$env:SystemDrive\Users\me"
        }
        It 'expands a REG_SZ with a variable too' {
            New-Item -Path "$script:PhProfileListKey\S-1-5-21-5" -Force | New-ItemProperty -Name ProfileImagePath -Value '%SystemDrive%\x' | Out-Null
            Get-PhProfilePath 'S-1-5-21-5' | Should -Be "$env:SystemDrive\x"
        }
        It 'returns nothing for an unknown SID' { Get-PhProfilePath 'S-1-5-21-9' | Should -BeNullOrEmpty }
        It 'returns nothing for an empty SID' { Get-PhProfilePath '' | Should -BeNullOrEmpty }
    }

    Context 'Set-PhAppSettings' {
        It 'sets the options in a signed-in user hive' {
            New-Item -Path "$script:PhUsersRoot\S-1-5-21-1" -Force | Out-Null
            Set-PhAppSettings 'S-1-5-21-1' | Should -BeTrue
            $k = "$script:PhUsersRoot\S-1-5-21-1\SOFTWARE\ParsecVDisplay"
            Get-RegValue $k 'FallbackDisplay' | Should -Be 1
            Get-RegValue $k 'KeepScreenOn' | Should -Be 1
            (Get-Item $k).GetValueKind('FallbackDisplay') | Should -Be 'DWord'
        }
        It 'overwrites options the user turned off' {
            $k = "$script:PhUsersRoot\S-1-5-21-1\SOFTWARE\ParsecVDisplay"
            New-Item -Path $k -Force | New-ItemProperty -Name FallbackDisplay -Value 0 -PropertyType DWord | Out-Null
            Set-PhAppSettings 'S-1-5-21-1' | Out-Null
            Get-RegValue $k 'FallbackDisplay' | Should -Be 1
        }
        It 'loads, sets and unloads the hive of an account that is not signed in' {
            $profileDir = Join-Path $TestDrive 'profile'; New-Item -ItemType Directory $profileDir -Force | Out-Null
            Set-Content (Join-Path $profileDir 'NTUSER.DAT') 'hive'
            New-Item -Path "$script:PhProfileListKey\S-1-5-21-3" -Force | New-ItemProperty -Name ProfileImagePath -Value $profileDir | Out-Null
            $script:regCalls = @()
            Mock Invoke-PhReg { $script:regCalls += , $Arguments; if ($Arguments[0] -eq 'load') { New-Item -Path "$script:PhUsersRoot\ParsecHeadless" -Force | Out-Null }; 0 }
            Set-PhAppSettings 'S-1-5-21-3' | Should -BeTrue
            Get-RegValue "$script:PhUsersRoot\ParsecHeadless\SOFTWARE\ParsecVDisplay" 'KeepScreenOn' | Should -Be 1
            $script:regCalls[0] | Should -Be @('load', 'HKU\ParsecHeadless', (Join-Path $profileDir 'NTUSER.DAT'))
            $script:regCalls[1] | Should -Be @('unload', 'HKU\ParsecHeadless')
        }
        It 'warns when the hive cannot be unloaded, but the options are set' {
            $profileDir = Join-Path $TestDrive 'profile2'; New-Item -ItemType Directory $profileDir -Force | Out-Null
            Set-Content (Join-Path $profileDir 'NTUSER.DAT') 'hive'
            New-Item -Path "$script:PhProfileListKey\S-1-5-21-4" -Force | New-ItemProperty -Name ProfileImagePath -Value $profileDir | Out-Null
            Mock Invoke-PhReg { if ($Arguments[0] -eq 'load') { New-Item -Path "$script:PhUsersRoot\ParsecHeadless" -Force | Out-Null; 0 } else { 1 } }
            Mock Write-Warning { }
            Set-PhAppSettings 'S-1-5-21-4' | Should -BeTrue
            Should -Invoke Write-Warning -ParameterFilter { $Message -like '*Could not unload*' }
        }
        It 'skips an account that never signed in' {
            Mock Write-Warning { }
            Mock Invoke-PhReg { 0 }
            Set-PhAppSettings 'S-1-5-21-77' | Should -BeFalse
            Should -Invoke Write-Warning -ParameterFilter { $Message -like '*has not signed in*' }
            Should -Invoke Invoke-PhReg -Times 0
        }
        It 'skips a profile without NTUSER.DAT' {
            New-Item -Path "$script:PhProfileListKey\S-1-5-21-6" -Force | New-ItemProperty -Name ProfileImagePath -Value (Join-Path $TestDrive 'empty') | Out-Null
            Mock Write-Warning { }
            Set-PhAppSettings 'S-1-5-21-6' | Should -BeFalse
        }
        It 'skips when the hive cannot be loaded' {
            $profileDir = Join-Path $TestDrive 'profile3'; New-Item -ItemType Directory $profileDir -Force | Out-Null
            Set-Content (Join-Path $profileDir 'NTUSER.DAT') 'hive'
            New-Item -Path "$script:PhProfileListKey\S-1-5-21-8" -Force | New-ItemProperty -Name ProfileImagePath -Value $profileDir | Out-Null
            Mock Invoke-PhReg { 1 }
            Mock Write-Warning { }
            Set-PhAppSettings 'S-1-5-21-8' | Should -BeFalse
            Should -Invoke Write-Warning -ParameterFilter { $Message -like '*Could not open*' }
            Should -Invoke Invoke-PhReg -Times 1
        }
    }
}

Describe 'Invoke-PhReg' {
    It 'returns 0 for a command that works' { Invoke-PhReg @('query', 'HKLM\SOFTWARE\Microsoft', '/ve') | Should -Be 0 }
    It 'returns 1 for a key that is not there' { Invoke-PhReg @('query', 'HKLM\SOFTWARE\NoSuchKey-' + [guid]::NewGuid()) | Should -Be 1 }
    It 'returns non-zero for a bad command' { Invoke-PhReg @('nonsense') | Should -Not -Be 0 }
    It 'returns non-zero with no arguments' { Invoke-PhReg @() | Should -Not -Be 0 }
    It 'prints nothing' { @(Invoke-PhReg @('query', 'HKLM\SOFTWARE\Microsoft', '/ve')).Count | Should -Be 1 }
}

Describe 'Register-PhParsecTask and Unregister-PhParsecTask' {
    BeforeEach {
        Mock New-ScheduledTaskAction { [pscustomobject]@{ Execute = $Execute; Arguments = $Argument; WorkingDirectory = $WorkingDirectory } }
        Mock New-ScheduledTaskTrigger {
            if ($AtLogOn) { [pscustomobject]@{ Kind = 'logon'; User = $User; Repetition = $null } }
            else { [pscustomobject]@{ Kind = 'once'; Repetition = [pscustomobject]@{ Interval = 'PT{0}M' -f $RepetitionInterval.TotalMinutes } } }
        }
        Mock New-ScheduledTaskPrincipal { [pscustomobject]@{ UserId = $UserId; LogonType = $LogonType; RunLevel = $RunLevel } }
        Mock New-ScheduledTaskSettingsSet { [pscustomobject]@{ Limit = $ExecutionTimeLimit; Multiple = $MultipleInstances; RestartCount = $RestartCount } }
        Mock Register-ScheduledTask -RemoveParameterType Action, Trigger, Principal, Settings { $script:registered = @{ Name = $TaskName; Action = $Action; Trigger = $Trigger; Principal = $Principal; Settings = $Settings; Force = $Force } }
        $script:registered = $null
    }
    It 'starts the app in the tray from its folder' {
        Register-PhParsecTask 'T' 'C:\Program Files\ParsecVDisplay\ParsecVDisplay.exe' 'PC\me'
        $script:registered.Action.Execute | Should -Be 'C:\Program Files\ParsecVDisplay\ParsecVDisplay.exe'
        $script:registered.Action.Arguments | Should -Be '-silent'
        $script:registered.Action.WorkingDirectory | Should -Be 'C:\Program Files\ParsecVDisplay'
    }
    It 'runs at the sign-in of that user and repeats every minute' {
        Register-PhParsecTask 'T' 'C:\a\b.exe' 'PC\me'
        $script:registered.Trigger.Kind | Should -Be 'logon'
        $script:registered.Trigger.User | Should -Be 'PC\me'
        $script:registered.Trigger.Repetition.Interval | Should -Be 'PT1M'
    }
    It 'runs as the user, interactively, with the highest rights' {
        Register-PhParsecTask 'T' 'C:\a\b.exe' 'PC\me'
        $script:registered.Principal.UserId | Should -Be 'PC\me'
        "$($script:registered.Principal.LogonType)" | Should -Be 'Interactive'
        "$($script:registered.Principal.RunLevel)" | Should -Be 'Highest'
    }
    It 'never stops the app, never starts a second one, and restarts it' {
        Register-PhParsecTask 'T' 'C:\a\b.exe' 'PC\me'
        $script:registered.Settings.Limit | Should -Be ([TimeSpan]::Zero)
        "$($script:registered.Settings.Multiple)" | Should -Be 'IgnoreNew'
        $script:registered.Settings.RestartCount | Should -Be 999
    }
    It 'replaces a task with the same name' {
        Register-PhParsecTask 'My task' 'C:\a\b.exe' 'PC\me'
        $script:registered.Name | Should -Be 'My task'
        $script:registered.Force | Should -BeTrue
    }
    It 'fails when Windows refuses the task' {
        Mock Register-ScheduledTask -RemoveParameterType Action, Trigger, Principal, Settings { throw 'Access is denied' }
        { Register-PhParsecTask 'T' 'C:\a\b.exe' 'PC\me' } | Should -Throw '*denied*'
    }
    It 'the resolution task runs the saved script hidden with -ApplyResolution, from its folder' {
        Register-PhResolutionTask 'R' 'C:\Program Files\ParsecVDisplay\Enable-ParsecHeadless.ps1' 'PC\me'
        $a = $script:registered.Action
        $a.Execute | Should -Be (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')
        $a.Arguments | Should -Be '-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File "C:\Program Files\ParsecVDisplay\Enable-ParsecHeadless.ps1" -ApplyResolution'
        $a.WorkingDirectory | Should -Be 'C:\Program Files\ParsecVDisplay'
    }
    It 'the resolution task runs once at the sign-in of that user, as that user, without extra rights' {
        Register-PhResolutionTask 'R' 'C:\a\s.ps1' 'PC\me'
        $script:registered.Trigger.Kind | Should -Be 'logon'
        $script:registered.Trigger.User | Should -Be 'PC\me'
        $script:registered.Trigger.Repetition | Should -BeNullOrEmpty
        $script:registered.Principal.UserId | Should -Be 'PC\me'
        "$($script:registered.Principal.LogonType)" | Should -Be 'Interactive'
        "$($script:registered.Principal.RunLevel)" | Should -Be 'Limited'
    }
    It 'the resolution task is stopped after 5 minutes and never runs twice at once' {
        Register-PhResolutionTask 'R' 'C:\a\s.ps1' 'PC\me'
        $script:registered.Settings.Limit | Should -Be (New-TimeSpan -Minutes 5)
        "$($script:registered.Settings.Multiple)" | Should -Be 'IgnoreNew'
    }
    It 'the resolution task replaces one with the same name' {
        Register-PhResolutionTask 'My resolution' 'C:\a\s.ps1' 'PC\me'
        $script:registered.Name | Should -Be 'My resolution'
        $script:registered.Force | Should -BeTrue
    }
    It 'the resolution task fails when Windows refuses it' {
        Mock Register-ScheduledTask -RemoveParameterType Action, Trigger, Principal, Settings { throw 'Access is denied' }
        { Register-PhResolutionTask 'R' 'C:\a\s.ps1' 'PC\me' } | Should -Throw '*denied*'
    }
    It 'deletes an existing task and says so' {
        Mock Get-ScheduledTask { [pscustomobject]@{ TaskName = 'T' } }
        Mock Unregister-ScheduledTask { }
        Unregister-PhParsecTask 'T' | Should -BeTrue
        Should -Invoke Unregister-ScheduledTask -Times 1 -ParameterFilter { $TaskName -eq 'T' }
    }
    It 'returns false when there is no such task' {
        Mock Get-ScheduledTask { }
        Mock Unregister-ScheduledTask { }
        Unregister-PhParsecTask 'T' | Should -BeFalse
        Should -Invoke Unregister-ScheduledTask -Times 0
    }
    It 'fails when the task cannot be deleted' {
        Mock Get-ScheduledTask { [pscustomobject]@{ TaskName = 'T' } }
        Mock Unregister-ScheduledTask { throw 'busy' }
        { Unregister-PhParsecTask 'T' } | Should -Throw '*busy*'
    }
}

Describe 'Invoke-PhMain' {
    BeforeEach {
        Mock Test-PhAdmin { $true }
        Mock Write-Host { }
        Mock Write-Warning { }
        Mock Resolve-PhAccount { [pscustomobject]@{ Sid = 'S-1-5-21-1'; Name = "PC\$User" } }
        Mock Install-PhParsecVdd { Join-Path $TestDrive 'ParsecVDisplay.exe' }
        Mock Set-PhPasswordLess { }
        Mock Enable-PhAutoSignIn { }
        Mock Disable-PhAutoSignIn { }
        Mock Set-PhAppSettings { $true }
        Mock Register-PhParsecTask { }
        Mock Unregister-PhParsecTask { $true }
        Mock Start-ScheduledTask { }
        Mock Set-PhHyperVVideo { if ($Enabled) { 'On' } else { 'Off' } }
        Mock Get-PhHyperVVideo { [pscustomobject]@{ ConfigManagerErrorCode = 0 } }
        Mock Save-PhScriptCopy { Join-Path $InstallDir 'Enable-ParsecHeadless.ps1' }
        Mock Register-PhResolutionTask { }
        Mock Set-PhSavedResolution { $Resolution }
        Mock Get-PhSavedResolution { '2560x1440@60' }
        Mock Invoke-PhApplyResolution { $true }
        Set-Content (Join-Path $TestDrive 'ParsecVDisplay.exe') 'app'
        $n = New-FakeNative
    }
    It 'saves the resolution, saves the script copy next to the app and registers the resolution task' {
        Invoke-PhMain -Credential (New-Cred 'me') -Native $n -Resolution '2560x1440@60' -ResolutionTaskName 'R'
        Should -Invoke Set-PhSavedResolution -Times 1 -ParameterFilter { $Resolution -eq '2560x1440@60' }
        Should -Invoke Save-PhScriptCopy -ParameterFilter { $InstallDir -eq $TestDrive.FullName -or $InstallDir -eq "$TestDrive" }
        Should -Invoke Register-PhResolutionTask -ParameterFilter { $TaskName -eq 'R' -and $ScriptPath -like '*Enable-ParsecHeadless.ps1' -and $UserName -eq 'PC\me' }
        Should -Invoke Start-ScheduledTask -ParameterFilter { $TaskName -eq 'R' }
    }
    It 'starts the resolution task only after the Hyper-V Video adapter is off' {
        $script:order = @()
        Mock Set-PhHyperVVideo { $script:order += 'video'; 'Off' }
        Mock Start-ScheduledTask { $script:order += $TaskName }
        Invoke-PhMain -Credential (New-Cred 'me') -Native $n -TaskName 'T' -ResolutionTaskName 'R'
        $script:order | Should -Be @('T', 'video', 'R')
    }
    It 'keeps the saved resolution when none is given' {
        Invoke-PhMain -Credential (New-Cred 'me') -Native $n
        Should -Invoke Set-PhSavedResolution -Times 0
        Should -Invoke Register-PhResolutionTask -Times 1
        Should -Invoke Write-Host -ParameterFilter { "$Object" -like "*sets 2560x1440@60 on the virtual display*" }
    }
    It 'registers the resolution task but does not start it when no resolution is saved' {
        Mock Get-PhSavedResolution { $null }
        Invoke-PhMain -Credential (New-Cred 'me') -Native $n -ResolutionTaskName 'R'
        Should -Invoke Register-PhResolutionTask -Times 1
        Should -Invoke Start-ScheduledTask -Times 0 -ParameterFilter { $TaskName -eq 'R' }
        Should -Invoke Write-Host -ParameterFilter { "$Object" -like '*sets the saved resolution*' }
    }
    It 'stops before any change for a resolution the driver does not have' {
        foreach ($bad in '1234x567@60', '1920x1080@75', 'big', '1920x1080') {
            { Invoke-PhMain -Credential (New-Cred 'me') -Native $n -Resolution $bad } | Should -Throw
        }
        Should -Invoke Install-PhParsecVdd -Times 0
        Should -Invoke Enable-PhAutoSignIn -Times 0
    }
    It 'warns but succeeds when the resolution task cannot start now' {
        Mock Start-ScheduledTask { throw 'not signed in' } -ParameterFilter { $TaskName -eq 'R' }
        { Invoke-PhMain -Credential (New-Cred 'me') -Native $n -ResolutionTaskName 'R' } | Should -Not -Throw
        Should -Invoke Write-Warning -ParameterFilter { $Message -like '*resolution task was not started*' }
    }
    It 'only sets the resolution with -ApplyResolution, without admin rights or any other change' {
        Mock Test-PhAdmin { $false }
        $screen = [pscustomobject]@{ Fake = 1 }
        Invoke-PhMain -ApplyResolution -Screen $screen
        Should -Invoke Invoke-PhApplyResolution -Times 1 -ParameterFilter { $Screen.Fake -eq 1 }
        Should -Invoke Install-PhParsecVdd -Times 0
        Should -Invoke Register-PhResolutionTask -Times 0
    }
    It '-Remove deletes the resolution task too' {
        Invoke-PhMain -Remove -TaskName 'T' -ResolutionTaskName 'R' -Native $n
        Should -Invoke Unregister-PhParsecTask -ParameterFilter { $TaskName -eq 'R' }
        Should -Invoke Write-Host -ParameterFilter { "$Object" -eq "Deleted the task 'R'." }
    }
    It 'turns the Hyper-V Video adapter off, after the task is there' {
        $script:order = @()
        Mock Register-PhParsecTask { $script:order += 'task' }
        Mock Set-PhHyperVVideo { $script:order += 'video'; 'Off' }
        Invoke-PhMain -Credential (New-Cred 'me') -Native $n
        $script:order | Should -Be @('task', 'video')
        Should -Invoke Set-PhHyperVVideo -Times 1 -ParameterFilter { -not $Enabled }
        Should -Invoke Write-Host -ParameterFilter { "$Object" -like 'Turned off the Hyper-V Video adapter*Remote Desktop*' }
    }
    It 'says nothing about the adapter on a computer without it' {
        Mock Set-PhHyperVVideo { $null }
        Invoke-PhMain -Credential (New-Cred 'me') -Native $n
        Should -Invoke Write-Host -Times 0 -ParameterFilter { "$Object" -like '*Hyper-V Video*' }
    }
    It 'keeps the adapter with -KeepHyperVVideo, and warns that no display is added' {
        Invoke-PhMain -Credential (New-Cred 'me') -Native $n -KeepHyperVVideo
        Should -Invoke Set-PhHyperVVideo -Times 0
        Should -Invoke Write-Warning -ParameterFilter { $Message -like '*stays on*no virtual display*' }
    }
    It 'does not warn with -KeepHyperVVideo when the adapter is already off' {
        Mock Get-PhHyperVVideo { [pscustomobject]@{ ConfigManagerErrorCode = 22 } }
        Invoke-PhMain -Credential (New-Cred 'me') -Native $n -KeepHyperVVideo
        Should -Invoke Write-Warning -Times 0
    }
    It 'leaves the adapter alone when the password is wrong' {
        { Invoke-PhMain -Credential (New-Cred 'me') -Native (New-FakeNative $false) } | Should -Throw
        Should -Invoke Set-PhHyperVVideo -Times 0
    }
    It 'turns the adapter back on with -Remove' {
        Invoke-PhMain -Remove -Native $n
        Should -Invoke Set-PhHyperVVideo -Times 1 -ParameterFilter { $Enabled }
        Should -Invoke Write-Host -ParameterFilter { "$Object" -eq 'The Hyper-V Video adapter is on again.' }
    }
    It '-Remove says nothing about the adapter without one' {
        Mock Set-PhHyperVVideo { $null }
        Invoke-PhMain -Remove -Native $n
        Should -Invoke Write-Host -Times 0 -ParameterFilter { "$Object" -like '*Hyper-V Video*' }
    }
    It 'refuses to run without administrator rights' {
        Mock Test-PhAdmin { $false }
        { Invoke-PhMain -Credential (New-Cred 'me') -Native $n } | Should -Throw '*elevated*'
        Should -Invoke Install-PhParsecVdd -Times 0
    }
    It 'does every step for a local account' {
        Invoke-PhMain -Credential (New-Cred 'me' 'secret') -InstallDir 'C:\x' -TaskName 'T' -Native $n
        $n.Checked | Should -Be @('me', $env:COMPUTERNAME, 'secret')
        Should -Invoke Install-PhParsecVdd -ParameterFilter { $InstallDir -eq 'C:\x' }
        Should -Invoke Set-PhPasswordLess -ParameterFilter { $Value -eq 0 }
        Should -Invoke Enable-PhAutoSignIn -ParameterFilter { $Account.User -eq 'me' -and $Password -eq 'secret' }
        Should -Invoke Set-PhAppSettings -ParameterFilter { $Sid -eq 'S-1-5-21-1' }
        Should -Invoke Register-PhParsecTask -ParameterFilter { $TaskName -eq 'T' -and $UserName -eq 'PC\me' -and $AppExe -like '*ParsecVDisplay.exe' }
        Should -Invoke Start-ScheduledTask -ParameterFilter { $TaskName -eq 'T' }
    }
    It 'checks a Microsoft account password without a domain' {
        Invoke-PhMain -Credential (New-Cred 'me@outlook.com') -Native $n
        $n.Checked[0] | Should -Be 'me@outlook.com'
        $n.Checked[1] | Should -BeNullOrEmpty
    }
    It 'changes nothing when the password is wrong' {
        $bad = New-FakeNative $false
        { Invoke-PhMain -Credential (New-Cred 'me') -Native $bad } | Should -Throw '*did not accept the password*'
        Should -Invoke Install-PhParsecVdd -Times 0
        Should -Invoke Enable-PhAutoSignIn -Times 0
    }
    It 'saves the password unchecked with -SkipCredentialCheck' {
        $bad = New-FakeNative $false
        Invoke-PhMain -Credential (New-Cred 'me') -Native $bad -SkipCredentialCheck
        $bad.Checked | Should -BeNullOrEmpty
        Should -Invoke Enable-PhAutoSignIn -Times 1
    }
    It 'uses the installed app with -SkipInstall' {
        Invoke-PhMain -Credential (New-Cred 'me') -Native $n -SkipInstall -InstallDir $TestDrive
        Should -Invoke Install-PhParsecVdd -Times 0
        Should -Invoke Register-PhParsecTask -ParameterFilter { $AppExe -eq (Join-Path $TestDrive 'ParsecVDisplay.exe') }
    }
    It 'fails with -SkipInstall when the app is not there' {
        { Invoke-PhMain -Credential (New-Cred 'me') -Native $n -SkipInstall -InstallDir (Join-Path $TestDrive 'none') } | Should -Throw '*app was not found*'
        Should -Invoke Enable-PhAutoSignIn -Times 0
    }
    It 'asks for the account when none is given' {
        Mock Get-Credential { New-Cred 'asked' }
        Invoke-PhMain -Native $n
        Should -Invoke Get-Credential -Times 1
        Should -Invoke Register-PhParsecTask -ParameterFilter { $UserName -eq 'PC\asked' }
    }
    It 'stops when the account question is cancelled' {
        Mock Get-Credential { $null }
        { Invoke-PhMain -Native $n } | Should -Throw '*No account*'
    }
    It 'stops on an unknown account' {
        Mock Resolve-PhAccount { throw 'was not found' }
        { Invoke-PhMain -Credential (New-Cred 'ghost') -Native $n } | Should -Throw '*not found*'
        Should -Invoke Install-PhParsecVdd -Times 0
    }
    It 'does not report the app options when they could not be set' {
        Mock Set-PhAppSettings { $false }
        Invoke-PhMain -Credential (New-Cred 'me') -Native $n
        Should -Invoke Write-Host -Times 0 -ParameterFilter { "$Object" -like '*Fallback display*' }
        Should -Invoke Register-PhParsecTask -Times 1
    }
    It 'warns but succeeds when the task cannot start now' {
        Mock Start-ScheduledTask { throw 'not signed in' }
        { Invoke-PhMain -Credential (New-Cred 'me') -Native $n } | Should -Not -Throw
        Should -Invoke Write-Warning -ParameterFilter { $Message -like '*next sign-in*' }
    }
    It 'creates the native helper when none is given' {
        Mock Get-PhNative { New-FakeNative }
        Invoke-PhMain -Credential (New-Cred 'me')
        Should -Invoke Get-PhNative -Times 1
    }
    It 'undoes everything with -Remove' {
        Invoke-PhMain -Remove -TaskName 'T' -Native $n
        Should -Invoke Unregister-PhParsecTask -ParameterFilter { $TaskName -eq 'T' }
        Should -Invoke Disable-PhAutoSignIn -Times 1
        Should -Invoke Set-PhPasswordLess -ParameterFilter { $Value -eq 2 }
        Should -Invoke Install-PhParsecVdd -Times 0
        Should -Invoke Enable-PhAutoSignIn -Times 0
    }
    It '-Remove works when there is no task' {
        Mock Unregister-PhParsecTask { $false }
        Invoke-PhMain -Remove -Native $n
        Should -Invoke Write-Host -Times 0 -ParameterFilter { "$Object" -like 'Deleted the task*' }
        Should -Invoke Disable-PhAutoSignIn -Times 1
    }
}

Describe 'the script file' {
    It 'runs Invoke-PhMain with its parameters when started (an empty task name stops it before any change)' {
        $path = Join-Path $PSScriptRoot '..' 'guest' 'Enable-ParsecHeadless.ps1'
        { & $path -TaskName '' -Remove } | Should -Throw '*TaskName*'
    }
    It 'knows its own text when dot-sourced' { $script:PhSelf | Should -BeLike '*function Invoke-PhMain*' }
    It 'its saved copy runs the resolution step without admin rights (in Windows PowerShell 5.1)' {
        $copy = Save-PhScriptCopy $TestDrive
        $out = & (Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe') -NoProfile -ExecutionPolicy Bypass -Command "& '$copy' -ApplyResolution 6>&1 3>&1" 2>&1
        $LASTEXITCODE | Should -Be 0
        "$out" | Should -Match 'resolution|virtual display'
    }
    It 'is plain ASCII, so Windows PowerShell 5.1 reads it right without a BOM' {
        $bytes = [IO.File]::ReadAllBytes((Join-Path $PSScriptRoot '..' 'guest' 'Enable-ParsecHeadless.ps1'))
        @($bytes | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }
}
