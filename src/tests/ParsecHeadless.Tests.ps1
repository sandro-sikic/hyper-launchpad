BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'guest' 'Enable-ParsecHeadless.ps1')

    # A fake of the native helper: records the secrets it deletes.
    function New-FakeNative {
        $n = [pscustomobject]@{ Deleted = @() }
        Add-Member -InputObject $n -MemberType ScriptMethod -Name DeleteSecret -Value { param($k) $this.Deleted += $k }
        $n
    }

    # A fake screen. The virtual display appears after $After lookups; MakePrimary records its calls and returns $Code.
    function New-FakeScreen([int]$After = 0, $Mode = @(1920, 1080, 60), [string]$Primary = '\\.\DISPLAY1', [int]$Code = 0) {
        $f = [pscustomobject]@{ Calls = 0; After = $After; Mode = $Mode; PrimaryName = $Primary; Code = $Code; Made = @(); Asked = $null }
        Add-Member -InputObject $f -MemberType ScriptMethod -Name Find -Value { param($id) $this.Asked = $id; $this.Calls++; if ($this.Calls -gt $this.After) { '\\.\DISPLAY2' } }
        Add-Member -InputObject $f -MemberType ScriptMethod -Name GetMode -Value { param($d) $this.Mode }
        Add-Member -InputObject $f -MemberType ScriptMethod -Name Primary -Value { $this.PrimaryName }
        Add-Member -InputObject $f -MemberType ScriptMethod -Name MakePrimary -Value { param($d) $this.Made += $d; $this.Code }
        $f
    }

    function Get-RegValue([string]$Key, [string]$Name) { (Get-ItemProperty -LiteralPath $Key -ErrorAction SilentlyContinue).$Name }

    # An uninstall registry entry like the one the installer writes
    function New-InstallEntry([string]$Key, [string]$Version = '1.4.1', [string]$Dir = 'C:\Program Files\ParsecVDA - Always Connected', [string]$Uninstaller) {
        if (-not $PSBoundParameters.ContainsKey('Uninstaller')) { $Uninstaller = "`"$Dir\unins000.exe`"" }
        $k = New-Item -Path $Key -Force
        if ($Version) { New-ItemProperty -LiteralPath $Key -Name DisplayVersion -Value $Version | Out-Null }
        if ($Dir) { New-ItemProperty -LiteralPath $Key -Name InstallLocation -Value "$Dir\" | Out-Null }
        if ($Uninstaller) { New-ItemProperty -LiteralPath $Key -Name UninstallString -Value $Uninstaller | Out-Null }
    }
}

Describe 'Get-PhDependency' {
    BeforeAll { $d = Get-PhDependency }
    It 'pins the version and its download from the project releases' {
        $d.Version | Should -Be '1.4.1'
        $d.Url | Should -BeLike "https://github.com/timminator/ParsecVDA-Always-Connected/releases/download/v$($d.Version)/*"
    }
    It 'downloads the installer for 64-bit Windows' { $d.Url | Should -BeLike '*-setup-x64.exe' }
    It 'saves it under a name without spaces' { $d.FileName | Should -Match '^[A-Za-z0-9.-]+\.exe$' }
    It 'has a 64-digit hex SHA-256' { $d.Sha256 | Should -Match '^[0-9A-F]{64}$' }
    It 'is called by its name' { $d.Name | Should -Be 'ParsecVDA - Always Connected' }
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

Describe 'Get-PhInstall' {
    BeforeEach {
        $root = "TestRegistry:\$([guid]::NewGuid().ToString('N'))"
        $script:PhUninstallKeys = @("$root\Wow\Entry", "$root\Native\Entry")
    }
    It 'reads the version, folder and uninstaller the installer registered' {
        New-InstallEntry $script:PhUninstallKeys[0]
        $i = Get-PhInstall
        $i.Version | Should -Be ([version]'1.4.1')
        $i.Dir | Should -Be 'C:\Program Files\ParsecVDA - Always Connected'
        $i.Uninstaller | Should -Be 'C:\Program Files\ParsecVDA - Always Connected\unins000.exe'
    }
    It 'finds it in the 64-bit view too' {
        New-InstallEntry $script:PhUninstallKeys[1] -Version '2.0'
        (Get-PhInstall).Version | Should -Be ([version]'2.0')
    }
    It 'prefers the first view when both have it' {
        New-InstallEntry $script:PhUninstallKeys[0] -Version '1.4.1'
        New-InstallEntry $script:PhUninstallKeys[1] -Version '9.9'
        (Get-PhInstall).Version | Should -Be ([version]'1.4.1')
    }
    It 'takes the folder from the uninstaller when no folder is registered' {
        New-InstallEntry $script:PhUninstallKeys[0] -Dir '' -Uninstaller '"D:\Apps\AC\unins000.exe"'
        (Get-PhInstall).Dir | Should -Be 'D:\Apps\AC'
    }
    It 'has no version for a version it cannot read' {
        New-InstallEntry $script:PhUninstallKeys[0] -Version 'beta'
        $i = Get-PhInstall
        $i | Should -Not -BeNullOrEmpty
        $i.Version | Should -BeNullOrEmpty
    }
    It 'returns nothing when it is not installed' { Get-PhInstall | Should -BeNullOrEmpty }
}

Describe 'Get-PhServiceState and Wait-PhServiceState' {
    It 'reads the state of the service' {
        Mock Get-Service { [pscustomobject]@{ Status = 'Running' } } -ParameterFilter { $Name -eq 'ParsecVDAAC' }
        Get-PhServiceState | Should -Be 'Running'
    }
    It 'returns nothing without the service' {
        Mock Get-Service { }
        Get-PhServiceState | Should -BeNullOrEmpty
    }
    It 'returns nothing for a real service that does not exist' {
        $script:PhServiceName = 'NoSuchService' + [guid]::NewGuid().ToString('N')
        try { Get-PhServiceState | Should -BeNullOrEmpty } finally { $script:PhServiceName = 'ParsecVDAAC' }
    }
    Context 'waiting' {
        BeforeEach {
            $script:clock = [datetime]'2026-01-01'
            Mock Get-Date { $script:clock }
            Mock Start-Sleep { $script:clock = $script:clock.AddSeconds($Seconds) }
        }
        It 'returns at once when the service is already in that state' {
            Mock Get-PhServiceState { 'Running' }
            Wait-PhServiceState 'Running' 30 | Should -BeTrue
            Should -Invoke Start-Sleep -Times 0
        }
        It 'waits until the service runs' {
            $script:n = 0
            Mock Get-PhServiceState { $script:n++; if ($script:n -gt 3) { 'Running' } else { 'StartPending' } }
            Wait-PhServiceState 'Running' 30 | Should -BeTrue
            Should -Invoke Start-Sleep -Times 3 -Exactly
        }
        It 'waits until the service is gone' {
            $script:n = 0
            Mock Get-PhServiceState { $script:n++; if ($script:n -le 2) { 'Stopped' } }
            Wait-PhServiceState $null 30 | Should -BeTrue
        }
        It 'gives up after the time limit' {
            Mock Get-PhServiceState { 'Stopped' }
            Wait-PhServiceState 'Running' 5 | Should -BeFalse
            Should -Invoke Start-Sleep -Times 5 -Exactly
        }
        It 'property: true exactly when the state is reached within the limit' {
            $rng = New-Object Random 13
            for ($i = 0; $i -lt 60; $i++) {
                $script:n = 0; $script:at = $rng.Next(0, 12); $limit = $rng.Next(0, 10)
                Mock Get-PhServiceState { $script:n++; if ($script:n -gt $script:at) { 'Running' } else { 'Stopped' } }
                Wait-PhServiceState 'Running' $limit | Should -Be ($script:at -le $limit)
            }
        }
    }
}

Describe 'Get-PhInstallerArguments' {
    It 'installs silently, without messages or a restart' {
        $a = Get-PhInstallerArguments $false
        $a | Should -Contain '/VERYSILENT'; $a | Should -Contain '/SUPPRESSMSGBOXES'; $a | Should -Contain '/NORESTART'
    }
    It 'installs the driver when it is missing' { Get-PhInstallerArguments $false | Should -Not -Contain '/MERGETASKS="!install_vdd"' }
    It 'skips the driver step when the driver is there' { Get-PhInstallerArguments $true | Should -Contain '/MERGETASKS="!install_vdd"' }
    It 'has three arguments without the driver step and four with it' {
        @(Get-PhInstallerArguments $false).Count | Should -Be 3
        @(Get-PhInstallerArguments $true).Count | Should -Be 4
    }
    It 'starts every argument with a slash' { Get-PhInstallerArguments $true | ForEach-Object { $_ | Should -BeLike '/*' } }
}

Describe 'Reset-PhFolderAccess' {
    BeforeEach {
        $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory (Join-Path $dir 'sub') -Force | Out-Null
        Set-Content (Join-Path $dir 'sub\a.txt') 'a'
    }
    It 'removes an Everyone: full control entry from the folder and what is in it' {
        $everyone = (New-Object Security.Principal.SecurityIdentifier('S-1-1-0')).Translate([Security.Principal.NTAccount]).Value
        & icacls $dir /grant '*S-1-1-0:(OI)(CI)F' /T /Q | Out-Null
        (Get-Acl $dir).Access | Where-Object { -not $_.IsInherited -and "$($_.IdentityReference)" -eq $everyone } | Should -Not -BeNullOrEmpty
        Reset-PhFolderAccess $dir
        foreach ($p in $dir, (Join-Path $dir 'sub'), (Join-Path $dir 'sub\a.txt')) {
            @((Get-Acl $p).Access | Where-Object { -not $_.IsInherited }).Count | Should -Be 0
        }
    }
    It 'leaves only inherited entries on a folder that had its own' {
        $acl = Get-Acl $dir; $acl.SetAccessRuleProtection($true, $true); Set-Acl $dir $acl
        Reset-PhFolderAccess $dir
        (Get-Acl $dir).AreAccessRulesProtected | Should -BeFalse
    }
    It 'is fine for a folder that has the usual permissions already' { { Reset-PhFolderAccess $dir } | Should -Not -Throw }
    It 'fails for a folder that does not exist' { { Reset-PhFolderAccess (Join-Path $TestDrive 'none') } | Should -Throw '*is missing*' }
    It 'fails for a file' { { Reset-PhFolderAccess (Join-Path $dir 'sub\a.txt') } | Should -Throw '*is missing*' }
    It 'fails when icacls fails' {
        Mock Test-Path { $true }
        { Reset-PhFolderAccess 'Q:\no\such\drive' } | Should -Throw '*icacls exit code*'
    }
}

Describe 'Install-PhAlwaysConnected' {
    BeforeEach {
        $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $setupFile = Join-Path $dir 'setup.exe'
        New-Item -ItemType Directory $dir | Out-Null; Set-Content $setupFile 'installer'
        $dep = Get-PhDependency
        $dep.Url = 'https://example.invalid/setup.exe'
        $dep.Sha256 = (Get-FileHash $setupFile -Algorithm SHA256).Hash
        $script:setupFile = $setupFile
        $script:installed = $null
        Mock Invoke-WebRequest { Copy-Item -LiteralPath $script:setupFile -Destination $OutFile }
        Mock Start-Process { $script:installed = [pscustomobject]@{ Version = [version]'1.4.1'; Dir = 'C:\AC'; Uninstaller = 'C:\AC\unins000.exe' }; [pscustomobject]@{ ExitCode = 0 } }
        Mock Get-PhInstall { $script:installed }
        Mock Get-PhServiceState { if ($script:installed) { 'Running' } }
        Mock Test-PhDriverInstalled { $true }
        Mock Reset-PhFolderAccess { }
        Mock Write-Host { }
    }
    It 'downloads, checks and runs the installer silently, then fixes the folder permissions' {
        $i = Install-PhAlwaysConnected $dep
        $i.Dir | Should -Be 'C:\AC'
        Should -Invoke Start-Process -Times 1 -ParameterFilter { $FilePath -like '*ParsecVDA-Always-Connected-v1.4.1-setup-x64.exe' -and $Wait -and $ArgumentList -contains '/VERYSILENT' }
        Should -Invoke Reset-PhFolderAccess -Times 1 -ParameterFilter { $Dir -eq 'C:\AC' }
    }
    It 'skips the driver step when the driver is there, and installs it when it is not' {
        Install-PhAlwaysConnected $dep | Out-Null
        Should -Invoke Start-Process -ParameterFilter { $ArgumentList -contains '/MERGETASKS="!install_vdd"' }
        $script:installed = $null; $script:drv = 0
        Mock Test-PhDriverInstalled { ($script:drv++) -gt 0 }
        Install-PhAlwaysConnected $dep | Out-Null
        Should -Invoke Start-Process -ParameterFilter { $ArgumentList -notcontains '/MERGETASKS="!install_vdd"' }
    }
    It 'does not install again when this version and its service are there' {
        $script:installed = [pscustomobject]@{ Version = [version]'1.4.1'; Dir = 'C:\AC'; Uninstaller = 'x' }
        Install-PhAlwaysConnected $dep | Out-Null
        Should -Invoke Invoke-WebRequest -Times 0
        Should -Invoke Reset-PhFolderAccess -Times 1
    }
    It 'does not replace a newer version' {
        $script:installed = [pscustomobject]@{ Version = [version]'2.0'; Dir = 'C:\AC'; Uninstaller = 'x' }
        Install-PhAlwaysConnected $dep | Out-Null
        Should -Invoke Start-Process -Times 0
    }
    It 'installs over an older version, one without a version or one whose service is missing' {
        foreach ($script:old in [version]'1.2.1', $null) {
            $script:installed = [pscustomobject]@{ Version = $script:old; Dir = 'C:\AC'; Uninstaller = 'x' }
            Install-PhAlwaysConnected $dep | Out-Null
        }
        Mock Get-PhServiceState { }
        Install-PhAlwaysConnected $dep | Out-Null
        Should -Invoke Start-Process -Times 3 -Exactly
    }
    It 'uses the pinned release when no dependency is given' {
        Mock Invoke-WebRequest { Set-Content -LiteralPath $OutFile -Value 'not the release' }
        { Install-PhAlwaysConnected } | Should -Throw "*$((Get-PhDependency).Url)*expected SHA-256*"
        Should -Invoke Start-Process -Times 0
    }
    It 'refuses a download that does not match the pin' {
        $dep.Sha256 = '0' * 64
        { Install-PhAlwaysConnected $dep } | Should -Throw '*does not match its expected SHA-256*'
        Should -Invoke Start-Process -Times 0
    }
    It 'reports an installer that fails' {
        Mock Start-Process { [pscustomobject]@{ ExitCode = 5 } }
        { Install-PhAlwaysConnected $dep } | Should -Throw '*exit code 5*'
    }
    It 'fails when the installer did not register it' {
        Mock Start-Process { [pscustomobject]@{ ExitCode = 0 } }
        { Install-PhAlwaysConnected $dep } | Should -Throw '*not registered as installed*'
    }
    It 'fails when the driver is still missing afterwards' {
        Mock Test-PhDriverInstalled { $false }
        { Install-PhAlwaysConnected $dep } | Should -Throw '*driver is not installed*'
        Should -Invoke Reset-PhFolderAccess -Times 0
    }
    It 'removes its download folder, also when the download fails' {
        $before = @(Get-ChildItem ([IO.Path]::GetTempPath()) -Filter 'parsec-vda-ac-*' -Directory).Count
        Install-PhAlwaysConnected $dep | Out-Null
        $script:installed = $null
        Mock Invoke-WebRequest { throw 'offline' }
        { Install-PhAlwaysConnected $dep } | Should -Throw '*offline*'
        @(Get-ChildItem ([IO.Path]::GetTempPath()) -Filter 'parsec-vda-ac-*' -Directory).Count | Should -Be $before
    }
}

Describe 'Start-PhService' {
    BeforeEach {
        Mock Set-Service { }
        Mock Start-Service { }
        Mock Write-Host { }
        Mock Wait-PhServiceState { $true }
    }
    It 'sets the service to start with Windows and starts it' {
        Mock Get-PhServiceState { 'Stopped' }
        Start-PhService
        Should -Invoke Set-Service -ParameterFilter { $Name -eq 'ParsecVDAAC' -and "$StartupType" -eq 'Automatic' }
        Should -Invoke Start-Service -Times 1 -ParameterFilter { $Name -eq 'ParsecVDAAC' }
        Should -Invoke Wait-PhServiceState -ParameterFilter { $State -eq 'Running' }
    }
    It 'does not start a service that runs' {
        Mock Get-PhServiceState { 'Running' }
        Start-PhService
        Should -Invoke Start-Service -Times 0
        Should -Invoke Set-Service -Times 1
    }
    It 'fails without the service' {
        Mock Get-PhServiceState { }
        { Start-PhService } | Should -Throw '*is missing*'
        Should -Invoke Set-Service -Times 0
    }
    It 'fails when the service does not start' {
        Mock Get-PhServiceState { 'Stopped' }
        Mock Wait-PhServiceState { $false }
        { Start-PhService } | Should -Throw '*did not start*'
    }
    It 'passes an error of Windows on' {
        Mock Get-PhServiceState { 'Stopped' }
        Mock Start-Service { throw 'Access is denied' }
        { Start-PhService } | Should -Throw '*denied*'
    }
}

Describe 'Uninstall-PhAlwaysConnected' {
    BeforeEach {
        $un = Join-Path $TestDrive 'unins000.exe'; Set-Content $un 'u'
        $script:un = $un
        Mock Get-PhInstall { [pscustomobject]@{ Version = [version]'1.4.1'; Dir = $TestDrive; Uninstaller = $script:un } }
        Mock Start-Process { [pscustomobject]@{ ExitCode = 0 } }
        Mock Wait-PhServiceState { $true }
    }
    It 'runs its uninstaller silently and waits until the service is gone' {
        Uninstall-PhAlwaysConnected | Should -BeTrue
        Should -Invoke Start-Process -Times 1 -ParameterFilter { $FilePath -eq $script:un -and $Wait -and $ArgumentList -contains '/VERYSILENT' }
        Should -Invoke Wait-PhServiceState -ParameterFilter { -not $State }
    }
    It 'returns false when it is not installed' {
        Mock Get-PhInstall { }
        Uninstall-PhAlwaysConnected | Should -BeFalse
        Should -Invoke Start-Process -Times 0
    }
    It 'returns false when no uninstaller is registered' {
        Mock Get-PhInstall { [pscustomobject]@{ Version = $null; Dir = 'C:\x'; Uninstaller = '' } }
        Uninstall-PhAlwaysConnected | Should -BeFalse
    }
    It 'fails when the uninstaller is missing' {
        Mock Get-PhInstall { [pscustomobject]@{ Uninstaller = 'C:\no\such\unins000.exe' } }
        { Uninstall-PhAlwaysConnected } | Should -Throw '*is missing*'
    }
    It 'fails when the uninstaller fails' {
        Mock Start-Process { [pscustomobject]@{ ExitCode = 3 } }
        { Uninstall-PhAlwaysConnected } | Should -Throw '*exit code 3*'
    }
    It 'fails when the service is still there afterwards' {
        Mock Wait-PhServiceState { $false }
        { Uninstall-PhAlwaysConnected } | Should -Throw '*still there*'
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

Describe 'Enable-PhHyperVVideo' {
    BeforeEach { Mock Enable-PnpDevice { } }
    It 'turns an adapter that is off back on' {
        Mock Get-PhHyperVVideo { [pscustomobject]@{ InstanceId = 'VMBUS\X'; ConfigManagerErrorCode = 22 } }
        Enable-PhHyperVVideo | Should -BeTrue
        Should -Invoke Enable-PnpDevice -Times 1 -ParameterFilter { $InstanceId -eq 'VMBUS\X' -and -not $Confirm }
    }
    It 'leaves an adapter that is on' {
        Mock Get-PhHyperVVideo { [pscustomobject]@{ InstanceId = 'VMBUS\X'; ConfigManagerErrorCode = 0 } }
        Enable-PhHyperVVideo | Should -BeFalse
        Should -Invoke Enable-PnpDevice -Times 0
    }
    It 'does nothing without the adapter' {
        Mock Get-PhHyperVVideo { }
        Enable-PhHyperVVideo | Should -BeFalse
        Should -Invoke Enable-PnpDevice -Times 0
    }
    It 'fails when Windows refuses to turn it on' {
        Mock Get-PhHyperVVideo { [pscustomobject]@{ InstanceId = 'VMBUS\X'; ConfigManagerErrorCode = 22 } }
        Mock Enable-PnpDevice { throw 'Access is denied' }
        { Enable-PhHyperVVideo } | Should -Throw '*denied*'
    }
    It 'property: turns it on exactly when it is off' {
        $rng = New-Object Random 9
        for ($i = 0; $i -lt 50; $i++) {
            $script:code = @(0, 22, 43)[$rng.Next(3)]
            Mock Get-PhHyperVVideo { [pscustomobject]@{ InstanceId = 'VMBUS\X'; ConfigManagerErrorCode = $script:code } }
            Enable-PhHyperVVideo | Should -Be ($script:code -eq 22)
        }
    }
}

Describe 'Get-PhScreen' {
    BeforeAll { $s = Get-PhScreen }
    It 'compiles the helper type' { $s.GetType().FullName | Should -Be 'ParsecHeadless.Screen' }
    It 'has Find, Primary, GetMode and MakePrimary' { ($s | Get-Member -Name Find, Primary, GetMode, MakePrimary).Count | Should -Be 4 }
    It 'reuses the type when called again' { (Get-PhScreen).GetType() | Should -Be $s.GetType() }
    It 'finds no display for a monitor that is not there' { $s.Find('NOSUCHMONITOR-' + [guid]::NewGuid().ToString('N')) | Should -BeNullOrEmpty }
    It 'reads no mode and changes nothing for a display that is not there' {
        $s.GetMode('\\.\NOSUCHDISPLAY99') | Should -BeNullOrEmpty
        $s.MakePrimary('\\.\NOSUCHDISPLAY99') | Should -Be -1
    }
    It 'reads a display of this session, and names the main display among them (an empty id finds any monitor)' {
        $d = $s.Find('')
        if ($d) {
            $d | Should -Match '^\\\\\.\\DISPLAY\d+$'
            $m = $s.GetMode($d)
            $m.Count | Should -Be 3; $m[0] | Should -BeGreaterThan 0; $m[1] | Should -BeGreaterThan 0
            $s.Primary() | Should -Match '^\\\\\.\\DISPLAY\d+$'
        } else { $s.Find('PSCCDD0') | Should -BeNullOrEmpty }
    }
}

Describe 'Get-PhVirtualDisplay' {
    It 'returns the display, its mode and whether it is the main display' {
        $d = Get-PhVirtualDisplay (New-FakeScreen -Mode @(2560, 1440, 60) -Primary '\\.\DISPLAY2')
        $d.Device | Should -Be '\\.\DISPLAY2'
        "$($d.Width)x$($d.Height)@$($d.Hz)" | Should -Be '2560x1440@60'
        $d.Primary | Should -BeTrue
    }
    It 'is not the main display when another one is' { (Get-PhVirtualDisplay (New-FakeScreen)).Primary | Should -BeFalse }
    It 'is not the main display when there is none' { (Get-PhVirtualDisplay (New-FakeScreen -Primary $null)).Primary | Should -BeFalse }
    It 'looks for the Parsec monitor' {
        $f = New-FakeScreen
        Get-PhVirtualDisplay $f | Out-Null
        $f.Asked | Should -Be 'PSCCDD0'
    }
    It 'returns nothing without a virtual display' { Get-PhVirtualDisplay (New-FakeScreen -After 1) | Should -BeNullOrEmpty }
    It 'returns nothing when its mode cannot be read' { Get-PhVirtualDisplay (New-FakeScreen -Mode $null) | Should -BeNullOrEmpty }
    It 'uses the real screen when none is given' {
        Mock Get-PhScreen { New-FakeScreen }
        (Get-PhVirtualDisplay).Device | Should -Be '\\.\DISPLAY2'
        Should -Invoke Get-PhScreen -Times 1
    }
}

Describe 'Set-PhVirtualDisplayPrimary' {
    BeforeEach {
        $script:clock = [datetime]'2026-01-01'
        Mock Get-Date { $script:clock }
        Mock Start-Sleep { $script:clock = $script:clock.AddSeconds($Seconds) }
        Mock Write-Host { }
        Mock Write-Warning { }
    }
    It 'makes the virtual display the main display' {
        $f = New-FakeScreen
        Set-PhVirtualDisplayPrimary $f | Should -BeTrue
        $f.Made | Should -Be @('\\.\DISPLAY2')
        Should -Invoke Write-Host -ParameterFilter { "$Object" -like 'Made the Parsec virtual display the main display*' }
    }
    It 'leaves it when it is the main display already' {
        $f = New-FakeScreen -Primary '\\.\DISPLAY2'
        Set-PhVirtualDisplayPrimary $f | Should -BeTrue
        $f.Made.Count | Should -Be 0
    }
    It 'waits for the virtual display to appear' {
        $f = New-FakeScreen -After 4
        Set-PhVirtualDisplayPrimary $f 20 | Should -BeTrue
        Should -Invoke Start-Sleep -Times 4 -Exactly
    }
    It 'gives up when it does not appear in time, and says what to do' {
        $f = New-FakeScreen -After 1000
        Set-PhVirtualDisplayPrimary $f 5 | Should -BeFalse
        $f.Made.Count | Should -Be 0
        Should -Invoke Write-Warning -ParameterFilter { $Message -like '*no Parsec virtual display in this session*Settings > Display*' }
    }
    It 'reports a change Windows refuses' {
        Set-PhVirtualDisplayPrimary (New-FakeScreen -Code -2) | Should -BeFalse
        Should -Invoke Write-Warning -ParameterFilter { $Message -like '*code -2*' }
    }
    It 'uses the real screen when none is given' {
        Mock Get-PhScreen { New-FakeScreen -Primary '\\.\DISPLAY2' }
        Set-PhVirtualDisplayPrimary | Should -BeTrue
        Should -Invoke Get-PhScreen -Times 1
    }
    It 'property: the display is the main one exactly when it appears in time' {
        $rng = New-Object Random 77
        for ($i = 0; $i -lt 40; $i++) {
            $after = $rng.Next(0, 8); $limit = $rng.Next(0, 10)
            $f = New-FakeScreen -After $after
            Set-PhVirtualDisplayPrimary $f $limit | Should -Be ($after -le $limit)
            $f.Made.Count | Should -Be $(if ($after -le $limit) { 1 } else { 0 })
        }
    }
}

Describe 'Get-PhNative' {
    BeforeAll { $n = Get-PhNative }
    It 'compiles the helper type' { 'ParsecHeadless.Native' -as [type] | Should -Not -BeNullOrEmpty }
    It 'returns an object with DeleteSecret' {
        $n.GetType().FullName | Should -Be 'ParsecHeadless.Native'
        ($n | Get-Member -Name DeleteSecret).Count | Should -Be 1
    }
    It 'reuses the type when called again' { (Get-PhNative).GetType() | Should -Be $n.GetType() }
    It 'deleting a secret that is not there is fine as administrator, and refused otherwise' {
        $name = 'ParsecHeadlessMissing' + [guid]::NewGuid().ToString('N')
        if (Test-PhAdmin) { { $n.DeleteSecret($name) } | Should -Not -Throw } else { { $n.DeleteSecret($name) } | Should -Throw }
    }
    It 'fails for an empty name as non-administrator, or deletes nothing as administrator' {
        if (Test-PhAdmin) { { $n.DeleteSecret('ParsecHeadlessEmpty') } | Should -Not -Throw } else { { $n.DeleteSecret('') } | Should -Throw }
    }
}

Describe 'what older versions set up' {
    BeforeEach {
        $root = "TestRegistry:\$([guid]::NewGuid().ToString('N'))"
        $script:PhWinlogonKey = "$root\Winlogon"
        $script:PhPasswordLessKey = "$root\PasswordLess\Device"
        $script:PhLegacySettingsKey = "$root\HyperLaunchpad\ParsecVdd"
        New-Item -Path $script:PhWinlogonKey -Force | Out-Null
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

    Context 'Disable-PhAutoSignIn' {
        It 'turns auto sign-in off and deletes the secret and a plain-text password' {
            New-ItemProperty -Path $script:PhWinlogonKey -Name AutoAdminLogon -Value '1' | Out-Null
            New-ItemProperty -Path $script:PhWinlogonKey -Name DefaultPassword -Value 'old' | Out-Null
            $n = New-FakeNative
            Disable-PhAutoSignIn $n
            Get-RegValue $script:PhWinlogonKey 'AutoAdminLogon' | Should -Be '0'
            $n.Deleted | Should -Be @('DefaultPassword')
            (Get-ItemProperty $script:PhWinlogonKey).PSObject.Properties.Name | Should -Not -Contain 'DefaultPassword'
        }
        It 'keeps the user name, so the sign-in screen still suggests it' {
            New-ItemProperty -Path $script:PhWinlogonKey -Name DefaultUserName -Value 'me' | Out-Null
            Disable-PhAutoSignIn (New-FakeNative)
            Get-RegValue $script:PhWinlogonKey 'DefaultUserName' | Should -Be 'me'
        }
        It 'is fine when auto sign-in was never on' {
            { Disable-PhAutoSignIn (New-FakeNative) } | Should -Not -Throw
            Get-RegValue $script:PhWinlogonKey 'AutoAdminLogon' | Should -Be '0'
        }
        It 'writes the value as a string' {
            Disable-PhAutoSignIn (New-FakeNative)
            (Get-Item $script:PhWinlogonKey).GetValueKind('AutoAdminLogon') | Should -Be 'String'
        }
        It 'fails when the secret cannot be deleted' {
            $n = New-FakeNative
            Add-Member -InputObject $n -MemberType ScriptMethod -Name DeleteSecret -Value { throw 'Access is denied' } -Force
            { Disable-PhAutoSignIn $n } | Should -Throw '*denied*'
        }
    }

    Context 'Restore-PhPasswordLess' {
        It 'creates the key and sets the Windows default 2' {
            Restore-PhPasswordLess
            Get-RegValue $script:PhPasswordLessKey 'DevicePasswordLessBuildVersion' | Should -Be 2
        }
        It 'replaces the 0 that older versions set' {
            New-Item -Path $script:PhPasswordLessKey -Force | New-ItemProperty -Name DevicePasswordLessBuildVersion -Value 0 -PropertyType DWord | Out-Null
            Restore-PhPasswordLess
            Get-RegValue $script:PhPasswordLessKey 'DevicePasswordLessBuildVersion' | Should -Be 2
        }
        It 'writes a DWORD' {
            Restore-PhPasswordLess
            (Get-Item $script:PhPasswordLessKey).GetValueKind('DevicePasswordLessBuildVersion') | Should -Be 'DWord'
        }
        It 'keeps the other values of the key' {
            New-Item -Path $script:PhPasswordLessKey -Force | New-ItemProperty -Name Other -Value 5 | Out-Null
            Restore-PhPasswordLess
            Get-RegValue $script:PhPasswordLessKey 'Other' | Should -Be 5
        }
        It 'can run twice' { { Restore-PhPasswordLess; Restore-PhPasswordLess } | Should -Not -Throw }
    }

    Context 'Get-PhLegacyTasks' {
        It 'lists the old tasks that are there' {
            Mock Get-ScheduledTask { [pscustomobject]@{ TaskName = $TaskName } } -ParameterFilter { $TaskName -eq 'Parsec VDD (headless)' }
            Mock Get-ScheduledTask { } -ParameterFilter { $TaskName -eq 'Parsec VDD (resolution)' }
            Get-PhLegacyTasks | Should -Be @('Parsec VDD (headless)')
        }
        It 'lists both when both are there' {
            Mock Get-ScheduledTask { [pscustomobject]@{ TaskName = $TaskName } }
            @(Get-PhLegacyTasks).Count | Should -Be 2
        }
        It 'lists none when none are there' {
            Mock Get-ScheduledTask { }
            @(Get-PhLegacyTasks).Count | Should -Be 0
        }
        It 'asks only for the old task names' {
            Mock Get-ScheduledTask { }
            Get-PhLegacyTasks | Out-Null
            Should -Invoke Get-ScheduledTask -Times 2 -Exactly
            Should -Invoke Get-ScheduledTask -ParameterFilter { $TaskName -in @('Parsec VDD (headless)', 'Parsec VDD (resolution)') } -Times 2 -Exactly
        }
        It 'finds no such task on this computer' { @(Get-PhLegacyTasks) | Should -Not -Contain 'something else' }
    }

    Context 'Remove-PhLegacySetup' {
        BeforeEach {
            Mock Get-PhLegacyTasks { @('Parsec VDD (headless)', 'Parsec VDD (resolution)') }
            Mock Unregister-ScheduledTask { }
            Mock Get-Process { } -ParameterFilter { $Name -eq 'ParsecVDisplay' }
            Mock Enable-PhHyperVVideo { $false }
            Mock Write-Host { }
            New-ItemProperty -Path $script:PhWinlogonKey -Name AutoAdminLogon -Value '1' | Out-Null
            New-Item -Path $script:PhLegacySettingsKey -Force | Out-Null
        }
        It 'deletes the old tasks, auto sign-in, its password and saved settings' {
            $n = New-FakeNative
            Remove-PhLegacySetup $n | Should -BeTrue
            Should -Invoke Unregister-ScheduledTask -Times 2 -Exactly
            Get-RegValue $script:PhWinlogonKey 'AutoAdminLogon' | Should -Be '0'
            $n.Deleted | Should -Contain 'DefaultPassword'
            Get-RegValue $script:PhPasswordLessKey 'DevicePasswordLessBuildVersion' | Should -Be 2
            Test-Path $script:PhLegacySettingsKey | Should -BeFalse
        }
        It 'stops the Parsec VDD app the old task kept running' {
            Mock Get-Process { [pscustomobject]@{ Name = 'ParsecVDisplay' } } -ParameterFilter { $Name -eq 'ParsecVDisplay' }
            Mock Stop-Process { }
            Remove-PhLegacySetup (New-FakeNative) | Out-Null
            Should -Invoke Stop-Process -Times 1
        }
        It 'leaves auto sign-in alone when there is no old setup' {
            Mock Get-PhLegacyTasks { @() }
            Remove-PhLegacySetup (New-FakeNative) | Should -BeFalse
            Get-RegValue $script:PhWinlogonKey 'AutoAdminLogon' | Should -Be '1'
            Should -Invoke Unregister-ScheduledTask -Times 0
        }
        It 'turns Hyper-V Video back on, also without an old setup' {
            Mock Get-PhLegacyTasks { @() }
            Mock Enable-PhHyperVVideo { $true }
            Remove-PhLegacySetup (New-FakeNative) | Should -BeTrue
            Should -Invoke Write-Host -ParameterFilter { "$Object" -eq 'Turned the Hyper-V Video adapter back on.' }
        }
        It 'creates the native helper when none is given' {
            Mock Get-PhNative { New-FakeNative }
            Remove-PhLegacySetup | Out-Null
            Should -Invoke Get-PhNative -Times 1
        }
        It 'fails when a task cannot be deleted, before touching sign-in' {
            Mock Unregister-ScheduledTask { throw 'busy' }
            { Remove-PhLegacySetup (New-FakeNative) } | Should -Throw '*busy*'
            Get-RegValue $script:PhWinlogonKey 'AutoAdminLogon' | Should -Be '1'
        }
    }
}

Describe 'Get-PhVbCable' {
    BeforeAll { $d = Get-PhVbCable }
    It 'pins the package from the official download site' {
        $d.Url | Should -Be 'https://download.vb-audio.com/Download_CABLE/VBCABLE_Driver_Pack46.zip'
        $d.Url | Should -BeLike "*/$($d.FileName)"
        $d.Url | Should -BeLike "*Pack$($d.Version).zip"
    }
    It 'has a 64-digit hex SHA-256' { $d.Sha256 | Should -Match '^[0-9A-F]{64}$' }
    It 'credits VB-Audio Software (Vincent Burel) and links vb-cable.com' {
        $d.Author | Should -Be 'VB-Audio Software (Vincent Burel)'
        $d.Website | Should -Be 'https://vb-cable.com'
    }
    It 'names the 64-bit setup, its signer and its playback device' {
        $d.Setup | Should -Be 'VBCABLE_Setup_x64.exe'
        $d.Signer | Should -Be 'BUREL VINCENT Entrepreneur individuel'
        $d.Device | Should -Be 'CABLE Input'
    }
    It 'returns a new object each time, so changing one does not change the pin' {
        $a = Get-PhVbCable; $a.Sha256 = 'x'
        (Get-PhVbCable).Sha256 | Should -Not -Be 'x'
    }
}

Describe 'Test-PhVbCableSignature' {
    BeforeAll {
        $file = Join-Path $TestDrive 'VBCABLE_Setup_x64.exe'; Set-Content $file 'x'
        function New-Sig([string]$Status, [string]$Subject) { [pscustomobject]@{ Status = $Status; SignerCertificate = [pscustomobject]@{ Subject = $Subject } } }
        $real = 'CN=BUREL VINCENT Entrepreneur individuel, O=BUREL VINCENT Entrepreneur individuel, STREET=21 avenue des Marguerites, L=Eymet, C=FR'
    }
    It 'accepts the author signature, as on the real setup' {
        Mock Get-AuthenticodeSignature { New-Sig 'Valid' $real }
        Test-PhVbCableSignature $file | Should -BeTrue
    }
    It 'refuses a signature of another publisher' {
        Mock Get-AuthenticodeSignature { New-Sig 'Valid' 'CN=x, O=Someone Else' }
        Test-PhVbCableSignature $file | Should -BeFalse
    }
    It 'refuses the author name when the signature is not valid' {
        foreach ($script:st in 'HashMismatch', 'NotTrusted', 'NotSigned') {
            Mock Get-AuthenticodeSignature { New-Sig $script:st $real }
            Test-PhVbCableSignature $file | Should -BeFalse
        }
    }
    It 'uses the signer of the dependency it is given' {
        Mock Get-AuthenticodeSignature { New-Sig 'Valid' 'O=Other Author' }
        Test-PhVbCableSignature $file ([pscustomobject]@{ Signer = 'Other Author' }) | Should -BeTrue
    }
    It 'refuses a missing file or a folder without checking a signature' {
        Mock Get-AuthenticodeSignature { New-Sig 'Valid' $real }
        Test-PhVbCableSignature (Join-Path $TestDrive 'none.exe') | Should -BeFalse
        Test-PhVbCableSignature $TestDrive | Should -BeFalse
        Should -Invoke Get-AuthenticodeSignature -Times 0
    }
    It 'refuses a real unsigned file and a real file signed by Microsoft' {
        Test-PhVbCableSignature $file | Should -BeFalse
        Test-PhVbCableSignature (Join-Path $env:windir 'System32\reg.exe') | Should -BeFalse
    }
}

Describe 'Test-PhVbCableDriver' {
    It 'is true for a device with its hardware id' {
        Mock Get-PnpDevice { [pscustomobject]@{ HardwareID = @('VBAudioVACWDM'); FriendlyName = 'x' } }
        Test-PhVbCableDriver | Should -BeTrue
    }
    It 'is true for a device with its name' {
        Mock Get-PnpDevice { [pscustomobject]@{ HardwareID = $null; FriendlyName = 'VB-Audio Virtual Cable' } }
        Test-PhVbCableDriver | Should -BeTrue
    }
    It 'is false for other sound devices' {
        Mock Get-PnpDevice { [pscustomobject]@{ HardwareID = @('ROOT\x'); FriendlyName = 'Parsec Virtual Audio' }; [pscustomobject]@{ HardwareID = @('y'); FriendlyName = 'Steam Streaming Speakers' } }
        Test-PhVbCableDriver | Should -BeFalse
    }
    It 'is false without sound devices' {
        Mock Get-PnpDevice { }
        Test-PhVbCableDriver | Should -BeFalse
    }
    It 'asks for sound devices, also ones that need a restart' {
        Mock Get-PnpDevice { }
        Test-PhVbCableDriver | Out-Null
        Should -Invoke Get-PnpDevice -ParameterFilter { $Class -eq 'MEDIA' -and -not $PresentOnly }
    }
}

Describe 'Get-PhAudio' {
    BeforeAll { $a = Get-PhAudio }
    It 'compiles the helper type' { $a.GetType().FullName | Should -Be 'ParsecHeadless.Audio' }
    It 'has GetPlaybackDevices and SetDefault' { ($a | Get-Member -Name GetPlaybackDevices, SetDefault).Count | Should -Be 2 }
    It 'reuses the type when called again' { (Get-PhAudio).GetType() | Should -Be $a.GetType() }
    It 'lists the playback devices of this computer, at most one of them the default' {
        $list = @($a.GetPlaybackDevices())
        @($list | Where-Object { $_.IsDefault }).Count | Should -BeLessOrEqual 1
        foreach ($d in $list) { $d.Id | Should -Not -BeNullOrEmpty }
    }
    It 'refuses a device that does not exist (and changes nothing)' {
        $a.SetDefault('{0.0.0.00000000}.{00000000-0000-0000-0000-000000000000}') | Should -Not -Be 0
    }
}

Describe 'Get-PhPlaybackDevices and Get-PhSpeakers' {
    BeforeAll {
        function New-Dev([string]$Name, [bool]$Default = $false) { [pscustomobject]@{ Id = "id-$Name"; Name = $Name; IsDefault = $Default } }
        function New-FakeAudio($Devices) {
            $f = [pscustomobject]@{ Devices = $Devices; Set = @(); Code = 0 }
            Add-Member -InputObject $f -MemberType ScriptMethod -Name GetPlaybackDevices -Value { $this.Devices }
            Add-Member -InputObject $f -MemberType ScriptMethod -Name SetDefault -Value { param($id) $this.Set += $id; $this.Code }
            $f
        }
    }
    BeforeEach { Mock Test-PhVbCableDriver { $true } }
    It 'lists the devices of the audio helper' {
        $l = Get-PhPlaybackDevices (New-FakeAudio @((New-Dev 'A'), (New-Dev 'B' $true)))
        $l.Count | Should -Be 2; $l[1].IsDefault | Should -BeTrue
    }
    It 'uses the real audio helper when none is given' {
        Mock Get-PhAudio { New-FakeAudio @(New-Dev 'X') }
        (Get-PhPlaybackDevices)[0].Name | Should -Be 'X'
    }
    It 'finds CABLE Input and the default device' {
        $s = Get-PhSpeakers (New-FakeAudio @((New-Dev 'Speakers (Steam Streaming Speakers)' $true), (New-Dev 'CABLE Input (VB-Audio Virtual Cable)')))
        $s.Driver | Should -BeTrue
        $s.Cable.Name | Should -Be 'CABLE Input (VB-Audio Virtual Cable)'
        $s.Default.Name | Should -Be 'Speakers (Steam Streaming Speakers)'
    }
    It 'does not take the 16-channel cable or a look-alike for CABLE Input' {
        $s = Get-PhSpeakers (New-FakeAudio @((New-Dev 'CABLE In 16 Ch (VB-Audio Virtual Cable)'), (New-Dev 'My CABLE Input')))
        $s.Cable | Should -BeNullOrEmpty
    }
    It 'has no cable and no default without devices, or when they cannot be read' {
        $s = Get-PhSpeakers (New-FakeAudio @())
        $s.Cable | Should -BeNullOrEmpty; $s.Default | Should -BeNullOrEmpty
        Mock Get-PhPlaybackDevices { throw 'no audio' }
        (Get-PhSpeakers (New-FakeAudio @())).Cable | Should -BeNullOrEmpty
    }
    It 'reports a driver without its device (before the restart)' {
        $s = Get-PhSpeakers (New-FakeAudio @(New-Dev 'Speakers' $true))
        $s.Driver | Should -BeTrue; $s.Cable | Should -BeNullOrEmpty
    }
    It 'property: Cable is the first device whose name starts with CABLE Input, Default the one marked default' {
        $rng = New-Object Random 46
        $names = @('CABLE Input (VB-Audio Virtual Cable)', 'CABLE In 16 Ch (VB-Audio Virtual Cable)', 'Speakers (Steam Streaming Speakers)', 'Remote Audio', 'CABLE Input 2')
        for ($i = 0; $i -lt 100; $i++) {
            $n = $rng.Next(0, 5); $def = $rng.Next(-1, $n)
            $devs = @(for ($j = 0; $j -lt $n; $j++) { New-Dev "$($names[$rng.Next($names.Count)])#$j" ($j -eq $def) })
            $s = Get-PhSpeakers (New-FakeAudio $devs)
            $expected = @($devs | Where-Object { $_.Name -like 'CABLE Input*' })[0]
            "$($s.Cable.Id)" | Should -Be "$($expected.Id)"
            "$($s.Default.Id)" | Should -Be "$(@($devs | Where-Object IsDefault)[0].Id)"
        }
    }

    Context 'Set-PhSpeakersDefault' {
        BeforeEach { Mock Write-Host { }; Mock Write-Warning { } }
        It 'makes CABLE Input the default' {
            $a = New-FakeAudio @((New-Dev 'Speakers' $true), (New-Dev 'CABLE Input (VB-Audio Virtual Cable)'))
            Set-PhSpeakersDefault $a | Should -BeTrue
            $a.Set | Should -Be @('id-CABLE Input (VB-Audio Virtual Cable)')
            Should -Invoke Write-Host -ParameterFilter { "$Object" -like 'Made CABLE Input*default*Parsec*' }
        }
        It 'leaves it when it is the default already' {
            $a = New-FakeAudio @(New-Dev 'CABLE Input (VB-Audio Virtual Cable)' $true)
            Set-PhSpeakersDefault $a | Should -BeTrue
            $a.Set.Count | Should -Be 0
        }
        It 'asks for a restart when the driver is there but the device is not' {
            Set-PhSpeakersDefault (New-FakeAudio @()) | Should -BeFalse
            Should -Invoke Write-Warning -ParameterFilter { $Message -like '*Restart the VM*Make default*' }
        }
        It 'says when VB-CABLE is not installed' {
            Mock Test-PhVbCableDriver { $false }
            Set-PhSpeakersDefault (New-FakeAudio @()) | Should -BeFalse
            Should -Invoke Write-Warning -ParameterFilter { $Message -eq 'VB-CABLE is not installed.' }
        }
        It 'fails with the code Windows gives' {
            $a = New-FakeAudio @(New-Dev 'CABLE Input')
            $a.Code = -2147023728
            { Set-PhSpeakersDefault $a } | Should -Throw '*did not make CABLE Input the default*0x80070490*'
        }
        It 'uses the real audio helper when none is given' {
            Mock Get-PhAudio { New-FakeAudio @(New-Dev 'CABLE Input' $true) }
            Set-PhSpeakersDefault | Should -BeTrue
            Should -Invoke Get-PhAudio -Times 1
        }
    }
}

Describe 'Install-PhVbCable' {
    BeforeEach {
        $dir = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory (Join-Path $dir 'content') -Force | Out-Null
        Set-Content (Join-Path $dir 'content\VBCABLE_Setup_x64.exe') 'setup'
        Set-Content (Join-Path $dir 'content\readme.txt') 'readme'
        $zip = Join-Path $dir 'pack.zip'
        Compress-Archive -Path (Join-Path $dir 'content\*') -DestinationPath $zip
        $script:zip = $zip
        $dep = Get-PhVbCable
        $dep.Url = 'https://example.invalid/pack.zip'
        $dep.Sha256 = (Get-FileHash $zip -Algorithm SHA256).Hash
        $script:driver = $false
        Mock Invoke-WebRequest { Copy-Item -LiteralPath $script:zip -Destination $OutFile }
        Mock Test-PhVbCableSignature { $true }
        Mock Start-Process { $script:driver = $true }
        Mock Test-PhVbCableDriver { $script:driver }
        Mock Set-PhSpeakersDefault { $true }
        Mock Write-Host { }
    }
    It 'downloads, checks, unpacks and runs the setup with its own window, then makes the cable the default' {
        Install-PhVbCable $dep
        Should -Invoke Test-PhVbCableSignature -ParameterFilter { $Path -like '*\pack\VBCABLE_Setup_x64.exe' }
        Should -Invoke Start-Process -Times 1 -ParameterFilter { $FilePath -like '*\pack\VBCABLE_Setup_x64.exe' -and $Wait -and -not $ArgumentList -and $WorkingDirectory -like '*\pack' }
        Should -Invoke Set-PhSpeakersDefault -Times 1
    }
    It 'credits the author and says it is donationware' {
        Install-PhVbCable $dep
        Should -Invoke Write-Host -ParameterFilter { "$Object" -like '*by VB-Audio Software (Vincent Burel)*' }
        Should -Invoke Write-Host -ParameterFilter { "$Object" -like '*donationware*https://vb-cable.com*' }
    }
    It 'uses the pinned package when no dependency is given' {
        Mock Invoke-WebRequest { Set-Content -LiteralPath $OutFile -Value 'not the package' }
        { Install-PhVbCable } | Should -Throw "*$((Get-PhVbCable).Url)*expected SHA-256*"
        Should -Invoke Start-Process -Times 0
    }
    It 'refuses a download that does not match the pin' {
        $dep.Sha256 = '0' * 64
        { Install-PhVbCable $dep } | Should -Throw '*does not match its expected SHA-256*'
        Should -Invoke Start-Process -Times 0
    }
    It 'refuses a setup that is not signed by the author' {
        Mock Test-PhVbCableSignature { $false }
        { Install-PhVbCable $dep } | Should -Throw '*not validly signed by BUREL VINCENT*'
        Should -Invoke Start-Process -Times 0
    }
    It 'fails when the setup was cancelled (no driver afterwards)' {
        Mock Start-Process { }
        { Install-PhVbCable $dep } | Should -Throw '*driver is not installed*cancelled*'
        Should -Invoke Set-PhSpeakersDefault -Times 0
    }
    It 'removes its download folder, also when the download fails' {
        $before = @(Get-ChildItem ([IO.Path]::GetTempPath()) -Filter 'vb-cable-*' -Directory).Count
        Install-PhVbCable $dep
        Mock Invoke-WebRequest { throw 'offline' }
        { Install-PhVbCable $dep } | Should -Throw '*offline*'
        @(Get-ChildItem ([IO.Path]::GetTempPath()) -Filter 'vb-cable-*' -Directory).Count | Should -Be $before
    }
    It 'passes the audio helper on' {
        Install-PhVbCable $dep ([pscustomobject]@{ A = 1 })
        Should -Invoke Set-PhSpeakersDefault -ParameterFilter { $Audio.A -eq 1 }
    }
}

Describe 'Invoke-PhMain' {
    BeforeEach {
        Mock Test-PhAdmin { $true }
        Mock Write-Host { }
        $script:order = @()
        Mock Remove-PhLegacySetup { $script:order += 'legacy'; $false }
        Mock Install-PhAlwaysConnected { $script:order += 'install'; [pscustomobject]@{ Dir = 'C:\AC' } }
        Mock Start-PhService { $script:order += 'service' }
        Mock Set-PhVirtualDisplayPrimary { $script:order += 'primary'; $true }
        Mock Uninstall-PhAlwaysConnected { $true }
    }
    It 'refuses to run without administrator rights' {
        Mock Test-PhAdmin { $false }
        { Invoke-PhMain } | Should -Throw '*elevated*'
        Should -Invoke Install-PhAlwaysConnected -Times 0
        { Invoke-PhMain -Remove } | Should -Throw '*elevated*'
        Should -Invoke Uninstall-PhAlwaysConnected -Times 0
    }
    It 'removes the old setup, installs, starts the service and makes the display the main one, in that order' {
        Invoke-PhMain
        $script:order | Should -Be @('legacy', 'install', 'service', 'primary')
    }
    It 'passes the dependency, the native helper and the screen on' {
        $dep = [pscustomobject]@{ Name = 'x' }; $nat = [pscustomobject]@{ N = 1 }; $scr = [pscustomobject]@{ S = 1 }
        Invoke-PhMain -Dependency $dep -Native $nat -Screen $scr
        Should -Invoke Install-PhAlwaysConnected -ParameterFilter { $Dependency.Name -eq 'x' }
        Should -Invoke Remove-PhLegacySetup -ParameterFilter { $Native.N -eq 1 }
        Should -Invoke Set-PhVirtualDisplayPrimary -ParameterFilter { $Screen.S -eq 1 }
    }
    It 'stops when the install fails, before the service' {
        Mock Install-PhAlwaysConnected { throw 'bad download' }
        { Invoke-PhMain } | Should -Throw '*bad download*'
        Should -Invoke Start-PhService -Times 0
    }
    It 'succeeds when the display cannot be made the main one (from PowerShell Direct)' {
        Mock Set-PhVirtualDisplayPrimary { $false }
        { Invoke-PhMain } | Should -Not -Throw
    }
    It 'uninstalls with -Remove, and changes nothing else' {
        Invoke-PhMain -Remove
        Should -Invoke Uninstall-PhAlwaysConnected -Times 1
        Should -Invoke Write-Host -ParameterFilter { "$Object" -like 'Uninstalled*driver is still installed*' }
        Should -Invoke Install-PhAlwaysConnected -Times 0
        Should -Invoke Remove-PhLegacySetup -Times 0
    }
    It '-Remove says so when it is not installed' {
        Mock Uninstall-PhAlwaysConnected { $false }
        Invoke-PhMain -Remove
        Should -Invoke Write-Host -ParameterFilter { "$Object" -like '*is not installed*' }
    }
}

Describe 'the script file' {
    BeforeAll { $path = Join-Path $PSScriptRoot '..' 'guest' 'Enable-ParsecHeadless.ps1' }
    It 'runs Invoke-PhMain with its parameters when started (-Remove changes nothing where it is not installed)' {
        if (Get-PhInstall) { throw 'ParsecVDA - Always Connected is installed on this computer; this test would uninstall it.' }
        if (Test-PhAdmin) { & $path -Remove 6>&1 | Out-String | Should -BeLike '*is not installed*' }
        else { { & $path -Remove } | Should -Throw '*elevated*' }
    }
    It 'has only the -Remove parameter' {
        (Get-Command $path).Parameters.Keys | Where-Object { $_ -notin [Management.Automation.PSCmdlet]::CommonParameters } | Should -Be @('Remove')
    }
    It 'is plain ASCII, so Windows PowerShell 5.1 reads it right without a BOM' {
        @([IO.File]::ReadAllBytes($path) | Where-Object { $_ -gt 127 }).Count | Should -Be 0
    }
    It 'has no syntax errors' {
        $errors = $null
        [void][Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$errors)
        $errors.Count | Should -Be 0
    }
    It 'pins a SHA-256 that matches the published installer (checked when it is downloaded)' {
        (Get-PhDependency).Sha256 | Should -Be '76F25589CCA93F8E98C3D0782BB7D4225440CBD996796061895093A060FFD3F3'
    }
}
