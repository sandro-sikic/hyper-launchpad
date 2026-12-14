BeforeAll {
    . (Join-Path $PSScriptRoot '..' 'HyperLaunchpad.Platform.ps1')
    . (Join-Path $PSScriptRoot '..' 'HyperLaunchpad.Core.ps1')
    . (Join-Path $PSScriptRoot '..' 'HyperLaunchpad.UiLogic.ps1')

    function New-FakeJob([string[]]$Messages) {
        [pscustomobject]@{ ChildJobs = @([pscustomobject]@{ Information = @($Messages | ForEach-Object { [pscustomobject]@{ MessageData = $_ } }) }) }
    }
    function New-HvItem($Overrides = @{}) {
        $i = @{ Kind = 'hv'; State = 'Off'; Busy = $false; BusyOn = $false; BusySsh = $false; BusyOff = $false }
        foreach ($k in $Overrides.Keys) { $i[$k] = $Overrides[$k] }
        [pscustomobject]$i
    }
    function Get-Row($Actions, [string]$Key) { @($Actions | Where-Object { $_.Key -eq $Key })[0] }
}

Describe "UI logic" {
BeforeEach {
    $script:UiConfig = Join-Path $TestDrive 'ui-config.json'
    Remove-Item $script:UiConfig -ErrorAction SilentlyContinue
    $script:UiJobs = @{}
    $script:UiVmPoll = $null
    $script:UiConnPoll = $null
}

Describe 'Get-UiEmptyText' {
    It 'explains an empty Hyper-V group, and a missing Hyper-V' {
        Get-UiEmptyText ([pscustomobject]@{ Error = $null }) 'hv' | Should -Be 'No virtual machines'
        Get-UiEmptyText ([pscustomobject]@{ Error = 'boom' }) 'hv' | Should -BeLike '*not available*'
    }
    It 'says the VMs are loading while the first answer is not in' {
        Get-UiEmptyText ([pscustomobject]@{ Error = $null; Loading = $true }) 'hv' | Should -Be 'Loading virtual machines...'
    }
    It 'explains an empty custom group' {
        Get-UiEmptyText ([pscustomobject]@{ Error = $null }) 'custom' | Should -BeLike '*Use Create*'
    }
}

Describe 'saved connections' {
    It 'starts empty, saves, reads back and removes by name' {
        @(Get-UiCustom).Count | Should -Be 0
        Save-UiCustom @([pscustomobject]@{ Name = 'a'; Address = 'h1' }, [pscustomobject]@{ Name = 'b'; Address = 'h2' })
        @(Get-UiCustom).Name | Should -Be @('a', 'b')
        Remove-UiCustom ([pscustomobject]@{ Name = 'a' })
        @(Get-UiCustom).Name | Should -Be @('b')
    }
}

Describe 'Get-UiJobStatus' {
    It 'is null without a job, and for a job that has said nothing' {
        Get-UiJobStatus 'vm' | Should -BeNullOrEmpty
        $script:UiJobs['hv:vm:On'] = [pscustomobject]@{ ChildJobs = @() }
        Get-UiJobStatus 'vm' | Should -BeNullOrEmpty
        $script:UiJobs['hv:vm:On'] = New-FakeJob @()
        Get-UiJobStatus 'vm' | Should -BeNullOrEmpty
    }
    It 'gives the latest message of the job' {
        $script:UiJobs['hv:vm:Ssh'] = New-FakeJob @('Starting', "Waiting for 'vm' to boot and accept SSH...")
        Get-UiJobStatus 'vm' | Should -Be "Waiting for 'vm' to boot and accept SSH..."
    }
    It 'looks at the other jobs of the VM too, and not at the jobs of another VM' {
        $script:UiJobs['hv:vm:Off'] = New-FakeJob @("Shutting down 'vm'...")
        $script:UiJobs['hv:other:On'] = New-FakeJob @('not mine')
        Get-UiJobStatus 'vm' | Should -Be "Shutting down 'vm'..."
    }
}

Describe 'Write-UiLog' {
    It 'appends a dated line to the log in the temp folder' {
        $env:TEMP = $TestDrive
        Write-UiLog 'first'
        Write-UiLog 'second'
        $lines = Get-Content (Join-Path $TestDrive 'hyper-launchpad-error.log')
        $lines.Count | Should -Be 2
        $lines[0] | Should -BeLike '* first'
        $lines[1] | Should -BeLike '* second'
    }
    It 'never throws when the log cannot be written' {
        $env:TEMP = Join-Path $TestDrive 'no\such\folder'
        { Write-UiLog 'x' } | Should -Not -Throw
    }
}

Describe 'Get-UiModel' {
    BeforeEach {
        Mock Get-HvmVmList {
            @([pscustomobject]@{ Name = 'a'; State = 'Running'; Cpus = 2; RamBytes = 1GB; CpuUsage = 5; RamUsedBytes = 1GB; RamDemandBytes = 0 },
              [pscustomobject]@{ Name = 'b'; State = 'Off'; Cpus = 4; RamBytes = 2GB; CpuUsage = 0; RamUsedBytes = 0; RamDemandBytes = 0 })
        }
        Set-Content $script:UiConfig ('{"Settings":{"RdpMicrophone":false,"RdpPrinters":true,"RdpDrives":"C:","SshForwardAgent":true},' +
            '"Vms":[{"Name":"b","Hidden":true},{"Name":"a","Hidden":false}],' +
            '"Connections":[{"Name":"c1","Address":"h1","User":"u","Port":2222,"KeyFile":"k","Fullscreen":false,"Multimon":false,"Clipboard":false,"Microphone":true,"Printers":false,"Smartcards":true,"Webauthn":true,"Drives":"D:","ForwardAgent":false},{"Name":"c2","Address":"h2"}]}')
    }
    It 'lists the VMs with their numbers and the hidden flag' {
        $m = Get-UiModel
        $m.Error | Should -BeNullOrEmpty
        $a = $m.HyperV | Where-Object Name -eq 'a'; $b = $m.HyperV | Where-Object Name -eq 'b'
        $a.Kind | Should -Be 'hv'; $a.State | Should -Be 'Running'; $a.Cpus | Should -Be 2
        $a.Hidden | Should -BeFalse
        $b.Hidden | Should -BeTrue
    }
    It 'marks which buttons of a VM are busy and takes the status of its jobs' {
        $script:UiJobs['hv:a:Ssh'] = New-FakeJob @('Waiting for SSH')
        $m = Get-UiModel
        $a = $m.HyperV | Where-Object Name -eq 'a'; $b = $m.HyperV | Where-Object Name -eq 'b'
        $a.BusySsh | Should -BeTrue; $a.BusyOn | Should -BeFalse; $a.BusyOff | Should -BeFalse
        $a.Busy | Should -BeTrue
        $a.Status | Should -Be 'Waiting for SSH'
        $b.Busy | Should -BeFalse
        $b.Status | Should -BeNullOrEmpty
    }
    It 'shows a VM without any entry in the config as visible' {
        Remove-Item $script:UiConfig
        ($m = Get-UiModel).HyperV | ForEach-Object { $_.Hidden | Should -BeFalse }
    }
    It 'reports a Hyper-V problem and still lists the connections' {
        Mock Get-HvmVmList { throw 'Hyper-V is off' }
        $m = Get-UiModel
        $m.Error | Should -Be 'Hyper-V is off'
        @($m.HyperV).Count | Should -Be 0
        @($m.Custom).Count | Should -Be 2
    }
    It 'reads a saved connection with its own values' {
        $c1 = (Get-UiModel).Custom | Where-Object Name -eq 'c1'
        $c1.Kind | Should -Be 'rdp'; $c1.State | Should -Be 'RDP/SSH'
        $c1.Address | Should -Be 'h1'; $c1.User | Should -Be 'u'; $c1.Port | Should -Be 2222; $c1.KeyFile | Should -Be 'k'
        $c1.Fullscreen | Should -BeFalse; $c1.Multimon | Should -BeFalse; $c1.Clipboard | Should -BeFalse
        $c1.Microphone | Should -BeTrue; $c1.Printers | Should -BeFalse; $c1.Smartcards | Should -BeTrue; $c1.Webauthn | Should -BeTrue
        $c1.Drives | Should -Be 'D:'
        $c1.ForwardAgent | Should -BeFalse
    }
    It 'adds whether a connection is online, and leaves it unknown when there is no answer for it' {
        $script:UiConnPoll = @{ Ready = $true; Stamp = Get-Date; Online = @{ c1 = $true } }
        $m = Get-UiModel
        ($m.Custom | Where-Object Name -eq 'c1').Online | Should -BeTrue
        ($m.Custom | Where-Object Name -eq 'c2').Online | Should -BeNullOrEmpty
        $script:UiConnPoll = @{ Ready = $true; Stamp = Get-Date; Online = @{ c1 = $false } }
        ((Get-UiModel).Custom | Where-Object Name -eq 'c1').Online | Should -BeFalse
    }
    It 'gives a connection that has not set a Remote Desktop option the built-in default, and the SSH agent option follows the Settings page' {
        $c2 = (Get-UiModel).Custom | Where-Object Name -eq 'c2'
        $c2.Port | Should -Be 0; $c2.KeyFile | Should -Be ''
        $c2.Fullscreen | Should -BeTrue; $c2.Multimon | Should -BeTrue; $c2.Clipboard | Should -BeTrue
        $c2.Microphone | Should -BeTrue            # the built-in default: the Settings page no longer has it
        $c2.Printers | Should -BeFalse             # the built-in default, whatever an old Settings section says
        $c2.Smartcards | Should -BeFalse; $c2.Webauthn | Should -BeFalse
        $c2.Drives | Should -Be ''
        $c2.ForwardAgent | Should -BeTrue          # from the Settings page
    }
}

Describe 'Get-UiConnectionStates' {
    It 'is empty without a poller, before its first answer and for a stale answer' {
        (Get-UiConnectionStates).Count | Should -Be 0
        $script:UiConnPoll = @{ Ready = $false; Stamp = $null; Online = @{ a = $true } }
        (Get-UiConnectionStates).Count | Should -Be 0
        $script:UiConnPoll = @{ Ready = $true; Stamp = (Get-Date).AddSeconds(-($script:UiConnPollMaxAge + 5)); Online = @{ a = $true } }
        (Get-UiConnectionStates).Count | Should -Be 0
    }
    It 'gives the latest answer of the poller' {
        $script:UiConnPoll = @{ Ready = $true; Stamp = Get-Date; Online = @{ a = $true; b = $false } }
        $s = Get-UiConnectionStates
        $s['a'] | Should -BeTrue; $s['b'] | Should -BeFalse
    }
}

Describe 'Get-UiSignature' {
    It 'changes when anything the window shows changes' {
        $base = [pscustomobject]@{ HyperV = @(New-HvItem @{ Name = 'a' }); Custom = @([pscustomobject]@{ Name = 'c'; Address = 'h'; User = ''; Port = 0; KeyFile = '' }); Error = $null }
        $same = Get-UiSignature $base
        $same | Should -Be (Get-UiSignature $base)
        foreach ($change in @{ State = 'Running' }, @{ Hidden = $true }, @{ BusyOn = $true }, @{ BusySsh = $true }, @{ BusyOff = $true }) {
            $m = [pscustomobject]@{ HyperV = @(New-HvItem (@{ Name = 'a' } + $change)); Custom = $base.Custom; Error = $null }
            Get-UiSignature $m | Should -Not -Be $same
        }
        $m = [pscustomobject]@{ HyperV = $base.HyperV; Custom = @([pscustomobject]@{ Name = 'c'; Address = 'h'; User = ''; Port = 22; KeyFile = '' }); Error = $null }
        Get-UiSignature $m | Should -Not -Be $same
        $m = [pscustomobject]@{ HyperV = $base.HyperV; Custom = @([pscustomobject]@{ Name = 'c'; Address = 'h'; User = ''; Port = 0; KeyFile = ''; Online = $true }); Error = $null }
        Get-UiSignature $m | Should -Not -Be $same          # a connection going online or offline redraws its card
        $m = [pscustomobject]@{ HyperV = $base.HyperV; Custom = $base.Custom; Error = 'e' }
        Get-UiSignature $m | Should -Not -Be $same
        $m = [pscustomobject]@{ HyperV = $base.HyperV; Custom = $base.Custom; Error = $null; Loading = $true }
        Get-UiSignature $m | Should -Not -Be $same          # so the list is drawn again once the VMs have loaded
    }
    It 'ignores the status text of a job, so a new message does not rebuild the whole list' {
        # the status changes every few seconds while a Start or SSH waits; a changed signature clears and rebuilds
        # the panel, which showed as a flash of the whole window every ~10 seconds
        $quiet = [pscustomobject]@{ HyperV = @(New-HvItem @{ Name = 'a'; Busy = $true; BusySsh = $true; Status = 'Waiting for SSH...' }); Custom = @(); Error = $null }
        $chatty = [pscustomobject]@{ HyperV = @(New-HvItem @{ Name = 'a'; Busy = $true; BusySsh = $true; Status = 'Still waiting for SSH on 10.0.0.8 port 22 (40s)...' }); Custom = @(); Error = $null }
        Get-UiSignature $chatty | Should -Be (Get-UiSignature $quiet)
    }
}

Describe 'Get-UiRowActions' {
    It 'offers Start, SSH, Stop and Edit for an off VM, with Stop disabled' {
        $a = @(Get-UiRowActions (New-HvItem @{ State = 'Off' }))
        $a.Key | Should -Be @('on', 'ssh', 'off', 'edit')
        (Get-Row $a 'on').Text | Should -Be 'Start'
        (Get-Row $a 'on').Enabled | Should -BeTrue
        (Get-Row $a 'ssh').Enabled | Should -BeTrue
        (Get-Row $a 'off').Enabled | Should -BeFalse
        (Get-Row $a 'edit').Enabled | Should -BeTrue
    }
    It 'offers Connect for a running VM and enables everything' {
        $a = @(Get-UiRowActions (New-HvItem @{ State = 'Running' }))
        (Get-Row $a 'on').Text | Should -Be 'Connect'
        foreach ($k in 'on', 'ssh', 'off', 'edit') { (Get-Row $a $k).Enabled | Should -BeTrue }
    }
    It 'lets a saved or a paused VM be started, but only a paused one stopped' {
        $saved = @(Get-UiRowActions (New-HvItem @{ State = 'Saved' }))
        (Get-Row $saved 'on').Text | Should -Be 'Start'
        (Get-Row $saved 'on').Enabled | Should -BeTrue
        (Get-Row $saved 'off').Enabled | Should -BeFalse
        $paused = @(Get-UiRowActions (New-HvItem @{ State = 'Paused' }))
        (Get-Row $paused 'on').Enabled | Should -BeTrue
        (Get-Row $paused 'off').Enabled | Should -BeTrue
    }
    It 'disables everything but Stop while a state change is under way' {
        $a = @(Get-UiRowActions (New-HvItem @{ State = 'Starting' }))
        (Get-Row $a 'on').Enabled | Should -BeFalse
        (Get-Row $a 'ssh').Enabled | Should -BeFalse
        (Get-Row $a 'off').Enabled | Should -BeTrue
    }
    It 'disables only the clicked button of a running VM, and Edit while anything runs' {
        $a = @(Get-UiRowActions (New-HvItem @{ State = 'Running'; Busy = $true; BusySsh = $true }))
        (Get-Row $a 'ssh').Enabled | Should -BeFalse
        (Get-Row $a 'on').Enabled | Should -BeTrue
        (Get-Row $a 'off').Enabled | Should -BeTrue
        (Get-Row $a 'edit').Enabled | Should -BeFalse
    }
    It 'keeps both start buttons off while a start still has to boot an off or saved VM' {
        foreach ($state in 'Off', 'Saved') {
            $a = @(Get-UiRowActions (New-HvItem @{ State = $state; Busy = $true; BusyOn = $true }))
            (Get-Row $a 'on').Enabled | Should -BeFalse
            (Get-Row $a 'ssh').Enabled | Should -BeFalse
        }
    }
    It 'disables Start and SSH while a stop runs, and Stop itself' {
        $a = @(Get-UiRowActions (New-HvItem @{ State = 'Running'; Busy = $true; BusyOff = $true }))
        (Get-Row $a 'on').Enabled | Should -BeFalse
        (Get-Row $a 'ssh').Enabled | Should -BeFalse
        (Get-Row $a 'off').Enabled | Should -BeFalse
    }
    It 'gives a saved connection Connect, SSH and Edit, all enabled' {
        $a = @(Get-UiRowActions ([pscustomobject]@{ Kind = 'rdp' }))
        $a.Key | Should -Be @('connect', 'ssh', 'edit')
        ($a | Where-Object { -not $_.Enabled }).Count | Should -Be 0
    }
    It 'gives a saved connection with a Parsec peer ID Connect, Parsec, SSH and Edit, all enabled' {
        $a = @(Get-UiRowActions ([pscustomobject]@{ Kind = 'rdp'; ParsecPeerId = 'Abc123' }))
        $a.Key | Should -Be @('connect', 'parsec', 'ssh', 'edit')
        ($a | Where-Object { -not $_.Enabled }).Count | Should -Be 0
    }
}

Describe 'Get-UiRowActions: the Parsec button' {
    It 'puts Parsec right after Connect on a running VM with a peer ID, enabled' {
        $a = @(Get-UiRowActions (New-HvItem @{ State = 'Running'; ParsecPeerId = 'Abc123' }))
        $a.Key | Should -Be @('on', 'parsec', 'ssh', 'off', 'edit')
        (Get-Row $a 'parsec').Text | Should -Be 'Parsec'
        (Get-Row $a 'parsec').Enabled | Should -BeTrue
    }
    It 'has no Parsec button on a running VM without a peer ID' -ForEach @(@{ P = '' }, @{ P = $null }) {
        $a = @(Get-UiRowActions (New-HvItem @{ State = 'Running'; ParsecPeerId = $P }))
        $a.Key | Should -Be @('on', 'ssh', 'off', 'edit')
    }
    It 'has no Parsec button on a running VM whose item has no peer ID property at all' {
        @(Get-UiRowActions (New-HvItem @{ State = 'Running' })).Key | Should -Not -Contain 'parsec'
    }
    It 'has no Parsec button on a saved connection without a peer ID' -ForEach @(@{ P = '' }, @{ P = $null }) {
        @(Get-UiRowActions ([pscustomobject]@{ Kind = 'rdp'; ParsecPeerId = $P })).Key | Should -Be @('connect', 'ssh', 'edit')
    }
    It 'has no Parsec button on a VM that is not running, even with a peer ID' -ForEach @(@{ S = 'Off' }, @{ S = 'Saved' }, @{ S = 'Paused' }, @{ S = 'Starting' }, @{ S = 'Stopping' }) {
        $a = @(Get-UiRowActions (New-HvItem @{ State = $S; ParsecPeerId = 'Abc123' }))
        $a.Key | Should -Not -Contain 'parsec'
        $a.Key | Should -Be @('on', 'ssh', 'off', 'edit')
    }
    It 'disables Parsec while the VM is being stopped' {
        (Get-Row @(Get-UiRowActions (New-HvItem @{ State = 'Running'; ParsecPeerId = 'x'; Busy = $true; BusyOff = $true })) 'parsec').Enabled | Should -BeFalse
    }
    It 'keeps Parsec usable while Connect or SSH is busy' {
        (Get-Row @(Get-UiRowActions (New-HvItem @{ State = 'Running'; ParsecPeerId = 'x'; Busy = $true; BusyOn = $true })) 'parsec').Enabled | Should -BeTrue
        (Get-Row @(Get-UiRowActions (New-HvItem @{ State = 'Running'; ParsecPeerId = 'x'; Busy = $true; BusySsh = $true })) 'parsec').Enabled | Should -BeTrue
    }
    It 'puts Parsec second on a saved connection with a peer ID, whether it is online, offline or not checked' -ForEach @(@{ O = $true }, @{ O = $false }, @{ O = $null }) {
        $a = @(Get-UiRowActions ([pscustomobject]@{ Kind = 'rdp'; Online = $O; ParsecPeerId = 'Abc123' }))
        $a[1].Key | Should -Be 'parsec'
        $a[1].Enabled | Should -BeTrue
    }
    It 'gives a connection Parsec exactly when it has a peer ID (property, 40 seeds)' -ForEach (1..40 | ForEach-Object { @{ Seed = $_ } }) {
        $r = [System.Random]::new($Seed)
        $peers = '', $null, 'a', 'Abc123', ('Z' * 64)
        $peer = $peers[$r.Next($peers.Count)]
        $online = @($true, $false, $null)[$r.Next(3)]
        $a = @(Get-UiRowActions ([pscustomobject]@{ Kind = 'rdp'; ParsecPeerId = $peer; Online = $online }))
        @($a | Where-Object { $null -eq $_ }).Count | Should -Be 0 -Because "seed $Seed"
        ($a.Key -contains 'parsec') | Should -Be ([bool]$peer) -Because "seed $Seed"
        $a[0].Key | Should -Be 'connect' -Because "seed $Seed"
        $a[-1].Key | Should -Be 'edit' -Because "seed $Seed"
    }
    It 'has Parsec exactly when the VM runs and has a peer ID, always second and never an empty entry (property, 60 seeds)' -ForEach (1..60 | ForEach-Object { @{ Seed = $_ } }) {
        $r = [System.Random]::new($Seed)
        $states = 'Off', 'Saved', 'Paused', 'Running', 'Starting', 'Stopping', 'Saving', 'Resuming'
        $peer = @('', $null, 'Abc123', 'x')[$r.Next(4)]
        $item = New-HvItem @{ State = $states[$r.Next($states.Count)]; ParsecPeerId = $peer; BusyOn = ($r.Next(2) -eq 1); BusySsh = ($r.Next(2) -eq 1); BusyOff = ($r.Next(2) -eq 1) }
        $item.Busy = $item.BusyOn -or $item.BusySsh -or $item.BusyOff
        $a = @(Get-UiRowActions $item)
        @($a | Where-Object { $null -eq $_ }).Count | Should -Be 0 -Because "seed $Seed"
        ($a.Key -contains 'parsec') | Should -Be ($item.State -eq 'Running' -and [bool]$peer) -Because "seed $Seed"
        if ($item.State -eq 'Running' -and $peer) {
            $a[1].Key | Should -Be 'parsec' -Because "seed $Seed"
            $a[1].Enabled | Should -Be (-not $item.BusyOff) -Because "seed $Seed"
        }
        $a[0].Key | Should -Be 'on' -Because "seed $Seed"
        $a[-1].Key | Should -Be 'edit' -Because "seed $Seed"
    }
}

Describe 'Parsec peer IDs of VMs and connections' {
    BeforeEach {
        Mock Get-HvmVmList {
            @([pscustomobject]@{ Name = 'a'; State = 'Running' }, [pscustomobject]@{ Name = 'b'; State = 'Off' }, [pscustomobject]@{ Name = 'z'; State = 'Off' })
        }
        Set-Content $script:UiConfig ('{"Vms":[{"Name":"a","ParsecPeerId":"PeerA1"},{"Name":"b","Hidden":true}],' +
            '"Connections":[{"Name":"c1","Address":"h1","ParsecPeerId":"PeerC1"},{"Name":"c2","Address":"h2"}]}')
    }
    It 'puts the peer ID of a VM and of a connection into the model' {
        $m = Get-UiModel
        ($m.HyperV | Where-Object Name -eq 'a').ParsecPeerId | Should -Be 'PeerA1'
        ($m.Custom | Where-Object Name -eq 'c1').ParsecPeerId | Should -Be 'PeerC1'
    }
    It 'gives an empty peer ID to a VM or connection without one, and to a VM without an entry' {
        $m = Get-UiModel
        ($m.HyperV | Where-Object Name -eq 'b').ParsecPeerId | Should -Be ''
        ($m.HyperV | Where-Object Name -eq 'z').ParsecPeerId | Should -Be ''
        ($m.Custom | Where-Object Name -eq 'c2').ParsecPeerId | Should -Be ''
    }
    It 'changes the signature when a peer ID changes, so the cards are drawn again' {
        $before = Get-UiSignature (Get-UiModel)
        Set-UiVmSetting 'a' 'a' '' $true -ParsecPeerId 'Other'
        $mid = Get-UiSignature (Get-UiModel)
        $mid | Should -Not -Be $before
        Save-UiCustom @([pscustomobject]@{ Name = 'c1'; Address = 'h1'; ParsecPeerId = 'Changed' })
        Get-UiSignature (Get-UiModel) | Should -Not -Be $mid
    }
    It 'reads the saved peer ID at the time of the click' {
        Get-UiParsecPeerId ([pscustomobject]@{ Kind = 'hv'; Name = 'a'; ParsecPeerId = 'stale' }) | Should -Be 'PeerA1'
        Get-UiParsecPeerId ([pscustomobject]@{ Kind = 'rdp'; Name = 'c1' }) | Should -Be 'PeerC1'
    }
    It 'reads an empty peer ID for an entry without one, a missing entry, or no config file' {
        Get-UiParsecPeerId ([pscustomobject]@{ Kind = 'hv'; Name = 'b' }) | Should -Be ''
        Get-UiParsecPeerId ([pscustomobject]@{ Kind = 'hv'; Name = 'nope' }) | Should -Be ''
        Get-UiParsecPeerId ([pscustomobject]@{ Kind = 'rdp'; Name = 'c2' }) | Should -Be ''
        Get-UiParsecPeerId ([pscustomobject]@{ Kind = 'rdp'; Name = 'a' }) | Should -Be ''          # a VM name is not a connection
        Remove-Item $script:UiConfig
        Get-UiParsecPeerId ([pscustomobject]@{ Kind = 'hv'; Name = 'a' }) | Should -Be ''
    }
    It 'opens Parsec with the saved peer ID of the clicked card' {
        Mock Connect-HvmParsec {}
        Connect-UiParsec ([pscustomobject]@{ Kind = 'rdp'; Name = 'c1' })
        Should -Invoke Connect-HvmParsec -Times 1 -ParameterFilter { $PeerId -eq 'PeerC1' }
        Connect-UiParsec ([pscustomobject]@{ Kind = 'hv'; Name = 'b' })
        Should -Invoke Connect-HvmParsec -Times 1 -ParameterFilter { $PeerId -eq '' }
    }
    It 'passes on the error when Parsec cannot be opened' {
        Mock Connect-HvmParsec { throw 'Parsec was not found.' }
        { Connect-UiParsec ([pscustomobject]@{ Kind = 'hv'; Name = 'a' }) } | Should -Throw 'Parsec was not found.'
    }
}

Describe 'Set-UiVmSetting: the Parsec peer ID' {
    It 'saves the peer ID' {
        Set-UiVmSetting 'vm' 'vm' '' $true -ParsecPeerId 'Abc123'
        (Get-UiVmSetting 'vm').ParsecPeerId | Should -Be 'Abc123'
    }
    It 'keeps the saved peer ID when none is given' {
        Set-UiVmSetting 'vm' 'vm' '' $true -ParsecPeerId 'Abc123'
        Set-UiVmSetting 'vm' 'vm' 'C:/s.ps1' $false
        (Get-UiVmSetting 'vm').ParsecPeerId | Should -Be 'Abc123'
    }
    It 'clears the peer ID when an empty one is given, leaving no property behind' {
        Set-UiVmSetting 'vm' 'vm' '' $true -ParsecPeerId 'Abc123'
        Set-UiVmSetting 'vm' 'vm' '' $true -ParsecPeerId ''
        (Get-UiVmSetting 'vm').ParsecPeerId | Should -Be ''
        ((Read-HvmConfigFile $script:UiConfig).Vms[0].PSObject.Properties.Name) | Should -Not -Contain 'ParsecPeerId'
    }
    It 'keeps the peer ID through a rename' {
        Set-UiVmSetting 'old' 'old' '' $true -ParsecPeerId 'Abc123'
        Set-UiVmSetting 'old' 'new' '' $true
        (Get-UiVmSetting 'new').ParsecPeerId | Should -Be 'Abc123'
    }
    It 'writes no peer ID for a new VM saved without one' {
        Set-UiVmSetting 'vm' 'vm' '' $true
        ((Read-HvmConfigFile $script:UiConfig).Vms[0].PSObject.Properties.Name) | Should -Not -Contain 'ParsecPeerId'
    }
    It 'reads back any valid peer ID it saved (property, 40 seeds)' -ForEach (1..40 | ForEach-Object { @{ Seed = $_ } }) {
        $r = [System.Random]::new($Seed)
        $chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'
        $id = -join (1..$r.Next(1, 65) | ForEach-Object { $chars[$r.Next($chars.Length)] })
        Set-UiVmSetting 'vm' 'vm' '' $true -ParsecPeerId $id
        Set-UiVmSetting 'vm' 'vm' '' ($r.Next(2) -eq 1)          # a later save without a peer ID keeps it
        (Get-UiVmSetting 'vm').ParsecPeerId | Should -BeExactly $id -Because "seed $Seed"
    }
}

Describe 'Get-UiVmProblem and Get-UiConnectionProblem: the Parsec peer ID' {
    BeforeEach { Mock Get-VM { $null } }
    It 'accepts an empty or a valid peer ID' {
        Get-UiVmProblem 'vm' 'vm' '' '' '' '' | Should -BeNullOrEmpty
        Get-UiVmProblem 'vm' 'vm' '' '' '' 'Abc123' | Should -BeNullOrEmpty
        Get-UiConnectionProblem 'n' 'h' '' '' @() '' 'Abc123' | Should -BeNullOrEmpty
        Get-UiConnectionProblem 'n' 'h' '' '' @() '' | Should -BeNullOrEmpty
    }
    It 'refuses a peer ID with other characters' -ForEach @(@{ P = 'a b' }, @{ P = 'a;calc' }, @{ P = "a`nb" }, @{ P = 'peer_id=x' }, @{ P = 'a-b' }) {
        Get-UiVmProblem 'vm' 'vm' '' '' '' $P | Should -BeLike '*Parsec peer ID*'
        Get-UiConnectionProblem 'n' 'h' '' '' @() '' $P | Should -BeLike '*Parsec peer ID*'
    }
    It 'refuses a peer ID longer than 64 characters' {
        Get-UiVmProblem 'vm' 'vm' '' '' '' ('a' * 65) | Should -BeLike '*Parsec peer ID*'
    }
    It 'reports the name and the Remote Desktop problems before the peer ID' {
        Get-UiVmProblem '' 'vm' '' '' '' 'a b' | Should -Be 'Enter a name.'
        Get-UiVmProblem 'vm' 'vm' '' "a`nb" '' 'a b' | Should -Be 'The user name must be one line.'
        Get-UiConnectionProblem 'n' 'bad host' '' '' @() '' 'a b' | Should -BeLike '*host name or IP address*'
        Get-UiConnectionProblem 'n' 'h' '' "C:`nD:" @() '' 'a b' | Should -Be 'The drives list must be one line.'
    }
}

Describe 'per-VM settings' {
    It 'reads them through the core' {
        Mock Get-HvmVmSettings { [pscustomobject]@{ Gpu = $false } }
        (Get-UiVmSetting 'vm').Gpu | Should -BeFalse
        Should -Invoke Get-HvmVmSettings -Times 1 -ParameterFilter { $VMName -eq 'vm' -and $ConfigFile -eq $script:UiConfig }
    }
    It 'saves every setting under the name' {
        Set-UiVmSetting 'vm' 'vm' 'C:/s.ps1' $false 'bob' 2222 'C:/k' $true
        $e = (Read-HvmConfigFile $script:UiConfig).Vms | Where-Object Name -eq 'vm'
        $e.PreLaunchScript | Should -Be 'C:/s.ps1'; $e.Gpu | Should -BeFalse
        $e.SshUser | Should -Be 'bob'; $e.SshPort | Should -Be 2222; $e.SshKeyFile | Should -Be 'C:/k'; $e.SshForwardAgent | Should -BeTrue
        $e.PSObject.Properties.Name | Should -Not -Contain 'Hidden'
    }
    It 'drops the entry of the old name when a VM is renamed' {
        Set-UiVmSetting 'old' 'old' '' $true
        Set-UiVmSetting 'old' 'new' '' $true
        @((Read-HvmConfigFile $script:UiConfig).Vms).Name | Should -Be @('new')
    }
    It 'keeps a hidden VM hidden through a rename and a save' {
        Set-UiVmHidden 'old' $true
        Set-UiVmSetting 'old' 'new' '' $true
        ((Read-HvmConfigFile $script:UiConfig).Vms | Where-Object Name -eq 'new').Hidden | Should -BeTrue
    }
    It 'hides a VM that has no entry, hides one that has, and shows it again' {
        Set-UiVmSetting 'a' 'a' 'C:/x.ps1' $false
        Set-UiVmHidden 'a' $true
        Set-UiVmHidden 'b' $true
        $vms = (Read-HvmConfigFile $script:UiConfig).Vms
        ($vms | Where-Object Name -eq 'a').Hidden | Should -BeTrue
        ($vms | Where-Object Name -eq 'a').PreLaunchScript | Should -Be 'C:/x.ps1'
        ($vms | Where-Object Name -eq 'b').Hidden | Should -BeTrue
        Set-UiVmHidden 'a' $false
        ((Read-HvmConfigFile $script:UiConfig).Vms | Where-Object Name -eq 'a').Hidden | Should -BeFalse
    }
}

Describe 'Get-UiTerminalOptions' {
    BeforeEach {
        Mock Get-HvmTerminals { @([pscustomobject]@{ Id = 'wt'; Name = 'Windows Terminal'; Path = 'C:\wt.exe' }, [pscustomobject]@{ Id = 'cmd'; Name = 'Command Prompt'; Path = 'C:\cmd.exe' }) }
        Mock Get-HvmTerminalCatalog { @([pscustomobject]@{ Id = 'wezterm'; Name = 'WezTerm' }) }
    }
    It 'lists Auto and every installed terminal' {
        $o = Get-UiTerminalOptions 'auto'
        @($o).Count | Should -Be 3
        $o[0][0] | Should -Be 'auto'; $o[0][1] | Should -Be 'Auto'
        $o[1][0] | Should -Be 'wt'; $o[2][1] | Should -Be 'Command Prompt'
    }
    It 'adds an installed terminal only once and nothing for an empty saved value' {
        $wt = Get-UiTerminalOptions 'wt'; @($wt).Count | Should -Be 3
        $none = Get-UiTerminalOptions ''; @($none).Count | Should -Be 3
    }
    It 'shows a saved terminal that is no longer installed, by its catalog name' {
        $o = Get-UiTerminalOptions 'wezterm'
        @($o).Count | Should -Be 4
        $o[3][0] | Should -Be 'wezterm'; $o[3][1] | Should -Be 'WezTerm (not installed)'
    }
    It 'shows an unknown saved id as it is' {
        (Get-UiTerminalOptions 'mystery')[3][1] | Should -Be 'mystery (not installed)'
    }
}

Describe 'Test-UiPresetCustom' {
    BeforeAll { $script:presets = @(@('NVIDIA', 'NVIDIA'), @('AMD', 'AMD'), @('Intel', 'Intel')) }
    It 'is false when the value is a preset, ignoring case' {
        Test-UiPresetCustom $script:presets 'AMD' $false | Should -BeFalse
        Test-UiPresetCustom $script:presets 'amd' $false | Should -BeFalse
    }
    It 'is true when the value is none of the presets, including an empty one' {
        Test-UiPresetCustom $script:presets 'RTX 4070' $false | Should -BeTrue
        Test-UiPresetCustom $script:presets '' $false | Should -BeTrue
    }
    It 'is true when Custom was just chosen, even for a preset value' {
        Test-UiPresetCustom $script:presets 'AMD' $true | Should -BeTrue
    }
}

Describe 'Get-UiSshInputProblem' {
    BeforeAll { $script:key = Join-Path $TestDrive 'id_ed25519'; Set-Content $script:key 'key' }
    It 'is null for fine values, and for empty ones' {
        Get-UiSshInputProblem 'bob' '2222' $script:key | Should -BeNullOrEmpty
        Get-UiSshInputProblem '' '' '' | Should -BeNullOrEmpty
    }
    It 'uses the rules of the core for the user and the port' {
        Get-UiSshInputProblem 'bob&x' '' '' | Should -BeLike '*SSH user name*'
        Get-UiSshInputProblem '' '70000' '' | Should -BeLike '*SSH port*'
    }
    It 'asks for a key file that exists' {
        Get-UiSshInputProblem '' '' (Join-Path $TestDrive 'missing') | Should -BeLike '*key file was not found*'
    }
    It 'reports a bad key path before looking for the file' {
        Get-UiSshInputProblem '' '' 'C:\a;b' | Should -BeLike '*key file path*'
    }
}

Describe 'Get-UiNameProblem' {
    It 'asks for a name, on one line, of up to 100 characters' {
        Get-UiNameProblem '' | Should -Be 'Enter a name.'
        Get-UiNameProblem ('a' + [char]10 + 'b') | Should -BeLike '*one line*'
        Get-UiNameProblem ('x' * 101) | Should -BeLike '*up to 100 characters*'
        Get-UiNameProblem ('x' * 100) | Should -BeNullOrEmpty
        Get-UiNameProblem 'My VM' | Should -BeNullOrEmpty
    }
}

Describe 'Get-UiVmProblem' {
    BeforeAll {
        Set-Item -Path 'function:global:Get-VM' -Value ([scriptblock]::Create('')) -Force
        $script:pre = Join-Path $TestDrive 'pre.ps1'; Set-Content $script:pre 'exit 0'
    }
    It 'is null for a VM that keeps its name, with no script or a script that exists' {
        Mock Get-VM { $null }
        Get-UiVmProblem 'vm' 'vm' '' | Should -BeNullOrEmpty
        Get-UiVmProblem 'vm' 'vm' $script:pre | Should -BeNullOrEmpty
    }
    It 'refuses a bad name before anything else' {
        Get-UiVmProblem '' 'vm' 'C:\missing.ps1' | Should -Be 'Enter a name.'
    }
    It 'refuses a new name that another VM already has, but not the current one' {
        Mock Get-VM { [pscustomobject]@{ Name = 'taken' } }
        Get-UiVmProblem 'taken' 'vm' '' | Should -BeLike "*'taken' already exists*"
        Get-UiVmProblem 'vm' 'vm' '' | Should -BeNullOrEmpty
    }
    It 'accepts a new name that is free' {
        Mock Get-VM { $null }
        Get-UiVmProblem 'free' 'vm' '' | Should -BeNullOrEmpty
    }
    It 'refuses a pre-launch script that does not exist' {
        Mock Get-VM { $null }
        Get-UiVmProblem 'vm' 'vm' (Join-Path $TestDrive 'nope.ps1') | Should -BeLike '*pre-launch script was not found*'
    }
}

Describe 'Get-UiConnectionProblem' {
    BeforeAll { $script:saved = @([pscustomobject]@{ Name = 'one' }, [pscustomobject]@{ Name = 'two' }) }
    It 'is null for good input, for a new connection and for one that keeps its name' {
        Get-UiConnectionProblem 'new' 'host.example.com' 'bob' 'C:;D:' $script:saved '' | Should -BeNullOrEmpty
        Get-UiConnectionProblem 'one' '10.0.0.5' '' '' $script:saved 'one' | Should -BeNullOrEmpty
        Get-UiConnectionProblem 'x' '[::1]' '' '' @() '' | Should -BeNullOrEmpty
    }
    It 'refuses a bad name' {
        Get-UiConnectionProblem '' 'h' '' '' $script:saved '' | Should -Be 'Enter a name.'
    }
    It 'refuses a name that another connection has' {
        Get-UiConnectionProblem 'two' 'h' '' '' $script:saved 'one' | Should -BeLike "*'two' already exists*"
        Get-UiConnectionProblem 'two' 'h' '' '' $script:saved '' | Should -BeLike '*already exists*'
    }
    It 'refuses a bad address' {
        Get-UiConnectionProblem 'n' 'bad host' '' '' $script:saved '' | Should -BeLike '*host name or IP address*'
        Get-UiConnectionProblem 'n' '' '' '' $script:saved '' | Should -BeLike '*host name or IP address*'
    }
    It 'refuses a user or a drives list over several lines' {
        Get-UiConnectionProblem 'n' 'h' ('a' + [char]10 + 'b') '' $script:saved '' | Should -BeLike '*user name must be one line*'
        Get-UiConnectionProblem 'n' 'h' '' ('C:' + [char]10 + 'D:') $script:saved '' | Should -BeLike '*drives list must be one line*'
    }
}

Describe 'Get-UiVmSnapshot' {
    BeforeEach {
        Mock Get-HvmVmList { @([pscustomobject]@{ Name = 'direct' }) }
        $script:snap = @([pscustomobject]@{ Name = 'polled' })
    }
    It 'asks Hyper-V directly when no poller runs' {
        $s = Get-UiVmSnapshot
        $s.Loading | Should -BeFalse
        @($s.Vms).Name | Should -Be @('direct')
        Should -Invoke Get-HvmVmList -Times 1
    }
    It 'hands out the latest snapshot of the poller without asking Hyper-V' {
        $script:UiVmPoll = @{ Ready = $true; Started = Get-Date; Stamp = Get-Date; Vms = $script:snap; Error = $null }
        $s = Get-UiVmSnapshot
        $s.Loading | Should -BeFalse
        @($s.Vms).Name | Should -Be @('polled')
        Should -Invoke Get-HvmVmList -Times 0
    }
    It 'passes on an error the poller ran into' {
        $script:UiVmPoll = @{ Ready = $true; Started = Get-Date; Stamp = Get-Date; Vms = @(); Error = 'Hyper-V is off' }
        { Get-UiVmSnapshot } | Should -Throw 'Hyper-V is off'
    }
    It 'says it is loading while the poller has not answered yet, without asking Hyper-V' {
        $script:UiVmPoll = @{ Ready = $false; Started = Get-Date; Stamp = $null; Vms = @(); Error = $null }
        $s = Get-UiVmSnapshot
        $s.Loading | Should -BeTrue
        @($s.Vms).Count | Should -Be 0
        Should -Invoke Get-HvmVmList -Times 0
    }
    It 'asks directly when the poller has not answered for too long, or never recorded a start' {
        $script:UiVmPoll = @{ Ready = $false; Started = (Get-Date).AddSeconds(-60); Stamp = $null; Vms = @(); Error = $null }
        (Get-UiVmSnapshot).Vms.Name | Should -Be 'direct'
        $script:UiVmPoll = @{ Ready = $false; Started = $null; Stamp = $null; Vms = @(); Error = $null }
        (Get-UiVmSnapshot).Vms.Name | Should -Be 'direct'
        Should -Invoke Get-HvmVmList -Times 2
    }
    It 'asks directly when a snapshot has no time stamp or is stale (the poller died)' {
        $script:UiVmPoll = @{ Ready = $true; Started = Get-Date; Stamp = $null; Vms = $script:snap; Error = $null }
        (Get-UiVmSnapshot).Vms.Name | Should -Be 'direct'
        $script:UiVmPoll = @{ Ready = $true; Started = Get-Date; Stamp = (Get-Date).AddSeconds(-60); Vms = $script:snap; Error = $null }
        (Get-UiVmSnapshot).Vms.Name | Should -Be 'direct'
        Should -Invoke Get-HvmVmList -Times 2
    }
    It 'still accepts a snapshot that is a few seconds old' {
        $script:UiVmPoll = @{ Ready = $true; Started = Get-Date; Stamp = (Get-Date).AddSeconds(-5); Vms = $script:snap; Error = $null }
        @((Get-UiVmSnapshot).Vms).Name | Should -Be @('polled')
    }
}

Describe 'Get-UiModel with a poller' {
    It 'builds the VM cards from the snapshot' {
        $script:UiVmPoll = @{ Ready = $true; Started = Get-Date; Stamp = Get-Date; Error = $null
            Vms = @([pscustomobject]@{ Name = 'polled'; State = 'Running'; Cpus = 2; RamBytes = 1GB; CpuUsage = 3; RamUsedBytes = 1GB; RamDemandBytes = 0 }) }
        Mock Get-HvmVmList { throw 'must not be asked' }
        $m = Get-UiModel
        $m.Error | Should -BeNullOrEmpty
        $m.Loading | Should -BeFalse
        @($m.HyperV).Name | Should -Be @('polled')
    }
    It 'is loading, with no VMs and no error, until the poller has answered' {
        $script:UiVmPoll = @{ Ready = $false; Started = Get-Date; Stamp = $null; Vms = @(); Error = $null }
        $m = Get-UiModel
        $m.Loading | Should -BeTrue
        $m.Error | Should -BeNullOrEmpty
        @($m.HyperV).Count | Should -Be 0
        Get-UiEmptyText $m 'hv' | Should -BeLike 'Loading*'
    }
    It 'reports an error of the poller like a direct one' {
        $script:UiVmPoll = @{ Ready = $true; Started = Get-Date; Stamp = Get-Date; Vms = @(); Error = 'Hyper-V is off' }
        $m = Get-UiModel
        $m.Error | Should -Be 'Hyper-V is off'
        $m.Loading | Should -BeFalse
        @($m.HyperV).Count | Should -Be 0
    }
}
}

Describe 'Source file encoding' {
    # Windows PowerShell 5.1 (which runs the app) reads a file without a byte order mark as ANSI, so characters such as the
    # middle dot would come out as "Â·". A file with any non-ASCII character must start with the UTF-8 byte order mark.
    It 'gives every script that has non-ASCII characters a UTF-8 byte order mark' {
        $bad = foreach ($f in Get-ChildItem (Join-Path $PSScriptRoot '..') -Recurse -Filter *.ps1 | Where-Object { $_.FullName -notmatch '[\\/]tests[\\/]' }) {   # the tests only run in PowerShell 7
            $bytes = [IO.File]::ReadAllBytes($f.FullName)
            $hasBom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
            if (-not $hasBom -and ($bytes | Where-Object { $_ -gt 127 } | Select-Object -First 1)) { $f.Name }
        }
        @($bad) | Should -BeNullOrEmpty
    }
}

Describe 'Edit mode: order and hidden state' {
    BeforeEach {
        $script:UiConfig = Join-Path $TestDrive 'edit-config.json'; Remove-Item $script:UiConfig -ErrorAction SilentlyContinue
        $script:UiJobs = @{}; $script:UiVmPoll = $null; $script:UiConnPoll = $null
        Mock Get-HvmVmList {
            @('a', 'b', 'c') | ForEach-Object { [pscustomobject]@{ Name = $_; State = 'Off'; Cpus = 1; RamBytes = 1GB; CpuUsage = 0; RamUsedBytes = 0; RamDemandBytes = 0 } }
        }
        Set-Content $script:UiConfig '{"Vms":[{"Name":"b","Gpu":true}],"Connections":[{"Name":"c1","Address":"h1"},{"Name":"c2","Address":"h2"},{"Name":"c3","Address":"h3"}]}'
    }
    It 'lists VMs without an order as Hyper-V gave them' {
        @((Get-UiModel).HyperV).Name | Should -Be @('a', 'b', 'c')
    }
    It 'saves the order of the VMs in their entries and lists them in that order' {
        Set-UiVmOrder @('c', 'a', 'b')
        @((Get-UiModel).HyperV).Name | Should -Be @('c', 'a', 'b')
        $vms = (Read-HvmConfigFile $script:UiConfig).Vms
        ($vms | Where-Object Name -eq 'b').Gpu | Should -BeTrue          # the other settings of the entry stay
        ($vms | Where-Object Name -eq 'c').Order | Should -Be 0
    }
    It 'puts a VM that was never ordered (a new one) after the ordered ones' {
        Set-UiVmOrder @('c', 'b')
        @((Get-UiModel).HyperV).Name | Should -Be @('c', 'b', 'a')
    }
    It 'keeps the place of a VM through a save of its settings' {
        Set-UiVmOrder @('b', 'a', 'c')
        Set-UiVmSetting 'b' 'b' '' $true
        @((Get-UiModel).HyperV).Name | Should -Be @('b', 'a', 'c')
    }
    It 'hides and shows a connection, and hidden shows in the model' {
        Set-UiCustomHidden 'c2' $true
        $c = (Get-UiModel).Custom
        ($c | Where-Object Name -eq 'c2').Hidden | Should -BeTrue
        ($c | Where-Object Name -eq 'c1').Hidden | Should -BeFalse
        Set-UiCustomHidden 'c2' $false
        ((Get-UiModel).Custom | Where-Object Name -eq 'c2').Hidden | Should -BeFalse
    }
    It 'keeps the order of the connections as the Connections section has them, and reorders them' {
        @((Get-UiModel).Custom).Name | Should -Be @('c1', 'c2', 'c3')
        Set-UiCustomOrder @('c3', 'c1', 'c2')
        @((Get-UiModel).Custom).Name | Should -Be @('c3', 'c1', 'c2')
    }
    It 'leaves a connection that is not named after the named ones, and ignores an unknown name' {
        Set-UiCustomOrder @('c3', 'nope')
        @((Get-UiModel).Custom).Name | Should -Be @('c3', 'c1', 'c2')
    }
    It 'changes the signature when a connection is hidden' {
        $before = Get-UiSignature (Get-UiModel)
        Set-UiCustomHidden 'c1' $true
        Get-UiSignature (Get-UiModel) | Should -Not -Be $before
    }
}

Describe 'Move-UiListItem' {
    It 'moves an item down, up, and nowhere' {
        Move-UiListItem @('a', 'b', 'c', 'd') 0 2 | Should -Be @('b', 'c', 'a', 'd')
        Move-UiListItem @('a', 'b', 'c', 'd') 3 1 | Should -Be @('a', 'd', 'b', 'c')
        Move-UiListItem @('a', 'b', 'c') 1 1 | Should -Be @('a', 'b', 'c')
    }
}

Describe 'Get-UiDropIndex' {
    It 'is the row slot the middle of the dragged row is in' {
        # rows start at 100 and are 52 apart; the middle of a row at the first place is 122
        Get-UiDropIndex 122 100 52 4 | Should -Be 0
        Get-UiDropIndex 160 100 52 4 | Should -Be 1
        Get-UiDropIndex 260 100 52 4 | Should -Be 3
    }
    It 'stays within the list when dragged past either end' {
        Get-UiDropIndex 0 100 52 4 | Should -Be 0
        Get-UiDropIndex 9999 100 52 4 | Should -Be 3
    }
}

Describe 'Remote Desktop options of a VM in the UI logic' {
    BeforeAll {
        $script:RdpNames = 'RdpUser', 'Fullscreen', 'Multimon', 'Clipboard', 'Microphone', 'Printers', 'Smartcards', 'Webauthn', 'Drives'
        function New-RandomRdp([int]$Seed) {
            $r = [System.Random]::new($Seed)
            $text = { $chars = 'ab C:;D:\*.-_'.ToCharArray(); $n = $r.Next(0, 12); $s = ''; for ($i = 0; $i -lt $n; $i++) { $s += $chars[$r.Next($chars.Count)] }; $s }
            [pscustomobject]@{
                RdpUser = (& $text); Fullscreen = ($r.Next(2) -eq 1); Multimon = ($r.Next(2) -eq 1); Clipboard = ($r.Next(2) -eq 1)
                Microphone = ($r.Next(2) -eq 1); Printers = ($r.Next(2) -eq 1); Smartcards = ($r.Next(2) -eq 1); Webauthn = ($r.Next(2) -eq 1); Drives = (& $text)
            }
        }
    }
    BeforeEach {
        $script:UiConfig = Join-Path $TestDrive 'rdp-config.json'; Remove-Item $script:UiConfig -ErrorAction SilentlyContinue
        $script:UiJobs = @{}; $script:UiVmPoll = $null; $script:UiConnPoll = $null
    }

    Describe 'Set-UiVmSetting with Remote Desktop options' {
        It 'saves the nine options in the entry of the VM' {
            $rdp = [pscustomobject]@{ RdpUser = 'bob'; Fullscreen = $false; Multimon = $false; Clipboard = $false; Microphone = $false; Printers = $true; Smartcards = $true; Webauthn = $true; Drives = 'C:' }
            Set-UiVmSetting 'vm' 'vm' '' $true '' 0 '' $false $rdp
            $e = (Read-HvmConfigFile $script:UiConfig).Vms | Where-Object Name -eq 'vm'
            foreach ($n in $script:RdpNames) { $e.$n | Should -Be $rdp.$n -Because $n }
        }
        It 'keeps the options a VM already has when none are given' {
            Set-UiVmSetting 'vm' 'vm' '' $true '' 0 '' $false ([pscustomobject]@{ RdpUser = 'bob'; Clipboard = $false; Drives = 'C:' })
            Set-UiVmSetting 'vm' 'vm' 'C:\x.ps1' $false
            $s = Get-HvmVmSettings 'vm' $script:UiConfig
            $s.RdpUser | Should -Be 'bob'; $s.Clipboard | Should -BeFalse; $s.Drives | Should -Be 'C:'
            $s.PreLaunchScript | Should -Be 'C:\x.ps1'
        }
        It 'keeps the options through a rename' {
            Set-UiVmSetting 'old' 'old' '' $true '' 0 '' $false ([pscustomobject]@{ Printers = $true; Drives = 'D:' })
            Set-UiVmSetting 'old' 'new' '' $true
            $s = Get-HvmVmSettings 'new' $script:UiConfig
            $s.Printers | Should -BeTrue; $s.Drives | Should -Be 'D:'
            @((Read-HvmConfigFile $script:UiConfig).Vms).Name | Should -Be @('new')
        }
        It 'replaces the options with new ones' {
            Set-UiVmSetting 'vm' 'vm' '' $true '' 0 '' $false ([pscustomobject]@{ Fullscreen = $false; Drives = 'C:' })
            Set-UiVmSetting 'vm' 'vm' '' $true '' 0 '' $false ([pscustomobject]@{ Fullscreen = $true; Drives = '' })
            $s = Get-HvmVmSettings 'vm' $script:UiConfig
            $s.Fullscreen | Should -BeTrue; $s.Drives | Should -Be ''
        }
        It 'saves a false and an empty text, so they stay different from a missing option' {
            Set-UiVmSetting 'vm' 'vm' '' $true '' 0 '' $false ([pscustomobject]@{ Clipboard = $false; RdpUser = '' })
            $e = (Read-HvmConfigFile $script:UiConfig).Vms | Where-Object Name -eq 'vm'
            $e.Clipboard | Should -BeFalse
            $e.PSObject.Properties.Name | Should -Contain 'RdpUser'
            $e.PSObject.Properties.Name | Should -Not -Contain 'Microphone'          # not given: not saved
        }
        It 'saves nothing extra for a VM that has no options and is given none' {
            Set-UiVmSetting 'vm' 'vm' '' $true
            $e = (Read-HvmConfigFile $script:UiConfig).Vms | Where-Object Name -eq 'vm'
            foreach ($n in $script:RdpNames) { $e.PSObject.Properties.Name | Should -Not -Contain $n }
        }
        It 'keeps hidden and order next to the options' {
            Set-UiVmHidden 'vm' $true; Set-UiVmOrder @('x', 'vm')
            Set-UiVmSetting 'vm' 'vm' '' $true '' 0 '' $false ([pscustomobject]@{ Printers = $true })
            $e = (Read-HvmConfigFile $script:UiConfig).Vms | Where-Object Name -eq 'vm'
            $e.Hidden | Should -BeTrue; $e.Order | Should -Be 1; $e.Printers | Should -BeTrue
        }
        It 'reads back what was saved, and keeps it when saved again without options (property, 40 seeds)' -ForEach (1..40 | ForEach-Object { @{ Seed = $_ } }) {
            $o = New-RandomRdp $Seed
            Set-UiVmSetting 'vm' 'vm' '' $true '' 0 '' $false $o
            $s = Get-HvmVmSettings 'vm' $script:UiConfig
            foreach ($n in $script:RdpNames) { $s.$n | Should -Be $o.$n -Because "seed $Seed, $n" }
            Set-UiVmSetting 'vm' 'vm' '' $true
            $s = Get-HvmVmSettings 'vm' $script:UiConfig
            foreach ($n in $script:RdpNames) { $s.$n | Should -Be $o.$n -Because "seed $Seed after a save without options, $n" }
        }
    }

    Describe 'Get-UiRdpInputProblem' {
        It 'accepts a normal user and drives list' {
            Get-UiRdpInputProblem 'bob' 'C:;D:' | Should -BeNullOrEmpty
            Get-UiRdpInputProblem 'DOMAIN\bob' '*' | Should -BeNullOrEmpty
        }
        It 'accepts both empty' { Get-UiRdpInputProblem '' '' | Should -BeNullOrEmpty }
        It 'accepts spaces and tabs' { Get-UiRdpInputProblem 'bob smith' "C:;`tD:" | Should -BeNullOrEmpty }
        It 'refuses a user with a line break' -ForEach @(@{ Text = "a`nb" }, @{ Text = "a`rb" }, @{ Text = "a`r`nb" }, @{ Text = "`nbob" }, @{ Text = "bob`n" }) {
            Get-UiRdpInputProblem $Text '' | Should -Be 'The user name must be one line.'
        }
        It 'refuses drives with a line break' -ForEach @(@{ Text = "C:`nD:" }, @{ Text = "C:`rD:" }, @{ Text = "C:`r`nD:" }) {
            Get-UiRdpInputProblem 'bob' $Text | Should -Be 'The drives list must be one line.'
        }
        It 'names the user first when both are wrong' {
            Get-UiRdpInputProblem "a`nb" "C:`nD:" | Should -Be 'The user name must be one line.'
        }
        It 'is a problem exactly when a text has a line break (property, 40 seeds)' -ForEach (1..40 | ForEach-Object { @{ Seed = $_ } }) {
            $r = [System.Random]::new($Seed)
            $pieces = 'a', 'b', ' ', 'C:', ';', "`n", "`r"
            $make = { $s = ''; for ($i = 0; $i -lt $r.Next(0, 8); $i++) { $s += $pieces[$r.Next($pieces.Count)] }; $s }
            $user = & $make; $drives = & $make
            $broken = ($user -match '[\r\n]') -or ($drives -match '[\r\n]')
            [bool](Get-UiRdpInputProblem $user $drives) | Should -Be $broken -Because "seed $Seed"
        }
    }

    Describe 'Get-UiVmProblem with Remote Desktop options' {
        BeforeEach { Mock Get-VM { $null } }
        It 'is fine without the options, as before' { Get-UiVmProblem 'vm' 'vm' '' | Should -BeNullOrEmpty }
        It 'is fine with a normal user and drives' { Get-UiVmProblem 'vm' 'vm' '' 'bob' 'C:' | Should -BeNullOrEmpty }
        It 'refuses a user with a line break' { Get-UiVmProblem 'vm' 'vm' '' "a`nb" '' | Should -Be 'The user name must be one line.' }
        It 'refuses drives with a line break' { Get-UiVmProblem 'vm' 'vm' '' 'bob' "C:`nD:" | Should -Be 'The drives list must be one line.' }
        It 'reports an empty name before the options' { Get-UiVmProblem '' 'vm' '' "a`nb" '' | Should -Be 'Enter a name.' }
        It 'reports a missing pre-launch script before the options' {
            Get-UiVmProblem 'vm' 'vm' (Join-Path $TestDrive 'missing.ps1') "a`nb" '' | Should -BeLike 'The pre-launch script was not found*'
        }
    }

    Describe 'the connection list after the options moved' {
        It 'shows the built-in defaults for a connection that has none, whatever an old Settings section says' {
            Set-Content $script:UiConfig '{"Settings":{"RdpMicrophone":false,"RdpPrinters":true,"RdpDrives":"X:","RdpClipboard":false},"Connections":[{"Name":"c","Address":"h"}]}'
            Mock Get-HvmVmList { @() }
            $c = (Get-UiModel).Custom | Where-Object Name -eq 'c'
            $c.Microphone | Should -BeTrue; $c.Printers | Should -BeFalse; $c.Drives | Should -Be ''; $c.Clipboard | Should -BeTrue
        }
    }
}
