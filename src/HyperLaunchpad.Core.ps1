# Core logic of the Hyper Launchpad (no UI): before a VM boots it runs the pre-launch script, sets up GPU
# acceleration (GPU-P adapter + host driver copy) and Remote Desktop tweaks, then attaches with Remote Desktop.
#
# All settings live in ONE file, config.json in the folder above the src folder these scripts are in:
#   Settings     every tunable value of Get-HvmDefaultConfig (GPU filter, Remote Desktop options, timeouts, ...)
#   Vms          per VM: PreLaunchScript, the Gpu pass-through switch and the SSH user/port/key (written by the Edit window)
#   Connections  the custom Remote Desktop connections (written by the window)
#   GpuCache     the host GPU driver file scan, refreshed automatically when the driver changes
#   Version      the file format version (HvmConfigVersion); older files are read as they are and stamped on the next save
#
# An installed copy (under Program Files, see tools\Install-HyperLaunchpad.ps1) keeps its config.json in
# %ProgramData%\HyperLaunchpad instead, a folder that only administrators can change.

$script:HvmConfigVersion = 1

# The keys of the default config that are not in the Settings section of config.json: the connection and the run set them.
# The Remote Desktop ones (user, screen, sharing) belong to one VM or one saved connection, see Get-HvmRdpDefaults.
$script:HvmNotStored = @('ConfigFile', 'EnableGpu', 'RdpUser', 'RdpFullscreen', 'RdpMultimon', 'RdpClipboard', 'RdpMicrophone',
                         'RdpPrinters', 'RdpSmartcards', 'RdpWebauthn', 'RdpDrives')

# The Remote Desktop options of one Hyper-V VM or one saved connection (set in its Edit window), and the values used
# until it has its own: the user to sign in as (empty = Remote Desktop asks), full screen, all monitors, and what is
# shared with the remote computer: clipboard, microphone, printers, smart cards, security keys (WebAuthn) and drives.
function Get-HvmRdpDefaults {
    [pscustomobject]@{
        User = ''; Fullscreen = $true; Multimon = $true
        Clipboard = $true; Microphone = $true; Printers = $false; Smartcards = $false; Webauthn = $false; Drives = ''
    }
}

# What a host name or IP address may look like (letters, digits, dots, dashes, colons and brackets for IPv6)
$script:HvmHostPattern = '^[A-Za-z0-9._:\[\]-]+$'

# Where config.json lives: in the folder above the scripts (the repo root), or in ProgramData when the scripts are installed under Program Files
function Get-HvmConfigPath([string]$Root = $PSScriptRoot) {
    $programFiles = @($env:ProgramFiles, ${env:ProgramFiles(x86)}) | Where-Object { $_ }
    foreach ($base in $programFiles) {
        if ($Root -and ($Root.TrimEnd('\') + '\').StartsWith($base.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) {
            return (Join-Path $env:ProgramData 'HyperLaunchpad\config.json')
        }
    }
    Join-Path (Split-Path -Parent $Root) 'config.json'
}

function Get-HvmDefaultConfig {
    $rdp = Get-HvmRdpDefaults
    [ordered]@{
        GpuFilter             = 'NVIDIA'   # only host GPUs whose name contains this (empty = all)
        SetupGpuAdapter       = $true      # add + configure a GPU partition adapter if the VM has none
        CleanOldDrivers       = $true      # wipe previously copied drivers in the VM first
        ConnectMode           = 'rdp'      # rdp | ssh | console | none
        SshUser               = ''         # default SSH user (empty = ssh asks / uses its own default); a VM can override it
        SshPort               = 22
        SshKeyFile            = ''         # private key passed to ssh -i (empty = ssh's default keys / agent)
        SshForwardAgent       = $false     # ssh -A: lets the remote host use your ssh-agent (and so your keys) for onward logins
        SshTerminal           = 'auto'     # terminal the SSH button opens: auto (Windows Terminal if installed, else Command Prompt) or an id of Get-HvmTerminalCatalog
        RdpWaitSeconds        = 180
        RdpFontSmoothing      = $true
        RdpSign               = $true
        AllowBlankPasswordRdp = $true
        Rdp60Fps              = $true
        RdpHighAudio          = $true
        PreLaunchTimeoutSeconds = 300      # a pre-launch script that runs longer than this is stopped and the start is cancelled
        RequireSecurePreLaunch = $false    # only run a pre-launch script that non-administrators cannot change (the app runs as administrator)
        ConnectionCheckSeconds = 5         # how often saved connections are checked for being online while the window is shown (0 = never)
        TrayHintShown         = $false     # the window sets this to true once it has shown "still running in the tray"; set it back to false to see that notice again
        # not stored in the Settings section:
        ConfigFile            = (Get-HvmConfigPath)
        EnableGpu             = $true      # GPU pass-through for this start; Start-HvmVm overrides it per VM from the Vms section
        RdpUser               = $rdp.User          # the Remote Desktop options of one VM or connection (Edit window), set before each connect:
        RdpFullscreen         = $rdp.Fullscreen    # Get-HvmRdpLines reads them from here
        RdpMultimon           = $rdp.Multimon
        RdpClipboard          = $rdp.Clipboard
        RdpMicrophone         = $rdp.Microphone
        RdpPrinters           = $rdp.Printers
        RdpSmartcards         = $rdp.Smartcards
        RdpWebauthn           = $rdp.Webauthn
        RdpDrives             = $rdp.Drives
    }
}

# The defaults that belong in the Settings section of config.json
function Get-HvmTunableSettings {
    $t = [ordered]@{}
    $d = Get-HvmDefaultConfig
    foreach ($k in $d.Keys) { if ($k -notin $script:HvmNotStored) { $t[$k] = $d[$k] } }
    $t
}

# Reads config.json. A missing file gives empty sections. An unreadable file also gives empty sections (with a
# warning), or throws with -Strict so that nothing writes over a file that could not be understood.
function Read-HvmConfigFile([string]$Path, [switch]$Strict) {
    $data = [ordered]@{ Version = 0; Settings = [ordered]@{}; Vms = @(); Connections = @(); GpuCache = $null }
    if ($Path -and (Test-Path -LiteralPath $Path)) {
        try {
            $parsed = ConvertFrom-Json (Get-Content -LiteralPath $Path -Raw)
            if ($parsed.Version) { $data.Version = [int]$parsed.Version }
            if ($parsed.Settings) { foreach ($prop in $parsed.Settings.PSObject.Properties) { $data.Settings[$prop.Name] = $prop.Value } }
            $data.Vms = @(@($parsed.Vms) | Where-Object { $_ })
            $data.Connections = @(@($parsed.Connections) | Where-Object { $_ })
            if ($parsed.GpuCache) { $data.GpuCache = $parsed.GpuCache }
        } catch {
            if ($Strict) { throw "The settings file '$Path' is not valid JSON ($($_.Exception.Message)). Fix or delete it." }
            Write-HvmLog "Could not read $Path ($($_.Exception.Message)), using the defaults." 'Yellow'
        }
    }
    $data
}

# Read-modify-write of config.json under a lock (the window and the Start job are separate processes), written
# through a temp file so a crash cannot leave half a file. $Change gets the data and edits its sections.
function Update-HvmConfigFile([string]$Path, [scriptblock]$Change) {
    $mutex = New-Object System.Threading.Mutex($false, 'Global\HyperLaunchpad-Config')
    $held = $false
    try {
        try { $held = $mutex.WaitOne(10000) } catch [System.Threading.AbandonedMutexException] { $held = $true }
        if (-not $held) { throw 'The settings file is locked by another process, try again.' }
        $data = Read-HvmConfigFile $Path -Strict
        & $Change $data
        $data.Version = $script:HvmConfigVersion
        if (-not $data.Settings.Count) { $data.Settings = Get-HvmTunableSettings }     # a new file lists every setting so it can be edited
        $dir = Split-Path -Parent $Path
        if ($dir -and -not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        $tmp = "$Path.tmp"
        ConvertTo-Json -InputObject $data -Depth 6 | Set-Content -LiteralPath $tmp -Encoding UTF8
        Move-Item -LiteralPath $tmp -Destination $Path -Force
    } finally {
        if ($held) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

# Creates config.json with all default settings if it does not exist yet
function Initialize-HvmConfigFile([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { Update-HvmConfigFile $Path { param($data) } }
}

# The defaults, overridden by the Settings section of config.json (values are converted to the default's type)
function Get-HvmConfig([string]$ConfigFile) {
    $cfg = Get-HvmDefaultConfig
    if ($ConfigFile) { $cfg.ConfigFile = $ConfigFile }
    $saved = (Read-HvmConfigFile $cfg.ConfigFile).Settings
    foreach ($key in @($cfg.Keys)) {
        if ($key -in $script:HvmNotStored -or -not $saved.Contains($key)) { continue }      # a Remote Desktop option an older file has in Settings is not used any more
        $default = $cfg[$key]; $value = $saved[$key]
        try {
            $cfg[$key] = if ($default -is [bool]) { if ($value -is [string]) { [bool]::Parse($value) } else { [bool]$value } }
                         elseif ($default -is [int]) { [int]$value }
                         else { "$value" }
        } catch { Write-HvmLog "Ignoring the invalid setting '$key' in the settings file." 'Yellow' }
    }
    $cfg
}

# Per-VM settings saved by the manager window (Edit): a pre-launch script, the GPU pass-through switch, the SSH
# login and the Remote Desktop options (RdpUser, Fullscreen, Multimon, Clipboard, Microphone, Printers, Smartcards, Webauthn,
# Drives) and the peer ID of the Parsec host in the VM (ParsecPeerId, '' = none). A VM without an entry (or an unreadable file) gets the defaults: no script, GPU pass-through on, the
# Get-HvmRdpDefaults options, and no SSH override (empty user / key, port 0, SshForwardAgent $null = use the global
# SshUser / SshPort / SshKeyFile / SshForwardAgent).
function Get-HvmVmSettings([string]$VMName, [string]$ConfigFile) {
    $rdp = Get-HvmRdpDefaults
    $settings = [pscustomobject]@{
        PreLaunchScript = ''; Gpu = $true; SshUser = ''; SshPort = 0; SshKeyFile = ''; SshForwardAgent = $null
        RdpUser = $rdp.User; Fullscreen = $rdp.Fullscreen; Multimon = $rdp.Multimon; Clipboard = $rdp.Clipboard; Microphone = $rdp.Microphone
        Printers = $rdp.Printers; Smartcards = $rdp.Smartcards; Webauthn = $rdp.Webauthn; Drives = $rdp.Drives
        ParsecPeerId = ''
    }
    $hit = @((Read-HvmConfigFile $ConfigFile).Vms | Where-Object { $_.Name -eq $VMName })[0]
    if ($hit) {
        if ($hit.ParsecPeerId) { $settings.ParsecPeerId = "$($hit.ParsecPeerId)" }
        if ($null -ne $hit.RdpUser) { $settings.RdpUser = "$($hit.RdpUser)" }
        if ($null -ne $hit.Drives) { $settings.Drives = "$($hit.Drives)" }
        foreach ($flag in 'Fullscreen', 'Multimon', 'Clipboard', 'Microphone', 'Printers', 'Smartcards', 'Webauthn') {
            if ($null -ne $hit.$flag) { $settings.$flag = [bool]$hit.$flag }
        }
        if ($hit.PreLaunchScript) { $settings.PreLaunchScript = "$($hit.PreLaunchScript)" }
        if ($null -ne $hit.Gpu) { $settings.Gpu = [bool]$hit.Gpu }
        if ($hit.SshUser) { $settings.SshUser = "$($hit.SshUser)" }
        if ($hit.SshPort) { $settings.SshPort = [int]$hit.SshPort }
        if ($hit.SshKeyFile) { $settings.SshKeyFile = "$($hit.SshKeyFile)" }
        if ($null -ne $hit.SshForwardAgent) { $settings.SshForwardAgent = [bool]$hit.SshForwardAgent }
    }
    $settings
}
function Write-HvmLog([string]$Message, [string]$Color = 'Cyan') {
    Write-Information $Message -Tags $Color
}

# Runs reg.exe and returns $true if it succeeded (errors are not fatal by themselves)
function Invoke-HvmReg {
    $ErrorActionPreference = 'Continue'
    & reg.exe @args 2>&1 | Out-Null
    return ($LASTEXITCODE -eq 0)
}

# Name, state and size of every VM: configured CPUs and RAM (startup memory), plus what only means something while it
# runs: the live CPU usage (percent), the RAM the host has assigned to the VM (RamUsedBytes) and the RAM the guest
# itself says it needs (RamDemandBytes: reported through the integration services, 0 when the VM does not report it)
function Get-HvmVmList {
    @(Get-VM | Sort-Object Name | ForEach-Object {
        [pscustomobject]@{
            Name           = $_.Name
            State          = "$($_.State)"
            Cpus           = [int]$_.ProcessorCount
            RamBytes       = [long]$_.MemoryStartup
            CpuUsage       = [int]$_.CPUUsage
            RamUsedBytes   = [long]$_.MemoryAssigned
            RamDemandBytes = [long]$_.MemoryDemand
        }
    })
}

function Test-HvmTcpPort([string]$Address, [int]$Port, [int]$TimeoutMs = 1000) {
    $tcp = New-Object System.Net.Sockets.TcpClient
    try {
        return ($tcp.ConnectAsync($Address, $Port).Wait($TimeoutMs) -and $tcp.Connected)
    } catch { return $false } finally { $tcp.Close() }
}

# Which saved connections are online: a connection is online when its Remote Desktop port or its SSH port (its own, or
# the default one) accepts a connection. A ping is not used, because many hosts and firewalls do not answer it. All the
# ports of all connections are tried at the same time, so one host that does not answer only costs one timeout.
# Returns a table of connection name -> $true / $false.
function Get-HvmConnectionOnline($Connections, [int]$DefaultSshPort = 22, [int]$RdpPort = 3389, [int]$TimeoutMs = 1500) {
    $probes = @(foreach ($c in @($Connections)) {
        $sshPort = if ($c.Port) { [int]$c.Port } else { $DefaultSshPort }
        foreach ($port in @($RdpPort, $sshPort | Select-Object -Unique)) {
            $tcp = New-Object System.Net.Sockets.TcpClient
            $task = try { $tcp.ConnectAsync("$($c.Address)", [int]$port) } catch { $null }      # an empty or impossible address
            [pscustomobject]@{ Name = "$($c.Name)"; Tcp = $tcp; Task = $task }
        }
    })
    $tasks = @($probes | Where-Object { $_.Task } | ForEach-Object { $_.Task })
    if ($tasks.Count) { try { [void][System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]$tasks, $TimeoutMs) } catch { } }   # a host that cannot be found fails its task
    $online = @{}
    foreach ($p in $probes) {
        if (-not $online.ContainsKey($p.Name)) { $online[$p.Name] = $false }
        if ($p.Task -and $p.Task.Status -eq 'RanToCompletion' -and $p.Tcp.Connected) { $online[$p.Name] = $true }
        $p.Tcp.Dispose()
    }
    $online
}

# Refuses passwordless Remote Desktop when the VM can be reached from the network
function Assert-HvmBlankPasswordSafe([string]$VMName) {
    foreach ($nic in Get-VMNetworkAdapter -VMName $VMName) {
        if (-not $nic.SwitchName) { continue }
        $sw = Get-VMSwitch -Name $nic.SwitchName -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($sw -and "$($sw.SwitchType)" -eq 'External') {
            throw ("Blank-password Remote Desktop was refused: '$VMName' is connected to the External switch " +
                   "'$($sw.Name)', so it can be reached from your network. Connect it to the Default Switch " +
                   "or an Internal switch, give the VM account a password, or turn AllowBlankPasswordRdp off.")
        }
    }
}

function Initialize-HvmGpuAdapter([string]$VMName) {
    if (Get-VMGpuPartitionAdapter -VMName $VMName) { return }
    Write-HvmLog "Adding a GPU partition adapter to '$VMName'..."
    Add-VMGpuPartitionAdapter -VMName $VMName
    Set-VMGpuPartitionAdapter -VMName $VMName `
        -MinPartitionVRAM 80000000    -MaxPartitionVRAM 100000000    -OptimalPartitionVRAM 100000000 `
        -MinPartitionEncode 80000000  -MaxPartitionEncode 100000000  -OptimalPartitionEncode 100000000 `
        -MinPartitionDecode 80000000  -MaxPartitionDecode 100000000  -OptimalPartitionDecode 100000000 `
        -MinPartitionCompute 80000000 -MaxPartitionCompute 100000000 -OptimalPartitionCompute 100000000
    Set-VM -VMName $VMName -GuestControlledCacheTypes $true `
        -LowMemoryMappedIoSpace 1GB -HighMemoryMappedIoSpace 32GB `
        -AutomaticStopAction TurnOff -CheckpointType Disabled
}

# GPU pass-through switched off for a VM: take the GPU partition adapter away again (the VM must be off)
function Remove-HvmGpuAdapter([string]$VMName) {
    if (-not (Get-VMGpuPartitionAdapter -VMName $VMName)) { return }
    Write-HvmLog "Removing the GPU partition adapter from '$VMName'..."
    Remove-VMGpuPartitionAdapter -VMName $VMName
}

# Runs the VM's pre-launch script (.ps1, .bat or .cmd) before the VM boots. The script gets the VM name as its
# first argument and runs elevated, like this app. If it fails or runs too long the start is cancelled.
function Invoke-HvmPreLaunchScript([string]$VMName, [string]$Script, [int]$TimeoutSeconds = 300, [bool]$RequireProtected = $false) {
    if (-not $Script) { return }
    if (-not (Test-Path -LiteralPath $Script -PathType Leaf)) { throw "The pre-launch script was not found: $Script" }
    if ($RequireProtected -and -not (Test-HvmPathProtected $Script)) {
        throw ("The pre-launch script '$Script' can be changed without administrator rights, so it is not run while " +
               "'Only run protected pre-launch scripts' is on. Move it (and its folder) to a place only administrators can write to, " +
               'or turn that setting off.')
    }
    $ext = [IO.Path]::GetExtension($Script).ToLowerInvariant()
    if ($ext -eq '.ps1') {
        $exe = 'powershell.exe'
        $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$Script`"", "`"$VMName`"")
    } elseif ($ext -in '.bat', '.cmd') {
        $exe = 'cmd.exe'
        $argList = @('/c', "`"`"$Script`" `"$VMName`"`"")
    } else {
        throw "Unsupported pre-launch script type '$ext' (use .ps1, .bat or .cmd)."
    }
    Write-HvmLog "Running pre-launch script: $Script"
    $outFile = [IO.Path]::GetTempFileName(); $errFile = [IO.Path]::GetTempFileName()
    try {
        $p = Start-Process -FilePath $exe -ArgumentList $argList -WorkingDirectory (Split-Path -Parent $Script) `
            -WindowStyle Hidden -PassThru -RedirectStandardOutput $outFile -RedirectStandardError $errFile
        # Windows PowerShell quirk: without touching the handle, ExitCode can come back empty after Start-Process -PassThru
        [void]$p.Handle
        if (-not $p.WaitForExit($TimeoutSeconds * 1000)) {
            try { $p.Kill() } catch { }
            throw "The pre-launch script did not finish within $TimeoutSeconds seconds and was stopped; '$VMName' was not started."
        }
        if ($p.ExitCode -ne 0) {
            $tail = (@(Get-Content -LiteralPath $errFile, $outFile -ErrorAction SilentlyContinue) | Where-Object { $_ } | Select-Object -Last 5) -join ' | '
            throw "The pre-launch script failed (exit code $($p.ExitCode)); '$VMName' was not started.$(if ($tail) { " Output: $tail" })"
        }
    } finally {
        Remove-Item -LiteralPath $outFile, $errFile -Force -ErrorAction SilentlyContinue
    }
    Write-HvmLog 'Pre-launch script finished.' 'Green'
}

function Get-HvmHostGpus([string]$GpuFilter) {
    $gpus = Get-CimInstance Win32_PnPSignedDriver -Filter "DeviceClass='DISPLAY'" | Where-Object {
        $_.DeviceName -notmatch 'Microsoft|Hyper-V|Remote|Basic Display'
    }
    # a plain, case-insensitive "contains": characters such as [ ] * ? in the text are not wildcards
    if ($GpuFilter) { $gpus = $gpus | Where-Object { "$($_.DeviceName)".IndexOf($GpuFilter, [StringComparison]::OrdinalIgnoreCase) -ge 0 } }
    if (-not $gpus) { throw "No matching GPU found on the host (GPU filter '$GpuFilter')." }
    @($gpus)
}

# The driver store folder each GPU is ACTUALLY using right now (never a leftover older package)
function Get-HvmDriverStoreDirs($Gpus) {
    $controllers = Get-CimInstance Win32_VideoController
    $dirs = foreach ($g in $Gpus) {
        $dir = $null
        $vc = $controllers | Where-Object { $_.PNPDeviceID -eq $g.DeviceID } | Select-Object -First 1
        foreach ($path in ("$($vc.InstalledDisplayDrivers)" -split ',')) {
            if ($path -match '^(.:\\windows\\system32\\driverstore\\filerepository\\[^\\]+)\\') { $dir = $Matches[1]; break }
        }
        if (-not $dir -and $g.InfName) {
            $active = (Get-ItemProperty "HKLM:\SYSTEM\DriverDatabase\DriverInfFiles\$($g.InfName)" -ErrorAction SilentlyContinue).Active
            if ($active) { $dir = "$env:windir\System32\DriverStore\FileRepository\$active" }
        }
        if (-not $dir -or -not (Test-Path -LiteralPath $dir)) {
            throw "Could not find the active driver folder for $($g.DeviceName)."
        }
        Write-HvmLog "  GPU: $($g.DeviceName)  (driver $($g.DriverVersion))" 'Gray'
        Write-HvmLog "       using $(Split-Path $dir -Leaf)" 'Gray'
        $dir
    }
    @($dirs | Sort-Object -Unique)
}

# Loose files outside the driver store (e.g. System32\nvapi64.dll). The slow scan result is cached in the
# GpuCache section of config.json until the GPU driver changes.
function Get-HvmLooseDriverFiles($Gpus, [string]$ConfigFile) {
    $cacheKey = 'v2;' + (($Gpus | Sort-Object DeviceID | ForEach-Object { "$($_.DeviceID)|$($_.DriverVersion)|$($_.InfName)" }) -join ';')
    $files = $null
    $cache = if ($ConfigFile) { (Read-HvmConfigFile $ConfigFile).GpuCache }
    if ($cache -and $cache.Key -eq $cacheKey -and $null -ne $cache.Files) {
        $files = @($cache.Files)
        if ($files | Where-Object { -not (Test-Path -LiteralPath $_) } | Select-Object -First 1) { $files = $null }
    }
    if ($null -ne $files) {
        Write-HvmLog "Using cached file list ($($files.Count) extra files)." 'Green'
        return $files
    }

    Write-HvmLog 'Driver changed or first run: scanning driver files (this can take a minute)...'
    $ids = @($Gpus.DeviceID)
    $files = Get-CimInstance Win32_PnPSignedDriverCIMDataFile |
        Where-Object { $ids -contains $_.Antecedent.DeviceID } | ForEach-Object { $_.Dependent.Name }
    $files = @($files | Where-Object { $_ -and $_ -notmatch '\\driverstore\\' } | Sort-Object -Unique)
    if ($ConfigFile) {
        try {
            $entry = [ordered]@{ Key = $cacheKey; Created = (Get-Date).ToString('s'); Files = $files }
            Update-HvmConfigFile $ConfigFile { param($data) $data.GpuCache = $entry }.GetNewClosure()
            Write-HvmLog "Saved the file list to $ConfigFile" 'Gray'
        } catch { Write-HvmLog "Could not save the file list: $($_.Exception.Message)" 'Yellow' }
    }
    return $files
}
# Finds (and if needed gives a drive letter to) the partition that contains Windows
function Find-HvmWindowsDrive($Disk, [string]$Vhd) {
    foreach ($p in Get-Partition -DiskNumber $Disk.Number | Where-Object { $_.Type -in 'Basic', 'IFS' }) {
        if ("$($p.DriveLetter)" -notmatch '^[A-Za-z]$') {
            $p | Add-PartitionAccessPath -AssignDriveLetter
            $p = Get-Partition -DiskNumber $Disk.Number -PartitionNumber $p.PartitionNumber
        }
        if ("$($p.DriveLetter)" -match '^[A-Za-z]$' -and (Test-Path "$($p.DriveLetter):\Windows\System32\config\SYSTEM")) {
            return "$($p.DriveLetter)"
        }
    }
    throw "Could not find a Windows installation inside $Vhd."
}

function Copy-HvmDrivers([string]$Drive, $StoreDirs, $Files, [bool]$CleanOld) {
    $hostStore = "${Drive}:\Windows\System32\HostDriverStore\FileRepository"
    if ($CleanOld -and (Test-Path $hostStore)) {
        Write-HvmLog 'Removing previously copied drivers...'
        Remove-Item $hostStore -Recurse -Force
    }
    New-Item -ItemType Directory -Path $hostStore -Force | Out-Null

    foreach ($srcDir in $StoreDirs) {
        $leaf = Split-Path $srcDir -Leaf
        Write-HvmLog "  [driver store] $leaf" 'Gray'
        robocopy $srcDir "$hostStore\$leaf" /E /R:1 /W:1 /NJH /NJS /NFL /NDL /NP | Out-Null
        if ($LASTEXITCODE -ge 8) { throw "Copy failed for $srcDir (robocopy code $LASTEXITCODE)" }
    }

    $count = 0
    foreach ($f in $Files) {
        if (Test-Path -LiteralPath $f) {
            $dest = $f -replace '^.:', "${Drive}:"
            New-Item -ItemType Directory -Path (Split-Path $dest) -Force | Out-Null
            Copy-Item -LiteralPath $f -Destination $dest -Force
            $count++
        }
    }
    Write-HvmLog "Copied $(@($StoreDirs).Count) driver package(s) and $count other file(s)." 'Green'
}

# Remote Desktop settings written into the offline VM registry
function Set-HvmGuestSettings([string]$Drive, $Config) {
    $rdp = $Config.ConnectMode -eq 'rdp'
    Write-HvmLog "Applying Remote Desktop settings (60 fps: $($Config.Rdp60Fps), high audio: $($Config.RdpHighAudio), blank password: $($Config.AllowBlankPasswordRdp))..."

    if (-not (Invoke-HvmReg load 'HKLM\GPUP_SYS' "${Drive}:\Windows\System32\config\SYSTEM")) {
        throw "Could not open the VM's registry (SYSTEM hive)."
    }
    try {
        $ErrorActionPreference = 'Continue'
        $controlSets = & reg.exe query 'HKLM\GPUP_SYS' 2>$null | Where-Object { $_ -match '\\ControlSet\d{3}$' }
        $ErrorActionPreference = 'Stop'
        foreach ($cs in $controlSets) {
            if ($rdp) {
                if (-not (Invoke-HvmReg add "$cs\Control\Terminal Server" /v fDenyTSConnections /t REG_DWORD /d 0 /f)) {
                    throw 'Could not enable Remote Desktop in the VM.'
                }
                $fwKey = "$cs\Services\SharedAccess\Parameters\FirewallPolicy\FirewallRules"
                foreach ($rule in 'RemoteDesktop-UserMode-In-TCP', 'RemoteDesktop-UserMode-In-UDP') {
                    $ErrorActionPreference = 'Continue'
                    $line = & reg.exe query $fwKey /v $rule 2>$null | Where-Object { $_ -match 'REG_SZ' } | Select-Object -First 1
                    $ErrorActionPreference = 'Stop'
                    if ($line -match 'REG_SZ\s+(.+)$') {
                        $val = $Matches[1].Trim()
                        if ($val -match 'Active=FALSE') {
                            Invoke-HvmReg add $fwKey /v $rule /t REG_SZ /d ($val -replace 'Active=FALSE', 'Active=TRUE') /f | Out-Null
                        }
                    }
                }
            }
            $blank = if ($Config.AllowBlankPasswordRdp) { 0 } else { 1 }
            if (-not (Invoke-HvmReg add "$cs\Control\Lsa" /v LimitBlankPasswordUse /t REG_DWORD /d $blank /f)) {
                throw 'Could not change the blank password rule in the VM.'
            }
            $key = "$cs\Control\Terminal Server\WinStations"
            if ($Config.Rdp60Fps) {
                if (-not (Invoke-HvmReg add $key /v DWMFRAMEINTERVAL /t REG_DWORD /d 15 /f)) { throw "Could not set the frame rate in $key" }
            } else {
                Invoke-HvmReg delete $key /v DWMFRAMEINTERVAL /f | Out-Null
            }
        }
    }
    finally {
        [gc]::Collect()
        if (-not (Invoke-HvmReg unload 'HKLM\GPUP_SYS')) { Write-HvmLog "Warning: could not unload the VM's SYSTEM hive." 'Yellow' }
    }

    if (-not (Invoke-HvmReg load 'HKLM\GPUP_SW' "${Drive}:\Windows\System32\config\SOFTWARE")) {
        throw "Could not open the VM's registry (SOFTWARE hive)."
    }
    try {
        $key = 'HKLM\GPUP_SW\Policies\Microsoft\Windows NT\Terminal Services'
        if ($Config.RdpHighAudio) {
            if (-not (Invoke-HvmReg add $key /v AllowedAudioQualityMode /t REG_DWORD /d 2 /f)) { throw 'Could not set the audio quality.' }
        } else {
            Invoke-HvmReg delete $key /v AllowedAudioQualityMode /f | Out-Null
        }
    }
    finally {
        [gc]::Collect()
        if (-not (Invoke-HvmReg unload 'HKLM\GPUP_SW')) { Write-HvmLog "Warning: could not unload the VM's SOFTWARE hive." 'Yellow' }
    }
    Write-HvmLog 'Remote Desktop settings applied.' 'Green'
}

# Leftovers of an interrupted start (the app was quit or killed while the disk was mounted): the virtual disk still
# attached to this PC and the VM's registry hives still loaded. Both would make the next start fail.
function Clear-HvmStaleState([string]$Vhd) {
    foreach ($hive in 'GPUP_SYS', 'GPUP_SW') {
        if (Invoke-HvmReg query "HKLM\$hive") {
            Write-HvmLog "Unloading the registry hive $hive left over from an interrupted start..." 'Yellow'
            [gc]::Collect()
            if (-not (Invoke-HvmReg unload "HKLM\$hive")) { Write-HvmLog "Warning: could not unload $hive." 'Yellow' }
        }
    }
    if ((Get-VHD -Path $Vhd -ErrorAction SilentlyContinue).Attached) {
        Write-HvmLog "Unmounting $Vhd, left mounted by an interrupted start..." 'Yellow'
        Dismount-VHD -Path $Vhd
    }
}

# Mounts the VM disk, copies GPU drivers and applies guest settings, always unmounts
function Install-HvmGuestDrivers([string]$VMName, $Config, $StoreDirs, $Files) {
    $vhd = (Get-VMHardDiskDrive -VMName $VMName | Where-Object Path | Select-Object -First 1).Path
    if (-not $vhd) { throw "VM '$VMName' has no virtual hard disk attached." }
    Clear-HvmStaleState $vhd
    Write-HvmLog "Mounting $vhd"
    $disk = Mount-VHD -Path $vhd -Passthru | Get-Disk
    try {
        if ($disk.IsOffline)  { $disk | Set-Disk -IsOffline  $false }
        if ($disk.IsReadOnly) { $disk | Set-Disk -IsReadOnly $false }
        $drv = Find-HvmWindowsDrive $disk $vhd
        Write-HvmLog "VM Windows partition mounted as ${drv}:"
        if ($Config.EnableGpu) { Copy-HvmDrivers $drv $StoreDirs $Files $Config.CleanOldDrivers }
        Set-HvmGuestSettings $drv $Config
    }
    finally {
        Write-HvmLog 'Unmounting virtual disk...'
        Dismount-VHD -Path $vhd
    }
}

# Everything that has to happen while the VM is off
function Initialize-HvmVmForGpu([string]$VMName, $Config) {
    if ($Config.AllowBlankPasswordRdp) { Assert-HvmBlankPasswordSafe $VMName }
    if ($Config.EnableGpu) {
        if ($Config.SetupGpuAdapter) { Initialize-HvmGpuAdapter $VMName }
        $gpus = Get-HvmHostGpus $Config.GpuFilter
        $storeDirs = Get-HvmDriverStoreDirs $gpus
        $files = Get-HvmLooseDriverFiles $gpus $Config.ConfigFile
    } else {
        Write-HvmLog "GPU pass-through is off for '$VMName'." 'Gray'
        if ($Config.SetupGpuAdapter) { Remove-HvmGpuAdapter $VMName }
        $storeDirs = @(); $files = @()
    }
    # the disk is still mounted when GPU is off: the Remote Desktop settings are applied inside the VM either way
    Install-HvmGuestDrivers $VMName $Config $storeDirs $files
}

# Signs an .rdp file with a self-signed certificate this PC trusts so Remote Desktop skips
# its security prompt. Returns $true if the file is signed.
function Add-HvmRdpSignature([string]$Path) {
    $subject = $script:HvmSigningSubject
    $cert = Get-ChildItem Cert:\LocalMachine\My |
        Where-Object { $_.Subject -eq $subject -and $_.HasPrivateKey -and $_.NotAfter -gt (Get-Date).AddDays(7) } |
        Sort-Object NotAfter -Descending | Select-Object -First 1
    if (-not $cert) {
        Write-HvmLog 'Creating a local certificate to sign the Remote Desktop file (one time only)...' 'Gray'
        $cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject $subject `
            -CertStoreLocation Cert:\LocalMachine\My -KeyExportPolicy NonExportable `
            -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -NotAfter (Get-Date).AddYears(10)
    }
    foreach ($storeName in 'Root', 'TrustedPublisher') { Add-HvmCertToStore $storeName $cert }

    $polKey = $script:HvmRdpPolicyKey
    if (-not (Test-Path $polKey)) { New-Item -Path $polKey -Force | Out-Null }
    $current = "$((Get-ItemProperty -Path $polKey -ErrorAction SilentlyContinue).TrustedCertThumbprints)"
    $list = @($current -split '[,;\s]+' | Where-Object { $_ })
    if ($list -notcontains $cert.Thumbprint) {
        New-ItemProperty -Path $polKey -Name TrustedCertThumbprints -PropertyType String -Force `
            -Value ((@($list) + $cert.Thumbprint) -join ',') | Out-Null
    }

    $sha256 = [BitConverter]::ToString(
        [Security.Cryptography.SHA256]::Create().ComputeHash($cert.RawData)) -replace '-', ''
    $ErrorActionPreference = 'Continue'
    foreach ($variant in @(@('/sha256', $sha256), @('/sha256', $cert.Thumbprint), @('/sha1', $cert.Thumbprint))) {
        & rdpsign.exe $variant[0] $variant[1] $Path 2>&1 | Out-Null
        if ((Get-Content -LiteralPath $Path -Raw) -match 'signature:s:') { return $true }
    }
    return $false
}

# The subject of the local certificate that signs the .rdp files, and the policy value that lists trusted signers
$script:HvmSigningSubject = 'CN=GPU-P Launcher (local RDP signing)'
$script:HvmRdpPolicyKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services'

# Undoes the machine-wide trust that Add-HvmRdpSignature set up: removes the signing certificate from the Personal,
# Root and Trusted Publisher stores and from the trusted-signers policy. Returns how many certificates were removed.
# (The now unused key container of the certificate stays behind; without the certificate it grants nothing.)
function Remove-HvmSigningCert {
    $certs = @(Get-ChildItem Cert:\LocalMachine\My | Where-Object { $_.Subject -eq $script:HvmSigningSubject })
    $thumbprints = @($certs | ForEach-Object { $_.Thumbprint })
    foreach ($cert in $certs) {
        foreach ($storeName in 'My', 'Root', 'TrustedPublisher') { Remove-HvmCertFromStore $storeName $cert.Thumbprint }
    }
    $current = "$((Get-ItemProperty -Path $script:HvmRdpPolicyKey -ErrorAction SilentlyContinue).TrustedCertThumbprints)"
    $list = @($current -split '[,;\s]+' | Where-Object { $_ -and $_ -notin $thumbprints })
    if ($thumbprints.Count -and $current) {
        if ($list.Count) { Set-ItemProperty -Path $script:HvmRdpPolicyKey -Name TrustedCertThumbprints -Value ($list -join ',') }
        else { Remove-ItemProperty -Path $script:HvmRdpPolicyKey -Name TrustedCertThumbprints -ErrorAction SilentlyContinue }
    }
    $certs.Count
}

# $true when only administrators (and the system) can change a file or folder: nobody else may write to it, delete
# it or change its permissions, and it is owned by an administrator. A program running as a normal user could
# otherwise change something this app then runs with administrator rights. The folder around a file is checked too.
function Test-HvmPathProtected([string]$Path) {
    $trusted = @('S-1-5-18', 'S-1-5-32-544', 'S-1-3-0', 'S-1-5-80-956008885-3418522649-1831038044-1853292631-2271478464')
    # write data, append data, extended attributes, delete child, write attributes, delete, change permissions, take ownership
    $writeRights = 2 -bor 4 -bor 16 -bor 64 -bor 256 -bor 65536 -bor 262144 -bor 524288
    $targets = if (Test-Path -LiteralPath $Path -PathType Container) { @($Path) } else { @($Path, (Split-Path -Parent $Path)) }
    foreach ($target in $targets) {
        try { $acl = Get-HvmAcl $target } catch { return $false }
        if ($acl.Owner -notin $trusted) { return $false }
        foreach ($rule in $acl.Rules) {
            if ($rule.Allow -and $rule.Sid -notin $trusted -and ($rule.Rights -band $writeRights)) { return $false }
        }
    }
    $true
}

# Where this copy of the app runs from, and whether that is protected: for the Settings page
function Get-HvmInstallStatus([string]$Root = $PSScriptRoot, [string]$ConfigFile = '') {
    if (-not $ConfigFile) { $ConfigFile = Get-HvmConfigPath }
    [pscustomobject]@{
        Root          = $Root
        ConfigFile    = $ConfigFile
        ScriptsSafe   = (Test-HvmPathProtected $Root)
        ConfigSafe    = (Test-HvmPathProtected $ConfigFile)
    }
}

# The version of this copy, for the Settings page: the VERSION file in the folder above src (a release is built from the
# tag that matches it). A git checkout may hold changes made after that version, so it says it is a development copy.
function Get-HvmAppVersion([string]$Root) {
    if (-not $Root) { $Root = Split-Path -Parent $PSScriptRoot }
    $file = Join-Path $Root 'VERSION'
    $version = if (Test-Path -LiteralPath $file -PathType Leaf) { "$(Get-Content -LiteralPath $file -Raw)".Trim() } else { '' }
    if ($version -notmatch '^\d+\.\d+\.\d+(-[0-9A-Za-z.]+)?$') { $version = 'unknown' }
    if (Test-Path -LiteralPath (Join-Path $Root '.git')) { "$version (development copy)" } else { $version }
}

# ---------- run at startup ----------
# "Run at startup" is a Task Scheduler task, not a value in config.json: it starts the app when the user signs in, with
# administrator rights and so without a UAC prompt (a Startup folder shortcut or a Run registry value cannot do that).
$script:HvmStartupTaskName = 'Hyper Launchpad'

# What the startup task runs: the launcher exe next to the src folder, or Windows PowerShell with the script when the
# exe is missing or a settings file other than the default one is used (the launcher cannot pass that on)
function Get-HvmStartupCommand([string]$Root = $PSScriptRoot, [string]$ConfigFile = '') {
    $appDir = Split-Path -Parent $Root
    $exe = Join-Path $appDir 'Hyper Launchpad.exe'
    if (-not $ConfigFile -and (Test-Path -LiteralPath $exe -PathType Leaf)) {
        return [pscustomobject]@{ Execute = $exe; Arguments = ''; WorkingDirectory = $appDir }
    }
    $arguments = "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File `"$(Join-Path $Root 'HyperLaunchpad.ps1')`""
    if ($ConfigFile) { $arguments += " -ConfigFile `"$ConfigFile`"" }
    [pscustomobject]@{ Execute = 'powershell.exe'; Arguments = $arguments; WorkingDirectory = $appDir }
}

# $true when the startup task exists
function Test-HvmStartupTask { [bool](Get-HvmScheduledTask $script:HvmStartupTaskName) }

# Turns "Run at startup" on (makes or replaces the task, for $User or the current user, pointing at this copy) or off
function Set-HvmStartupTask([bool]$Enabled, [string]$Root = $PSScriptRoot, [string]$ConfigFile = '', [string]$User = '') {
    if (-not $Enabled) { Unregister-HvmScheduledTask $script:HvmStartupTaskName; return }
    if (-not $User) { $User = Get-HvmCurrentUserName }
    Register-HvmLogonTask $script:HvmStartupTaskName (Get-HvmStartupCommand $Root $ConfigFile) $User
}

# Waits until one of the VM's IPv4 addresses answers on a TCP port and returns that address. Progress goes to the
# log every ~10 seconds, and a timeout says whether the VM never reported an address or nothing answered on the port.
function Wait-HvmPort([string]$VMName, [int]$Port, [int]$WaitSeconds, [string]$What) {
    $started = Get-Date
    $deadline = $started.AddSeconds($WaitSeconds)
    $seenIp = $null; $lastNote = $started
    Write-HvmLog "Waiting for '$VMName' to boot and accept $What..."
    while ((Get-Date) -lt $deadline) {
        $ips = (Get-VMNetworkAdapter -VMName $VMName).IPAddresses |
            Where-Object { $_ -match '^\d{1,3}(\.\d{1,3}){3}$' -and $_ -notmatch '^169\.254\.' }
        foreach ($candidate in $ips) {
            $seenIp = $candidate
            if (Test-HvmTcpPort $candidate $Port) { return $candidate }
        }
        if (((Get-Date) - $lastNote).TotalSeconds -ge 10) {
            $lastNote = Get-Date
            $elapsed = [int]((Get-Date) - $started).TotalSeconds
            Write-HvmLog $(if ($seenIp) { "Still waiting for $What on $seenIp port $Port (${elapsed}s)..." } else { "Still waiting for '$VMName' to report an IP address (${elapsed}s)..." }) 'Yellow'
        }
        Start-Sleep -Seconds 2
    }
    $why = if ($seenIp) {
        "The VM has the address $seenIp but nothing answered on port $Port. Check that the $What server is running in the VM and that its firewall allows it."
    } else {
        'The VM never reported an IP address. Check that it has a network adapter connected to a switch and that the guest integration services are running, or use console mode.'
    }
    throw "'$VMName' did not accept a $What connection within $WaitSeconds seconds. $why"
}

function Wait-HvmRdp([string]$VMName, [int]$WaitSeconds) { Wait-HvmPort $VMName 3389 $WaitSeconds 'Remote Desktop' }
function Wait-HvmSsh([string]$VMName, [int]$Port, [int]$WaitSeconds) { Wait-HvmPort $VMName $Port $WaitSeconds 'SSH' }

# Arguments for ssh.exe. The key path is quoted for a command line, unless -Raw asks for the plain values.
function Get-HvmSshArgs([string]$Address, [string]$User, [int]$Port, [string]$KeyFile, [bool]$ForwardAgent = $false, [switch]$Raw) {
    $a = @()
    if ($Port -gt 0 -and $Port -ne 22) { $a += '-p', "$Port" }
    if ($KeyFile) { $a += '-i', $(if ($Raw) { $KeyFile } else { "`"$KeyFile`"" }) }
    if ($ForwardAgent) {
        $a += '-A'                                         # forward the ssh-agent, not the key file itself
        if ($KeyFile) { $a += '-o', 'AddKeysToAgent=yes' }  # so the -i key is actually in the agent that gets forwarded
    }
    $a += '--'                  # everything after this is the target, never an ssh option
    $a += if ($User) { "$User@$Address" } else { $Address }
    $a
}

# The problem with an SSH host, user, key path or port, as text, or $null when they are fine. The edit dialogs and
# Connect-HvmSsh use the same rules, because the values end up in a shell or a terminal's own command parser: only
# plain characters are accepted. An empty user, key or port is fine (optional); -SkipAddress is for the VM dialog,
# which has no address of its own. $PortText is the port as typed.
function Get-HvmSshInputProblem([string]$Address, [string]$User, [string]$KeyFile, [string]$PortText = '', [switch]$SkipAddress) {
    if (-not $SkipAddress -and $Address -notmatch $script:HvmHostPattern) { return "'$Address' is not a valid host name or IP address for SSH." }
    if ($User -and $User -notmatch '^[A-Za-z0-9._\\-]+$') { return "The SSH user name '$User' can only contain letters, digits, dots, dashes, underscores and backslashes." }
    if ($KeyFile -match '[%";\r\n]') { return 'The SSH key file path cannot contain %, " or ; characters.' }
    if ($PortText -and ($PortText -notmatch '^\d{1,5}$' -or [int]$PortText -lt 1 -or [int]$PortText -gt 65535)) { return 'The SSH port must be a number from 1 to 65535.' }
    $null
}

# ---------- terminals for the SSH button ----------

# The terminals the app knows how to start ssh in. Id is what the SshTerminal setting stores; Paths are extra places
# to look (environment variables are expanded) besides PATH and the Windows "App Paths" registry entries.
function Get-HvmTerminalCatalog {
    @(
        [pscustomobject]@{ Id = 'wt';         Name = 'Windows Terminal';   Exe = 'wt.exe';          Paths = @() }
        [pscustomobject]@{ Id = 'cmd';        Name = 'Command Prompt';     Exe = 'cmd.exe';         Paths = @() }
        [pscustomobject]@{ Id = 'powershell'; Name = 'Windows PowerShell'; Exe = 'powershell.exe';  Paths = @() }
        [pscustomobject]@{ Id = 'pwsh';       Name = 'PowerShell 7';       Exe = 'pwsh.exe';        Paths = @('%ProgramFiles%\PowerShell\7\pwsh.exe') }
        [pscustomobject]@{ Id = 'wezterm';    Name = 'WezTerm';            Exe = 'wezterm-gui.exe'; Paths = @('%ProgramFiles%\WezTerm\wezterm-gui.exe', '%LOCALAPPDATA%\Programs\WezTerm\wezterm-gui.exe') }
        [pscustomobject]@{ Id = 'alacritty';  Name = 'Alacritty';          Exe = 'alacritty.exe';   Paths = @('%ProgramFiles%\Alacritty\alacritty.exe', '%LOCALAPPDATA%\Programs\Alacritty\alacritty.exe') }
        [pscustomobject]@{ Id = 'conemu';     Name = 'ConEmu';             Exe = 'ConEmu64.exe';    Paths = @('%ProgramFiles%\ConEmu\ConEmu64.exe', '%ProgramFiles(x86)%\ConEmu\ConEmu64.exe') }
    )
}

# Full path of a catalog terminal, or $null when it is not installed
function Find-HvmTerminal($Entry) {
    $found = Get-Command $Entry.Exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { return $found.Source }
    foreach ($candidate in $Entry.Paths) {
        $full = [Environment]::ExpandEnvironmentVariables($candidate)
        if (Test-Path -LiteralPath $full) { return $full }
    }
    $registered = Get-HvmAppPath $Entry.Exe
    if ($registered -and (Test-Path -LiteralPath $registered)) { return $registered }
    $null
}

# The catalog terminals that are installed on this computer (scanned on every call, so a new install shows up at once)
function Get-HvmTerminals {
    @(Get-HvmTerminalCatalog | ForEach-Object {
        $path = Find-HvmTerminal $_
        if ($path) { [pscustomobject]@{ Id = $_.Id; Name = $_.Name; Path = $path } }
    })
}

# The terminal for a setting value: 'auto' = Windows Terminal when installed, else the Command Prompt. A terminal that
# is not installed (any more) falls back to the Command Prompt.
function Resolve-HvmTerminal([string]$Id) {
    $installed = @(Get-HvmTerminals)
    $wanted = if (-not $Id -or $Id -eq 'auto') { 'wt' } else { $Id }
    $hit = $installed | Where-Object { $_.Id -eq $wanted } | Select-Object -First 1
    if ($hit) { return $hit }
    if ($Id -and $Id -ne 'auto') { Write-HvmLog "The terminal '$Id' was not found, using the Command Prompt." 'Yellow' }
    $cmd = $installed | Where-Object { $_.Id -eq 'cmd' } | Select-Object -First 1
    if ($cmd) { $cmd } else { [pscustomobject]@{ Id = 'cmd'; Name = 'Command Prompt'; Path = 'cmd.exe' } }
}

# What to start for a terminal: its program and the argument line that runs ssh in a window that stays open.
# Each terminal has its own way to take a command, and its own quoting.
function Get-HvmTerminalLaunch($Terminal, [string]$Address, [string]$User, [int]$Port, [string]$KeyFile, [bool]$ForwardAgent) {
    $line = 'ssh.exe ' + ((Get-HvmSshArgs $Address $User $Port $KeyFile $ForwardAgent) -join ' ')
    $title = "SSH $Address"
    $arguments = switch ($Terminal.Id) {
        'wt'        { "new-tab --title `"$title`" -- $line" }
        { $_ -in 'powershell', 'pwsh' } {
            # an encoded command avoids every quoting problem; the arguments are single-quoted inside it
            $quoted = Get-HvmSshArgs $Address $User $Port $KeyFile $ForwardAgent -Raw | ForEach-Object { "'" + ($_ -replace "'", "''") + "'" }
            $script = '& ssh.exe ' + ($quoted -join ' ')
            "-NoLogo -NoExit -EncodedCommand $([Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($script)))"
        }
        'wezterm'   { "start -- $line" }
        'alacritty' { "--title `"$title`" --hold -e $line" }
        'conemu'    { "-run $line" }
        default     { "/k $line" }     # cmd: /k keeps the window open after ssh exits
    }
    [pscustomobject]@{ FilePath = $Terminal.Path; ArgumentList = $arguments }
}

# Opens ssh.exe in the chosen terminal ($Terminal = the SshTerminal setting). The terminal inherits this program's
# administrator rights: Windows does not hand windows of elevated programs to the default terminal, so the app starts
# the chosen one itself. The values may end up in a shell or in a terminal's own parser, so only plain characters
# are accepted in them.
function Connect-HvmSsh([string]$Address, [string]$User, [int]$Port, [string]$KeyFile, [bool]$ForwardAgent = $false, [string]$Terminal = 'auto') {
    $ssh = Get-Command ssh.exe -ErrorAction SilentlyContinue
    if (-not $ssh) { throw 'ssh.exe was not found. Install the "OpenSSH Client" optional feature of Windows (Settings > System > Optional features).' }
    $problem = Get-HvmSshInputProblem $Address $User $KeyFile
    if ($problem) { throw $problem }
    Write-HvmLog "Opening SSH to $Address..."
    $launch = Get-HvmTerminalLaunch (Resolve-HvmTerminal $Terminal) $Address $User $Port $KeyFile $ForwardAgent
    Start-Process $launch.FilePath -ArgumentList $launch.ArgumentList
}

# ---------- Parsec ----------

# Where Parsec may be installed: the per-computer and the per-user installer folders (looked up like a terminal, see Find-HvmTerminal)
function Get-HvmParsecEntry {
    [pscustomobject]@{ Id = 'parsec'; Name = 'Parsec'; Exe = 'parsecd.exe'; Paths = @('%ProgramFiles%\Parsec\parsecd.exe', '%APPDATA%\Parsec\parsecd.exe', '%LOCALAPPDATA%\Parsec\parsecd.exe') }
}

# The problem with a Parsec peer ID, or $null. Empty is fine (Parsec then only opens, with its list of computers).
# A peer ID is letters and digits; it goes on the command line of parsecd.exe, so nothing else is accepted.
function Get-HvmParsecPeerIdProblem([string]$PeerId) {
    if (-not $PeerId) { return $null }
    if ($PeerId -cnotmatch '^[A-Za-z0-9]{1,64}$') { return 'The Parsec peer ID must be letters and digits only (up to 64).' }
    $null
}

# What to start for Parsec: parsecd.exe with peer_id=<id> to connect to that host at once, or without arguments to
# only open Parsec
function Get-HvmParsecLaunch([string]$Path, [string]$PeerId) {
    [pscustomobject]@{ FilePath = $Path; ArgumentList = @(if ($PeerId) { "peer_id=$PeerId" }) }
}

# Opens Parsec and connects to the host with this peer ID (the Parsec host running in the VM or on the remote
# computer). Without a peer ID Parsec only opens, showing the computers of the signed-in Parsec account.
function Connect-HvmParsec([string]$PeerId) {
    $problem = Get-HvmParsecPeerIdProblem $PeerId
    if ($problem) { throw $problem }
    $path = Find-HvmTerminal (Get-HvmParsecEntry)
    if (-not $path) { throw 'Parsec was not found. Install it from https://parsec.app and try again.' }
    $launch = Get-HvmParsecLaunch $path $PeerId
    if ($PeerId) {
        Write-HvmLog "Opening Parsec to peer $PeerId..."
        Start-Process $launch.FilePath -ArgumentList $launch.ArgumentList
    } else {
        Write-HvmLog 'Opening Parsec...'
        Start-Process $launch.FilePath
    }
}

# Puts the Remote Desktop options of one VM or connection (Options has Fullscreen, Multimon, Clipboard, Microphone,
# Printers, Smartcards, Webauthn and Drives) and the user to sign in as into a config table, for Get-HvmRdpLines
function Set-HvmRdpOptions($Config, [string]$User, $Options) {
    $Config.RdpUser = $User
    $Config.RdpFullscreen = [bool]$Options.Fullscreen; $Config.RdpMultimon = [bool]$Options.Multimon; $Config.RdpClipboard = [bool]$Options.Clipboard
    $Config.RdpMicrophone = [bool]$Options.Microphone; $Config.RdpPrinters = [bool]$Options.Printers
    $Config.RdpSmartcards = [bool]$Options.Smartcards; $Config.RdpWebauthn = [bool]$Options.Webauthn; $Config.RdpDrives = "$($Options.Drives)"
}

function Get-HvmRdpLines([string]$Ip, $Config) {
    $b = { param($v) if ($v) { 1 } else { 0 } }
    $lines = @(
        "full address:s:$Ip"
        "screen mode id:i:$(if ($Config.RdpFullscreen) { 2 } else { 1 })"
        "use multimon:i:$(& $b $Config.RdpMultimon)"
        'dynamic resolution:i:1'
        'smart sizing:i:1'
        'session bpp:i:32'
        "allow font smoothing:i:$(& $b $Config.RdpFontSmoothing)"
        'allow desktop composition:i:1'
        "redirectclipboard:i:$(& $b $Config.RdpClipboard)"
        "redirectprinters:i:$(& $b $Config.RdpPrinters)"
        "drivestoredirect:s:$($Config.RdpDrives)"
        'redirectcomports:i:0'
        "redirectsmartcards:i:$(& $b $Config.RdpSmartcards)"
        "redirectwebauthn:i:$(& $b $Config.RdpWebauthn)"
        'audiomode:i:0'
        'audioqualitymode:i:2'
        "audiocapturemode:i:$(& $b $Config.RdpMicrophone)"
        'connection type:i:6'
        'networkautodetect:i:0'
        'bandwidthautodetect:i:1'
        'compression:i:0'
        'displayconnectionbar:i:1'
        'autoreconnection enabled:i:1'
        'authentication level:i:0'
        'prompt for credentials:i:0'
    )
    if ($Config.RdpUser) { $lines += "username:s:$($Config.RdpUser)" }
    $lines
}

# A shallow copy of a config table, so a caller's config stays untouched when a run changes a value
function Copy-HvmConfig($Config) {
    $copy = [ordered]@{}
    foreach ($k in $Config.Keys) { $copy[$k] = $Config[$k] }
    $copy
}

# Attaches to a running VM exactly like the .bat files: Remote Desktop, SSH, console or nothing
function Connect-HvmVm([string]$VMName, $Config) {
    if ($Config.ConnectMode -eq 'console') {
        Start-Process vmconnect.exe -ArgumentList 'localhost', "`"$VMName`""
    }
    elseif ($Config.ConnectMode -eq 'ssh') {
        # the VM's own SSH user / port / key (Edit window) win over the global ones
        $vm = Get-HvmVmSettings $VMName $Config.ConfigFile
        $user = if ($vm.SshUser) { $vm.SshUser } else { $Config.SshUser }
        $port = if ($vm.SshPort -gt 0) { $vm.SshPort } else { $Config.SshPort }
        $key = if ($vm.SshKeyFile) { $vm.SshKeyFile } else { $Config.SshKeyFile }
        $forward = if ($null -ne $vm.SshForwardAgent) { [bool]$vm.SshForwardAgent } else { [bool]$Config.SshForwardAgent }
        $ip = Wait-HvmSsh $VMName $port $Config.RdpWaitSeconds
        Write-HvmLog "VM is reachable at $ip"
        Connect-HvmSsh $ip $user $port $key $forward $Config.SshTerminal
    }
    elseif ($Config.ConnectMode -eq 'rdp') {
        $ip = Wait-HvmRdp $VMName $Config.RdpWaitSeconds
        Write-HvmLog "VM is reachable at $ip"
        $rdpFile = Join-Path $env:TEMP "GPU-VM-$VMName.rdp"
        $vm = Get-HvmVmSettings $VMName $Config.ConfigFile          # the user, screen and sharing of this VM (Edit window)
        $rdp = Copy-HvmConfig $Config
        Set-HvmRdpOptions $rdp $vm.RdpUser $vm
        Get-HvmRdpLines $ip $rdp | Set-Content -LiteralPath $rdpFile -Encoding Unicode
        if ($Config.RdpSign) {
            try {
                if (Add-HvmRdpSignature $rdpFile) {
                    Write-HvmLog 'Remote Desktop file signed, no security prompt.' 'Gray'
                } else {
                    Write-HvmLog 'Warning: could not sign the Remote Desktop file, Windows will show its security prompt.' 'Yellow'
                }
            } catch {
                Write-HvmLog "Warning: signing failed ($($_.Exception.Message)), Windows will show its security prompt." 'Yellow'
            }
        }
        Write-HvmLog 'Opening Remote Desktop...'
        Start-Process mstsc.exe -ArgumentList "`"$rdpFile`""
    }
}

# "On": prepare GPU + boot if the VM is off, then attach. Already running = just attach; a paused or saved VM is
# resumed (its disk cannot be prepared while it holds memory state).
function Start-HvmVm([string]$VMName, $Config, [string]$ConnectMode) {
    if (-not $Config) { $Config = Get-HvmConfig }
    if ($ConnectMode) {                                        # one-off override of ConnectMode (the SSH button)
        $Config = Copy-HvmConfig $Config
        $Config.ConnectMode = $ConnectMode
    }
    $vm = Get-VM -Name $VMName -ErrorAction SilentlyContinue
    if (-not $vm) { throw "No VM named '$VMName' was found. Existing VMs: $((Get-VM).Name -join ', ')" }

    if ($vm.State -eq 'Running') {
        Write-HvmLog "VM '$VMName' is already running, attaching." 'Yellow'
    }
    elseif ($vm.State -eq 'Paused') {
        Write-HvmLog "Resuming the paused VM '$VMName'..."
        Resume-VM -Name $VMName
    }
    elseif ($vm.State -eq 'Saved') {
        Write-HvmLog "Resuming the saved VM '$VMName'..."
        Start-VM -Name $VMName
    }
    elseif ($vm.State -ne 'Off') {
        throw "VM '$VMName' is in state '$($vm.State)'. Wait until it is running or off and try again."
    }
    else {
        # per-VM settings (Vms section of config.json, written by the Edit window): GPU switch and pre-launch script
        $settings = Get-HvmVmSettings $VMName $Config.ConfigFile
        $Config = Copy-HvmConfig $Config                       # work on a copy: the caller's config stays untouched
        $Config.EnableGpu = [bool]($Config.EnableGpu -and $settings.Gpu)
        Invoke-HvmPreLaunchScript $VMName $settings.PreLaunchScript $Config.PreLaunchTimeoutSeconds $Config.RequireSecurePreLaunch
        Initialize-HvmVmForGpu $VMName $Config
        Write-HvmLog "Starting VM '$VMName'..."
        Start-VM -Name $VMName
        Write-HvmLog "VM '$VMName' started." 'Green'
    }
    Connect-HvmVm $VMName $Config
    Write-HvmLog "Done: $VMName" 'Green'
}

# "Off": graceful guest shutdown
function Stop-HvmVm([string]$VMName) {
    $vm = Get-VM -Name $VMName -ErrorAction SilentlyContinue
    if (-not $vm) { throw "No VM named '$VMName' was found." }
    if ($vm.State -eq 'Off') {
        Write-HvmLog "VM '$VMName' is already off." 'Yellow'
        return
    }
    Write-HvmLog "Shutting down '$VMName'..."
    Stop-VM -Name $VMName -Confirm:$false
    Write-HvmLog "VM '$VMName' is off." 'Green'
}
