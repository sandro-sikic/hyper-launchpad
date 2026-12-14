BeforeAll {
    # Stubs for Windows-only commands so they can be mocked on any OS
    foreach ($n in 'Get-VM', 'Get-VMNetworkAdapter', 'Get-VMSwitch', 'Get-VMGpuPartitionAdapter',
                   'Add-VMGpuPartitionAdapter', 'Set-VMGpuPartitionAdapter', 'Set-VM', 'Get-CimInstance',
                   'Get-VMHardDiskDrive', 'Mount-VHD', 'Dismount-VHD', 'Start-VM', 'Stop-VM',
                   'New-SelfSignedCertificate', 'robocopy', 'reg.exe', 'rdpsign.exe', 'Remove-VMGpuPartitionAdapter',
                   'Resume-VM', 'Get-VHD') {
        Set-Item -Path "function:global:$n" -Value ([scriptblock]::Create('')) -Force
    }
    Set-Item -Path 'function:global:Get-Partition' -Force -Value ([scriptblock]::Create('param($DiskNumber, $PartitionNumber)'))
    foreach ($n in 'Get-Disk', 'Set-Disk', 'Add-PartitionAccessPath') {
        Set-Item -Path "function:global:$n" -Force -Value ([scriptblock]::Create(
            'param([Parameter(ValueFromPipeline)]$InputObject, $IsOffline, $IsReadOnly, [switch]$AssignDriveLetter) process {}'))
    }
    # Task Scheduler cmdlets (ScheduledTasks module), with the parameters the app uses. Only where the real ones are
    # missing (not Windows), and removed again in AfterAll: other test files mock the real ones with more parameters.
    $script:taskStubs = @{
        'Get-ScheduledTask'            = '[CmdletBinding()] param($TaskName)'
        'Unregister-ScheduledTask'     = '[CmdletBinding(SupportsShouldProcess)] param($TaskName)'
        'Register-ScheduledTask'       = '[CmdletBinding()] param($TaskName, $Action, $Trigger, $Principal, $Settings, $Description, [switch]$Force)'
        'New-ScheduledTaskAction'      = '[CmdletBinding()] param($Execute, $Argument, $WorkingDirectory)'
        'New-ScheduledTaskTrigger'     = '[CmdletBinding()] param([switch]$AtLogOn, $User)'
        'New-ScheduledTaskPrincipal'   = '[CmdletBinding()] param($UserId, $LogonType, $RunLevel)'
        'New-ScheduledTaskSettingsSet' = '[CmdletBinding()] param([switch]$AllowStartIfOnBatteries, [switch]$DontStopIfGoingOnBatteries, $ExecutionTimeLimit, $MultipleInstances)'
    }
    $script:taskStubbed = @($script:taskStubs.Keys | Where-Object { -not (Get-Command $_ -ErrorAction SilentlyContinue) })
    foreach ($n in $script:taskStubbed) { Set-Item -Path "function:global:$n" -Force -Value ([scriptblock]::Create($script:taskStubs[$n])) }
    . (Join-Path $PSScriptRoot '..' 'HyperLaunchpad.Platform.ps1')
    . (Join-Path $PSScriptRoot '..' 'HyperLaunchpad.Core.ps1')

    function New-Cfg([hashtable]$Override = @{}) {
        $c = Get-HvmDefaultConfig
        foreach ($k in $Override.Keys) { $c[$k] = $Override[$k] }
        $c
    }

    # Stand-in for the process object Start-Process -PassThru returns
    function New-FakeProc([int]$Exit = 0, [bool]$Finishes = $true, [bool]$KillThrows = $false) {
        $p = [pscustomobject]@{ ExitCode = $Exit; Finishes = $Finishes; KillThrows = $KillThrows; Killed = $false }
        Add-Member -InputObject $p -MemberType ScriptMethod -Name WaitForExit -Value { param($ms) $this.Finishes }
        Add-Member -InputObject $p -MemberType ScriptMethod -Name Kill -Value { if ($this.KillThrows) { throw 'cannot kill' }; $this.Killed = $true }
        $p
    }
}

AfterAll {
    foreach ($n in $script:taskStubbed) { Remove-Item -Path "function:global:$n" -ErrorAction SilentlyContinue }
}

Describe 'Get-HvmDefaultConfig' {
    It 'has the documented defaults' {
        $c = Get-HvmDefaultConfig
        $c.GpuFilter | Should -Be 'NVIDIA'
        $c.ConnectMode | Should -Be 'rdp'
        $c.EnableGpu | Should -BeTrue
        $c.PreLaunchTimeoutSeconds | Should -Be 300
        $c.SshUser | Should -Be ''
        $c.SshPort | Should -Be 22
        $c.SshKeyFile | Should -Be ''
        $c.SshForwardAgent | Should -BeFalse
        $c.SshTerminal | Should -Be 'auto'
        $c.RequireSecurePreLaunch | Should -BeFalse
    }
    It 'points at config.json' {
        (Get-HvmDefaultConfig).ConfigFile | Should -Be (Get-HvmConfigPath)
        Get-HvmConfigPath | Should -BeLike '*config.json'
    }
    It 'has no separate cache or settings file any more' {
        $c = Get-HvmDefaultConfig
        $c.Contains('CacheFile') | Should -BeFalse
        $c.Contains('VmSettingsFile') | Should -BeFalse
    }
}

Describe 'Get-HvmTunableSettings' {
    It 'lists the settings but not the per-run values' {
        $t = Get-HvmTunableSettings
        $t.GpuFilter | Should -Be 'NVIDIA'
        $t.Contains('RdpFontSmoothing') | Should -BeTrue      # the options that stay global
        $t.Contains('ConfigFile') | Should -BeFalse
        $t.Contains('EnableGpu') | Should -BeFalse
        $t.TrayHintShown | Should -BeFalse     # the tray notice has not been shown yet in a fresh config
    }
}

Describe 'Read-HvmConfigFile' {
    BeforeEach {
        $script:f = Join-Path $TestDrive 'config.json'
        Remove-Item $script:f -ErrorAction SilentlyContinue
    }
    It 'gives empty sections without a file or path' {
        foreach ($p in $script:f, '') {
            $d = Read-HvmConfigFile $p
            $d.Settings.Count | Should -Be 0
            @($d.Vms).Count | Should -Be 0
            @($d.Connections).Count | Should -Be 0
            $d.GpuCache | Should -BeNullOrEmpty
        }
    }
    It 'reads every section' {
        Set-Content $script:f '{"Settings":{"GpuFilter":"AMD"},"Vms":[{"Name":"a","Gpu":false}],"Connections":[{"Name":"c","Address":"h"},{"Name":"d","Address":"i"}],"GpuCache":{"Key":"k","Files":["x"]}}'
        $d = Read-HvmConfigFile $script:f
        $d.Settings.GpuFilter | Should -Be 'AMD'
        @($d.Vms).Count | Should -Be 1
        @($d.Connections).Count | Should -Be 2
        $d.GpuCache.Key | Should -Be 'k'
    }
    It 'accepts a file with only some sections' {
        Set-Content $script:f '{"Vms":[{"Name":"a"}]}'
        $d = Read-HvmConfigFile $script:f
        @($d.Vms).Count | Should -Be 1
        @($d.Connections).Count | Should -Be 0
    }
    It 'falls back to empty sections and warns when the file is broken' {
        Mock Write-HvmLog {}
        Set-Content $script:f 'this is not json'
        (Read-HvmConfigFile $script:f).Settings.Count | Should -Be 0
        Should -Invoke Write-HvmLog -Times 1 -ParameterFilter { $Message -like '*Could not read*' }
    }
    It 'throws instead when -Strict is used on a broken file' {
        Set-Content $script:f 'this is not json'
        { Read-HvmConfigFile $script:f -Strict } | Should -Throw '*not valid JSON*'
    }
}

Describe 'Update-HvmConfigFile' {
    BeforeEach {
        $script:f = Join-Path $TestDrive 'sub\config.json'
        Remove-Item (Split-Path $script:f) -Recurse -ErrorAction SilentlyContinue
    }
    It 'creates the file and its folder, listing every default setting' {
        Update-HvmConfigFile $script:f { param($data) $data.Vms = @([pscustomobject]@{ Name = 'a'; Gpu = $false }) }
        $d = Read-HvmConfigFile $script:f
        $d.Settings.GpuFilter | Should -Be 'NVIDIA'
        @($d.Vms)[0].Name | Should -Be 'a'
        Test-Path "$($script:f).tmp" | Should -BeFalse
    }
    It 'keeps what other sections already hold' {
        Update-HvmConfigFile $script:f { param($data) $data.Connections = @([pscustomobject]@{ Name = 'c'; Address = 'h' }) }
        Update-HvmConfigFile $script:f { param($data) $data.GpuCache = [ordered]@{ Key = 'k'; Files = @('x') } }
        $d = Read-HvmConfigFile $script:f
        @($d.Connections)[0].Name | Should -Be 'c'
        $d.GpuCache.Key | Should -Be 'k'
    }
    It 'keeps single entries and empty lists as lists' {
        Update-HvmConfigFile $script:f { param($data) $data.Vms = @([pscustomobject]@{ Name = 'a' }); $data.GpuCache = [ordered]@{ Key = 'k'; Files = @('only') } }
        $raw = Get-Content $script:f -Raw
        $raw | Should -Match '"Vms":\s*\['
        $raw | Should -Match '"Connections":\s*\[\s*\]'
        $raw | Should -Match '"Files":\s*\[\s*"only"\s*\]'
    }
    It 'keeps the user''s own settings values' {
        Update-HvmConfigFile $script:f { param($data) $data.Settings = [ordered]@{ GpuFilter = 'AMD' } }
        Update-HvmConfigFile $script:f { param($data) $data.Vms = @() }
        (Read-HvmConfigFile $script:f).Settings.GpuFilter | Should -Be 'AMD'
    }
    It 'refuses to overwrite a file it cannot read' {
        New-Item -ItemType Directory -Path (Split-Path $script:f) | Out-Null
        Set-Content $script:f 'precious but broken'
        { Update-HvmConfigFile $script:f { param($data) $data.Vms = @() } } | Should -Throw '*not valid JSON*'
        Get-Content $script:f -Raw | Should -BeLike 'precious but broken*'
    }
    It 'passes on an error from the change and releases the lock' {
        { Update-HvmConfigFile $script:f { param($data) throw 'nope' } } | Should -Throw 'nope'
        { Update-HvmConfigFile $script:f { param($data) } } | Should -Not -Throw
    }
    It 'recovers from a lock left behind by a crashed process' {
        # a thread that takes the lock and ends without releasing it = what a crashed process leaves behind
        if (-not ('HvmAbandonLock' -as [type])) {
            Add-Type -TypeDefinition @'
using System.Threading;
public static class HvmAbandonLock {
    static Mutex keep;      // kept alive: if the garbage collector closed the handle, the lock would vanish instead of being abandoned
    public static void Take(string name) {
        Thread t = new Thread(delegate() { keep = new Mutex(false, name); keep.WaitOne(); });
        t.Start(); t.Join();
    }
}
'@
        }
        [HvmAbandonLock]::Take('Global\HyperLaunchpad-Config')
        { Update-HvmConfigFile $script:f { param($data) } } | Should -Not -Throw
        Test-Path $script:f | Should -BeTrue
    }
    It 'gives up when the lock stays taken' {
        Mock New-Object { [pscustomobject]@{} | Add-Member -MemberType ScriptMethod -Name WaitOne -Value { param($ms) $false } -PassThru |
                          Add-Member -MemberType ScriptMethod -Name Dispose -Value {} -PassThru } -ParameterFilter { $TypeName -like '*Mutex*' }
        { Update-HvmConfigFile $script:f { param($data) } } | Should -Throw '*locked*'
    }
}

Describe 'Initialize-HvmConfigFile' {
    It 'creates a new config.json with all settings, and leaves an existing one alone' {
        $f = Join-Path $TestDrive 'init-config.json'
        Initialize-HvmConfigFile $f
        (Read-HvmConfigFile $f).Settings.RdpWaitSeconds | Should -Be 180
        Set-Content $f '{"Settings":{"RdpWaitSeconds":5}}'
        Initialize-HvmConfigFile $f
        (Read-HvmConfigFile $f).Settings.RdpWaitSeconds | Should -Be 5
    }
}

Describe 'Get-HvmConfig' {
    BeforeEach {
        $script:f = Join-Path $TestDrive 'cfg.json'
        Remove-Item $script:f -ErrorAction SilentlyContinue
    }
    It 'is the defaults when the file has no settings' {
        $c = Get-HvmConfig $script:f
        $c.GpuFilter | Should -Be 'NVIDIA'
        $c.ConfigFile | Should -Be $script:f
    }
    It 'uses the default config file path when none is given' {
        (Get-HvmConfig).ConfigFile | Should -Be (Get-HvmConfigPath)
    }
    It 'applies saved settings, converted to the type of the default' {
        Set-Content $script:f '{"Settings":{"GpuFilter":"AMD","RdpWaitSeconds":"45","Rdp60Fps":"false","RdpHighAudio":false,"RdpFontSmoothing":"false"}}'
        $c = Get-HvmConfig $script:f
        $c.GpuFilter | Should -Be 'AMD'
        $c.RdpWaitSeconds | Should -Be 45
        $c.RdpWaitSeconds | Should -BeOfType [int]
        $c.Rdp60Fps | Should -BeFalse
        $c.RdpHighAudio | Should -BeFalse
        $c.RdpFontSmoothing | Should -BeFalse
    }
    It 'ignores unknown keys, per-run keys and invalid values (with a warning)' {
        Mock Write-HvmLog {}
        Set-Content $script:f '{"Settings":{"Nonsense":1,"EnableGpu":false,"ConfigFile":"elsewhere","RdpWaitSeconds":"abc","RdpSign":"maybe"}}'
        $c = Get-HvmConfig $script:f
        $c.EnableGpu | Should -BeTrue
        $c.ConfigFile | Should -Be $script:f
        $c.RdpWaitSeconds | Should -Be 180
        $c.RdpSign | Should -BeTrue
        Should -Invoke Write-HvmLog -Times 2 -ParameterFilter { $Message -like '*invalid setting*' }
    }
}

Describe 'Get-HvmVmSettings' {
    BeforeEach {
        $script:f = Join-Path $TestDrive 'vm-config.json'
        Remove-Item $script:f -ErrorAction SilentlyContinue
    }
    It 'defaults to no script and GPU on without a file' {
        $s = Get-HvmVmSettings 'a' $script:f
        $s.PreLaunchScript | Should -Be ''
        $s.Gpu | Should -BeTrue
    }
    It 'defaults when no file is configured' {
        (Get-HvmVmSettings 'a' '').Gpu | Should -BeTrue
    }
    It 'has no Parsec peer ID without a file, or for a VM without one' {
        (Get-HvmVmSettings 'a' $script:f).ParsecPeerId | Should -Be ''
        Set-Content $script:f '{"Vms":[{"Name":"a","Gpu":false},{"Name":"b","ParsecPeerId":""}]}'
        (Get-HvmVmSettings 'a' $script:f).ParsecPeerId | Should -Be ''
        (Get-HvmVmSettings 'b' $script:f).ParsecPeerId | Should -Be ''
    }
    It 'reads the Parsec peer ID of a VM, and only of that VM' {
        Set-Content $script:f '{"Vms":[{"Name":"a","ParsecPeerId":"Abc123"},{"Name":"b"}]}'
        (Get-HvmVmSettings 'a' $script:f).ParsecPeerId | Should -Be 'Abc123'
        (Get-HvmVmSettings 'b' $script:f).ParsecPeerId | Should -Be ''
        (Get-HvmVmSettings 'c' $script:f).ParsecPeerId | Should -Be ''
    }
    It 'reads the entry of the VM' {
        Set-Content $script:f '{"Vms":[{"Name":"a","PreLaunchScript":"C:\\x.ps1","Gpu":false},{"Name":"b","PreLaunchScript":"","Gpu":true}]}'
        $a = Get-HvmVmSettings 'a' $script:f
        $a.PreLaunchScript | Should -Be 'C:\x.ps1'
        $a.Gpu | Should -BeFalse
        (Get-HvmVmSettings 'b' $script:f).Gpu | Should -BeTrue
    }
    It 'uses the defaults for a VM without an entry' {
        Set-Content $script:f '{"Vms":[{"Name":"a","PreLaunchScript":"C:\\x.ps1","Gpu":false}]}'
        $s = Get-HvmVmSettings 'other' $script:f
        $s.PreLaunchScript | Should -Be ''
        $s.Gpu | Should -BeTrue
    }
    It 'keeps the default for fields an entry leaves out' {
        Set-Content $script:f '{"Vms":[{"Name":"a"}]}'
        $s = Get-HvmVmSettings 'a' $script:f
        $s.PreLaunchScript | Should -Be ''
        $s.Gpu | Should -BeTrue
        $s.SshUser | Should -Be ''
        $s.SshPort | Should -Be 0
        $s.SshKeyFile | Should -Be ''
    }
    It 'reads the SSH login of the VM' {
        Set-Content $script:f '{"Vms":[{"Name":"a","SshUser":"bob","SshPort":2022,"SshKeyFile":"C:\\k\\id"}]}'
        $s = Get-HvmVmSettings 'a' $script:f
        $s.SshUser | Should -Be 'bob'
        $s.SshPort | Should -Be 2022
        $s.SshKeyFile | Should -Be 'C:\k\id'
    }
    It 'leaves agent forwarding unset unless the VM entry has it' {
        Set-Content $script:f '{"Vms":[{"Name":"a"}]}'
        (Get-HvmVmSettings 'a' $script:f).SshForwardAgent | Should -BeNullOrEmpty
        (Get-HvmVmSettings 'nope' $script:f).SshForwardAgent | Should -BeNullOrEmpty
    }
    It 'reads the agent forwarding switch of the VM, on and off' {
        Set-Content $script:f '{"Vms":[{"Name":"a","SshForwardAgent":true},{"Name":"b","SshForwardAgent":false}]}'
        (Get-HvmVmSettings 'a' $script:f).SshForwardAgent | Should -BeTrue
        (Get-HvmVmSettings 'b' $script:f).SshForwardAgent | Should -BeFalse
    }
}
Describe 'Remove-HvmGpuAdapter' {
    BeforeEach { Mock Remove-VMGpuPartitionAdapter {} }
    It 'removes an existing adapter' {
        Mock Get-VMGpuPartitionAdapter { [pscustomobject]@{ Id = 1 } }
        Remove-HvmGpuAdapter 'vm'
        Should -Invoke Remove-VMGpuPartitionAdapter -Times 1
    }
    It 'does nothing when there is no adapter' {
        Mock Get-VMGpuPartitionAdapter { }
        Remove-HvmGpuAdapter 'vm'
        Should -Invoke Remove-VMGpuPartitionAdapter -Times 0
    }
}

Describe 'Invoke-HvmPreLaunchScript' {
    BeforeEach {
        $script:proc = New-FakeProc
        $script:started = $null
        Mock Start-Process { $script:started = @{ File = $FilePath; Args = $ArgumentList; Dir = $WorkingDirectory }; $script:proc }
        $script:ps1 = Join-Path $TestDrive 'pre launch.ps1'; Set-Content $script:ps1 'exit 0'
        $script:bat = Join-Path $TestDrive 'pre.bat'; Set-Content $script:bat '@echo off'
    }
    It 'does nothing without a script' {
        Invoke-HvmPreLaunchScript 'vm' ''
        Should -Invoke Start-Process -Times 0
    }
    It 'throws when the script is missing' {
        { Invoke-HvmPreLaunchScript 'vm' (Join-Path $TestDrive 'nope.ps1') } | Should -Throw '*not found*'
        Should -Invoke Start-Process -Times 0
    }
    It 'rejects other file types' {
        $txt = Join-Path $TestDrive 'a.txt'; Set-Content $txt 'x'
        { Invoke-HvmPreLaunchScript 'vm' $txt } | Should -Throw '*Unsupported*'
    }
    It 'runs a ps1 through powershell with the VM name as argument' {
        Invoke-HvmPreLaunchScript 'my vm' $script:ps1
        $script:started.File | Should -Be 'powershell.exe'
        $script:started.Args | Should -Contain '-File'
        $script:started.Args | Should -Contain "`"$($script:ps1)`""
        $script:started.Args | Should -Contain '"my vm"'
        $script:started.Dir | Should -Be $TestDrive
    }
    It 'runs a bat through cmd.exe' {
        Invoke-HvmPreLaunchScript 'vm' $script:bat
        $script:started.File | Should -Be 'cmd.exe'
        $script:started.Args[0] | Should -Be '/c'
        $script:started.Args[1] | Should -BeLike '*pre.bat*vm*'
    }
    It 'throws with the script output when it fails' {
        $script:proc = New-FakeProc 3
        Mock Start-Process { Set-Content -LiteralPath $RedirectStandardError 'disk full'; $script:proc }
        { Invoke-HvmPreLaunchScript 'vm' $script:ps1 } | Should -Throw '*exit code 3*not started*Output: disk full*'
    }
    It 'throws without output text when the failing script printed nothing' {
        $script:proc = New-FakeProc 1
        $err = $null
        try { Invoke-HvmPreLaunchScript 'vm' $script:ps1 } catch { $err = $_.Exception.Message }
        $err | Should -BeLike '*exit code 1*'
        $err | Should -Not -BeLike '*Output:*'
    }
    It 'stops a script that runs too long' {
        $script:proc = New-FakeProc 0 $false
        { Invoke-HvmPreLaunchScript 'vm' $script:ps1 5 } | Should -Throw '*did not finish within 5 seconds*'
        $script:proc.Killed | Should -BeTrue
    }
    It 'still reports the timeout when the process cannot be killed' {
        $script:proc = New-FakeProc 0 $false $true
        { Invoke-HvmPreLaunchScript 'vm' $script:ps1 5 } | Should -Throw '*did not finish*'
    }
}

Describe 'Get-HvmVmList' {
    It 'returns name and state sorted by name' {
        Mock Get-VM { [pscustomobject]@{ Name = 'b'; State = 'Off' }; [pscustomobject]@{ Name = 'a'; State = 'Running' } }
        $l = Get-HvmVmList
        $l.Name | Should -Be 'a', 'b'
        $l[0].State | Should -Be 'Running'
    }
    It 'returns the configured size and the live usage' {
        Mock Get-VM { [pscustomobject]@{ Name = 'a'; State = 'Running'; ProcessorCount = 4; MemoryStartup = 8GB; CPUUsage = 17; MemoryAssigned = 3GB; MemoryDemand = 2GB } }
        $v = @(Get-HvmVmList)[0]
        $v.Cpus | Should -Be 4
        $v.RamBytes | Should -Be 8GB
        $v.CpuUsage | Should -Be 17
        $v.RamUsedBytes | Should -Be 3GB
        $v.RamDemandBytes | Should -Be 2GB
    }
    It 'treats values a VM does not report as zero' {
        Mock Get-VM { [pscustomobject]@{ Name = 'a'; State = 'Off' } }
        $v = @(Get-HvmVmList)[0]
        $v.Cpus | Should -Be 0
        $v.RamUsedBytes | Should -Be 0
        $v.RamDemandBytes | Should -Be 0
    }
}

Describe 'Write-HvmLog' {
    It 'emits an information record tagged with the color' {
        $r = Write-HvmLog 'hi' 'Green' 6>&1
        $r.MessageData | Should -Be 'hi'
        $r.Tags | Should -Be 'Green'
    }
}

Describe 'Invoke-HvmReg' {
    It 'is true when reg.exe exits 0' {
        Mock reg.exe { $global:LASTEXITCODE = 0 }
        Invoke-HvmReg query x | Should -BeTrue
    }
    It 'is false when reg.exe fails' {
        Mock reg.exe { $global:LASTEXITCODE = 1 }
        Invoke-HvmReg query x | Should -BeFalse
    }
}

Describe 'Test-HvmTcpPort' {
    It 'is true for an open port' {
        $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $l.Start()
        try { Test-HvmTcpPort '127.0.0.1' $l.LocalEndpoint.Port 2000 | Should -BeTrue } finally { $l.Stop() }
    }
    It 'is false for a closed port' {
        $l = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $l.Start(); $port = $l.LocalEndpoint.Port; $l.Stop()
        Test-HvmTcpPort '127.0.0.1' $port 2000 | Should -BeFalse
    }
    It 'is false when the connection attempt throws' {
        Test-HvmTcpPort 'not a valid host name' 22 500 | Should -BeFalse
    }
}

Describe 'Get-HvmConnectionOnline' {
    BeforeEach {
        $script:open = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0); $script:open.Start()
        $script:openPort = $script:open.LocalEndpoint.Port
        $closed = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0); $closed.Start()
        $script:closedPort = $closed.LocalEndpoint.Port; $closed.Stop()
    }
    AfterEach { $script:open.Stop() }
    It 'is online when the SSH port of the connection answers, and offline when nothing does' {
        $conns = @([pscustomobject]@{ Name = 'up'; Address = '127.0.0.1'; Port = $script:openPort },
                   [pscustomobject]@{ Name = 'down'; Address = '127.0.0.1'; Port = $script:closedPort })
        $r = Get-HvmConnectionOnline $conns 22 $script:closedPort 2000
        $r['up'] | Should -BeTrue
        $r['down'] | Should -BeFalse
    }
    It 'is online when only the Remote Desktop port answers' {
        $r = Get-HvmConnectionOnline @([pscustomobject]@{ Name = 'rdp'; Address = '127.0.0.1'; Port = $script:closedPort }) 22 $script:openPort 2000
        $r['rdp'] | Should -BeTrue
    }
    It 'uses the default SSH port for a connection without its own' {
        $r = Get-HvmConnectionOnline @([pscustomobject]@{ Name = 'd'; Address = '127.0.0.1'; Port = 0 }) $script:openPort $script:closedPort 2000
        $r['d'] | Should -BeTrue
    }
    It 'tries one port once when both ports are the same' {
        $r = Get-HvmConnectionOnline @([pscustomobject]@{ Name = 's'; Address = '127.0.0.1'; Port = $script:openPort }) 22 $script:openPort 2000
        $r['s'] | Should -BeTrue
    }
    It 'is offline for an address that cannot be used, and still answers for the others' {
        $conns = @([pscustomobject]@{ Name = 'bad'; Address = ''; Port = 0 },
                   [pscustomobject]@{ Name = 'nohost'; Address = 'no such host.invalid'; Port = 0 },
                   [pscustomobject]@{ Name = 'up'; Address = '127.0.0.1'; Port = $script:openPort })
        $r = Get-HvmConnectionOnline $conns 22 $script:closedPort 2000
        $r['bad'] | Should -BeFalse
        $r['nohost'] | Should -BeFalse
        $r['up'] | Should -BeTrue
    }
    It 'is an empty table without connections' {
        (Get-HvmConnectionOnline @()).Count | Should -Be 0
    }
}

Describe 'Get-HvmAppPath' {
    It 'reads the default value of the machine entry and strips quotes' {
        Mock Get-ItemProperty { if ($LiteralPath -like 'HKLM:*') { [pscustomobject]@{ '(default)' = '"C:\Apps\x.exe"' } } }
        Get-HvmAppPath 'x.exe' | Should -Be 'C:\Apps\x.exe'
    }
    It 'falls back to the per-user entry' {
        Mock Get-ItemProperty { if ($LiteralPath -like 'HKCU:*') { [pscustomobject]@{ '(default)' = 'C:\Users\me\x.exe' } } }
        Get-HvmAppPath 'x.exe' | Should -Be 'C:\Users\me\x.exe'
    }
    It 'is null when neither is registered' {
        Mock Get-ItemProperty { $null }
        Get-HvmAppPath 'x.exe' | Should -BeNullOrEmpty
    }
}

Describe 'Add-HvmCertToStore' {
    BeforeEach {
        $script:added = 0; $script:closed = 0; $script:existing = @()
        $store = [pscustomobject]@{}
        $store | Add-Member ScriptProperty Certificates { $script:existing }
        $store | Add-Member ScriptMethod Open { param($m) }
        $store | Add-Member ScriptMethod Add { param($c) $script:added++ }
        $store | Add-Member ScriptMethod Close { $script:closed++ }
        $script:fakeStore = $store
        Mock New-Object { if ($TypeName -like '*X509Store') { $script:fakeStore } else { 'cert2' } }
    }
    It 'adds a missing certificate' {
        Add-HvmCertToStore 'Root' ([pscustomobject]@{ Thumbprint = 'A'; RawData = [byte[]](1, 2) })
        $script:added | Should -Be 1
        $script:closed | Should -Be 1
    }
    It 'skips a certificate that is already there' {
        $script:existing = @([pscustomobject]@{ Thumbprint = 'A' })
        Add-HvmCertToStore 'Root' ([pscustomobject]@{ Thumbprint = 'A'; RawData = [byte[]](1, 2) })
        $script:added | Should -Be 0
        $script:closed | Should -Be 1
    }
}

Describe 'Assert-HvmBlankPasswordSafe' {
    It 'passes for internal switches and unplugged adapters' {
        Mock Get-VMNetworkAdapter { [pscustomobject]@{ SwitchName = '' }; [pscustomobject]@{ SwitchName = 'Default' } }
        Mock Get-VMSwitch { [pscustomobject]@{ Name = 'Default'; SwitchType = 'Internal' } }
        { Assert-HvmBlankPasswordSafe 'vm' } | Should -Not -Throw
    }
    It 'passes when the switch cannot be found' {
        Mock Get-VMNetworkAdapter { [pscustomobject]@{ SwitchName = 'Gone' } }
        Mock Get-VMSwitch { $null }
        { Assert-HvmBlankPasswordSafe 'vm' } | Should -Not -Throw
    }
    It 'refuses an external switch' {
        Mock Get-VMNetworkAdapter { [pscustomobject]@{ SwitchName = 'Ext' } }
        Mock Get-VMSwitch { [pscustomobject]@{ Name = 'Ext'; SwitchType = 'External' } }
        { Assert-HvmBlankPasswordSafe 'vm' } | Should -Throw '*External switch*'
    }
}

Describe 'Initialize-HvmGpuAdapter' {
    It 'does nothing when an adapter exists' {
        Mock Get-VMGpuPartitionAdapter { 'adapter' }
        Mock Add-VMGpuPartitionAdapter {}
        Initialize-HvmGpuAdapter 'vm'
        Should -Invoke Add-VMGpuPartitionAdapter -Times 0
    }
    It 'adds and configures an adapter when missing' {
        Mock Get-VMGpuPartitionAdapter { $null }
        Mock Add-VMGpuPartitionAdapter {}
        Mock Set-VMGpuPartitionAdapter {}
        Mock Set-VM {}
        Initialize-HvmGpuAdapter 'vm'
        Should -Invoke Add-VMGpuPartitionAdapter -Times 1
        Should -Invoke Set-VMGpuPartitionAdapter -Times 1
        Should -Invoke Set-VM -Times 1
    }
}

Describe 'Get-HvmHostGpus' {
    BeforeEach {
        Mock Get-CimInstance {
            [pscustomobject]@{ DeviceName = 'NVIDIA RTX' }
            [pscustomobject]@{ DeviceName = 'Intel UHD' }
            [pscustomobject]@{ DeviceName = 'Microsoft Basic Display Adapter' }
        }
    }
    It 'filters by name' { @(Get-HvmHostGpus 'NVIDIA').DeviceName | Should -Be 'NVIDIA RTX' }
    It 'ignores case in the filter' { @(Get-HvmHostGpus 'nvidia rtx').DeviceName | Should -Be 'NVIDIA RTX' }
    It 'returns all physical GPUs without a filter' { @(Get-HvmHostGpus '').Count | Should -Be 2 }
    It 'throws when nothing matches' { { Get-HvmHostGpus 'AMD' } | Should -Throw '*No matching GPU*' }
    It 'does not treat wildcard characters in the filter as wildcards' {
        { Get-HvmHostGpus 'N*A' } | Should -Throw '*No matching GPU*'
        { Get-HvmHostGpus 'Intel [UHD]' } | Should -Throw '*No matching GPU*'
        { Get-HvmHostGpus 'RTX?' } | Should -Throw '*No matching GPU*'
    }
}

Describe 'Get-HvmDriverStoreDirs' {
    BeforeEach {
        $script:dir = 'c:\windows\system32\driverstore\filerepository\nv_dispi.inf_amd64_abc'
        Mock Get-CimInstance {
            [pscustomobject]@{ PNPDeviceID = 'dev1'; InstalledDisplayDrivers = "c:\windows\system32\foo.dll,$script:dir\nvd3dum.dll" }
            [pscustomobject]@{ PNPDeviceID = 'dev2'; InstalledDisplayDrivers = 'nothing' }
        }
        Mock Test-Path { $true }
    }
    It 'uses the folder of the installed display driver' {
        $g = [pscustomobject]@{ DeviceID = 'dev1'; DeviceName = 'NV'; DriverVersion = '1'; InfName = 'oem1.inf' }
        Get-HvmDriverStoreDirs @($g, $g) | Should -Be $script:dir
    }
    It 'falls back to the driver database' {
        Mock Get-ItemProperty { [pscustomobject]@{ Active = 'nv_active' } }
        $g = [pscustomobject]@{ DeviceID = 'dev2'; DeviceName = 'NV'; DriverVersion = '1'; InfName = 'oem1.inf' }
        Get-HvmDriverStoreDirs @($g) | Should -BeLike '*nv_active'
    }
    It 'throws when the database has no active package' {
        Mock Get-ItemProperty { $null }
        $g = [pscustomobject]@{ DeviceID = 'dev2'; DeviceName = 'NV'; DriverVersion = '1'; InfName = 'oem1.inf' }
        { Get-HvmDriverStoreDirs @($g) } | Should -Throw '*active driver folder*'
    }
    It 'throws without an INF name' {
        $g = [pscustomobject]@{ DeviceID = 'dev2'; DeviceName = 'NV'; DriverVersion = '1'; InfName = '' }
        { Get-HvmDriverStoreDirs @($g) } | Should -Throw '*active driver folder*'
    }
    It 'throws when the folder does not exist' {
        Mock Test-Path { $false }
        $g = [pscustomobject]@{ DeviceID = 'dev1'; DeviceName = 'NV'; DriverVersion = '1'; InfName = 'x' }
        { Get-HvmDriverStoreDirs @($g) } | Should -Throw '*active driver folder*'
    }
}

Describe 'Get-HvmLooseDriverFiles' {
    BeforeEach {
        $script:gpu = [pscustomobject]@{ DeviceID = 'dev1'; DriverVersion = '1.0'; InfName = 'oem1.inf' }
        $script:key = 'v2;dev1|1.0|oem1.inf'
        $script:real = Join-Path $TestDrive 'real.dll'
        Set-Content $script:real 'x'
        $script:cache = Join-Path $TestDrive 'cache-config.json'
        Remove-Item $script:cache -ErrorAction SilentlyContinue
        Mock Get-CimInstance {
            [pscustomobject]@{ Antecedent = [pscustomobject]@{ DeviceID = 'dev1' }; Dependent = [pscustomobject]@{ Name = 'c:\a\x.dll' } }
            [pscustomobject]@{ Antecedent = [pscustomobject]@{ DeviceID = 'dev1' }; Dependent = [pscustomobject]@{ Name = 'c:\windows\system32\driverstore\y.sys' } }
            [pscustomobject]@{ Antecedent = [pscustomobject]@{ DeviceID = 'dev1' }; Dependent = [pscustomobject]@{ Name = $null } }
            [pscustomobject]@{ Antecedent = [pscustomobject]@{ DeviceID = 'other' }; Dependent = [pscustomobject]@{ Name = 'c:\b\z.dll' } }
        }
    }
    It 'uses a valid cache' {
        Set-Content $script:cache (@{ GpuCache = @{ Key = $script:key; Files = @($script:real) } } | ConvertTo-Json -Depth 4)
        Get-HvmLooseDriverFiles @($script:gpu) $script:cache | Should -Be $script:real
        Should -Invoke Get-CimInstance -Times 0
    }
    It 'rescans when the key differs, and rewrites the cache' {
        Set-Content $script:cache (@{ GpuCache = @{ Key = 'old'; Files = @($script:real) } } | ConvertTo-Json -Depth 4)
        Get-HvmLooseDriverFiles @($script:gpu) $script:cache | Should -Be 'c:\a\x.dll'
        (Read-HvmConfigFile $script:cache).GpuCache.Key | Should -Be $script:key
    }
    It 'rescans when the cache has no file list' {
        Set-Content $script:cache (@{ GpuCache = @{ Key = $script:key } } | ConvertTo-Json -Depth 4)
        Get-HvmLooseDriverFiles @($script:gpu) $script:cache | Should -Be 'c:\a\x.dll'
    }
    It 'rescans when a cached file is gone' {
        Set-Content $script:cache (@{ GpuCache = @{ Key = $script:key; Files = @('/no/such/file') } } | ConvertTo-Json -Depth 4)
        Get-HvmLooseDriverFiles @($script:gpu) $script:cache | Should -Be 'c:\a\x.dll'
    }
    It 'rescans when the file has no cache yet, and keeps the other sections' {
        Set-Content $script:cache '{"Vms":[{"Name":"keep me"}]}'
        Get-HvmLooseDriverFiles @($script:gpu) $script:cache | Should -Be 'c:\a\x.dll'
        $d = Read-HvmConfigFile $script:cache
        @($d.Vms)[0].Name | Should -Be 'keep me'
        $d.GpuCache.Files | Should -Be 'c:\a\x.dll'
    }
    It 'rescans when the config file is unreadable (and does not overwrite it)' {
        Set-Content $script:cache '{ not json'
        Get-HvmLooseDriverFiles @($script:gpu) $script:cache | Should -Be 'c:\a\x.dll'
        Get-Content $script:cache -Raw | Should -BeLike '{ not json*'
    }
    It 'works without a config file' {
        Get-HvmLooseDriverFiles @($script:gpu) '' | Should -Be 'c:\a\x.dll'
    }
    It 'warns when the cache cannot be written' {
        Mock Set-Content { throw 'denied' }
        Get-HvmLooseDriverFiles @($script:gpu) (Join-Path $TestDrive 'w.json') | Should -Be 'c:\a\x.dll'
    }
}
Describe 'Find-HvmWindowsDrive' {
    BeforeEach {
        Mock Add-PartitionAccessPath {}
        Mock Test-Path { $DriveLetter = "$Path".Substring(0, 1); $DriveLetter -eq 'E' }
    }
    It 'skips non data partitions, assigns missing letters and finds Windows' {
        Mock Get-Partition {
            if ($PartitionNumber) { return [pscustomobject]@{ Type = 'Basic'; DriveLetter = 'E'; PartitionNumber = 2 } }
            [pscustomobject]@{ Type = 'Recovery'; DriveLetter = ''; PartitionNumber = 1 }
            [pscustomobject]@{ Type = 'Basic'; DriveLetter = 'F'; PartitionNumber = 3 }
            [pscustomobject]@{ Type = 'Basic'; DriveLetter = ''; PartitionNumber = 2 }
        }
        Find-HvmWindowsDrive ([pscustomobject]@{ Number = 5 }) 'x.vhdx' | Should -Be 'E'
    }
    It 'throws when the letter could not be assigned or there is no Windows' {
        Mock Get-Partition {
            if ($PartitionNumber) { return [pscustomobject]@{ Type = 'Basic'; DriveLetter = ''; PartitionNumber = 2 } }
            [pscustomobject]@{ Type = 'Basic'; DriveLetter = ''; PartitionNumber = 2 }
        }
        { Find-HvmWindowsDrive ([pscustomobject]@{ Number = 5 }) 'x.vhdx' } | Should -Throw '*Could not find a Windows*'
    }
}

Describe 'Copy-HvmDrivers' {
    BeforeEach {
        $script:rc = 1
        Mock Test-Path { $true }
        Mock Remove-Item {}
        Mock New-Item {}
        Mock Copy-Item {}
        Mock robocopy { $global:LASTEXITCODE = $script:rc }
    }
    It 'cleans, copies packages and loose files' {
        Mock Test-Path { $LiteralPath -ne 'missing' -and $true }
        Mock Split-Path { if ($Leaf) { 'leaf' } else { 'parent' } }
        Copy-HvmDrivers 'E' @('c:\store\a') @('c:\x\f.dll', 'missing') $true
        Should -Invoke Remove-Item -Times 1
        Should -Invoke robocopy -Times 1
        Should -Invoke Copy-Item -Times 1
    }
    It 'does not clean when disabled or when there is nothing to clean' {
        Mock Split-Path { 'x' }
        Copy-HvmDrivers 'E' @() @() $false
        Mock Test-Path { $false }
        Copy-HvmDrivers 'E' @() @() $true
        Should -Invoke Remove-Item -Times 0
    }
    It 'throws when robocopy fails' {
        $script:rc = 8
        Mock Split-Path { 'x' }
        { Copy-HvmDrivers 'E' @('c:\store\a') @() $false } | Should -Throw '*Copy failed*'
    }
}

Describe 'Set-HvmGuestSettings' {
    BeforeEach {
        $script:regCalls = @()
        $script:regFail = @()
        Mock reg.exe {
            $line = $args -join ' '
            $script:regCalls += $line
            $global:LASTEXITCODE = if ($script:regFail | Where-Object { $line -match $_ }) { 1 } else { 0 }
            if ($args[0] -eq 'query' -and $args.Count -eq 2) { 'HKLM\GPUP_SYS\ControlSet001'; 'HKLM\GPUP_SYS\Select' }
            if ($args[0] -eq 'query' -and $args -contains 'RemoteDesktop-UserMode-In-TCP') { '    RemoteDesktop-UserMode-In-TCP    REG_SZ    v2.30|Active=FALSE|Dir=In' }
            if ($args[0] -eq 'query' -and $args -contains 'RemoteDesktop-UserMode-In-UDP') { '    RemoteDesktop-UserMode-In-UDP    REG_SZ    v2.30|Active=TRUE|Dir=In' }
        }
    }
    It 'applies everything in rdp mode' {
        Set-HvmGuestSettings 'E' (New-Cfg)
        $script:regCalls | Should -Contain 'add HKLM\GPUP_SYS\ControlSet001\Control\Terminal Server /v fDenyTSConnections /t REG_DWORD /d 0 /f'
        ($script:regCalls -match 'Active=TRUE').Count | Should -BeGreaterThan 0
        $script:regCalls | Should -Contain 'add HKLM\GPUP_SYS\ControlSet001\Control\Lsa /v LimitBlankPasswordUse /t REG_DWORD /d 0 /f'
        ($script:regCalls -match 'DWMFRAMEINTERVAL /t REG_DWORD /d 15').Count | Should -Be 1
        ($script:regCalls -match 'AllowedAudioQualityMode /t REG_DWORD /d 2').Count | Should -Be 1
    }
    It 'reverts to Windows defaults when features are off' {
        Set-HvmGuestSettings 'E' (New-Cfg @{ ConnectMode = 'console'; AllowBlankPasswordRdp = $false; Rdp60Fps = $false; RdpHighAudio = $false })
        ($script:regCalls -match 'fDenyTSConnections').Count | Should -Be 0
        ($script:regCalls -match 'LimitBlankPasswordUse /t REG_DWORD /d 1').Count | Should -Be 1
        ($script:regCalls -match 'delete .*DWMFRAMEINTERVAL').Count | Should -Be 1
        ($script:regCalls -match 'delete .*AllowedAudioQualityMode').Count | Should -Be 1
    }
    It 'fails when the SYSTEM hive cannot be loaded' {
        $script:regFail = 'load HKLM\\GPUP_SYS'
        { Set-HvmGuestSettings 'E' (New-Cfg) } | Should -Throw '*SYSTEM hive*'
    }
    It 'fails when Remote Desktop cannot be enabled' {
        $script:regFail = 'fDenyTSConnections'
        { Set-HvmGuestSettings 'E' (New-Cfg) } | Should -Throw '*enable Remote Desktop*'
    }
    It 'fails when the blank password rule cannot be changed' {
        $script:regFail = 'LimitBlankPasswordUse'
        { Set-HvmGuestSettings 'E' (New-Cfg) } | Should -Throw '*blank password*'
    }
    It 'fails when the frame rate cannot be set' {
        $script:regFail = 'DWMFRAMEINTERVAL'
        { Set-HvmGuestSettings 'E' (New-Cfg) } | Should -Throw '*frame rate*'
    }
    It 'fails when the SOFTWARE hive cannot be loaded' {
        $script:regFail = 'load HKLM\\GPUP_SW'
        { Set-HvmGuestSettings 'E' (New-Cfg) } | Should -Throw '*SOFTWARE hive*'
    }
    It 'fails when the audio quality cannot be set' {
        $script:regFail = 'AllowedAudioQualityMode'
        { Set-HvmGuestSettings 'E' (New-Cfg) } | Should -Throw '*audio quality*'
    }
    It 'only warns when a hive cannot be unloaded' {
        $script:regFail = 'unload'
        { Set-HvmGuestSettings 'E' (New-Cfg) } | Should -Not -Throw
    }
}

Describe 'Install-HvmGuestDrivers' {
    BeforeEach {
        Mock Get-VMHardDiskDrive { [pscustomobject]@{ Path = $null }; [pscustomobject]@{ Path = 'd.vhdx' } }
        Mock Mount-VHD { 'mounted' }
        Mock Get-Disk { [pscustomobject]@{ Number = 3; IsOffline = $true; IsReadOnly = $true } }
        Mock Set-Disk {}
        Mock Find-HvmWindowsDrive { 'E' }
        Mock Copy-HvmDrivers {}
        Mock Set-HvmGuestSettings {}
        Mock Dismount-VHD {}
        Mock Clear-HvmStaleState {}
    }
    It 'cleans up after an interrupted start before it mounts the disk' {
        Install-HvmGuestDrivers 'vm' (New-Cfg) @() @()
        Should -Invoke Clear-HvmStaleState -Times 1 -ParameterFilter { $Vhd -eq 'd.vhdx' }
    }
    It 'throws without a disk' {
        Mock Get-VMHardDiskDrive { }
        { Install-HvmGuestDrivers 'vm' (New-Cfg) @() @() } | Should -Throw '*no virtual hard disk*'
    }
    It 'brings the disk online, copies, applies settings and unmounts' {
        Install-HvmGuestDrivers 'vm' (New-Cfg) @('a') @('b')
        Should -Invoke Set-Disk -Times 2
        Should -Invoke Copy-HvmDrivers -Times 1
        Should -Invoke Set-HvmGuestSettings -Times 1
        Should -Invoke Dismount-VHD -Times 1
    }
    It 'still applies the guest settings but copies no drivers when GPU is off' {
        Install-HvmGuestDrivers 'vm' (New-Cfg @{ EnableGpu = $false }) @() @()
        Should -Invoke Copy-HvmDrivers -Times 0
        Should -Invoke Set-HvmGuestSettings -Times 1
        Should -Invoke Dismount-VHD -Times 1
    }
    It 'leaves an online writable disk alone' {
        Mock Get-Disk { [pscustomobject]@{ Number = 3; IsOffline = $false; IsReadOnly = $false } }
        Install-HvmGuestDrivers 'vm' (New-Cfg) @() @()
        Should -Invoke Set-Disk -Times 0
    }
    It 'unmounts even when something fails' {
        Mock Find-HvmWindowsDrive { throw 'boom' }
        { Install-HvmGuestDrivers 'vm' (New-Cfg) @() @() } | Should -Throw 'boom'
        Should -Invoke Dismount-VHD -Times 1
    }
}

Describe 'Initialize-HvmVmForGpu' {
    BeforeEach {
        Mock Assert-HvmBlankPasswordSafe {}
        Mock Initialize-HvmGpuAdapter {}
        Mock Get-HvmHostGpus { , @('gpu') }
        Mock Get-HvmDriverStoreDirs { , @('dir') }
        Mock Get-HvmLooseDriverFiles { , @('file') }
        Mock Install-HvmGuestDrivers {}
    }
    It 'runs every step' {
        Initialize-HvmVmForGpu 'vm' (New-Cfg)
        Should -Invoke Assert-HvmBlankPasswordSafe -Times 1
        Should -Invoke Initialize-HvmGpuAdapter -Times 1
        Should -Invoke Install-HvmGuestDrivers -Times 1
    }
    It 'skips optional steps' {
        Initialize-HvmVmForGpu 'vm' (New-Cfg @{ AllowBlankPasswordRdp = $false; SetupGpuAdapter = $false })
        Should -Invoke Assert-HvmBlankPasswordSafe -Times 0
        Should -Invoke Initialize-HvmGpuAdapter -Times 0
    }
    It 'with GPU off removes the adapter and prepares the guest without drivers' {
        Mock Remove-HvmGpuAdapter {}
        Initialize-HvmVmForGpu 'vm' (New-Cfg @{ EnableGpu = $false })
        Should -Invoke Initialize-HvmGpuAdapter -Times 0
        Should -Invoke Get-HvmHostGpus -Times 0
        Should -Invoke Remove-HvmGpuAdapter -Times 1
        Should -Invoke Install-HvmGuestDrivers -Times 1 -ParameterFilter { @($StoreDirs).Count -eq 0 -and @($Files).Count -eq 0 }
    }
    It 'with GPU off leaves the adapter alone when adapter setup is disabled' {
        Mock Remove-HvmGpuAdapter {}
        Initialize-HvmVmForGpu 'vm' (New-Cfg @{ EnableGpu = $false; SetupGpuAdapter = $false })
        Should -Invoke Remove-HvmGpuAdapter -Times 0
        Should -Invoke Install-HvmGuestDrivers -Times 1
    }
}

Describe 'Add-HvmRdpSignature' {
    BeforeEach {
        $script:rdp = Join-Path $TestDrive 'a.rdp'
        Set-Content $script:rdp 'full address:s:1.2.3.4'
        $script:signOn = 2
        $script:calls = 0
        $script:cert = [pscustomobject]@{
            Subject = 'CN=GPU-P Launcher (local RDP signing)'; HasPrivateKey = $true
            NotAfter = (Get-Date).AddYears(5); Thumbprint = 'TP'; RawData = [byte[]](1, 2, 3)
        }
        Mock Get-ChildItem { $script:cert }
        Mock New-SelfSignedCertificate { $script:cert }
        Mock Add-HvmCertToStore {}
        Mock Test-Path { $true }
        Mock New-Item {}
        Mock Get-ItemProperty { [pscustomobject]@{ TrustedCertThumbprints = 'TP' } }
        Mock New-ItemProperty {}
        Mock rdpsign.exe { $script:calls++; if ($script:calls -ge $script:signOn) { Add-Content $script:rdp 'signature:s:abc' } }
    }
    It 'signs with an existing, already trusted certificate (second hash variant)' {
        Add-HvmRdpSignature $script:rdp | Should -BeTrue
        Should -Invoke New-SelfSignedCertificate -Times 0
        Should -Invoke Add-HvmCertToStore -Times 2
        Should -Invoke New-ItemProperty -Times 0
        $script:calls | Should -Be 2
    }
    It 'creates the certificate and policy when missing' {
        Mock Get-ChildItem { }
        Mock Test-Path { $false }
        Mock Get-ItemProperty { $null }
        Add-HvmRdpSignature $script:rdp | Should -BeTrue
        Should -Invoke New-SelfSignedCertificate -Times 1
        Should -Invoke New-Item -Times 1
        Should -Invoke New-ItemProperty -Times 1
    }
    It 'appends to an existing thumbprint list' {
        Mock Get-ItemProperty { [pscustomobject]@{ TrustedCertThumbprints = 'OTHER' } }
        Add-HvmRdpSignature $script:rdp | Should -BeTrue
        Should -Invoke New-ItemProperty -Times 1 -ParameterFilter { $Value -eq 'OTHER,TP' }
    }
    It 'returns false when no variant signs' {
        $script:signOn = 99
        Add-HvmRdpSignature $script:rdp | Should -BeFalse
        $script:calls | Should -Be 3
    }
}

Describe 'Wait-HvmRdp' {
    It 'throws when the deadline has passed' {
        { Wait-HvmRdp 'vm' 0 } | Should -Throw '*did not accept*'
    }
    It 'waits until a reachable address shows up' {
        $script:tries = 0
        Mock Get-VMNetworkAdapter { [pscustomobject]@{ IPAddresses = @('169.254.1.1', 'fe80::1', '10.0.0.5') } }
        Mock Test-HvmTcpPort { $script:tries++; $script:tries -ge 2 }
        Mock Start-Sleep {}
        Wait-HvmRdp 'vm' 30 | Should -Be '10.0.0.5'
        Should -Invoke Start-Sleep -Times 1
    }
    It 'probes the Remote Desktop port' {
        Mock Get-VMNetworkAdapter { [pscustomobject]@{ IPAddresses = @('10.0.0.5') } }
        Mock Test-HvmTcpPort { $true }
        Wait-HvmRdp 'vm' 30 | Should -Be '10.0.0.5'
        Should -Invoke Test-HvmTcpPort -Times 1 -ParameterFilter { $Port -eq 3389 }
    }
}

Describe 'Wait-HvmSsh' {
    It 'throws a message that names SSH when the deadline has passed' {
        { Wait-HvmSsh 'vm' 22 0 } | Should -Throw '*did not accept a SSH connection*'
    }
    It 'probes the given port and returns the address' {
        Mock Get-VMNetworkAdapter { [pscustomobject]@{ IPAddresses = @('169.254.1.1', '10.0.0.7') } }
        Mock Test-HvmTcpPort { $true }
        Wait-HvmSsh 'vm' 2222 30 | Should -Be '10.0.0.7'
        Should -Invoke Test-HvmTcpPort -Times 1 -ParameterFilter { $Port -eq 2222 -and $Address -eq '10.0.0.7' }
    }
}

Describe 'Get-HvmSshArgs' {
    It 'is just the address without a user, port or key' {
        @(Get-HvmSshArgs '10.0.0.5' '' 22 '') | Should -Be @('--', '10.0.0.5')
    }
    It 'treats port 0 as the default port' {
        @(Get-HvmSshArgs '10.0.0.5' '' 0 '') | Should -Be @('--', '10.0.0.5')
    }
    It 'puts the user in front of the address' {
        @(Get-HvmSshArgs '10.0.0.5' 'bob' 22 '') | Should -Be @('--', 'bob@10.0.0.5')
    }
    It 'adds a non-default port' {
        @(Get-HvmSshArgs 'h' '' 2222 '') | Should -Be @('-p', '2222', '--', 'h')
    }
    It 'adds a quoted key file' {
        @(Get-HvmSshArgs 'h' 'bob' 22 'C:\my keys\id_ed25519') | Should -Be @('-i', '"C:\my keys\id_ed25519"', '--', 'bob@h')
    }
    It 'forwards the agent with -A' {
        @(Get-HvmSshArgs 'h' '' 22 '' $true) | Should -Be @('-A', '--', 'h')
    }
    It 'loads the -i key into the agent when forwarding it' {
        @(Get-HvmSshArgs 'h' '' 22 'C:\k' $true) | Should -Be @('-i', '"C:\k"', '-A', '-o', 'AddKeysToAgent=yes', '--', 'h')
    }
    It 'does not forward the agent by default' {
        @(Get-HvmSshArgs 'h' '' 22 'C:\k') | Should -Not -Contain '-A'
    }
    It 'gives the key path unquoted with -Raw' {
        @(Get-HvmSshArgs 'h' '' 22 'C:\my keys\id' $false -Raw) | Should -Be @('-i', 'C:\my keys\id', '--', 'h')
    }
}

Describe 'Get-HvmTerminalCatalog' {
    It 'lists each terminal once, with the Command Prompt among them' {
        $c = @(Get-HvmTerminalCatalog)
        ($c.Id | Select-Object -Unique).Count | Should -Be $c.Count
        $c.Id | Should -Contain 'cmd'
        $c.Id | Should -Contain 'wt'
    }
}

Describe 'Find-HvmTerminal' {
    BeforeEach {
        Mock Get-Command { $null }
        Mock Test-Path { $false }
        Mock Get-HvmAppPath { $null }
        $script:entry = [pscustomobject]@{ Id = 'x'; Name = 'X'; Exe = 'x.exe'; Paths = @('%ProgramFiles%\X\x.exe') }
    }
    It 'prefers the program found on PATH' {
        Mock Get-Command { [pscustomobject]@{ Source = 'C:\bin\x.exe' } }
        Find-HvmTerminal $script:entry | Should -Be 'C:\bin\x.exe'
    }
    It 'looks in the known install folders next, expanding variables' {
        Mock Test-Path { $LiteralPath -like '*\X\x.exe' }
        Find-HvmTerminal $script:entry | Should -Be ([Environment]::ExpandEnvironmentVariables('%ProgramFiles%\X\x.exe'))
    }
    It 'then uses the App Paths registry entry when the file exists' {
        Mock Get-HvmAppPath { 'D:\apps\x.exe' }
        Mock Test-Path { $LiteralPath -eq 'D:\apps\x.exe' }
        Find-HvmTerminal $script:entry | Should -Be 'D:\apps\x.exe'
    }
    It 'ignores a registry entry whose file is gone' {
        Mock Get-HvmAppPath { 'D:\gone\x.exe' }
        Find-HvmTerminal $script:entry | Should -BeNullOrEmpty
    }
    It 'is null when the terminal is nowhere' {
        Find-HvmTerminal $script:entry | Should -BeNullOrEmpty
    }
}

Describe 'Get-HvmTerminals' {
    It 'returns only the installed terminals, with their paths' {
        Mock Get-HvmTerminalCatalog {
            @([pscustomobject]@{ Id = 'a'; Name = 'A'; Exe = 'a.exe'; Paths = @() }, [pscustomobject]@{ Id = 'b'; Name = 'B'; Exe = 'b.exe'; Paths = @() })
        }
        Mock Find-HvmTerminal { if ($Entry.Id -eq 'b') { 'C:\b.exe' } else { $null } }
        $t = @(Get-HvmTerminals)
        $t.Count | Should -Be 1
        $t[0].Id | Should -Be 'b'
        $t[0].Name | Should -Be 'B'
        $t[0].Path | Should -Be 'C:\b.exe'
    }
}

Describe 'Resolve-HvmTerminal' {
    BeforeEach {
        Mock Write-HvmLog {}
        $script:wt = [pscustomobject]@{ Id = 'wt'; Name = 'Windows Terminal'; Path = 'C:\wt.exe' }
        $script:cmd = [pscustomobject]@{ Id = 'cmd'; Name = 'Command Prompt'; Path = 'C:\cmd.exe' }
        $script:ps = [pscustomobject]@{ Id = 'powershell'; Name = 'Windows PowerShell'; Path = 'C:\ps.exe' }
        Mock Get-HvmTerminals { @($script:wt, $script:cmd, $script:ps) }
    }
    It 'picks Windows Terminal for auto, an empty value, and when it is installed' {
        (Resolve-HvmTerminal 'auto').Id | Should -Be 'wt'
        (Resolve-HvmTerminal '').Id | Should -Be 'wt'
    }
    It 'falls back to the Command Prompt for auto when Windows Terminal is not installed' {
        Mock Get-HvmTerminals { @($script:cmd, $script:ps) }
        (Resolve-HvmTerminal 'auto').Id | Should -Be 'cmd'
        Should -Invoke Write-HvmLog -Times 0
    }
    It 'returns the terminal that was asked for' {
        (Resolve-HvmTerminal 'powershell').Path | Should -Be 'C:\ps.exe'
    }
    It 'warns and uses the Command Prompt when the chosen terminal is gone' {
        (Resolve-HvmTerminal 'wezterm').Id | Should -Be 'cmd'
        Should -Invoke Write-HvmLog -Times 1 -ParameterFilter { $Message -like "*'wezterm'*" }
    }
    It 'still works when not even the Command Prompt was found' {
        Mock Get-HvmTerminals { @() }
        $t = Resolve-HvmTerminal 'auto'
        $t.Id | Should -Be 'cmd'
        $t.Path | Should -Be 'cmd.exe'
    }
}

Describe 'Get-HvmTerminalLaunch' {
    BeforeAll {
        function T($id, $path = "C:\$id.exe") { [pscustomobject]@{ Id = $id; Name = $id; Path = $path } }
    }
    It 'opens a Windows Terminal tab with a title' {
        $l = Get-HvmTerminalLaunch (T 'wt') '10.0.0.5' 'bob' 2222 '' $false
        $l.FilePath | Should -Be 'C:\wt.exe'
        $l.ArgumentList | Should -Be 'new-tab --title "SSH 10.0.0.5" -- ssh.exe -p 2222 -- bob@10.0.0.5'
    }
    It 'runs a cmd shell that stays open' {
        $l = Get-HvmTerminalLaunch (T 'cmd') 'h' '' 22 'C:\my keys\id' $true
        $l.ArgumentList | Should -Be '/k ssh.exe -i "C:\my keys\id" -A -o AddKeysToAgent=yes -- h'
    }
    It 'passes WezTerm the command after start --' {
        (Get-HvmTerminalLaunch (T 'wezterm') 'h' 'u' 22 '' $false).ArgumentList | Should -Be 'start -- ssh.exe -- u@h'
    }
    It 'keeps Alacritty open after ssh exits and titles it' {
        (Get-HvmTerminalLaunch (T 'alacritty') 'h' '' 22 '' $false).ArgumentList | Should -Be '--title "SSH h" --hold -e ssh.exe -- h'
    }
    It 'runs the command in ConEmu with -run' {
        (Get-HvmTerminalLaunch (T 'conemu') 'h' '' 22 '' $false).ArgumentList | Should -Be '-run ssh.exe -- h'
    }
    It 'uses an encoded command for both PowerShell editions, with the arguments single-quoted' {
        foreach ($id in 'powershell', 'pwsh') {
            $l = Get-HvmTerminalLaunch (T $id) 'h' '' 22 "C:\it's here\id" $false
            $l.ArgumentList | Should -BeLike '-NoLogo -NoExit -EncodedCommand *'
            $encoded = ($l.ArgumentList -split ' ')[-1]
            [Text.Encoding]::Unicode.GetString([Convert]::FromBase64String($encoded)) | Should -Be "& ssh.exe '-i' 'C:\it''s here\id' '--' 'h'"
        }
    }
}

Describe 'Get-HvmParsecEntry' {
    It 'looks for parsecd.exe' { (Get-HvmParsecEntry).Exe | Should -Be 'parsecd.exe' }
    It 'knows the per-computer install folder' { (Get-HvmParsecEntry).Paths | Should -Contain '%ProgramFiles%\Parsec\parsecd.exe' }
    It 'knows the per-user install folders' {
        (Get-HvmParsecEntry).Paths | Should -Contain '%APPDATA%\Parsec\parsecd.exe'
        (Get-HvmParsecEntry).Paths | Should -Contain '%LOCALAPPDATA%\Parsec\parsecd.exe'
    }
    It 'is found like a terminal: through PATH first' {
        Mock Get-Command { [pscustomobject]@{ Source = 'C:\bin\parsecd.exe' } }
        Find-HvmTerminal (Get-HvmParsecEntry) | Should -Be 'C:\bin\parsecd.exe'
    }
    It 'is not found when it is nowhere' {
        Mock Get-Command { $null }; Mock Test-Path { $false }; Mock Get-HvmAppPath { $null }
        Find-HvmTerminal (Get-HvmParsecEntry) | Should -BeNullOrEmpty
    }
}

Describe 'Get-HvmParsecPeerIdProblem' {
    It 'accepts an empty or missing peer ID' {
        Get-HvmParsecPeerIdProblem '' | Should -BeNullOrEmpty
        Get-HvmParsecPeerIdProblem $null | Should -BeNullOrEmpty
    }
    It 'accepts letters and digits, from 1 up to 64 characters' -ForEach @(@{ P = 'a' }, @{ P = '7' }, @{ P = '2Abc9XyZ01' }, @{ P = ('Z' * 64) }) {
        Get-HvmParsecPeerIdProblem $P | Should -BeNullOrEmpty
    }
    It 'refuses more than 64 characters' {
        Get-HvmParsecPeerIdProblem ('a' * 65) | Should -BeLike '*letters and digits only*'
    }
    It 'refuses anything that could change the command line' -ForEach @(@{ P = 'a b' }, @{ P = 'a"b' }, @{ P = 'a&calc' }, @{ P = "a`r`nb" }, @{ P = 'peer_id=x' }, @{ P = 'a-b' }, @{ P = 'a.b' }, @{ P = ' ab' }) {
        Get-HvmParsecPeerIdProblem $P | Should -Be 'The Parsec peer ID must be letters and digits only (up to 64).'
    }
    It 'refuses letters outside A-Z, even ones that look alike' -ForEach @(@{ P = 'café' }, @{ P = 'Ａbc' }, @{ P = 'ı1' }) {
        Get-HvmParsecPeerIdProblem $P | Should -Not -BeNullOrEmpty
    }
    It 'is fine exactly for 1-64 letters and digits (property, 80 seeds)' -ForEach (1..80 | ForEach-Object { @{ Seed = $_ } }) {
        $r = [System.Random]::new($Seed)
        $good = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'
        $bad = ' -_.;&|"''`$=/\:' + [char]10 + [char]9 + [char]0xE9
        $id = -join (1..$r.Next(1, 70) | ForEach-Object { if ($r.Next(8) -eq 0) { $bad[$r.Next($bad.Length)] } else { $good[$r.Next($good.Length)] } })
        $valid = ($id.Length -le 64) -and -not ($id.ToCharArray() | Where-Object { $good.IndexOf($_) -lt 0 })
        [bool](Get-HvmParsecPeerIdProblem $id) | Should -Be (-not $valid) -Because "seed $Seed, '$id'"
    }
}

Describe 'Get-HvmParsecLaunch' {
    It 'connects to the peer with peer_id=' {
        $l = Get-HvmParsecLaunch 'C:\P\parsecd.exe' 'Abc123'
        $l.FilePath | Should -Be 'C:\P\parsecd.exe'
        @($l.ArgumentList) | Should -Be @('peer_id=Abc123')
    }
    It 'only opens Parsec without a peer ID' {
        $l = Get-HvmParsecLaunch 'C:\P\parsecd.exe' ''
        @($l.ArgumentList).Count | Should -Be 0
    }
    It 'only opens Parsec for a missing peer ID' { @((Get-HvmParsecLaunch 'C:\P\parsecd.exe' $null).ArgumentList).Count | Should -Be 0 }
    It 'keeps a path with spaces as it is' { (Get-HvmParsecLaunch 'C:\Program Files\Parsec\parsecd.exe' 'x').FilePath | Should -Be 'C:\Program Files\Parsec\parsecd.exe' }
    It 'gives one peer_id argument for any valid peer ID (property, 40 seeds)' -ForEach (1..40 | ForEach-Object { @{ Seed = $_ } }) {
        $r = [System.Random]::new($Seed)
        $chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'
        $id = -join (1..$r.Next(1, 65) | ForEach-Object { $chars[$r.Next($chars.Length)] })
        $a = @((Get-HvmParsecLaunch 'p.exe' $id).ArgumentList)
        $a.Count | Should -Be 1 -Because "seed $Seed"
        $a[0] | Should -BeExactly "peer_id=$id" -Because "seed $Seed"
    }
}

Describe 'Connect-HvmParsec' {
    BeforeEach {
        Mock Start-Process {}
        Mock Find-HvmTerminal { 'C:\P\parsecd.exe' }
    }
    It 'starts parsecd.exe connected to the peer' {
        Connect-HvmParsec 'Abc123'
        Should -Invoke Start-Process -Times 1 -ParameterFilter { $FilePath -eq 'C:\P\parsecd.exe' -and @($ArgumentList) -join ',' -eq 'peer_id=Abc123' }
    }
    It 'only opens Parsec without a peer ID' {
        Connect-HvmParsec ''
        Should -Invoke Start-Process -Times 1 -ParameterFilter { $FilePath -eq 'C:\P\parsecd.exe' -and -not $ArgumentList }
    }
    It 'looks for Parsec in its install folders' {
        Connect-HvmParsec ''
        Should -Invoke Find-HvmTerminal -Times 1 -ParameterFilter { $Entry.Exe -eq 'parsecd.exe' }
    }
    It 'explains where to get Parsec when it is not installed' {
        Mock Find-HvmTerminal { $null }
        { Connect-HvmParsec 'Abc123' } | Should -Throw '*parsec.app*'
        Should -Invoke Start-Process -Times 0
    }
    It 'refuses a bad peer ID before looking for Parsec' -ForEach @(@{ P = 'a b' }, @{ P = 'a&calc' }, @{ P = ('a' * 65) }) {
        { Connect-HvmParsec $P } | Should -Throw '*letters and digits only*'
        Should -Invoke Find-HvmTerminal -Times 0
        Should -Invoke Start-Process -Times 0
    }
}

Describe 'Connect-HvmSsh' {
    BeforeEach { Mock Start-Process {} }
    It 'explains how to get ssh.exe when it is missing' {
        Mock Get-Command { $null }
        { Connect-HvmSsh '10.0.0.5' '' 22 '' } | Should -Throw '*OpenSSH Client*'
        Should -Invoke Start-Process -Times 0
    }
    Context 'with ssh.exe available' {
        BeforeEach {
            Mock Get-Command { [pscustomobject]@{ Source = 'C:\Windows\System32\OpenSSH\ssh.exe' } }
            Mock Resolve-HvmTerminal { [pscustomobject]@{ Id = 'cmd'; Name = 'Command Prompt'; Path = 'cmd.exe' } }
        }
        It 'starts the terminal the setting names' {
            Mock Resolve-HvmTerminal { [pscustomobject]@{ Id = 'wt'; Name = 'Windows Terminal'; Path = 'C:\wt.exe' } }
            Connect-HvmSsh '10.0.0.5' '' 22 '' $false 'wt'
            Should -Invoke Resolve-HvmTerminal -Times 1 -ParameterFilter { $Id -eq 'wt' }
            Should -Invoke Start-Process -Times 1 -ParameterFilter { $FilePath -eq 'C:\wt.exe' -and $ArgumentList -like 'new-tab *ssh.exe -- 10.0.0.5' }
        }
        It 'chooses the terminal automatically by default' {
            Connect-HvmSsh '10.0.0.5' '' 22 ''
            Should -Invoke Resolve-HvmTerminal -Times 1 -ParameterFilter { $Id -eq 'auto' }
        }
        It 'refuses a key path with a semicolon' {
            { Connect-HvmSsh '10.0.0.5' '' 22 'C:\a;b' } | Should -Throw '*key file path*'
            Should -Invoke Start-Process -Times 0
        }
        It 'runs ssh.exe inside a cmd shell that stays open' {
            Connect-HvmSsh '10.0.0.5' 'bob' 2222 ''
            Should -Invoke Start-Process -Times 1 -ParameterFilter {
                $FilePath -eq 'cmd.exe' -and ($ArgumentList -join ' ') -eq '/k ssh.exe -p 2222 -- bob@10.0.0.5'
            }
        }
        It 'adds -A when the agent is forwarded' {
            Connect-HvmSsh '10.0.0.5' '' 22 '' $true
            Should -Invoke Start-Process -Times 1 -ParameterFilter { ($ArgumentList -join ' ') -eq '/k ssh.exe -A -- 10.0.0.5' }
        }
        It 'quotes the key file and allows a domain user' {
            Connect-HvmSsh 'host.example.com' 'CORP\bob' 22 'C:\my keys\id'
            Should -Invoke Start-Process -Times 1 -ParameterFilter {
                ($ArgumentList -join ' ') -eq '/k ssh.exe -i "C:\my keys\id" -- CORP\bob@host.example.com'
            }
        }
        It 'refuses an address with shell characters' {
            { Connect-HvmSsh '10.0.0.5&calc' '' 22 '' } | Should -Throw '*not a valid host name*'
            Should -Invoke Start-Process -Times 0
        }
        It 'refuses a user name with shell characters' {
            { Connect-HvmSsh '10.0.0.5' 'bob&calc' 22 '' } | Should -Throw '*SSH user name*'
            Should -Invoke Start-Process -Times 0
        }
        It 'refuses a key path with % or quote characters' {
            { Connect-HvmSsh '10.0.0.5' '' 22 'C:\%TEMP%\id' } | Should -Throw '*key file path*'
            { Connect-HvmSsh '10.0.0.5' '' 22 'C:\a"b' } | Should -Throw '*key file path*'
            Should -Invoke Start-Process -Times 0
        }
    }
}

Describe 'Get-HvmRdpLines' {
    It 'renders the defaults' {
        $l = Get-HvmRdpLines '1.2.3.4' (New-Cfg)
        $l | Should -Contain 'full address:s:1.2.3.4'
        $l | Should -Contain 'screen mode id:i:2'
        $l | Should -Contain 'use multimon:i:1'
        $l | Should -Contain 'redirectclipboard:i:1'
        $l | Should -Contain 'redirectprinters:i:0'
        $l | Should -Not -Contain 'username:s:x'
    }
    It 'honours overrides and the user name' {
        $l = Get-HvmRdpLines '1.2.3.4' (New-Cfg @{ RdpFullscreen = $false; RdpMultimon = $false; RdpUser = 'bob'; RdpDrives = '*' })
        $l | Should -Contain 'screen mode id:i:1'
        $l | Should -Contain 'use multimon:i:0'
        $l | Should -Contain 'username:s:bob'
        $l | Should -Contain 'drivestoredirect:s:*'
    }
}

Describe 'Connect-HvmVm' {
    BeforeEach {
        $env:TEMP = $TestDrive
        Mock Start-Process {}
        Mock Wait-HvmRdp { '10.0.0.5' }
        Mock Add-HvmRdpSignature { $true }
    }
    It 'opens the console' {
        Connect-HvmVm 'vm' (New-Cfg @{ ConnectMode = 'console' })
        Should -Invoke Start-Process -Times 1 -ParameterFilter { $FilePath -eq 'vmconnect.exe' }
    }
    It 'does nothing in none mode' {
        Connect-HvmVm 'vm' (New-Cfg @{ ConnectMode = 'none' })
        Should -Invoke Start-Process -Times 0
    }
    It 'writes a signed rdp file and starts mstsc' {
        Connect-HvmVm 'vm' (New-Cfg)
        (Get-Content (Join-Path $TestDrive 'GPU-VM-vm.rdp') -Raw) | Should -BeLike '*full address:s:10.0.0.5*'
        Should -Invoke Start-Process -Times 1 -ParameterFilter { $FilePath -eq 'mstsc.exe' }
    }
    It 'still connects when signing fails or is off' {
        Mock Add-HvmRdpSignature { $false }
        Connect-HvmVm 'vm' (New-Cfg)
        Mock Add-HvmRdpSignature { throw 'no cert' }
        Connect-HvmVm 'vm' (New-Cfg)
        Connect-HvmVm 'vm' (New-Cfg @{ RdpSign = $false })
        Should -Invoke Start-Process -Times 3
    }
    Context 'ssh mode' {
        BeforeEach {
            Mock Wait-HvmSsh { '10.0.0.9' }
            Mock Connect-HvmSsh {}
            Mock Get-HvmVmSettings { [pscustomobject]@{ PreLaunchScript = ''; Gpu = $true; SshUser = ''; SshPort = 0; SshKeyFile = '' } }
        }
        It 'uses the global SSH settings' {
            Connect-HvmVm 'vm' (New-Cfg @{ ConnectMode = 'ssh'; SshUser = 'root'; SshPort = 2200; SshKeyFile = 'C:\k' })
            Should -Invoke Wait-HvmSsh -Times 1 -ParameterFilter { $VMName -eq 'vm' -and $Port -eq 2200 }
            Should -Invoke Connect-HvmSsh -Times 1 -ParameterFilter { $Address -eq '10.0.0.9' -and $User -eq 'root' -and $Port -eq 2200 -and $KeyFile -eq 'C:\k' }
            Should -Invoke Start-Process -Times 0
        }
        It 'lets the VM override user, port and key' {
            Mock Get-HvmVmSettings { [pscustomobject]@{ PreLaunchScript = ''; Gpu = $true; SshUser = 'bob'; SshPort = 2022; SshKeyFile = 'C:\vm.key' } }
            Connect-HvmVm 'vm' (New-Cfg @{ ConnectMode = 'ssh'; SshUser = 'root'; SshPort = 2200; SshKeyFile = 'C:\k'; ConfigFile = 'S:\c.json' })
            Should -Invoke Get-HvmVmSettings -Times 1 -ParameterFilter { $VMName -eq 'vm' -and $ConfigFile -eq 'S:\c.json' }
            Should -Invoke Connect-HvmSsh -Times 1 -ParameterFilter { $User -eq 'bob' -and $Port -eq 2022 -and $KeyFile -eq 'C:\vm.key' }
        }
        It 'hands the terminal setting to ssh' {
            Connect-HvmVm 'vm' (New-Cfg @{ ConnectMode = 'ssh'; SshTerminal = 'wezterm' })
            Should -Invoke Connect-HvmSsh -Times 1 -ParameterFilter { $Terminal -eq 'wezterm' }
        }
        It 'forwards the agent when the global setting says so' {
            Connect-HvmVm 'vm' (New-Cfg @{ ConnectMode = 'ssh'; SshForwardAgent = $true })
            Should -Invoke Connect-HvmSsh -Times 1 -ParameterFilter { $ForwardAgent -eq $true }
        }
        It 'does not forward the agent by default' {
            Connect-HvmVm 'vm' (New-Cfg @{ ConnectMode = 'ssh' })
            Should -Invoke Connect-HvmSsh -Times 1 -ParameterFilter { $ForwardAgent -eq $false }
        }
        It 'lets the VM turn agent forwarding off or on against the global setting' {
            Mock Get-HvmVmSettings { [pscustomobject]@{ PreLaunchScript = ''; Gpu = $true; SshUser = ''; SshPort = 0; SshKeyFile = ''; SshForwardAgent = $false } }
            Connect-HvmVm 'vm' (New-Cfg @{ ConnectMode = 'ssh'; SshForwardAgent = $true })
            Should -Invoke Connect-HvmSsh -Times 1 -ParameterFilter { $ForwardAgent -eq $false }
            Mock Get-HvmVmSettings { [pscustomobject]@{ PreLaunchScript = ''; Gpu = $true; SshUser = ''; SshPort = 0; SshKeyFile = ''; SshForwardAgent = $true } }
            Connect-HvmVm 'vm' (New-Cfg @{ ConnectMode = 'ssh'; SshForwardAgent = $false })
            Should -Invoke Connect-HvmSsh -Times 1 -ParameterFilter { $ForwardAgent -eq $true }
        }
    }
}

Describe 'Start-HvmVm' {
    BeforeEach {
        Mock Initialize-HvmVmForGpu {}
        Mock Start-VM {}
        Mock Connect-HvmVm {}
        Mock Get-HvmVmSettings { [pscustomobject]@{ PreLaunchScript = ''; Gpu = $true } }
        Mock Invoke-HvmPreLaunchScript {}
    }
    It 'throws for an unknown VM' {
        Mock Get-VM { }
        { Start-HvmVm 'nope' (New-Cfg) } | Should -Throw "*No VM named 'nope'*"
    }
    It 'only attaches to a running VM' {
        Mock Get-VM { [pscustomobject]@{ State = 'Running' } }
        Start-HvmVm 'vm' (New-Cfg)
        Should -Invoke Initialize-HvmVmForGpu -Times 0
        Should -Invoke Start-VM -Times 0
        Should -Invoke Connect-HvmVm -Times 1
    }
    It 'refuses states that are changing' {
        Mock Get-VM { [pscustomobject]@{ State = 'Starting' } }
        { Start-HvmVm 'vm' (New-Cfg) } | Should -Throw "*state 'Starting'*"
        Should -Invoke Start-VM -Times 0
    }
    It 'resumes a saved VM without preparing its disk, then attaches' {
        Mock Get-VM { [pscustomobject]@{ State = 'Saved' } }
        Start-HvmVm 'vm' (New-Cfg)
        Should -Invoke Start-VM -Times 1
        Should -Invoke Initialize-HvmVmForGpu -Times 0
        Should -Invoke Invoke-HvmPreLaunchScript -Times 0
        Should -Invoke Connect-HvmVm -Times 1
    }
    It 'resumes a paused VM, then attaches' {
        Mock Get-VM { [pscustomobject]@{ State = 'Paused' } }
        Mock Resume-VM {}
        Start-HvmVm 'vm' (New-Cfg)
        Should -Invoke Resume-VM -Times 1
        Should -Invoke Start-VM -Times 0
        Should -Invoke Connect-HvmVm -Times 1
    }
    It 'passes the protected-script setting to the pre-launch script' {
        Mock Get-VM { [pscustomobject]@{ State = 'Off' } }
        Mock Get-HvmVmSettings { [pscustomobject]@{ PreLaunchScript = 'x.ps1'; Gpu = $true } }
        Start-HvmVm 'vm' (New-Cfg @{ RequireSecurePreLaunch = $true })
        Should -Invoke Invoke-HvmPreLaunchScript -Times 1 -ParameterFilter { $RequireProtected -eq $true }
    }
    It 'prepares, boots and attaches an off VM (config loaded from config.json)' {
        Mock Get-VM { [pscustomobject]@{ State = 'Off' } }
        Mock Get-HvmConfig { New-Cfg }
        Start-HvmVm 'vm'
        Should -Invoke Get-HvmConfig -Times 1
        Should -Invoke Initialize-HvmVmForGpu -Times 1
        Should -Invoke Start-VM -Times 1
        Should -Invoke Connect-HvmVm -Times 1
    }
    It 'runs the pre-launch script first, then prepares and boots' {
        Mock Get-VM { [pscustomobject]@{ State = 'Off' } }
        Mock Get-HvmVmSettings { [pscustomobject]@{ PreLaunchScript = 'x.ps1'; Gpu = $true } }
        $script:order = @()
        Mock Invoke-HvmPreLaunchScript { $script:order += 'script' }
        Mock Initialize-HvmVmForGpu { $script:order += 'prepare' }
        Mock Start-VM { $script:order += 'boot' }
        Start-HvmVm 'vm' (New-Cfg @{ PreLaunchTimeoutSeconds = 42 })
        $script:order -join ',' | Should -Be 'script,prepare,boot'
        Should -Invoke Invoke-HvmPreLaunchScript -Times 1 -ParameterFilter { $VMName -eq 'vm' -and $Script -eq 'x.ps1' -and $TimeoutSeconds -eq 42 }
    }
    It 'does not boot the VM when the pre-launch script fails' {
        Mock Get-VM { [pscustomobject]@{ State = 'Off' } }
        Mock Invoke-HvmPreLaunchScript { throw 'script failed' }
        { Start-HvmVm 'vm' (New-Cfg) } | Should -Throw '*script failed*'
        Should -Invoke Initialize-HvmVmForGpu -Times 0
        Should -Invoke Start-VM -Times 0
        Should -Invoke Connect-HvmVm -Times 0
    }
    It 'turns GPU pass-through off for a VM whose settings say so' {
        Mock Get-VM { [pscustomobject]@{ State = 'Off' } }
        Mock Get-HvmVmSettings { [pscustomobject]@{ PreLaunchScript = ''; Gpu = $false } }
        $cfg = New-Cfg
        Start-HvmVm 'vm' $cfg
        Should -Invoke Initialize-HvmVmForGpu -Times 1 -ParameterFilter { $Config.EnableGpu -eq $false }
        $cfg.EnableGpu | Should -BeTrue    # the caller's config is not modified
    }
    It 'keeps GPU pass-through on when the VM settings allow it' {
        Mock Get-VM { [pscustomobject]@{ State = 'Off' } }
        Start-HvmVm 'vm' (New-Cfg)
        Should -Invoke Initialize-HvmVmForGpu -Times 1 -ParameterFilter { $Config.EnableGpu -eq $true }
    }
    It 'cannot be switched on per VM when the global config has GPU off' {
        Mock Get-VM { [pscustomobject]@{ State = 'Off' } }
        Start-HvmVm 'vm' (New-Cfg @{ EnableGpu = $false })
        Should -Invoke Initialize-HvmVmForGpu -Times 1 -ParameterFilter { $Config.EnableGpu -eq $false }
    }
    It 'reads the VM settings from the configured file' {
        Mock Get-VM { [pscustomobject]@{ State = 'Off' } }
        Start-HvmVm 'vm' (New-Cfg @{ ConfigFile = 'S:\my-config.json' })
        Should -Invoke Get-HvmVmSettings -Times 1 -ParameterFilter { $VMName -eq 'vm' -and $ConfigFile -eq 'S:\my-config.json' }
    }
    It 'connects with the requested mode without changing the caller''s config' {
        Mock Get-VM { [pscustomobject]@{ State = 'Off' } }
        $cfg = New-Cfg
        Start-HvmVm 'vm' $cfg 'ssh'
        Should -Invoke Connect-HvmVm -Times 1 -ParameterFilter { $Config.ConnectMode -eq 'ssh' }
        $cfg.ConnectMode | Should -Be 'rdp'
    }
    It 'uses the requested mode for a running VM too' {
        Mock Get-VM { [pscustomobject]@{ State = 'Running' } }
        Start-HvmVm 'vm' (New-Cfg) 'ssh'
        Should -Invoke Connect-HvmVm -Times 1 -ParameterFilter { $Config.ConnectMode -eq 'ssh' }
        Should -Invoke Start-VM -Times 0
    }
    It 'does not run the pre-launch script when the VM is already running' {
        Mock Get-VM { [pscustomobject]@{ State = 'Running' } }
        Start-HvmVm 'vm' (New-Cfg)
        Should -Invoke Get-HvmVmSettings -Times 0
        Should -Invoke Invoke-HvmPreLaunchScript -Times 0
    }
}

Describe 'Stop-HvmVm' {
    BeforeEach { Mock Stop-VM {} }
    It 'throws for an unknown VM' {
        Mock Get-VM { }
        { Stop-HvmVm 'nope' } | Should -Throw "*No VM named 'nope'*"
    }
    It 'leaves an off VM alone' {
        Mock Get-VM { [pscustomobject]@{ State = 'Off' } }
        Stop-HvmVm 'vm'
        Should -Invoke Stop-VM -Times 0
    }
    It 'shuts a running VM down' {
        Mock Get-VM { [pscustomobject]@{ State = 'Running' } }
        Stop-HvmVm 'vm'
        Should -Invoke Stop-VM -Times 1
    }
}

Describe 'Get-HvmConfigPath' {
    It 'is config.json above the scripts folder when they are not under Program Files' {
        Get-HvmConfigPath 'D:\tools\hvm\src' | Should -Be 'D:\tools\hvm\config.json'
    }
    It 'is in ProgramData for an installed copy, also from a subfolder' {
        $root = Join-Path $env:ProgramFiles 'HyperLaunchpad'
        $expected = Join-Path $env:ProgramData 'HyperLaunchpad\config.json'
        Get-HvmConfigPath (Join-Path $root 'src') | Should -Be $expected
        Get-HvmConfigPath (Join-Path $root 'src\ui') | Should -Be $expected
    }
    It 'does not mistake a sibling folder that starts with the same letters' {
        Get-HvmConfigPath ($env:ProgramFiles + ' Tools\app\src') | Should -Be (($env:ProgramFiles + ' Tools\app') + '\config.json')
    }
    It 'also treats the 32-bit Program Files as installed' {
        $x86 = ${env:ProgramFiles(x86)}
        if ($x86) { Get-HvmConfigPath (Join-Path $x86 'HyperLaunchpad') | Should -Be (Join-Path $env:ProgramData 'HyperLaunchpad\config.json') }
    }
}

Describe 'config file version' {
    BeforeEach { $script:f = Join-Path $TestDrive 'versioned.json'; Remove-Item $script:f -ErrorAction SilentlyContinue }
    It 'reads a missing file, and a file without a version, as version 0' {
        (Read-HvmConfigFile $script:f).Version | Should -Be 0
        Set-Content $script:f '{"Settings":{}}'
        (Read-HvmConfigFile $script:f).Version | Should -Be 0
    }
    It 'stamps the current version when the file is saved, and reads it back' {
        Update-HvmConfigFile $script:f { param($data) }
        (Read-HvmConfigFile $script:f).Version | Should -Be 1
    }
    It 'keeps a version from the file when it reads it' {
        Set-Content $script:f '{"Version":1,"Settings":{}}'
        (Read-HvmConfigFile $script:f).Version | Should -Be 1
    }
}

Describe 'Get-HvmSshInputProblem' {
    It 'accepts plain values, also with an IPv6 address, a domain user and a key path with spaces' {
        Get-HvmSshInputProblem 'host.example.com' 'bob' 'C:\my keys\id' '2222' | Should -BeNullOrEmpty
        Get-HvmSshInputProblem '[::1]' 'CORP\bob' '' '' | Should -BeNullOrEmpty
    }
    It 'treats an empty user, key and port as fine' {
        Get-HvmSshInputProblem '10.0.0.5' '' '' '' | Should -BeNullOrEmpty
    }
    It 'refuses an address with shell characters or none at all' {
        Get-HvmSshInputProblem '10.0.0.5&calc' '' '' | Should -BeLike '*not a valid host name*'
        Get-HvmSshInputProblem '' '' '' | Should -BeLike '*not a valid host name*'
    }
    It 'skips the address for the VM dialog' {
        Get-HvmSshInputProblem '' 'bob' '' '22' -SkipAddress | Should -BeNullOrEmpty
    }
    It 'refuses a user with shell characters or spaces' {
        Get-HvmSshInputProblem 'h' 'bob&calc' '' | Should -BeLike '*SSH user name*'
        Get-HvmSshInputProblem 'h' 'bob smith' '' | Should -BeLike '*SSH user name*'
    }
    It 'refuses a key path with %, a quote, a semicolon or a line break' {
        foreach ($bad in 'C:\%TEMP%\id', 'C:\a"b', 'C:\a;b', ('C:\a' + [char]10 + 'b')) { Get-HvmSshInputProblem 'h' '' $bad | Should -BeLike '*key file path*' }
    }
    It 'refuses a port that is not a number from 1 to 65535' {
        foreach ($bad in '0', '65536', 'abc', '22.5', '-1', '123456') { Get-HvmSshInputProblem 'h' '' '' $bad | Should -BeLike '*SSH port*' }
        Get-HvmSshInputProblem 'h' '' '' '65535' | Should -BeNullOrEmpty
        Get-HvmSshInputProblem 'h' '' '' '1' | Should -BeNullOrEmpty
    }
}

Describe 'Copy-HvmConfig' {
    It 'copies the values so changing the copy leaves the original alone' {
        $c = New-Cfg @{ ConnectMode = 'rdp' }
        $copy = Copy-HvmConfig $c
        $copy.ConnectMode = 'ssh'
        $copy.Keys.Count | Should -Be $c.Keys.Count
        $c.ConnectMode | Should -Be 'rdp'
        $copy.GpuFilter | Should -Be $c.GpuFilter
    }
}

Describe 'Wait-HvmPort progress and failure details' {
    BeforeEach {
        $script:now = [datetime]'2026-01-01T00:00:00'
        Mock Get-Date { $script:now = $script:now.AddSeconds(4); $script:now }
        Mock Start-Sleep {}
        Mock Write-HvmLog {}
    }
    It 'says the VM never reported an address when none shows up, and reports progress meanwhile' {
        Mock Get-VMNetworkAdapter { [pscustomobject]@{ IPAddresses = @() } }
        { Wait-HvmPort 'vm' 22 60 'SSH' } | Should -Throw '*never reported an IP address*'
        Should -Invoke Write-HvmLog -ParameterFilter { $Message -like "*Still waiting for 'vm' to report an IP address*" }
    }
    It 'names the address and port when nothing answers' {
        Mock Get-VMNetworkAdapter { [pscustomobject]@{ IPAddresses = @('10.0.0.8') } }
        Mock Test-HvmTcpPort { $false }
        { Wait-HvmPort 'vm' 22 60 'SSH' } | Should -Throw '*10.0.0.8 but nothing answered on port 22*'
        Should -Invoke Write-HvmLog -ParameterFilter { $Message -like '*Still waiting for SSH on 10.0.0.8 port 22*' }
    }
}

Describe 'Clear-HvmStaleState' {
    BeforeEach {
        $script:reg = @()
        $script:regAnswer = { param($verb) $false }
        Mock Write-HvmLog {}
        Mock Dismount-VHD {}
        Mock Get-VHD { [pscustomobject]@{ Attached = $false } }
        Mock Invoke-HvmReg { $script:reg += ($args -join ' '); & $script:regAnswer $args[0] }
    }
    It 'does nothing when nothing was left behind' {
        Clear-HvmStaleState 'd.vhdx'
        $script:reg | Should -Be @('query HKLM\GPUP_SYS', 'query HKLM\GPUP_SW')
        Should -Invoke Dismount-VHD -Times 0
    }
    It 'unloads registry hives left loaded' {
        $script:regAnswer = { param($verb) $true }
        Clear-HvmStaleState 'd.vhdx'
        $script:reg | Should -Contain 'unload HKLM\GPUP_SYS'
        $script:reg | Should -Contain 'unload HKLM\GPUP_SW'
        Should -Invoke Write-HvmLog -Times 2 -ParameterFilter { $Message -like '*left over from an interrupted start*' }
    }
    It 'warns when a hive cannot be unloaded' {
        $script:regAnswer = { param($verb) $verb -eq 'query' }
        Clear-HvmStaleState 'd.vhdx'
        Should -Invoke Write-HvmLog -Times 2 -ParameterFilter { $Message -like '*could not unload*' }
    }
    It 'unmounts a disk that is still attached' {
        Mock Get-VHD { [pscustomobject]@{ Attached = $true } }
        Clear-HvmStaleState 'd.vhdx'
        Should -Invoke Dismount-VHD -Times 1
    }
}

Describe 'Test-HvmPathProtected' {
    BeforeAll {
        $script:file = Join-Path $TestDrive 'pre.ps1'; Set-Content $script:file 'exit 0'
        $script:admin = 'S-1-5-32-544'; $script:system = 'S-1-5-18'; $script:user = 'S-1-5-21-1-2-3-1001'; $script:users = 'S-1-5-32-545'
        function New-Rule($sid, $rights, $allow = $true) { [pscustomobject]@{ Sid = $sid; Rights = $rights; Allow = $allow } }
        $script:readOnly = 1179817        # ReadAndExecute | Synchronize
        $script:modify = 1245631          # Modify
        $script:full = 2032127            # FullControl
    }
    BeforeEach {
        $script:acls = @{}
        Mock Get-HvmAcl { if ($script:acls.ContainsKey($Path)) { $script:acls[$Path] } else { $script:acls['*'] } }
        $script:acls['*'] = [pscustomobject]@{ Owner = $script:admin; Rules = @((New-Rule $script:system $script:full), (New-Rule $script:admin $script:full), (New-Rule $script:users $script:readOnly)) }
    }
    It 'is true when only administrators and the system can write' {
        Test-HvmPathProtected $script:file | Should -BeTrue
    }
    It 'checks the file and the folder around it' {
        Test-HvmPathProtected $script:file | Out-Null
        Should -Invoke Get-HvmAcl -Times 2
        Should -Invoke Get-HvmAcl -Times 1 -ParameterFilter { $Path -eq $script:file }
        Should -Invoke Get-HvmAcl -Times 1 -ParameterFilter { $Path -eq $TestDrive }
    }
    It 'checks only the folder itself for a folder' {
        Test-HvmPathProtected $TestDrive | Out-Null
        Should -Invoke Get-HvmAcl -Times 1
    }
    It 'is false when the file can be modified by a normal user' {
        $script:acls[$script:file] = [pscustomobject]@{ Owner = $script:admin; Rules = @((New-Rule $script:users $script:modify)) }
        Test-HvmPathProtected $script:file | Should -BeFalse
    }
    It 'is false when the folder can be written to, even if the file cannot' {
        $script:acls[$TestDrive] = [pscustomobject]@{ Owner = $script:admin; Rules = @((New-Rule $script:users $script:modify)) }
        Test-HvmPathProtected $script:file | Should -BeFalse
    }
    It 'is false when a normal user owns it, since the owner can change its permissions' {
        $script:acls[$script:file] = [pscustomobject]@{ Owner = $script:user; Rules = @() }
        Test-HvmPathProtected $script:file | Should -BeFalse
    }
    It 'ignores deny rules and read-only access for other users' {
        $script:acls[$script:file] = [pscustomobject]@{ Owner = $script:admin; Rules = @((New-Rule $script:users $script:modify $false), (New-Rule $script:user $script:readOnly)) }
        Test-HvmPathProtected $script:file | Should -BeTrue
    }
    It 'is false when the permissions cannot be read' {
        Mock Get-HvmAcl { throw 'access denied' }
        Test-HvmPathProtected $script:file | Should -BeFalse
    }
}

Describe 'Get-HvmAppVersion' {
    BeforeEach {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory $root | Out-Null
    }
    It 'reads the VERSION file' {
        Set-Content (Join-Path $root 'VERSION') '1.0.0'
        Get-HvmAppVersion $root | Should -Be '1.0.0'
    }
    It 'ignores spaces and line endings around it' {
        [IO.File]::WriteAllText((Join-Path $root 'VERSION'), "  2.10.3`r`n`r`n")
        Get-HvmAppVersion $root | Should -Be '2.10.3'
    }
    It 'accepts a pre-release version' {
        Set-Content (Join-Path $root 'VERSION') '1.1.0-beta.2'
        Get-HvmAppVersion $root | Should -Be '1.1.0-beta.2'
    }
    It 'says when the copy is a git checkout (folder or worktree file)' {
        Set-Content (Join-Path $root 'VERSION') '1.0.0'
        New-Item -ItemType Directory (Join-Path $root '.git') | Out-Null
        Get-HvmAppVersion $root | Should -Be '1.0.0 (development copy)'
        $wt = Join-Path $TestDrive 'wt'; New-Item -ItemType Directory $wt | Out-Null
        Set-Content (Join-Path $wt 'VERSION') '1.0.0'; Set-Content (Join-Path $wt '.git') 'gitdir: x'
        Get-HvmAppVersion $wt | Should -Be '1.0.0 (development copy)'
    }
    It 'is unknown without a VERSION file' { Get-HvmAppVersion $root | Should -Be 'unknown' }
    It 'is unknown when VERSION is a folder' {
        New-Item -ItemType Directory (Join-Path $root 'VERSION') | Out-Null
        Get-HvmAppVersion $root | Should -Be 'unknown'
    }
    It 'is unknown for an empty or malformed VERSION' {
        foreach ($bad in '', 'v1.0.0', '1.0', '1.0.0.0', 'latest', '1.0.0-', '1.0.0 beta', "1.0.0`n2.0.0", '1.0.0-$(evil)') {
            Set-Content (Join-Path $root 'VERSION') $bad
            Get-HvmAppVersion $root | Should -Be 'unknown'
        }
    }
    It 'says unknown (development copy) for a checkout without a VERSION file' {
        New-Item -ItemType Directory (Join-Path $root '.git') | Out-Null
        Get-HvmAppVersion $root | Should -Be 'unknown (development copy)'
    }
    It 'uses the folder above src by default, which holds this repository VERSION' {
        $expected = "$(Get-Content (Join-Path $PSScriptRoot '..' '..' 'VERSION') -Raw)".Trim()
        Get-HvmAppVersion | Should -BeLike "$expected*"
    }
    It 'property: gives back any valid version it reads' {
        $rng = New-Object Random 21
        for ($i = 0; $i -lt 100; $i++) {
            $v = '{0}.{1}.{2}' -f $rng.Next(0, 1000), $rng.Next(0, 1000), $rng.Next(0, 1000)
            if ($rng.Next(3) -eq 0) { $v += '-rc.' + $rng.Next(0, 99) }
            Set-Content (Join-Path $root 'VERSION') $v
            Get-HvmAppVersion $root | Should -Be $v
        }
    }
}

Describe 'Get-HvmInstallStatus' {
    It 'reports whether the scripts and the config are protected' {
        Mock Test-HvmPathProtected { $Path -eq 'C:\app' }
        $s = Get-HvmInstallStatus 'C:\app' 'C:\data\config.json'
        $s.Root | Should -Be 'C:\app'
        $s.ConfigFile | Should -Be 'C:\data\config.json'
        $s.ScriptsSafe | Should -BeTrue
        $s.ConfigSafe | Should -BeFalse
    }
    It 'looks up the config file of this copy when none is given' {
        Mock Test-HvmPathProtected { $true }
        (Get-HvmInstallStatus 'C:\app').ConfigFile | Should -Be (Get-HvmConfigPath)
    }
}

Describe 'Invoke-HvmPreLaunchScript with protection required' {
    BeforeEach {
        Mock Start-Process { New-FakeProc }
        $script:ps1 = Join-Path $TestDrive 'guarded.ps1'; Set-Content $script:ps1 'exit 0'
    }
    It 'refuses a script that non-administrators can change' {
        Mock Test-HvmPathProtected { $false }
        { Invoke-HvmPreLaunchScript 'vm' $script:ps1 300 $true } | Should -Throw '*can be changed without administrator rights*'
        Should -Invoke Start-Process -Times 0
    }
    It 'runs a protected script' {
        Mock Test-HvmPathProtected { $true }
        Invoke-HvmPreLaunchScript 'vm' $script:ps1 300 $true
        Should -Invoke Start-Process -Times 1
    }
    It 'does not check anything when protection is not required' {
        Mock Test-HvmPathProtected { $false }
        Invoke-HvmPreLaunchScript 'vm' $script:ps1 300 $false
        Should -Invoke Test-HvmPathProtected -Times 0
        Should -Invoke Start-Process -Times 1
    }
}

Describe 'Remove-HvmSigningCert' {
    BeforeEach {
        Mock Remove-HvmCertFromStore {}
        Mock Set-ItemProperty {}
        Mock Remove-ItemProperty {}
        Mock Get-ChildItem {
            [pscustomobject]@{ Subject = 'CN=GPU-P Launcher (local RDP signing)'; Thumbprint = 'AAA' }
            [pscustomobject]@{ Subject = 'CN=Something else'; Thumbprint = 'ZZZ' }
        }
    }
    It 'removes the certificate from every store and keeps other trusted signers' {
        Mock Get-ItemProperty { [pscustomobject]@{ TrustedCertThumbprints = 'BBB,AAA' } }
        Remove-HvmSigningCert | Should -Be 1
        foreach ($store in 'My', 'Root', 'TrustedPublisher') {
            Should -Invoke Remove-HvmCertFromStore -Times 1 -ParameterFilter { $StoreName -eq $store -and $Thumbprint -eq 'AAA' }
        }
        Should -Invoke Remove-HvmCertFromStore -Times 0 -ParameterFilter { $Thumbprint -eq 'ZZZ' }
        Should -Invoke Set-ItemProperty -Times 1 -ParameterFilter { $Value -eq 'BBB' }
        Should -Invoke Remove-ItemProperty -Times 0
    }
    It 'removes the policy value when ours was the only signer' {
        Mock Get-ItemProperty { [pscustomobject]@{ TrustedCertThumbprints = 'AAA' } }
        Remove-HvmSigningCert | Should -Be 1
        Should -Invoke Remove-ItemProperty -Times 1 -ParameterFilter { $Name -eq 'TrustedCertThumbprints' }
        Should -Invoke Set-ItemProperty -Times 0
    }
    It 'leaves the policy alone when there is no certificate to remove' {
        Mock Get-ChildItem { [pscustomobject]@{ Subject = 'CN=Something else'; Thumbprint = 'ZZZ' } }
        Mock Get-ItemProperty { [pscustomobject]@{ TrustedCertThumbprints = 'BBB' } }
        Remove-HvmSigningCert | Should -Be 0
        Should -Invoke Remove-HvmCertFromStore -Times 0
        Should -Invoke Set-ItemProperty -Times 0
        Should -Invoke Remove-ItemProperty -Times 0
    }
    It 'copes with a missing policy value' {
        Mock Get-ItemProperty { $null }
        Remove-HvmSigningCert | Should -Be 1
        Should -Invoke Set-ItemProperty -Times 0
        Should -Invoke Remove-ItemProperty -Times 0
    }
}

Describe 'Get-HvmAcl' {
    It 'turns the access list into plain owner and rule data' {
        $acl = [pscustomobject]@{}
        $acl | Add-Member ScriptMethod GetOwner { param($type) [pscustomobject]@{ Value = 'S-1-5-32-544' } }
        $acl | Add-Member ScriptMethod GetAccessRules {
            param($explicit, $inherited, $type)
            [pscustomobject]@{ IdentityReference = [pscustomobject]@{ Value = 'S-1-5-18' }; FileSystemRights = 2032127; AccessControlType = 'Allow' }
            [pscustomobject]@{ IdentityReference = [pscustomobject]@{ Value = 'S-1-5-32-545' }; FileSystemRights = 2; AccessControlType = 'Deny' }
        }
        Mock Get-Acl { $acl }
        $r = Get-HvmAcl 'C:\x'
        $r.Owner | Should -Be 'S-1-5-32-544'
        @($r.Rules).Count | Should -Be 2
        $r.Rules[0].Sid | Should -Be 'S-1-5-18'
        $r.Rules[0].Rights | Should -Be 2032127
        $r.Rules[0].Allow | Should -BeTrue
        $r.Rules[1].Allow | Should -BeFalse
    }
}

Describe 'Remove-HvmCertFromStore' {
    BeforeEach {
        $script:removed = @(); $script:closed = 0
        $script:fakeStore = [pscustomobject]@{}
        $script:fakeStore | Add-Member ScriptProperty Certificates { @([pscustomobject]@{ Thumbprint = 'AAA' }, [pscustomobject]@{ Thumbprint = 'BBB' }) }
        $script:fakeStore | Add-Member ScriptMethod Open { param($m) }
        $script:fakeStore | Add-Member ScriptMethod Remove { param($c) $script:removed += $c.Thumbprint }
        $script:fakeStore | Add-Member ScriptMethod Close { $script:closed++ }
        Mock New-Object { $script:fakeStore }
    }
    It 'removes only the certificate with that thumbprint and closes the store' {
        Remove-HvmCertFromStore 'Root' 'AAA'
        $script:removed | Should -Be @('AAA')
        $script:closed | Should -Be 1
    }
    It 'does nothing when the certificate is not there' {
        Remove-HvmCertFromStore 'Root' 'NOPE'
        $script:removed.Count | Should -Be 0
        $script:closed | Should -Be 1
    }
}

# ---------- Remote Desktop options of one VM (user, screen, sharing) ----------

Describe 'Remote Desktop options helpers' {
    BeforeAll {
        $script:RdpNames = 'RdpUser', 'Fullscreen', 'Multimon', 'Clipboard', 'Microphone', 'Printers', 'Smartcards', 'Webauthn', 'Drives'
        $script:RdpFlags = 'Fullscreen', 'Multimon', 'Clipboard', 'Microphone', 'Printers', 'Smartcards', 'Webauthn'
        # A reproducible random set of options: the seed is in the name of a failing case, so it can be run again.
        function New-RandomRdp([int]$Seed) {
            $r = [System.Random]::new($Seed)
            $text = { $chars = 'ab C:;D:\*.-_'.ToCharArray(); $n = $r.Next(0, 12); $s = ''; for ($i = 0; $i -lt $n; $i++) { $s += $chars[$r.Next($chars.Count)] }; $s }
            [pscustomobject]@{
                RdpUser = (& $text); Fullscreen = ($r.Next(2) -eq 1); Multimon = ($r.Next(2) -eq 1); Clipboard = ($r.Next(2) -eq 1)
                Microphone = ($r.Next(2) -eq 1); Printers = ($r.Next(2) -eq 1); Smartcards = ($r.Next(2) -eq 1); Webauthn = ($r.Next(2) -eq 1); Drives = (& $text)
            }
        }
    }

    Describe 'Get-HvmRdpDefaults' {
        It 'has the nine options' {
            @((Get-HvmRdpDefaults).PSObject.Properties.Name) | Should -Be @('User', 'Fullscreen', 'Multimon', 'Clipboard', 'Microphone', 'Printers', 'Smartcards', 'Webauthn', 'Drives')
        }
        It 'asks for the user and shares no drives by default' {
            (Get-HvmRdpDefaults).User | Should -Be ''
            (Get-HvmRdpDefaults).Drives | Should -Be ''
        }
        It 'starts full screen on all monitors' {
            (Get-HvmRdpDefaults).Fullscreen | Should -BeTrue
            (Get-HvmRdpDefaults).Multimon | Should -BeTrue
        }
        It 'shares the clipboard and the microphone, but not printers, smart cards or security keys' {
            $d = Get-HvmRdpDefaults
            $d.Clipboard | Should -BeTrue; $d.Microphone | Should -BeTrue
            $d.Printers | Should -BeFalse; $d.Smartcards | Should -BeFalse; $d.Webauthn | Should -BeFalse
        }
        It 'keeps the types: seven switches and two texts' {
            $d = Get-HvmRdpDefaults
            foreach ($flag in $script:RdpFlags) { $d.$flag | Should -BeOfType [bool] }
            $d.User | Should -BeOfType [string]; $d.Drives | Should -BeOfType [string]
        }
        It 'gives a new object each time, so changing one leaves the next alone' {
            $a = Get-HvmRdpDefaults; $a.Clipboard = $false; $a.Drives = 'X:'
            $b = Get-HvmRdpDefaults
            $b.Clipboard | Should -BeTrue; $b.Drives | Should -Be ''
        }
    }

    Describe 'the Remote Desktop options in the default config' {
        It 'are in the default config with the built-in values' {
            $c = Get-HvmDefaultConfig; $d = Get-HvmRdpDefaults
            $c.RdpUser | Should -Be $d.User; $c.RdpFullscreen | Should -Be $d.Fullscreen; $c.RdpMultimon | Should -Be $d.Multimon
            $c.RdpClipboard | Should -Be $d.Clipboard; $c.RdpMicrophone | Should -Be $d.Microphone; $c.RdpPrinters | Should -Be $d.Printers
            $c.RdpSmartcards | Should -Be $d.Smartcards; $c.RdpWebauthn | Should -Be $d.Webauthn; $c.RdpDrives | Should -Be $d.Drives
        }
        It 'are not settings: none is in the Settings section a new file lists' -ForEach @(
            @{ Key = 'RdpUser' }, @{ Key = 'RdpFullscreen' }, @{ Key = 'RdpMultimon' }, @{ Key = 'RdpClipboard' }, @{ Key = 'RdpMicrophone' },
            @{ Key = 'RdpPrinters' }, @{ Key = 'RdpSmartcards' }, @{ Key = 'RdpWebauthn' }, @{ Key = 'RdpDrives' }) {
            (Get-HvmTunableSettings).Contains($Key) | Should -BeFalse
        }
        It 'leave the other Remote Desktop settings where they were' -ForEach @(
            @{ Key = 'RdpFontSmoothing' }, @{ Key = 'Rdp60Fps' }, @{ Key = 'RdpHighAudio' }, @{ Key = 'RdpSign' }, @{ Key = 'RdpWaitSeconds' }) {
            (Get-HvmTunableSettings).Contains($Key) | Should -BeTrue
        }
        It 'are not read from the Settings section of an older file' -ForEach @(
            @{ Key = 'RdpUser'; Saved = '"bob"'; Default = '' }, @{ Key = 'RdpFullscreen'; Saved = 'false'; Default = $true },
            @{ Key = 'RdpMultimon'; Saved = 'false'; Default = $true }, @{ Key = 'RdpClipboard'; Saved = 'false'; Default = $true },
            @{ Key = 'RdpMicrophone'; Saved = 'false'; Default = $true }, @{ Key = 'RdpPrinters'; Saved = 'true'; Default = $false },
            @{ Key = 'RdpSmartcards'; Saved = 'true'; Default = $false }, @{ Key = 'RdpWebauthn'; Saved = 'true'; Default = $false },
            @{ Key = 'RdpDrives'; Saved = '"C:"'; Default = '' }) {
            $f = Join-Path $TestDrive 'old-settings.json'
            Set-Content $f "{`"Settings`":{`"$Key`":$Saved}}"
            (Get-HvmConfig $f)[$Key] | Should -Be $Default
        }
        It 'are never read from the Settings section, for any saved value (property, 40 seeds)' -ForEach (1..40 | ForEach-Object { @{ Seed = $_ } }) {
            $o = New-RandomRdp $Seed
            $settings = [ordered]@{ RdpUser = $o.RdpUser; RdpFullscreen = $o.Fullscreen; RdpMultimon = $o.Multimon; RdpClipboard = $o.Clipboard
                                    RdpMicrophone = $o.Microphone; RdpPrinters = $o.Printers; RdpSmartcards = $o.Smartcards; RdpWebauthn = $o.Webauthn; RdpDrives = $o.Drives }
            $f = Join-Path $TestDrive "prop-$Seed.json"
            (@{ Settings = $settings } | ConvertTo-Json) | Set-Content $f
            $c = Get-HvmConfig $f; $d = Get-HvmDefaultConfig
            foreach ($k in $settings.Keys) { $c[$k] | Should -Be $d[$k] -Because "seed $Seed, $k" }
        }
    }

    Describe 'Get-HvmVmSettings Remote Desktop options' {
        BeforeEach { $script:f = Join-Path $TestDrive 'vm-rdp.json'; Remove-Item $script:f -ErrorAction SilentlyContinue }
        It 'gives the built-in defaults without a file' {
            $s = Get-HvmVmSettings 'a' $script:f; $d = Get-HvmRdpDefaults
            $s.RdpUser | Should -Be $d.User; $s.Drives | Should -Be $d.Drives
            foreach ($flag in $script:RdpFlags) { $s.$flag | Should -Be $d.$flag }
        }
        It 'gives the built-in defaults for a VM without an entry' {
            Set-Content $script:f '{"Vms":[{"Name":"a","Clipboard":false,"RdpUser":"x"}]}'
            $s = Get-HvmVmSettings 'other' $script:f
            $s.Clipboard | Should -BeTrue; $s.RdpUser | Should -Be ''
        }
        It 'reads the options of the entry' {
            Set-Content $script:f '{"Vms":[{"Name":"a","RdpUser":"bob","Fullscreen":false,"Multimon":false,"Clipboard":false,"Microphone":false,"Printers":true,"Smartcards":true,"Webauthn":true,"Drives":"C:;D:"}]}'
            $s = Get-HvmVmSettings 'a' $script:f
            $s.RdpUser | Should -Be 'bob'; $s.Drives | Should -Be 'C:;D:'
            $s.Fullscreen | Should -BeFalse; $s.Multimon | Should -BeFalse; $s.Clipboard | Should -BeFalse; $s.Microphone | Should -BeFalse
            $s.Printers | Should -BeTrue; $s.Smartcards | Should -BeTrue; $s.Webauthn | Should -BeTrue
        }
        It 'keeps the default of an option the entry leaves out, and a saved false is not mistaken for a missing one' {
            Set-Content $script:f '{"Vms":[{"Name":"a","Clipboard":false,"Printers":true}]}'
            $s = Get-HvmVmSettings 'a' $script:f
            $s.Clipboard | Should -BeFalse; $s.Printers | Should -BeTrue
            $s.Microphone | Should -BeTrue; $s.Fullscreen | Should -BeTrue; $s.Webauthn | Should -BeFalse
        }
        It 'reads an empty user and empty drives as saved, not as missing' {
            Set-Content $script:f '{"Vms":[{"Name":"a","RdpUser":"","Drives":""}]}'
            $s = Get-HvmVmSettings 'a' $script:f
            $s.RdpUser | Should -Be ''; $s.Drives | Should -Be ''
        }
        It 'does not mix up two VMs' {
            Set-Content $script:f '{"Vms":[{"Name":"a","Drives":"A:"},{"Name":"b","Drives":"B:","Smartcards":true}]}'
            (Get-HvmVmSettings 'a' $script:f).Drives | Should -Be 'A:'
            (Get-HvmVmSettings 'b' $script:f).Drives | Should -Be 'B:'
            (Get-HvmVmSettings 'a' $script:f).Smartcards | Should -BeFalse
        }
        It 'reads back whatever was saved (property, 40 seeds)' -ForEach (1..40 | ForEach-Object { @{ Seed = $_ } }) {
            $o = New-RandomRdp $Seed
            $entry = [ordered]@{ Name = 'vm' }; foreach ($n in $script:RdpNames) { $entry[$n] = $o.$n }
            (@{ Vms = @($entry) } | ConvertTo-Json -Depth 4) | Set-Content $script:f
            $s = Get-HvmVmSettings 'vm' $script:f
            foreach ($n in $script:RdpNames) { $s.$n | Should -Be $o.$n -Because "seed $Seed, $n" }
        }
    }

    Describe 'Set-HvmRdpOptions' {
        It 'puts the user and the eight options into the config' {
            $c = Get-HvmDefaultConfig
            Set-HvmRdpOptions $c 'bob' ([pscustomobject]@{ Fullscreen = $false; Multimon = $false; Clipboard = $false; Microphone = $false; Printers = $true; Smartcards = $true; Webauthn = $true; Drives = 'C:' })
            $c.RdpUser | Should -Be 'bob'; $c.RdpDrives | Should -Be 'C:'
            $c.RdpFullscreen | Should -BeFalse; $c.RdpMultimon | Should -BeFalse; $c.RdpClipboard | Should -BeFalse; $c.RdpMicrophone | Should -BeFalse
            $c.RdpPrinters | Should -BeTrue; $c.RdpSmartcards | Should -BeTrue; $c.RdpWebauthn | Should -BeTrue
        }
        It 'clears the user when none is given' {
            $c = Get-HvmDefaultConfig; $c.RdpUser = 'old'
            Set-HvmRdpOptions $c '' (Get-HvmRdpDefaults)
            $c.RdpUser | Should -Be ''
        }
        It 'leaves every other setting alone' {
            $c = Get-HvmDefaultConfig; $before = Copy-HvmConfig $c
            Set-HvmRdpOptions $c 'bob' ([pscustomobject]@{ Fullscreen = $false; Multimon = $false; Clipboard = $false; Microphone = $false; Printers = $true; Smartcards = $true; Webauthn = $true; Drives = 'C:' })
            foreach ($k in $before.Keys | Where-Object { $_ -notin $script:HvmNotStored }) { $c[$k] | Should -Be $before[$k] -Because $k }
        }
        It 'turns a value that is not a bool into one' {
            $c = Get-HvmDefaultConfig
            Set-HvmRdpOptions $c 'u' ([pscustomobject]@{ Fullscreen = 0; Multimon = 1; Clipboard = ''; Microphone = 'x'; Printers = $null; Smartcards = 2; Webauthn = 0; Drives = 5 })
            $c.RdpFullscreen | Should -BeFalse; $c.RdpMultimon | Should -BeTrue; $c.RdpClipboard | Should -BeFalse
            $c.RdpMicrophone | Should -BeTrue; $c.RdpPrinters | Should -BeFalse; $c.RdpSmartcards | Should -BeTrue
            $c.RdpDrives | Should -Be '5'
        }
        It 'turns everything off for options that are missing' {
            $c = Get-HvmDefaultConfig
            Set-HvmRdpOptions $c 'u' ([pscustomobject]@{})
            foreach ($k in 'RdpFullscreen', 'RdpMultimon', 'RdpClipboard', 'RdpMicrophone', 'RdpPrinters', 'RdpSmartcards', 'RdpWebauthn') { $c[$k] | Should -BeFalse -Because $k }
            $c.RdpDrives | Should -Be ''
        }
        It 'gives the lines of the .rdp file what was set, for any options (property, 40 seeds)' -ForEach (1..40 | ForEach-Object { @{ Seed = $_ } }) {
            $o = New-RandomRdp $Seed
            $c = Get-HvmDefaultConfig
            Set-HvmRdpOptions $c $o.RdpUser $o
            $l = Get-HvmRdpLines '1.2.3.4' $c
            $b = { param($v) if ($v) { 1 } else { 0 } }
            $l | Should -Contain "screen mode id:i:$(if ($o.Fullscreen) { 2 } else { 1 })"
            $l | Should -Contain "use multimon:i:$(& $b $o.Multimon)"
            $l | Should -Contain "redirectclipboard:i:$(& $b $o.Clipboard)"
            $l | Should -Contain "audiocapturemode:i:$(& $b $o.Microphone)"
            $l | Should -Contain "redirectprinters:i:$(& $b $o.Printers)"
            $l | Should -Contain "redirectsmartcards:i:$(& $b $o.Smartcards)"
            $l | Should -Contain "redirectwebauthn:i:$(& $b $o.Webauthn)"
            $l | Should -Contain "drivestoredirect:s:$($o.Drives)"
            if ($o.RdpUser) { $l | Should -Contain "username:s:$($o.RdpUser)" } else { @($l | Where-Object { $_ -like 'username:*' }).Count | Should -Be 0 }
        }
    }

    Describe 'Connect-HvmVm uses the options of the VM' {
        BeforeEach {
            $env:TEMP = $TestDrive
            Mock Start-Process {}
            Mock Wait-HvmRdp { '10.0.0.5' }
            Mock Add-HvmRdpSignature { $true }
            $script:f = Join-Path $TestDrive 'connect-config.json'; Remove-Item $script:f -ErrorAction SilentlyContinue
            function Read-RdpFile { Get-Content (Join-Path $TestDrive 'GPU-VM-vm.rdp') }
        }
        It 'writes the user, screen and sharing of the VM into its .rdp file' {
            Set-Content $script:f '{"Vms":[{"Name":"vm","RdpUser":"bob","Fullscreen":false,"Multimon":false,"Clipboard":false,"Microphone":false,"Printers":true,"Smartcards":true,"Webauthn":true,"Drives":"C:"}]}'
            Connect-HvmVm 'vm' (New-Cfg @{ ConfigFile = $script:f })
            $l = Read-RdpFile
            $l | Should -Contain 'username:s:bob'; $l | Should -Contain 'screen mode id:i:1'; $l | Should -Contain 'use multimon:i:0'
            $l | Should -Contain 'redirectclipboard:i:0'; $l | Should -Contain 'audiocapturemode:i:0'; $l | Should -Contain 'redirectprinters:i:1'
            $l | Should -Contain 'redirectsmartcards:i:1'; $l | Should -Contain 'redirectwebauthn:i:1'; $l | Should -Contain 'drivestoredirect:s:C:'
        }
        It 'uses the built-in defaults for a VM that has no entry' {
            Connect-HvmVm 'vm' (New-Cfg @{ ConfigFile = $script:f })
            $l = Read-RdpFile
            $l | Should -Contain 'screen mode id:i:2'; $l | Should -Contain 'redirectclipboard:i:1'; $l | Should -Contain 'redirectprinters:i:0'
            @($l | Where-Object { $_ -like 'username:*' }).Count | Should -Be 0
        }
        It 'does not take the options from the config the caller passes in' {
            Connect-HvmVm 'vm' (New-Cfg @{ ConfigFile = $script:f; RdpFullscreen = $false; RdpClipboard = $false; RdpUser = 'global' })
            $l = Read-RdpFile
            $l | Should -Contain 'screen mode id:i:2'; $l | Should -Contain 'redirectclipboard:i:1'
            @($l | Where-Object { $_ -like 'username:*' }).Count | Should -Be 0
        }
        It 'leaves the config of the caller untouched' {
            Set-Content $script:f '{"Vms":[{"Name":"vm","RdpUser":"bob","Printers":true}]}'
            $cfg = New-Cfg @{ ConfigFile = $script:f }
            Connect-HvmVm 'vm' $cfg
            $cfg.RdpUser | Should -Be ''; $cfg.RdpPrinters | Should -BeFalse
        }
        It 'keeps the VMs apart' {
            Set-Content $script:f '{"Vms":[{"Name":"vm","Drives":"A:"},{"Name":"other","Drives":"B:"}]}'
            Connect-HvmVm 'vm' (New-Cfg @{ ConfigFile = $script:f })
            Read-RdpFile | Should -Contain 'drivestoredirect:s:A:'
        }
    }
}

# ---------- run at startup (Task Scheduler) ----------

Describe 'Get-HvmStartupCommand' {
    BeforeEach {
        $script:app = Join-Path $TestDrive "app $([guid]::NewGuid().ToString('N').Substring(0, 6))"
        $script:src = Join-Path $script:app 'src'
        New-Item -ItemType Directory -Path $script:src -Force | Out-Null
        $script:exe = Join-Path $script:app 'Hyper Launchpad.exe'
    }
    It 'runs the launcher exe when it is next to the src folder' {
        Set-Content -LiteralPath $script:exe -Value 'x'
        $c = Get-HvmStartupCommand $script:src
        $c.Execute | Should -Be $script:exe
        $c.Arguments | Should -Be ''
        $c.WorkingDirectory | Should -Be $script:app
    }
    It 'runs the script with Windows PowerShell when there is no launcher' {
        $c = Get-HvmStartupCommand $script:src
        $c.Execute | Should -Be 'powershell.exe'
        $c.Arguments | Should -Be "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File `"$(Join-Path $script:src 'HyperLaunchpad.ps1')`""
        $c.WorkingDirectory | Should -Be $script:app
    }
    It 'passes a settings file on, through PowerShell, even when the launcher is there' {
        Set-Content -LiteralPath $script:exe -Value 'x'
        $c = Get-HvmStartupCommand $script:src 'D:\My Settings\config.json'
        $c.Execute | Should -Be 'powershell.exe'
        $c.Arguments | Should -BeLike '*-File "*HyperLaunchpad.ps1" -ConfigFile "D:\My Settings\config.json"'
    }
    It 'quotes a script path with spaces' {
        $c = Get-HvmStartupCommand $script:src
        $c.Arguments | Should -Match '-File "[^"]* [^"]*\\HyperLaunchpad\.ps1"$'
    }
    It 'does not take a folder named like the launcher for the launcher' {
        New-Item -ItemType Directory -Path $script:exe | Out-Null
        (Get-HvmStartupCommand $script:src).Execute | Should -Be 'powershell.exe'
    }
    It 'adds no -ConfigFile when the settings file is empty' {
        (Get-HvmStartupCommand $script:src '').Arguments | Should -Not -Match 'ConfigFile'
    }
    It 'defaults to the folder of the scripts' {
        $c = Get-HvmStartupCommand
        $c.WorkingDirectory | Should -Be (Split-Path -Parent (Resolve-Path (Join-Path $PSScriptRoot '..')).Path)
    }
    It 'property: for any folder and settings file, -ConfigFile is passed exactly when a settings file is given, and the exe only runs without one' {
        $rng = New-Object System.Random 4711
        $chars = 'abcXYZ019 _-.()'.ToCharArray()
        for ($i = 0; $i -lt 200; $i++) {
            $name = -join (1..($rng.Next(1, 12)) | ForEach-Object { $chars[$rng.Next($chars.Length)] })
            $name = $name.Trim(' .'); if (-not $name) { $name = 'n' }
            $app = Join-Path $TestDrive "p$i-$name"
            $src = Join-Path $app 'src'
            New-Item -ItemType Directory -Path $src -Force | Out-Null
            $withExe = $rng.Next(2) -eq 1
            if ($withExe) { Set-Content -LiteralPath (Join-Path $app 'Hyper Launchpad.exe') -Value 'x' }
            $cfg = if ($rng.Next(2) -eq 1) { Join-Path $TestDrive "cfg $name.json" } else { '' }
            $c = Get-HvmStartupCommand $src $cfg
            $c.WorkingDirectory | Should -Be $app
            ($c.Arguments -match ' -ConfigFile ') | Should -Be ([bool]$cfg)
            if ($withExe -and -not $cfg) { $c.Execute | Should -Be (Join-Path $app 'Hyper Launchpad.exe'); $c.Arguments | Should -Be '' }
            else {
                $c.Execute | Should -Be 'powershell.exe'
                $c.Arguments | Should -BeLike "*-File `"$([WildcardPattern]::Escape((Join-Path $src 'HyperLaunchpad.ps1')))`"*"
                ([regex]::Matches($c.Arguments, '"')).Count % 2 | Should -Be 0     # every quote is closed
            }
        }
    }
}

Describe 'Test-HvmStartupTask' {
    It 'is $true when the task exists' {
        Mock Get-HvmScheduledTask { [pscustomobject]@{ TaskName = 'Hyper Launchpad' } }
        Test-HvmStartupTask | Should -BeTrue
    }
    It 'is $false when there is no task' {
        Mock Get-HvmScheduledTask { $null }
        Test-HvmStartupTask | Should -BeFalse
    }
    It 'is $false when the lookup returns nothing at all' {
        Mock Get-HvmScheduledTask { }
        Test-HvmStartupTask | Should -BeFalse
    }
    It 'looks for the task by its name' {
        Mock Get-HvmScheduledTask { $null }
        Test-HvmStartupTask | Out-Null
        Should -Invoke Get-HvmScheduledTask -Times 1 -ParameterFilter { $Name -eq 'Hyper Launchpad' }
    }
    It 'returns a plain boolean' {
        Mock Get-HvmScheduledTask { [pscustomobject]@{} }
        Test-HvmStartupTask | Should -BeOfType [bool]
    }
    It 'lets a failed lookup through' {
        Mock Get-HvmScheduledTask { throw 'no task scheduler' }
        { Test-HvmStartupTask } | Should -Throw 'no task scheduler'
    }
}

Describe 'Set-HvmStartupTask' {
    BeforeEach {
        Mock Register-HvmLogonTask {}
        Mock Unregister-HvmScheduledTask {}
        Mock Get-HvmCurrentUserName { 'PC\me' }
        Mock Get-HvmStartupCommand { [pscustomobject]@{ Execute = "x:$Root|$ConfigFile"; Arguments = ''; WorkingDirectory = 'w' } }
    }
    It 'makes the task for the given user, running this copy' {
        Set-HvmStartupTask $true 'C:\App\src' '' 'PC\other'
        Should -Invoke Register-HvmLogonTask -Times 1 -ParameterFilter { $Name -eq 'Hyper Launchpad' -and $User -eq 'PC\other' -and $Command.Execute -eq 'x:C:\App\src|' }
        Should -Invoke Get-HvmCurrentUserName -Times 0
    }
    It 'uses the current user when none is given' {
        Set-HvmStartupTask $true 'C:\App\src'
        Should -Invoke Register-HvmLogonTask -Times 1 -ParameterFilter { $User -eq 'PC\me' }
    }
    It 'passes the settings file on to the command' {
        Set-HvmStartupTask $true 'C:\App\src' 'D:\c.json'
        Should -Invoke Register-HvmLogonTask -Times 1 -ParameterFilter { $Command.Execute -eq 'x:C:\App\src|D:\c.json' }
    }
    It 'defaults to the folder of the scripts' {
        Set-HvmStartupTask $true
        Should -Invoke Get-HvmStartupCommand -Times 1 -ParameterFilter { $Root -and (Test-Path -LiteralPath (Join-Path $Root 'HyperLaunchpad.Core.ps1')) }
    }
    It 'removes the task when turned off, without making one' {
        Set-HvmStartupTask $false 'C:\App\src'
        Should -Invoke Unregister-HvmScheduledTask -Times 1 -ParameterFilter { $Name -eq 'Hyper Launchpad' }
        Should -Invoke Register-HvmLogonTask -Times 0
        Should -Invoke Get-HvmCurrentUserName -Times 0
    }
    It 'does not remove anything when turned on' {
        Set-HvmStartupTask $true 'C:\App\src'
        Should -Invoke Unregister-HvmScheduledTask -Times 0
    }
    It 'lets a failure to make the task through' {
        Mock Register-HvmLogonTask { throw 'Access is denied' }
        { Set-HvmStartupTask $true 'C:\App\src' } | Should -Throw 'Access is denied'
    }
    It 'lets a failure to remove the task through' {
        Mock Unregister-HvmScheduledTask { throw 'busy' }
        { Set-HvmStartupTask $false } | Should -Throw 'busy'
    }
    It 'property: on always registers exactly once, off always unregisters exactly once' {
        $rng = New-Object System.Random 99
        for ($i = 0; $i -lt 100; $i++) {
            $on = $rng.Next(2) -eq 1
            $user = if ($rng.Next(2) -eq 1) { "PC\u$i" } else { '' }
            Set-HvmStartupTask $on "C:\A$i\src" '' $user
        }
        # the same seed again, to count what was expected
        $rng = New-Object System.Random 99; $ons = 0; $currentUser = 0
        for ($i = 0; $i -lt 100; $i++) { $on = $rng.Next(2) -eq 1; $named = $rng.Next(2) -eq 1; if ($on) { $ons++; if (-not $named) { $currentUser++ } } }
        Should -Invoke Register-HvmLogonTask -Times $ons -Exactly
        Should -Invoke Unregister-HvmScheduledTask -Times (100 - $ons) -Exactly
        Should -Invoke Get-HvmCurrentUserName -Times $currentUser -Exactly
    }
}

Describe 'Get-HvmScheduledTask' {
    It 'returns the task with that name' {
        Mock Get-ScheduledTask { [pscustomobject]@{ TaskName = $TaskName } }
        (Get-HvmScheduledTask 'Hyper Launchpad').TaskName | Should -Be 'Hyper Launchpad'
    }
    It 'returns nothing when there is no such task' {
        Mock Get-ScheduledTask { }
        Get-HvmScheduledTask 'missing' | Should -BeNullOrEmpty
    }
    It 'asks quietly, so a missing task is not an error' {
        Mock Get-ScheduledTask { Write-Error 'No MSFT_ScheduledTask objects found' }
        $ErrorActionPreference = 'Stop'; { Get-HvmScheduledTask 'x' } | Should -Not -Throw
        Should -Invoke Get-ScheduledTask -Times 1 -ParameterFilter { $TaskName -eq 'x' }
    }
}

Describe 'Get-HvmCurrentUserName' {
    It 'is the account of this process' {
        Get-HvmCurrentUserName | Should -Be ([Security.Principal.WindowsIdentity]::GetCurrent().Name)
    }
    It 'names the computer or domain and the user' {
        Get-HvmCurrentUserName | Should -Match '^[^\\]+\\[^\\]+$'
    }
}

Describe 'Register-HvmLogonTask' {
    BeforeEach {
        Mock New-ScheduledTaskAction { 'ACTION' }
        Mock New-ScheduledTaskTrigger { 'TRIGGER' }
        Mock New-ScheduledTaskPrincipal { 'PRINCIPAL' }
        Mock New-ScheduledTaskSettingsSet { 'SETTINGS' }
        Mock Register-ScheduledTask -RemoveParameterType Action, Trigger, Principal, Settings { 'TASK' }
        $script:cmd = [pscustomobject]@{ Execute = 'powershell.exe'; Arguments = '-File "C:\A b\x.ps1"'; WorkingDirectory = 'C:\A b' }
    }
    It 'runs the command with its arguments in its folder' {
        Register-HvmLogonTask 'T' $script:cmd 'PC\me'
        Should -Invoke New-ScheduledTaskAction -Times 1 -ParameterFilter { $Execute -eq 'powershell.exe' -and $Argument -eq '-File "C:\A b\x.ps1"' -and $WorkingDirectory -eq 'C:\A b' }
    }
    It 'passes no arguments when the command has none' {
        $script:cmd.Arguments = ''
        Register-HvmLogonTask 'T' $script:cmd 'PC\me'
        Should -Invoke New-ScheduledTaskAction -Times 1 -ParameterFilter { -not $PSBoundParameters.ContainsKey('Argument') }
    }
    It 'starts when that user signs in' {
        Register-HvmLogonTask 'T' $script:cmd 'PC\me'
        Should -Invoke New-ScheduledTaskTrigger -Times 1 -ParameterFilter { $AtLogOn -and $User -eq 'PC\me' }
    }
    It 'runs as that user with administrator rights' {
        Register-HvmLogonTask 'T' $script:cmd 'PC\me'
        Should -Invoke New-ScheduledTaskPrincipal -Times 1 -ParameterFilter { $UserId -eq 'PC\me' -and $LogonType -eq 'Interactive' -and $RunLevel -eq 'Highest' }
    }
    It 'is never stopped for running long or for running on battery' {
        Register-HvmLogonTask 'T' $script:cmd 'PC\me'
        Should -Invoke New-ScheduledTaskSettingsSet -Times 1 -ParameterFilter { $AllowStartIfOnBatteries -and $DontStopIfGoingOnBatteries -and $ExecutionTimeLimit -eq [TimeSpan]::Zero -and $MultipleInstances -eq 'IgnoreNew' }
    }
    It 'registers the parts under the name, replacing an older task, and returns nothing' {
        $out = Register-HvmLogonTask 'Hyper Launchpad' $script:cmd 'PC\me'
        $out | Should -BeNullOrEmpty
        Should -Invoke Register-ScheduledTask -Times 1 -ParameterFilter {
            $TaskName -eq 'Hyper Launchpad' -and $Action -eq 'ACTION' -and $Trigger -eq 'TRIGGER' -and $Principal -eq 'PRINCIPAL' -and $Settings -eq 'SETTINGS' -and $Force -and $Description
        }
    }
    It 'lets a failure to register through' {
        Mock Register-ScheduledTask -RemoveParameterType Action, Trigger, Principal, Settings { throw 'Access is denied' }
        { Register-HvmLogonTask 'T' $script:cmd 'PC\me' } | Should -Throw 'Access is denied'
    }
}

Describe 'Unregister-HvmScheduledTask' {
    BeforeEach { Mock Unregister-ScheduledTask {} }
    It 'removes the task when it exists' {
        Mock Get-ScheduledTask { [pscustomobject]@{ TaskName = 'T' } }
        Unregister-HvmScheduledTask 'T'
        Should -Invoke Unregister-ScheduledTask -Times 1 -ParameterFilter { $TaskName -eq 'T' }
    }
    It 'does nothing when the task is not there' {
        Mock Get-ScheduledTask { }
        Unregister-HvmScheduledTask 'T'
        Should -Invoke Unregister-ScheduledTask -Times 0
    }
    It 'looks the task up quietly by its name' {
        Mock Get-ScheduledTask { Write-Error 'No MSFT_ScheduledTask objects found' }
        $ErrorActionPreference = 'Stop'; { Unregister-HvmScheduledTask 'Hyper Launchpad' } | Should -Not -Throw
        Should -Invoke Get-ScheduledTask -Times 1 -ParameterFilter { $TaskName -eq 'Hyper Launchpad' }
    }
    It 'lets a failure to remove through' {
        Mock Get-ScheduledTask { [pscustomobject]@{ TaskName = 'T' } }
        Mock Unregister-ScheduledTask { throw 'busy' }
        { Unregister-HvmScheduledTask 'T' } | Should -Throw 'busy'
    }
}
