# Hyper Launchpad GUI: a small window with two groups.
#   Hyper-V group: every VM with a live screen preview, Start/Connect, SSH, Stop and Edit.
#                  Start = run the VM's pre-launch script, prepare GPU acceleration (GPU-P adapter, host driver copy,
#                  Remote Desktop tweaks) if the VM is off, start it, then attach (Remote Desktop).
#                  SSH = the same start, then a terminal with ssh instead of Remote Desktop.
#                  Running = Connect only. Stop = graceful shutdown.
#   Custom group:  saved Remote Desktop or SSH connections (Connect, Remove, Edit) and a Create button.
#   Edit:          rename; per Hyper-V VM a pre-launch script and a GPU pass-through switch; per connection its details.
# System tray: the close button only hides the window. Click the tray icon (or start the app again) to bring it back;
# right-click the icon and choose Quit to exit.
# All settings, VMs, connections and the GPU driver cache are in config.json in the folder above src (created on first run).
param([string]$ConfigFile, [string]$Shot)

. (Join-Path $PSScriptRoot 'ui\Ui.MainWindow.ps1')

# Hyper-V and disk mounting need administrator rights: re-launch elevated if needed
if (-not $Shot) { Assert-UiAdmin $PSCommandPath $ConfigFile }

# Single instance: a second launch just asks the running one to show its window
if (-not $Shot) {
    $createdNew = $false
    $script:mutex = New-Object System.Threading.Mutex($true, 'Global\HyperLaunchpad-GUI', [ref]$createdNew)
    $showEvent = New-Object System.Threading.EventWaitHandle($false, 'AutoReset', 'Global\HyperLaunchpad-GUI-Show')
    if (-not $createdNew) { [void]$showEvent.Set(); exit }
    $showTimer = New-Object System.Windows.Forms.Timer
    $showTimer.Interval = 400
    $showTimer.Add_Tick({
        if ($showEvent.WaitOne(0) -and $script:UiForm) { Show-MainWindow }     # also brings it back from the tray
    })
    $showTimer.Start()
}

# Amber Charcoal
$theme = @{
    Name = 'Amber Charcoal'; Title = 'Hyper Launchpad'; Dark = $true
    Back = (Clr '#161411'); Surface = (Clr '#1f1c17'); Surface2 = (Clr '#2d2921'); Border = (Clr '#36312a'); Field = (Clr '#12100d')
    Text = (Clr '#f1ece2'); Muted = (Clr '#9a917f'); Accent = (Clr '#f5a524'); AccentFg = (Clr '#2a1c00')
    Run = (Clr '#a3e635'); Off = (Clr '#8d8574'); Warn = (Clr '#f5a524'); ThumbBack = (Clr '#0d0b09')
    Parsec = (Clr '#e5484d'); ParsecFg = (Clr '#ffffff')     # the red Parsec button
    RadiusCard = 10; RadiusBtn = 8; RadiusInput = 8; RadiusThumb = 8
    Font = 'Segoe UI Variable Text'; FontBold = 'Segoe UI Variable Display'
    HeaderCaps = $true     # small-caps section titles
    Outline = $false       # tonal (filled) secondary buttons
}

Start-MainWindow $theme $PSCommandPath $ConfigFile $Shot
if ($script:mutex) { $script:mutex.ReleaseMutex() }
