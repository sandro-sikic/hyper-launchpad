# The logic behind the Hyper Launchpad window that needs no Windows Forms: the model the window shows, the buttons of
# a row, saved connections and per-VM settings in config.json, and the progress text of background jobs. It lives
# apart from the ui\ files so it can be unit tested (tests\UiLogic.Tests.ps1) like the core.
# The state it uses is set by Initialize-Ui: $script:UiConfig (the config file) and $script:UiJobs (the running
# background jobs, one per VM and action).

function Get-UiEmptyText($Model, [string]$Group) {
    if ($Group -eq 'hv') {
        if ($Model.Loading) { 'Loading virtual machines...' }
        elseif ($Model.Error) { 'Hyper-V is not available on this PC' }
        else { 'No virtual machines' }
    }
    else { 'No connections yet. Use Create to add one.' }
}

# ---------- saved custom RDP connections (Connections section of config.json) ----------
function Get-UiCustom { @((Read-HvmConfigFile $script:UiConfig).Connections) }

function Save-UiCustom($Items) {
    $list = @($Items)
    Update-HvmConfigFile $script:UiConfig { param($data) $data.Connections = $list }.GetNewClosure()
}

function Remove-UiCustom($Item) {
    Save-UiCustom @(Get-UiCustom | Where-Object { $_.Name -ne $Item.Name })
}

# Hides or shows a saved connection in the list (Hidden in its entry; no Hidden = shown)
function Set-UiCustomHidden([string]$Name, [bool]$Hidden) {
    Save-UiCustom @(Get-UiCustom | ForEach-Object {
        if ($_.Name -eq $Name) { $_ | Add-Member -NotePropertyName Hidden -NotePropertyValue $Hidden -Force }
        $_
    })
}

# Puts the saved connections in the given order of names (the order of the Connections section is the order shown);
# a connection that is not named stays after the named ones
function Set-UiCustomOrder([string[]]$Names) {
    $items = @(Get-UiCustom)
    $named = @($Names | ForEach-Object { $n = $_; $items | Where-Object { $_.Name -eq $n } | Select-Object -First 1 } | Where-Object { $_ })
    Save-UiCustom (@($named) + @($items | Where-Object { $Names -notcontains $_.Name }))
}

# ---------- model ----------

# The latest progress message of the background jobs of a VM (for example "Waiting for 'vm' to boot and accept SSH..."),
# or $null when they have said nothing yet. The messages are what the core logs with Write-HvmLog.
function Get-UiJobStatus([string]$Name) {
    foreach ($action in 'Ssh', 'On', 'Off') {
        $job = $script:UiJobs["hv:${Name}:$action"]
        if ($job -and $job.ChildJobs.Count) {
            $last = @($job.ChildJobs[0].Information) | Select-Object -Last 1
            if ($last) { return "$($last.MessageData)" }
        }
    }
    $null
}

# Notes an error or warning in the log file next to the temp files, for what the window cannot show right away
function Write-UiLog([string]$Message) {
    try { Add-Content -LiteralPath (Join-Path $env:TEMP 'hyper-launchpad-error.log') -Value "$(Get-Date -Format s) $Message" -ErrorAction Stop } catch { }
}

# The VM list for the window. Asking Hyper-V takes from 30 ms to well over half a second, and doing that on the
# window's own thread froze it every few seconds, so a background poller (Start-UiVmPoller) keeps $script:UiVmPoll up
# to date and this only reads its latest snapshot. Returns Loading (the poller has not answered yet, for the first few
# seconds the Hyper-V module is being loaded) and Vms. A Hyper-V error of the poller is thrown here, so the model
# reports it like a direct one. With no poller (tests), a poller that has died (its snapshot is stale), or one that
# has not answered for too long, the list is asked for directly.
function Get-UiVmSnapshot {
    $poll = $script:UiVmPoll
    if ($poll) {
        $maxAge = $script:UiVmPollMaxAge
        if ($poll.Ready) {
            if ($poll.Stamp -and ((Get-Date) - $poll.Stamp).TotalSeconds -lt $maxAge) {
                if ($poll.Error) { throw $poll.Error }
                return [pscustomobject]@{ Loading = $false; Vms = @($poll.Vms) }
            }
        } elseif ($poll.Started -and ((Get-Date) - $poll.Started).TotalSeconds -lt $maxAge) {
            return [pscustomobject]@{ Loading = $true; Vms = @() }
        }
    }
    [pscustomobject]@{ Loading = $false; Vms = @(Get-HvmVmList) }
}
$script:UiVmPollMaxAge = 15       # seconds after which a snapshot (or a poller that never answers) counts as dead

# Which saved connections answered the latest check of the connection poller (Start-UiConnPoller): a table of
# name -> $true / $false. Empty (so every connection is "unknown") with no poller, before its first answer, or when the
# answer is too old to trust (the poller died, or the window was hidden and has not checked again yet).
function Get-UiConnectionStates {
    $poll = $script:UiConnPoll
    if ($poll -and $poll.Ready -and $poll.Stamp -and ((Get-Date) - $poll.Stamp).TotalSeconds -lt $script:UiConnPollMaxAge) { return $poll.Online }
    @{}
}
$script:UiConnPollMaxAge = 30

# The VMs the user has put in an order first (by that order), the rest after them in the order they came in
function Sort-UiByOrder($Items, $Order) {
    $items = @($Items)
    $pos = @{}; for ($i = 0; $i -lt $items.Count; $i++) { $pos[$items[$i].Name] = $i }
    @($items | Sort-Object -Property @{ Expression = { if ($Order.ContainsKey($_.Name)) { 0 } else { 1 } } },
                                     @{ Expression = { if ($Order.ContainsKey($_.Name)) { $Order[$_.Name] } else { $pos[$_.Name] } } })
}

function Get-UiModel {
    $hv = @(); $err = $null; $loading = $false
    $file = Read-HvmConfigFile $script:UiConfig
    # VMs the user hid (Hidden in their Vms entry of config.json); a VM without an entry, such as a new one, is shown
    $hidden = @($file.Vms | Where-Object { $_.Hidden -eq $true } | ForEach-Object { "$($_.Name)" })
    $order = @{}; foreach ($v in @($file.Vms)) { if ($null -ne $v.Order) { $order["$($v.Name)"] = [int]$v.Order } }      # the order the user gave the VMs (Order of their Vms entry)
    $peers = @{}; foreach ($v in @($file.Vms)) { if ($v.ParsecPeerId) { $peers["$($v.Name)"] = "$($v.ParsecPeerId)" } }      # the Parsec peer ID of a VM (its Edit window)
    try {
        $snapshot = Get-UiVmSnapshot
        $loading = $snapshot.Loading
        $hv = @($snapshot.Vms | ForEach-Object {
            [pscustomobject]@{
                Kind = 'hv'; Name = $_.Name; State = $_.State; Detail = $_.State; Hidden = ($hidden -contains $_.Name); Status = $null; Busy = $false; BusyOn = $false; BusySsh = $false; BusyOff = $false
                ParsecPeerId = $(if ($peers.ContainsKey("$($_.Name)")) { $peers["$($_.Name)"] } else { '' })
                Cpus = $_.Cpus; RamBytes = $_.RamBytes; CpuUsage = $_.CpuUsage; RamUsedBytes = $_.RamUsedBytes; RamDemandBytes = $_.RamDemandBytes
            }
        })
        $hv = Sort-UiByOrder $hv $order
    } catch { $err = $_.Exception.Message }
    foreach ($i in $hv) {                       # one background job per VM and button, so Connect and SSH run independently
        $i.BusyOn = $script:UiJobs.ContainsKey("hv:$($i.Name):On")
        $i.BusySsh = $script:UiJobs.ContainsKey("hv:$($i.Name):Ssh")
        $i.BusyOff = $script:UiJobs.ContainsKey("hv:$($i.Name):Off")
        $i.Busy = $i.BusyOn -or $i.BusySsh -or $i.BusyOff
        if ($i.Busy) { $i.Status = Get-UiJobStatus $i.Name }
    }
    $states = Get-UiConnectionStates
    $global = Get-HvmConfig $script:UiConfig        # the SSH agent option of a connection that has not set it yet follows the Settings page
    $rdp = Get-HvmRdpDefaults                       # and the Remote Desktop options it has not set are the built-in defaults
    $cu = @(@($file.Connections) | ForEach-Object {
        [pscustomobject]@{
            Kind = 'rdp'; Name = "$($_.Name)"; Hidden = ($_.Hidden -eq $true); State = 'RDP/SSH'; Detail = "$($_.Address)"; Address = "$($_.Address)"; User = "$($_.User)"; Busy = $false
            Online = $(if ($states.ContainsKey("$($_.Name)")) { [bool]$states["$($_.Name)"] } else { $null })
            Port = $(if ($_.Port) { [int]$_.Port } else { 0 }); KeyFile = "$($_.KeyFile)"; ParsecPeerId = "$($_.ParsecPeerId)"
            Fullscreen = if ($null -ne $_.Fullscreen) { [bool]$_.Fullscreen } else { $rdp.Fullscreen }
            Multimon   = if ($null -ne $_.Multimon)   { [bool]$_.Multimon }   else { $rdp.Multimon }
            Clipboard  = if ($null -ne $_.Clipboard)  { [bool]$_.Clipboard }  else { $rdp.Clipboard }
            Microphone = if ($null -ne $_.Microphone) { [bool]$_.Microphone } else { $rdp.Microphone }
            Printers   = if ($null -ne $_.Printers)   { [bool]$_.Printers }   else { $rdp.Printers }
            Smartcards = if ($null -ne $_.Smartcards) { [bool]$_.Smartcards } else { $rdp.Smartcards }
            Webauthn   = if ($null -ne $_.Webauthn)   { [bool]$_.Webauthn }   else { $rdp.Webauthn }
            Drives     = if ($null -ne $_.Drives)     { "$($_.Drives)" }      else { $rdp.Drives }
            ForwardAgent = if ($null -ne $_.ForwardAgent) { [bool]$_.ForwardAgent } else { [bool]$global.SshForwardAgent }
        }
    })
    [pscustomobject]@{ HyperV = $hv; Custom = $cu; Error = $err; Loading = $loading }
}

function Get-UiSignature($Model) {
    # the status text is left out on purpose: it changes every few seconds while a job waits, and a changed signature
    # rebuilds the whole list (a flash). The window updates that text in place instead (Update-Live).
    ((@($Model.HyperV) | ForEach-Object { "$($_.Name)|$($_.State)|$($_.Hidden)|$($_.BusyOn)|$($_.BusySsh)|$($_.BusyOff)|$($_.ParsecPeerId)" }) -join ';') + '#' +
    ((@($Model.Custom) | ForEach-Object { "$($_.Name)|$($_.Address)|$($_.User)|$($_.Port)|$($_.KeyFile)|$($_.Online)|$($_.Hidden)|$($_.ParsecPeerId)" }) -join ';') + '#' + $Model.Error + '#' + $Model.Loading
}

# The buttons of a row: Hyper-V = Start/Connect + SSH + Stop + Edit, Custom = Connect (RDP) + SSH + Edit (Edit also holds Delete).
# Parsec comes right after Connect, only when a Parsec peer ID is set (Edit): on a running VM (its Parsec host only
# answers once it is up) and on a saved connection.
function Get-UiRowActions($Item) {
    $parsec = [bool]$Item.ParsecPeerId
    if ($Item.Kind -eq 'hv') {
        $first = if ($Item.State -eq 'Running') { 'Connect' } else { 'Start' }
        # Each button is disabled only by its own running job, so after Connect you can still SSH and the other way round.
        # While the VM is still Off a pending start owns the boot (pre-launch script, GPU setup), so then both stay disabled.
        # A saved or paused VM is resumed by Start, so it counts like an off one.
        $booting = ($Item.State -in 'Off', 'Saved', 'Paused' -and ($Item.BusyOn -or $Item.BusySsh))
        $usable = (($Item.State -in 'Off', 'Saved', 'Paused', 'Running') -and -not $Item.BusyOff -and -not $booting)
        @(
            @{ Key = 'on';  Text = $first; Enabled = ($usable -and -not $Item.BusyOn) }
            if ($parsec -and $Item.State -eq 'Running') { @{ Key = 'parsec'; Text = 'Parsec'; Enabled = (-not $Item.BusyOff) } }     # not while it shuts down
            @{ Key = 'ssh'; Text = 'SSH';  Enabled = ($usable -and -not $Item.BusySsh) }
            @{ Key = 'off'; Text = 'Stop'; Enabled = ($Item.State -notin 'Off', 'Saved' -and -not $Item.BusyOff) }     # also while a Start / SSH is busy: Stop cancels it
            @{ Key = 'edit'; Text = 'Edit'; Enabled = (-not $Item.Busy) }
        )
    } else {
        @(
            @{ Key = 'connect'; Text = 'Connect'; Enabled = $true }
            if ($parsec) { @{ Key = 'parsec'; Text = 'Parsec'; Enabled = $true } }
            @{ Key = 'ssh';     Text = 'SSH';     Enabled = $true }
            @{ Key = 'edit';    Text = 'Edit';    Enabled = $true }
        )
    }
}

# ---------- per-VM settings (Vms section of config.json) ----------

# Pre-launch script and GPU pass-through switch of a Hyper-V VM (defaults: no script, GPU on)
function Get-UiVmSetting([string]$Name) { Get-HvmVmSettings $Name $script:UiConfig }

# The Remote Desktop options a VM entry holds, by their name in the entry
$script:UiVmRdpNames = @('RdpUser', 'Fullscreen', 'Multimon', 'Clipboard', 'Microphone', 'Printers', 'Smartcards', 'Webauthn', 'Drives')

# Saves the settings under the (possibly new) name and drops the entry of the old name. $Rdp holds the Remote Desktop
# options (the names of $script:UiVmRdpNames); without it a VM keeps the ones it already has. The same goes for
# $ParsecPeerId: $null keeps the saved one, '' clears it.
function Set-UiVmSetting([string]$OldName, [string]$NewName, [string]$Script, [bool]$Gpu, [string]$SshUser = '', [int]$SshPort = 0, [string]$SshKeyFile = '', [bool]$SshForwardAgent = $false, $Rdp = $null, $ParsecPeerId = $null) {
    $rdpNames = $script:UiVmRdpNames          # a copy: the closure below cannot see script-scope variables
    $entry = [pscustomobject]@{ Name = $NewName; PreLaunchScript = $Script; Gpu = $Gpu; SshUser = $SshUser; SshPort = $SshPort; SshKeyFile = $SshKeyFile; SshForwardAgent = $SshForwardAgent }
    Update-HvmConfigFile $script:UiConfig {
        param($data)
        $previous = @($data.Vms | Where-Object { $_.Name -eq $OldName })[0]      # a renamed VM stays hidden if it was hidden
        if ($previous -and $previous.Hidden -eq $true) { $entry | Add-Member -NotePropertyName Hidden -NotePropertyValue $true }
        if ($previous -and $null -ne $previous.Order) { $entry | Add-Member -NotePropertyName Order -NotePropertyValue $previous.Order }      # and keeps its place in the list
        foreach ($name in $rdpNames) {
            $value = if ($Rdp) { $Rdp.$name } elseif ($previous) { $previous.$name }
            if ($null -ne $value) { $entry | Add-Member -NotePropertyName $name -NotePropertyValue $value }
        }
        $peer = if ($null -ne $ParsecPeerId) { "$ParsecPeerId" } elseif ($previous) { "$($previous.ParsecPeerId)" }
        if ($peer) { $entry | Add-Member -NotePropertyName ParsecPeerId -NotePropertyValue $peer }
        $data.Vms = @(@($data.Vms | Where-Object { $_.Name -ne $OldName -and $_.Name -ne $NewName }) + $entry)
    }.GetNewClosure()
}

# Hides or shows a Hyper-V VM in the list (kept in its Vms entry; no entry = shown)
function Set-UiVmHidden([string]$Name, [bool]$Hidden) {
    Update-HvmConfigFile $script:UiConfig {
        param($data)
        $entry = @($data.Vms | Where-Object { $_.Name -eq $Name })[0]
        if ($entry) { $entry | Add-Member -NotePropertyName Hidden -NotePropertyValue $Hidden -Force }
        else { $data.Vms = @(@($data.Vms) + [pscustomobject]@{ Name = $Name; Hidden = $Hidden }) }
    }.GetNewClosure()
}

# Saves the order of the Hyper-V VMs: the names, first to last, become the Order (0, 1, 2...) of their Vms entries
function Set-UiVmOrder([string[]]$Names) {
    Update-HvmConfigFile $script:UiConfig {
        param($data)
        $vms = @($data.Vms)
        for ($i = 0; $i -lt $Names.Count; $i++) {
            $entry = @($vms | Where-Object { $_.Name -eq $Names[$i] })[0]
            if ($entry) { $entry | Add-Member -NotePropertyName Order -NotePropertyValue $i -Force }
            else { $vms += [pscustomobject]@{ Name = $Names[$i]; Order = $i } }
        }
        $data.Vms = $vms
    }.GetNewClosure()
}

# ---------- reordering by dragging ----------

# The list of names with the one at index From moved to index To
function Move-UiListItem([string[]]$Names, [int]$From, [int]$To) {
    $list = [System.Collections.Generic.List[string]]::new()
    foreach ($n in $Names) { $list.Add($n) }
    $item = $list[$From]; $list.RemoveAt($From); $list.Insert($To, $item)
    @($list)
}

# The row a dragged row is over: rows are Slot pixels apart, the first one starts at FirstTop; CenterY is the middle of
# the dragged row. Always a valid index (a row dragged past the ends lands first or last).
function Get-UiDropIndex([double]$CenterY, [double]$FirstTop, [double]$Slot, [int]$Count) {
    [Math]::Max(0, [Math]::Min($Count - 1, [int][Math]::Floor(($CenterY - $FirstTop) / $Slot)))
}

# ---------- settings page ----------

# The terminals for the drop-down: Auto, every installed terminal, and (so the page shows what is really saved)
# the saved one when it is not installed any more. Each option is @(value, caption).
function Get-UiTerminalOptions([string]$Saved) {
    $installed = @(Get-HvmTerminals)
    $options = @()
    $options += , @('auto', 'Auto')
    foreach ($t in $installed) { $options += , @($t.Id, $t.Name) }
    if ($Saved -and $Saved -ne 'auto' -and ($installed.Id -notcontains $Saved)) {
        $name = @(Get-HvmTerminalCatalog | Where-Object { $_.Id -eq $Saved } | ForEach-Object { $_.Name })[0]
        $options += , @($Saved, "$(if ($name) { $name } else { $Saved }) (not installed)")
    }
    , $options
}

# Whether a 'presets' setting shows its Custom text field: the Custom button was just clicked, or the saved value is
# none of the presets. $Options are @(value, caption); the comparison ignores case.
function Test-UiPresetCustom($Options, [string]$Value, [bool]$CustomChosen) {
    $CustomChosen -or (@($Options | ForEach-Object { $_[0] }) -notcontains $Value)
}

# The problem with the SSH inputs of an edit dialog, or $null when they are fine: the core's rules for the user,
# key path and port (no address here), plus that a key file has to exist.
function Get-UiSshInputProblem([string]$User, [string]$PortText, [string]$KeyFile) {
    $problem = Get-HvmSshInputProblem '' $User $KeyFile $PortText -SkipAddress
    if (-not $problem -and $KeyFile -and -not (Test-Path -LiteralPath $KeyFile -PathType Leaf)) { return "The SSH key file was not found:`n$KeyFile" }
    $problem
}

# ---------- the edit dialogs ----------

# The problem with a name typed into an edit dialog, or $null
function Get-UiNameProblem([string]$Name) {
    if (-not $Name) { return 'Enter a name.' }
    if ($Name -match '[\r\n]' -or $Name.Length -gt 100) { return 'The name must be one line, up to 100 characters.' }
    $null
}

# The problem with the Remote Desktop user and the drives list typed into an edit dialog, or $null: both end up as a line
# of the .rdp file, so each has to be one line
function Get-UiRdpInputProblem([string]$User, [string]$Drives) {
    if ($User -match '[\r\n]') { return 'The user name must be one line.' }
    if ($Drives -match '[\r\n]') { return 'The drives list must be one line.' }
    $null
}

# The problem with what was typed into the dialog of a Hyper-V VM, or $null. $OriginalName is the VM's current name
# (renaming to a name another VM already has is refused).
function Get-UiVmProblem([string]$Name, [string]$OriginalName, [string]$ScriptPath, [string]$RdpUser = '', [string]$Drives = '', [string]$ParsecPeerId = '') {
    $problem = Get-UiNameProblem $Name
    if ($problem) { return $problem }
    if ($Name -ne $OriginalName -and (Get-VM -Name $Name -ErrorAction SilentlyContinue)) { return "A VM named '$Name' already exists." }
    if ($ScriptPath -and -not (Test-Path -LiteralPath $ScriptPath -PathType Leaf)) { return "The pre-launch script was not found:`n$ScriptPath" }
    $problem = Get-UiRdpInputProblem $RdpUser $Drives
    if ($problem) { return $problem }
    Get-HvmParsecPeerIdProblem $ParsecPeerId
}

# The problem with what was typed into the dialog of a saved connection, or $null. $Existing are the saved
# connections; $OriginalName is the name of the one being edited ('' for a new one).
function Get-UiConnectionProblem([string]$Name, [string]$Address, [string]$User, [string]$Drives, $Existing, [string]$OriginalName, [string]$ParsecPeerId = '') {
    $problem = Get-UiNameProblem $Name
    if ($problem) { return $problem }
    if (@($Existing | Where-Object { $_.Name -eq $Name -and $_.Name -ne $OriginalName }).Count) { return "A connection named '$Name' already exists." }
    if ($Address -notmatch $script:HvmHostPattern) { return 'Enter a host name or IP address (letters, digits, dots, dashes, colons).' }
    $problem = Get-UiRdpInputProblem $User $Drives
    if ($problem) { return $problem }
    Get-HvmParsecPeerIdProblem $ParsecPeerId
}

# ---------- Parsec ----------

# The saved Parsec peer ID of a VM or a connection, read from config.json at the moment of the click (a card may have
# been drawn before an edit), or '' when it has none
function Get-UiParsecPeerId($Item) {
    $file = Read-HvmConfigFile $script:UiConfig
    $list = if ($Item.Kind -eq 'hv') { $file.Vms } else { $file.Connections }
    $hit = @(@($list) | Where-Object { $_.Name -eq $Item.Name })[0]
    if ($hit -and $hit.ParsecPeerId) { "$($hit.ParsecPeerId)" } else { '' }
}

# The Parsec button: opens Parsec connected to the Parsec host of the VM or the connection (or only opens Parsec when
# no peer ID is saved)
function Connect-UiParsec($Item) { Connect-HvmParsec (Get-UiParsecPeerId $Item) }
