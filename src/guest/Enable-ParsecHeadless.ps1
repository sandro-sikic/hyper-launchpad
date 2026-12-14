#Requires -Version 5.1
<#
.SYNOPSIS
    Makes a VM ready for Parsec without anybody signing in: installs Parsec VDD, signs a user in by itself, and keeps
    the Parsec VDD app running.

.DESCRIPTION
    Run this INSIDE the VM (the guest), from an elevated PowerShell. It does what the Parsec VDD README advises for
    "Headless before user login" (https://github.com/nomi-san/parsec-vdd):

    1. Installs the dependency: the ParsecVDisplay app (to Program Files\ParsecVDisplay) and the Parsec Virtual Display
       driver, from the pinned release below. The download is checked against its SHA-256 before anything runs.
    2. Allows signing in with a password: turns off "For improved security, only allow Windows Hello sign-in", which
       stops Windows from signing a user in by itself.
    3. Turns on auto sign-in for the given account. The password is kept as the LSA secret Windows reads for this
       (like Sysinternals Autologon does), never as plain text in the registry.
    4. Registers a Task Scheduler task that starts the app in the tray when that user signs in, and starts it again
       within a minute whenever it is not running. The app's "Fallback display" and "Keep screen on" options are
       turned on for that user.
    5. Turns off the Microsoft Hyper-V Video display adapter inside Windows. The app's "Fallback display" only adds a
       virtual display when Windows has no monitor at all, and the Hyper-V monitor always counts as one. With it off,
       the Parsec virtual display is the only monitor, from sign-in on, so Parsec finds it ready. Remote Desktop and
       Hyper-V Enhanced Session do not use this adapter and keep working; only the basic Hyper-V console (VMConnect
       without Enhanced Session) stays black once Windows has started. Keep it with -KeepHyperVVideo.
    6. Saves the resolution of the virtual display (-Resolution, e.g. 2560x1440@60) and registers a second task that
       sets it at each sign-in, once the virtual display is there. A copy of this script next to the app does that.

    Undo it with -Remove (turns auto sign-in off, deletes the task, allows Windows Hello-only sign-in again and turns
    the Hyper-V Video adapter back on; the app and the driver stay installed).

    From the host you can also run it through PowerShell Direct, without opening the VM:
        Invoke-Command -VMName <vm> -Credential (Get-Credential) -FilePath .\src\guest\Enable-ParsecHeadless.ps1 `
            -ArgumentList (Get-Credential)

.PARAMETER Credential
    The account to sign in automatically, with its password. The user name can be "user", ".\user", "DOMAIN\user", or
    the e-mail of a Microsoft account. Asked for when not given (the current user is suggested).

.PARAMETER InstallDir
    Where the app goes. Default: %ProgramFiles%\ParsecVDisplay (only administrators can change it there, and the task
    runs the app with the user's highest rights).

.PARAMETER TaskName
    The name of the Task Scheduler task. Default: "Parsec VDD (headless)".

.PARAMETER Remove
    Undo the sign-in changes and delete the task.

.PARAMETER SkipInstall
    Do not install or update the app and the driver (they must already be in -InstallDir).

.PARAMETER SkipCredentialCheck
    Do not check the password with Windows before saving it (for an account Windows cannot check offline).

.PARAMETER KeepHyperVVideo
    Leave the Hyper-V Video adapter on (step 5 is skipped). The app then adds no virtual display by itself.

.PARAMETER Resolution
    The resolution and refresh rate of the virtual display, as WIDTHxHEIGHT@HZ (e.g. 1920x1080@60, 3840x2160@144); one
    of the display modes the Parsec VDD driver has built in. Without it, a resolution saved before is kept.

.PARAMETER ApplyResolution
    Only set the saved resolution on the virtual display, waiting for it to appear (what the resolution task runs).
#>
[CmdletBinding()]
param(
    [Parameter(Position = 0)][pscredential]$Credential,
    [string]$InstallDir,                 # the defaults are in Invoke-PhMain
    [string]$TaskName,
    [switch]$Remove,
    [switch]$SkipInstall,
    [switch]$SkipCredentialCheck,
    [switch]$KeepHyperVVideo,
    [string]$Resolution,
    [switch]$ApplyResolution
)

# The text of this script. A copy of it goes next to the app for the resolution task; this also works when the script
# was sent with Invoke-Command -FilePath, where there is no file to copy.
$script:PhSelf = "$($MyInvocation.MyCommand.ScriptBlock)"
$script:PhSettingsKey = 'HKLM:\SOFTWARE\HyperLaunchpad\ParsecVdd'               # the saved resolution
$script:PhMonitorId = 'PSCCDD0'                                                 # the monitor of a Parsec virtual display
$script:PhHyperVVideoId = 'VMBUS\{DA0A7802-E377-4AAC-8E77-0558EB1073F8}'     # the hardware id of Hyper-V synthetic video

$script:PhWinlogonKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
$script:PhPasswordLessKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\PasswordLess\Device'
$script:PhProfileListKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList'
$script:PhUsersRoot = 'Registry::HKEY_USERS'

# The pinned dependency: the portable release of the ParsecVDisplay app. The zip holds the app and the signed Parsec VDD
# driver setup. To update it, change all of these together (Sha256 is Get-FileHash of the downloaded zip).
function Get-PhDependency {
    [pscustomobject]@{
        Name        = 'ParsecVDisplay'
        Version     = '0.45.1'
        Url         = 'https://github.com/nomi-san/parsec-vdd/releases/download/v0.45.1/ParsecVDisplay-v0.45-portable.zip'
        FileName    = 'ParsecVDisplay-v0.45-portable.zip'
        Sha256      = '9792E4121D85ED3E4C40C2D8BA36EC8657E13227A8357D719D923E801238CCDD'
        AppExe      = 'ParsecVDisplay.exe'
        DriverSetup = 'parsec-vdd-0.45.0.0.exe'
        HardwareId  = 'Root\Parsec\VDA'
        SettingsKey = 'SOFTWARE\ParsecVDisplay'
    }
}

function Test-PhSha256([string]$Path, [string]$Expected) {
    if (-not $Expected -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -eq $Expected.Trim().ToUpperInvariant()
}

function Test-PhAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    (New-Object Security.Principal.WindowsPrincipal($id)).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

# The Windows calls PowerShell has no command for: the LSA secret that holds the auto sign-in password, and checking a
# password. Returned as an object so the tests can hand in a fake one.
function Get-PhNative {
    if (-not ('ParsecHeadless.Native' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
namespace ParsecHeadless {
    public class Native {
        [StructLayout(LayoutKind.Sequential)]
        struct LsaString { public ushort Length; public ushort MaximumLength; public IntPtr Buffer; }
        [StructLayout(LayoutKind.Sequential)]
        struct LsaAttributes { public int Length; public IntPtr RootDirectory; public IntPtr ObjectName; public uint Attributes; public IntPtr SecurityDescriptor; public IntPtr SecurityQualityOfService; }
        [DllImport("advapi32.dll")] static extern uint LsaOpenPolicy(IntPtr system, ref LsaAttributes attributes, uint access, out IntPtr policy);
        [DllImport("advapi32.dll")] static extern uint LsaStorePrivateData(IntPtr policy, ref LsaString key, IntPtr data);
        [DllImport("advapi32.dll")] static extern uint LsaClose(IntPtr policy);
        [DllImport("advapi32.dll")] static extern int LsaNtStatusToWinError(uint status);
        [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
        static extern bool LogonUser(string user, string domain, string password, int type, int provider, out IntPtr token);
        [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr handle);

        const uint PolicyCreateSecret = 0x20;
        const uint StatusObjectNameNotFound = 0xC0000034;

        static LsaString ToLsa(string s) {
            var r = new LsaString();
            r.Buffer = Marshal.StringToHGlobalUni(s);
            r.Length = (ushort)(s.Length * 2);
            r.MaximumLength = (ushort)(s.Length * 2 + 2);
            return r;
        }

        // Stores an LSA private secret; a null value deletes it.
        public void StoreSecret(string name, string value) {
            var attributes = new LsaAttributes();
            attributes.Length = Marshal.SizeOf(typeof(LsaAttributes));
            IntPtr policy;
            uint status = LsaOpenPolicy(IntPtr.Zero, ref attributes, PolicyCreateSecret, out policy);
            if (status != 0) throw new Win32Exception(LsaNtStatusToWinError(status));
            var key = ToLsa(name);
            var data = new LsaString();
            IntPtr dataPtr = IntPtr.Zero;
            try {
                if (value != null) {
                    data = ToLsa(value);
                    dataPtr = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(LsaString)));
                    Marshal.StructureToPtr(data, dataPtr, false);
                }
                status = LsaStorePrivateData(policy, ref key, dataPtr);
                if (status != 0 && !(value == null && status == StatusObjectNameNotFound))
                    throw new Win32Exception(LsaNtStatusToWinError(status));
            } finally {
                Marshal.FreeHGlobal(key.Buffer);
                if (data.Buffer != IntPtr.Zero) {
                    Marshal.Copy(new byte[data.MaximumLength], 0, data.Buffer, data.MaximumLength);
                    Marshal.FreeHGlobal(data.Buffer);
                }
                if (dataPtr != IntPtr.Zero) Marshal.FreeHGlobal(dataPtr);
                LsaClose(policy);
            }
        }

        // True when Windows accepts the password for an interactive sign-in.
        public bool ValidateLogon(string user, string domain, string password) {
            IntPtr token;
            if (!LogonUser(user, domain, password, 2, 0, out token)) return false;
            CloseHandle(token);
            return true;
        }
    }
}
'@
    }
    New-Object ParsecHeadless.Native
}

# "user", ".\user", "DOMAIN\user" or "someone@example.com" (a Microsoft account) -> the domain and user name Winlogon
# wants. A bare or ".\" name is an account of this computer.
function Split-PhUserName([string]$UserName, [string]$ComputerName = $env:COMPUTERNAME) {
    $name = "$UserName".Trim()
    if (-not $name) { throw 'A user name is needed.' }
    if ($name.Contains('\')) {
        $domain, $user = $name.Split([char]'\', 2)
        if (-not $domain -or -not $user -or $user.Contains('\')) { throw "'$UserName' is not a valid user name. Use user, DOMAIN\user or an e-mail address." }
        if ($domain -eq '.') { $domain = $ComputerName }
    } elseif ($name.Contains('@')) {
        $domain, $user = 'MicrosoftAccount', $name
    } else {
        $domain, $user = $ComputerName, $name
    }
    if ($user.IndexOfAny([char[]]'/[]:;|=,+*?<>"') -ge 0) { throw "'$UserName' has characters a Windows user name cannot have." }
    [pscustomobject]@{ Domain = $domain; User = $user }
}

# The account's SID and the name Windows knows it by (for a Microsoft account, the local name, e.g. PC\sandr).
function Resolve-PhAccount([string]$Domain, [string]$User) {
    try {
        $sid = (New-Object Security.Principal.NTAccount($Domain, $User)).Translate([Security.Principal.SecurityIdentifier])
    } catch {
        throw "The account '$Domain\$User' was not found on this computer."
    }
    [pscustomobject]@{ Sid = $sid.Value; Name = $sid.Translate([Security.Principal.NTAccount]).Value }
}

function Test-PhDriverInstalled {
    $hwid = (Get-PhDependency).HardwareId
    $found = @(Get-PnpDevice -Class Display -ErrorAction SilentlyContinue | Where-Object {
        @($_.HardwareID) -contains $hwid -or "$($_.FriendlyName)" -like 'Parsec Virtual Display*' })
    $found.Count -gt 0
}

# The Microsoft Hyper-V Video adapter of this VM (present, on or off), or $null when there is none (not a Hyper-V VM).
function Get-PhHyperVVideo {
    $id = $script:PhHyperVVideoId
    @(Get-PnpDevice -Class Display -PresentOnly -ErrorAction SilentlyContinue | Where-Object {
        @(@($_.HardwareID) | Where-Object { "$_" -like "$id*" }).Count -gt 0 -or "$($_.FriendlyName)" -eq 'Microsoft Hyper-V Video' })[0]
}

# 'On', 'Off' (turned off in Device Manager, problem code 22) or $null without the adapter.
function Get-PhHyperVVideoState($Device) {
    if (-not $Device) { return $null }
    if ("$($Device.ConfigManagerErrorCode)" -in @('22', 'CM_PROB_DISABLED')) { 'Off' } else { 'On' }
}

# Turns the Hyper-V Video adapter on or off. Returns its state afterwards ($null when the VM has none).
function Set-PhHyperVVideo([bool]$Enabled) {
    $device = Get-PhHyperVVideo
    $state = Get-PhHyperVVideoState $device
    if (-not $state) { return $null }
    if ($Enabled -and $state -eq 'Off') {
        Enable-PnpDevice -InstanceId $device.InstanceId -Confirm:$false -ErrorAction Stop
        return 'On'
    }
    if (-not $Enabled -and $state -eq 'On') {
        Disable-PnpDevice -InstanceId $device.InstanceId -Confirm:$false -ErrorAction Stop
        return 'Off'
    }
    $state
}

# The display modes the Parsec VDD driver has built in ("Preset display modes" in its README): one entry per
# resolution, with its common name and its refresh rates.
function Get-PhDisplayModes {
    $all = '24,30,60,144,240'; $high = '60,144,240'
    @(
        @(4096, 2160, 'DCI 4K', $all), @(3840, 2160, '4K UHD', $all), @(3840, 1600, 'UltraWide', $all),
        @(3840, 1080, 'UltraWide', $all), @(3440, 1440, 'UltraWide', $all), @(3240, 2160, '', '60'),
        @(3200, 1800, '3K', $all), @(3000, 2000, '', '60'), @(2880, 1800, '2.8K', '60'), @(2880, 1620, '2.8K', $all),
        @(2736, 1824, '', '60'), @(2560, 1600, '2K', $all), @(2560, 1440, '2K', $all), @(2560, 1080, 'UltraWide', $all),
        @(2496, 1664, '', '60'), @(2256, 1504, '', '60'), @(2048, 1152, '', $high), @(1920, 1200, 'FHD', $high),
        @(1920, 1080, 'FHD', $all), @(1800, 1200, 'FHD', '60'), @(1680, 1050, 'HD+', $high), @(1600, 1200, 'HD+', $all),
        @(1600, 900, 'HD+', $high), @(1440, 900, 'HD', $high), @(1366, 768, '', $high), @(1280, 800, 'HD', $high),
        @(1280, 720, 'HD', $high)
    ) | ForEach-Object {
        [pscustomobject]@{ Width = $_[0]; Height = $_[1]; Name = $_[2]; Rates = [int[]]($_[3] -split ',') }
    }
}

# The default resolution: what the driver itself uses.
function Get-PhDefaultResolution { '1920x1080@60' }

# "2560x1440@60" (spaces and an upper-case X are fine) -> the mode; throws for text that is not a mode the driver has.
function ConvertTo-PhDisplayMode([string]$Text) {
    $t = "$Text" -replace '\s', ''
    if ($t -notmatch '^(\d{1,5})[xX](\d{1,5})@(\d{1,3})$') { throw "'$Text' is not a resolution. Write it as WIDTHxHEIGHT@HZ, for example $(Get-PhDefaultResolution)." }
    $w, $h, $hz = [int]$Matches[1], [int]$Matches[2], [int]$Matches[3]
    $mode = Get-PhDisplayModes | Where-Object { $_.Width -eq $w -and $_.Height -eq $h }
    if (-not $mode) { throw "The Parsec virtual display has no ${w}x$h resolution." }
    if ($mode.Rates -notcontains $hz) { throw "The Parsec virtual display has ${w}x$h only at $($mode.Rates -join ', ') Hz, not $hz Hz." }
    [pscustomobject]@{ Width = $w; Height = $h; Hz = $hz }
}

function Format-PhDisplayMode($Mode) { '{0}x{1}@{2}' -f $Mode.Width, $Mode.Height, $Mode.Hz }

# The saved resolution ("2560x1440@60"), or $null when none is saved or it is not valid.
function Get-PhSavedResolution {
    $v = (Get-ItemProperty -LiteralPath $script:PhSettingsKey -ErrorAction SilentlyContinue).Resolution
    if (-not $v) { return $null }
    try { Format-PhDisplayMode (ConvertTo-PhDisplayMode $v) } catch { $null }
}

function Set-PhSavedResolution([string]$Resolution) {
    $text = Format-PhDisplayMode (ConvertTo-PhDisplayMode $Resolution)
    if (-not (Test-Path -LiteralPath $script:PhSettingsKey)) { New-Item -Path $script:PhSettingsKey -Force | Out-Null }
    New-ItemProperty -LiteralPath $script:PhSettingsKey -Name 'Resolution' -Value $text -PropertyType String -Force | Out-Null
    $text
}

# The Windows display calls PowerShell has no command for: find the display a monitor is on, read and set its mode.
# Returned as an object so the tests can hand in a fake one.
function Get-PhScreen {
    if (-not ('ParsecHeadless.Screen' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace ParsecHeadless {
    public class Screen {
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct DisplayDevice {
            public int cb;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string DeviceName;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceString;
            public int StateFlags;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceID;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string DeviceKey;
        }
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct DevMode {
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
            public short dmSpecVersion, dmDriverVersion, dmSize, dmDriverExtra;
            public int dmFields, dmPositionX, dmPositionY, dmDisplayOrientation, dmDisplayFixedOutput;
            public short dmColor, dmDuplex, dmYResolution, dmTTOption, dmCollate;
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
            public short dmLogPixels;
            public int dmBitsPerPel, dmPelsWidth, dmPelsHeight, dmDisplayFlags, dmDisplayFrequency, dmICMMethod, dmICMIntent,
                dmMediaType, dmDitherType, dmReserved1, dmReserved2, dmPanningWidth, dmPanningHeight;
        }
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool EnumDisplayDevices(string device, uint index, ref DisplayDevice info, uint flags);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool EnumDisplaySettings(string device, int mode, ref DevMode info);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int ChangeDisplaySettingsEx(string device, ref DevMode mode, IntPtr hwnd, uint flags, IntPtr param);

        const int AttachedToDesktop = 1, CurrentSettings = -1;
        const int FieldWidth = 0x80000, FieldHeight = 0x100000, FieldFrequency = 0x400000;
        const uint UpdateRegistry = 1;

        // The display (\\.\DISPLAYn) showing a monitor whose id contains monitorId, or null.
        public string Find(string monitorId) {
            var adapter = new DisplayDevice(); adapter.cb = Marshal.SizeOf(adapter);
            for (uint i = 0; EnumDisplayDevices(null, i, ref adapter, 0); i++) {
                if ((adapter.StateFlags & AttachedToDesktop) == 0) continue;
                var monitor = new DisplayDevice(); monitor.cb = Marshal.SizeOf(monitor);
                for (uint j = 0; EnumDisplayDevices(adapter.DeviceName, j, ref monitor, 0); j++) {
                    if ((monitor.DeviceID ?? "").IndexOf(monitorId, StringComparison.OrdinalIgnoreCase) >= 0) return adapter.DeviceName;
                }
            }
            return null;
        }

        // { width, height, refresh rate } of a display, or null.
        public int[] GetMode(string device) {
            var m = new DevMode(); m.dmSize = (short)Marshal.SizeOf(m);
            if (!EnumDisplaySettings(device, CurrentSettings, ref m)) return null;
            return new int[] { m.dmPelsWidth, m.dmPelsHeight, m.dmDisplayFrequency };
        }

        // Sets the mode and saves it for the display; returns the DISP_CHANGE code (0 = done).
        public int SetMode(string device, int width, int height, int hz) {
            var m = new DevMode(); m.dmSize = (short)Marshal.SizeOf(m);
            if (!EnumDisplaySettings(device, CurrentSettings, ref m)) return -1;
            m.dmPelsWidth = width; m.dmPelsHeight = height; m.dmDisplayFrequency = hz;
            m.dmFields = FieldWidth | FieldHeight | FieldFrequency;
            return ChangeDisplaySettingsEx(device, ref m, IntPtr.Zero, UpdateRegistry, IntPtr.Zero);
        }
    }
}
'@
    }
    New-Object ParsecHeadless.Screen
}

# The Parsec virtual display and its mode, or $null when there is none.
function Get-PhVirtualDisplay($Screen) {
    if (-not $Screen) { $Screen = Get-PhScreen }
    $device = $Screen.Find($script:PhMonitorId)
    if (-not $device) { return $null }
    $m = $Screen.GetMode($device)
    if (-not $m) { return $null }
    [pscustomobject]@{ Device = $device; Width = $m[0]; Height = $m[1]; Hz = $m[2] }
}

# Sets the saved resolution on the virtual display, waiting up to TimeoutSeconds for it to appear (the app adds it a
# moment after sign-in). Returns $true when the display has that resolution.
function Invoke-PhApplyResolution($Screen, [int]$TimeoutSeconds = 120) {
    $saved = Get-PhSavedResolution
    if (-not $saved) { Write-Host 'No resolution is saved; nothing to set.'; return $false }
    $mode = ConvertTo-PhDisplayMode $saved
    if (-not $Screen) { $Screen = Get-PhScreen }
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while (-not ($display = Get-PhVirtualDisplay $Screen) -and (Get-Date) -lt $deadline) { Start-Sleep -Seconds 1 }
    if (-not $display) { Write-Warning "There is no Parsec virtual display now; $saved is set when it appears at the next sign-in."; return $false }
    if ((Format-PhDisplayMode $display) -eq $saved) { Write-Host "The virtual display already runs at $saved."; return $true }
    $code = $Screen.SetMode($display.Device, $mode.Width, $mode.Height, $mode.Hz)
    if ($code -ne 0) { Write-Warning "Windows did not set $saved on the virtual display (code $code)."; return $false }
    Write-Host "Set the virtual display to $saved."
    $true
}

# Saves a new resolution and sets it now when the virtual display is there (the helper window runs this when the
# resolution is changed while headless mode is on).
function Update-PhResolution([string]$Resolution, $Screen) {
    $text = Set-PhSavedResolution $Resolution
    Write-Host "Saved the resolution $text."
    Invoke-PhApplyResolution $Screen 0 | Out-Null
}

# Saves this script next to the app, where only administrators can change it, for the resolution task. Returns its path.
function Save-PhScriptCopy([string]$InstallDir) {
    if (-not $script:PhSelf) { throw 'The text of this script is not known, so it could not be saved for the resolution task.' }
    $path = Join-Path $InstallDir 'Enable-ParsecHeadless.ps1'
    [IO.File]::WriteAllText($path, $script:PhSelf, [Text.Encoding]::ASCII)
    $path
}

# "0.45.1", "v0.46" or "1" -> a [version]; $null when it is not a version.
function ConvertTo-PhVersion([string]$Text) {
    $t = "$Text".Trim().TrimStart('v', 'V')
    if ($t -match '^\d+$') { $t += '.0' }
    $v = $null
    if ([version]::TryParse($t, [ref]$v)) { $v } else { $null }
}

# The version of the app in InstallDir (from the .version file written when it was installed), or $null.
function Get-PhInstalledVersion([string]$InstallDir, $Dependency) {
    if (-not $Dependency) { $Dependency = Get-PhDependency }
    $marker = Join-Path $InstallDir '.version'
    if (-not (Test-Path -LiteralPath (Join-Path $InstallDir $Dependency.AppExe)) -or -not (Test-Path -LiteralPath $marker)) { return $null }
    ConvertTo-PhVersion (Get-Content -LiteralPath $marker -Raw)
}

# The organization (O=) of a certificate subject, without quotes; $null when it has none.
function Get-PhSubjectOrganization([string]$Subject) {
    if ("$Subject" -match '(?:^|,)\s*O=(?:"((?:[^"]|"")*)"|([^,]*))') {
        if ($Matches[1] -ne $null) { $Matches[1].Replace('""', '"') } else { $Matches[2].Trim() }
    } else { $null }
}

# True when the file is validly signed by Parsec: the driver setup is signed by Parsec Cloud, Inc., the Parsec installer
# by Unity Technologies SF (Unity owns Parsec).
function Test-PhParsecSignature([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    $s = Get-AuthenticodeSignature -LiteralPath $Path
    "$($s.Status)" -eq 'Valid' -and (Get-PhSubjectOrganization "$($s.SignerCertificate.Subject)") -in @('Parsec Cloud, Inc.', 'Unity Technologies SF')
}

# The newest release on GitHub, as a dependency like Get-PhDependency. Its SHA-256 is the one GitHub publishes for the
# file, when it publishes one.
function Get-PhLatestDependency {
    $repo = 'https://github.com/nomi-san/parsec-vdd/releases/download/'
    $r = Invoke-RestMethod -Uri 'https://api.github.com/repos/nomi-san/parsec-vdd/releases/latest' -UseBasicParsing `
        -Headers @{ 'User-Agent' = 'HyperLaunchpadHelper'; Accept = 'application/vnd.github+json' } -ErrorAction Stop
    $asset = @($r.assets | Where-Object { "$($_.name)" -like '*portable*.zip' })[0]
    if (-not $asset) { throw "The latest Parsec VDD release ($($r.tag_name)) has no portable zip." }
    $url = "$($asset.browser_download_url)"
    if (-not $url.StartsWith($repo, [StringComparison]::OrdinalIgnoreCase)) { throw "The latest release points somewhere unexpected: $url" }
    $version = "$($r.tag_name)".Trim().TrimStart('v', 'V')
    if (-not (ConvertTo-PhVersion $version)) { throw "The latest release has a tag that is not a version: '$($r.tag_name)'." }
    $d = Get-PhDependency
    $d.Version = $version
    $d.Url = $url
    $d.FileName = "$($asset.name)"
    $d.Sha256 = if ("$($asset.digest)" -match '^sha256:([0-9a-fA-F]{64})$') { $Matches[1].ToUpperInvariant() } else { $null }
    $d.DriverSetup = $null                                          # found in the zip after it is unpacked
    $d
}

# The driver setup in InstallDir: the one the dependency names, or else the newest parsec-vdd-*.exe there.
function Find-PhDriverSetup([string]$InstallDir, $Dependency) {
    if ($Dependency.DriverSetup) { return (Join-Path $InstallDir $Dependency.DriverSetup) }
    $found = @(Get-ChildItem -LiteralPath $InstallDir -Filter 'parsec-vdd-*.exe' -File -ErrorAction SilentlyContinue |
        Sort-Object { ConvertTo-PhVersion ($_.BaseName -replace '^parsec-vdd-', '') } -Descending)
    if ($found.Count) { $found[0].FullName } else { Join-Path $InstallDir 'parsec-vdd-*.exe' }
}

# Installs the app into InstallDir unless the same or a newer version is there, and the driver if it is missing.
# Returns the path of the app.
function Install-PhParsecVdd([string]$InstallDir, $Dependency) {
    if (-not $Dependency) { $Dependency = Get-PhDependency }
    $exe = Join-Path $InstallDir $Dependency.AppExe
    $installed = Get-PhInstalledVersion $InstallDir $Dependency
    $wanted = ConvertTo-PhVersion $Dependency.Version
    if ($installed -and $wanted -and $installed -ge $wanted) {
        Write-Host "$($Dependency.Name) $installed is already in $InstallDir."
    } else {
        $work = Join-Path ([IO.Path]::GetTempPath()) ("parsec-vdd-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $work -Force | Out-Null
        try {
            $zip = Join-Path $work $Dependency.FileName
            Write-Host "Downloading $($Dependency.Name) $($Dependency.Version)..."
            Invoke-WebRequest -Uri $Dependency.Url -OutFile $zip -UseBasicParsing -ErrorAction Stop
            if ($Dependency.Sha256) {
                if (-not (Test-PhSha256 $zip $Dependency.Sha256)) { throw "The download of $($Dependency.Url) does not match its expected SHA-256; nothing was installed." }
            } else {
                Write-Warning "GitHub publishes no SHA-256 for $($Dependency.FileName); it was only checked by downloading it over HTTPS from GitHub."
            }
            Get-Process -Name ([IO.Path]::GetFileNameWithoutExtension($Dependency.AppExe)) -ErrorAction SilentlyContinue | Stop-Process -Force
            New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
            Expand-Archive -LiteralPath $zip -DestinationPath $InstallDir -Force
            Set-Content -LiteralPath (Join-Path $InstallDir '.version') -Value $Dependency.Version
            Write-Host "Installed $($Dependency.Name) $($Dependency.Version) to $InstallDir."
        } finally {
            Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    if (Test-PhDriverInstalled) {
        Write-Host 'The Parsec Virtual Display driver is installed.'
    } else {
        $setup = Find-PhDriverSetup $InstallDir $Dependency
        if (-not (Test-Path -LiteralPath $setup)) { throw "The driver setup $setup is missing. Run this again without -SkipInstall." }
        if (-not (Test-PhParsecSignature $setup)) { throw "The driver setup $setup is not validly signed by Parsec; it was not run." }
        Write-Host 'Installing the Parsec Virtual Display driver...'
        $p = Start-Process -FilePath $setup -ArgumentList '/S' -Wait -PassThru
        if ($p.ExitCode -ne 0) { throw "The driver setup failed (exit code $($p.ExitCode))." }
        if (-not (Test-PhDriverInstalled)) { throw 'The driver setup finished, but the Parsec Virtual Display adapter was not found.' }
    }
    $exe
}

# Parsec itself (the client and host app), from its official download.
function Get-PhParsecClient {
    [pscustomobject]@{ Name = 'Parsec'; Url = 'https://builds.parsec.app/package/parsec-windows.exe'; FileName = 'parsec-windows.exe' }
}

# Where Parsec is installed (for all users or for this user), or $null.
function Get-PhParsecClientPath {
    foreach ($dir in @((Join-Path "$env:ProgramFiles" 'Parsec'), (Join-Path "$env:APPDATA" 'Parsec'))) {
        $exe = Join-Path $dir 'parsecd.exe'
        if (Test-Path -LiteralPath $exe) { return $exe }
    }
    $null
}

# Downloads the Parsec installer, checks it is signed by Parsec, and runs it (its own window asks the questions).
function Install-PhParsecClient($Client) {
    if (-not $Client) { $Client = Get-PhParsecClient }
    $work = Join-Path ([IO.Path]::GetTempPath()) ("parsec-client-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $work -Force | Out-Null
    try {
        $setup = Join-Path $work $Client.FileName
        Write-Host "Downloading $($Client.Name) from $($Client.Url)..."
        Invoke-WebRequest -Uri $Client.Url -OutFile $setup -UseBasicParsing -ErrorAction Stop
        if (-not (Test-PhParsecSignature $setup)) { throw "The downloaded $($Client.FileName) is not validly signed by Parsec; it was not run." }
        Write-Host "Running the $($Client.Name) installer..."
        $p = Start-Process -FilePath $setup -Wait -PassThru
        if ($p.ExitCode -ne 0) { throw "The $($Client.Name) installer ended with exit code $($p.ExitCode)." }
        Write-Host "The $($Client.Name) installer finished."
    } finally {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    }
}

# What is set up: the app and driver, Parsec, and whether headless mode (the task and auto sign-in) is on.
function Get-PhStatus([string]$InstallDir, [string]$TaskName) {
    if (-not $InstallDir) { $InstallDir = Join-Path $env:ProgramFiles 'ParsecVDisplay' }
    if (-not $TaskName) { $TaskName = 'Parsec VDD (headless)' }
    $wl = Get-ItemProperty -LiteralPath $script:PhWinlogonKey -ErrorAction SilentlyContinue
    $task = [bool](Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue)
    $auto = "$($wl.AutoAdminLogon)" -eq '1'
    [pscustomobject]@{
        VddVersion = Get-PhInstalledVersion $InstallDir
        Driver     = [bool](Test-PhDriverInstalled)
        Parsec     = Get-PhParsecClientPath
        Task       = $task
        AutoSignIn = $auto
        User       = if ($auto -and $wl.DefaultUserName) { "$($wl.DefaultDomainName)\$($wl.DefaultUserName)".TrimStart('\') } else { $null }
        Headless   = $task -and $auto
        HyperVVideo = Get-PhHyperVVideoState (Get-PhHyperVVideo)
        Display    = $(try { $d = Get-PhVirtualDisplay; if ($d) { Format-PhDisplayMode $d } } catch { $null })
        Resolution = Get-PhSavedResolution
    }
}

# The status lines the Hyper Launchpad Helper window shows.
function Format-PhStatus($Status) {
    $vdd = if ($Status.VddVersion) { "Version $($Status.VddVersion) installed" } else { 'App not installed' }
    $vdd += if ($Status.Driver) { ', driver ready' } else { ', no driver' }
    $parsec = if ($Status.Parsec) { 'Installed' } else { 'Not installed' }
    $who = if ($Status.User) { $Status.User } else { 'the saved user' }
    $headless = if ($Status.Headless) { "On: signs in $who and keeps the app running" }
        elseif ($Status.AutoSignIn) { 'Off (auto sign-in is on, but the task is missing)' }
        elseif ($Status.Task) { 'Off (the task is there, but auto sign-in is off)' }
        else { 'Off' }
    $display = if ($Status.Display) { "Virtual display $($Status.Display)" } else { 'No virtual display' }
    $display += switch ("$($Status.HyperVVideo)") {
        'On' { ', Hyper-V Video on' }
        'Off' { ', Hyper-V Video off' }
        default { '' }
    }
    [pscustomobject]@{ Vdd = $vdd; Parsec = $parsec; Headless = $headless; Display = $display }
}
# 0 lets a password sign in (and auto sign-in) work; 2 is the Windows default with "only allow Windows Hello sign-in".
function Set-PhPasswordLess([ValidateSet(0, 2)][int]$Value) {
    if (-not (Test-Path -LiteralPath $script:PhPasswordLessKey)) { New-Item -Path $script:PhPasswordLessKey -Force | Out-Null }
    New-ItemProperty -LiteralPath $script:PhPasswordLessKey -Name 'DevicePasswordLessBuildVersion' -Value $Value -PropertyType DWord -Force | Out-Null
}

function Remove-PhWinlogonValues([string[]]$Names) {
    $props = Get-ItemProperty -LiteralPath $script:PhWinlogonKey -ErrorAction Stop
    foreach ($n in $Names) {
        if ($null -ne $props.$n) { Remove-ItemProperty -LiteralPath $script:PhWinlogonKey -Name $n }
    }
}

function Enable-PhAutoSignIn($Account, [string]$Password, $Native) {
    $Native.StoreSecret('DefaultPassword', $Password)
    Set-ItemProperty -LiteralPath $script:PhWinlogonKey -Name 'DefaultUserName' -Value $Account.User -Type String
    Set-ItemProperty -LiteralPath $script:PhWinlogonKey -Name 'DefaultDomainName' -Value $Account.Domain -Type String
    Set-ItemProperty -LiteralPath $script:PhWinlogonKey -Name 'AutoAdminLogon' -Value '1' -Type String
    # a plain-text DefaultPassword would win over the secret, and AutoLogonCount would turn auto sign-in off again
    Remove-PhWinlogonValues @('DefaultPassword', 'AutoLogonCount')
}

function Disable-PhAutoSignIn($Native) {
    Set-ItemProperty -LiteralPath $script:PhWinlogonKey -Name 'AutoAdminLogon' -Value '0' -Type String
    $Native.StoreSecret('DefaultPassword', $null)
    Remove-PhWinlogonValues @('DefaultPassword')
}

function Invoke-PhReg([string[]]$Arguments) {
    & (Join-Path $env:SystemRoot 'System32\reg.exe') @Arguments 2>&1 | Out-Null
    $LASTEXITCODE
}

function Get-PhProfilePath([string]$Sid) {
    $p = Get-ItemProperty -LiteralPath (Join-Path $script:PhProfileListKey $Sid) -ErrorAction SilentlyContinue
    if ($p) { [Environment]::ExpandEnvironmentVariables("$($p.ProfileImagePath)") }
}

# Turns on the app's "Fallback display" (add a virtual display when no monitor is found) and "Keep screen on" for the
# account, in its own registry hive (loaded for the moment when the account is not signed in).
function Set-PhAppSettings([string]$Sid, $Dependency) {
    if (-not $Dependency) { $Dependency = Get-PhDependency }
    $root = Join-Path $script:PhUsersRoot $Sid
    $loaded = Test-Path -LiteralPath $root
    if (-not $loaded) {
        $profilePath = Get-PhProfilePath $Sid
        $hive = if ($profilePath) { Join-Path $profilePath 'NTUSER.DAT' }
        if (-not $hive -or -not (Test-Path -LiteralPath $hive)) {
            Write-Warning 'The account has not signed in on this computer yet, so the app options were not set. Run this again after it has.'
            return $false
        }
        if ((Invoke-PhReg @('load', 'HKU\ParsecHeadless', $hive)) -ne 0) {
            Write-Warning "Could not open $hive, so the app options were not set."
            return $false
        }
        $root = Join-Path $script:PhUsersRoot 'ParsecHeadless'
    }
    try {
        $key = Join-Path $root $Dependency.SettingsKey
        if (-not (Test-Path -LiteralPath $key)) { New-Item -Path $key -Force | Out-Null }
        foreach ($n in 'FallbackDisplay', 'KeepScreenOn') {
            New-ItemProperty -LiteralPath $key -Name $n -Value 1 -PropertyType DWord -Force | Out-Null
        }
    } finally {
        if (-not $loaded) {
            [GC]::Collect(); [GC]::WaitForPendingFinalizers()          # let go of the hive before it is unloaded
            if ((Invoke-PhReg @('unload', 'HKU\ParsecHeadless')) -ne 0) { Write-Warning 'Could not unload the user hive HKU\ParsecHeadless; it goes away at the next restart.' }
        }
    }
    $true
}

# The task: at the user's sign-in, start the app in the tray; check every minute and start it again when it is not
# running (a second copy is never started while one runs).
function Register-PhParsecTask([string]$TaskName, [string]$AppExe, [string]$UserName) {
    $action = New-ScheduledTaskAction -Execute $AppExe -Argument '-silent' -WorkingDirectory (Split-Path -Parent $AppExe)
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $UserName
    $trigger.Repetition = (New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Minutes 1)).Repetition
    $principal = New-ScheduledTaskPrincipal -UserId $UserName -LogonType Interactive -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable `
        -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1)
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings `
        -Description 'Keeps the Parsec VDD app (virtual displays for Parsec) running for the auto sign-in user.' -Force | Out-Null
}

# The resolution task: at the user's sign-in, run the saved copy of this script with -ApplyResolution in a hidden
# window. It waits for the virtual display and sets the saved resolution on it.
function Register-PhResolutionTask([string]$TaskName, [string]$ScriptPath, [string]$UserName) {
    $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ScriptPath`" -ApplyResolution"
    $action = New-ScheduledTaskAction -Execute $powershell -Argument $arguments -WorkingDirectory (Split-Path -Parent $ScriptPath)
    $trigger = New-ScheduledTaskTrigger -AtLogOn -User $UserName
    $principal = New-ScheduledTaskPrincipal -UserId $UserName -LogonType Interactive -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
        -ExecutionTimeLimit (New-TimeSpan -Minutes 5) -MultipleInstances IgnoreNew
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings `
        -Description 'Sets the saved resolution on the Parsec virtual display at sign-in.' -Force | Out-Null
}

function Unregister-PhParsecTask([string]$TaskName) {
    if (Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue) {
        Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
        return $true
    }
    $false
}

function Invoke-PhMain {
    param(
        [pscredential]$Credential,
        [string]$InstallDir = (Join-Path $env:ProgramFiles 'ParsecVDisplay'),
        [ValidateNotNullOrEmpty()][string]$TaskName = 'Parsec VDD (headless)',
        [switch]$Remove,
        [switch]$SkipInstall,
        [switch]$SkipCredentialCheck,
        [switch]$KeepHyperVVideo,
        [string]$Resolution,
        [switch]$ApplyResolution,
        [ValidateNotNullOrEmpty()][string]$ResolutionTaskName = 'Parsec VDD (resolution)',
        $Native,
        $Screen
    )
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'                  # Invoke-WebRequest is much slower with its progress bar
    if ($ApplyResolution) {                                   # the resolution task: runs as the user, needs no admin rights
        Invoke-PhApplyResolution $Screen | Out-Null
        return
    }
    if (-not (Test-PhAdmin)) { throw 'Run this from an elevated PowerShell (Run as administrator).' }
    if ($Resolution) { ConvertTo-PhDisplayMode $Resolution | Out-Null }      # a wrong resolution stops before any change
    if (-not $Native) { $Native = Get-PhNative }

    if ($Remove) {
        if (Unregister-PhParsecTask $TaskName) { Write-Host "Deleted the task '$TaskName'." }
        if (Unregister-PhParsecTask $ResolutionTaskName) { Write-Host "Deleted the task '$ResolutionTaskName'." }
        Disable-PhAutoSignIn $Native
        Set-PhPasswordLess 2
        Write-Host 'Auto sign-in is off and Windows Hello-only sign-in is allowed again. The app and the driver are still installed.'
        if ((Set-PhHyperVVideo $true) -eq 'On') { Write-Host 'The Hyper-V Video adapter is on again.' }
        return
    }

    if (-not $Credential) {
        $Credential = Get-Credential -UserName ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -Message 'The account to sign in automatically'
        if (-not $Credential) { throw 'No account was given.' }
    }
    $account = Split-PhUserName $Credential.UserName
    $resolved = Resolve-PhAccount $account.Domain $account.User
    $password = $Credential.GetNetworkCredential().Password
    if (-not $SkipCredentialCheck) {
        $checkDomain = if ($account.Domain -eq 'MicrosoftAccount') { $null } else { $account.Domain }
        if (-not $Native.ValidateLogon($account.User, $checkDomain, $password)) {
            throw "Windows did not accept the password for '$($Credential.UserName)'. Nothing was changed. (Use -SkipCredentialCheck to save it anyway.)"
        }
    }

    $exe = if ($SkipInstall) { Join-Path $InstallDir (Get-PhDependency).AppExe } else { Install-PhParsecVdd $InstallDir }
    if (-not (Test-Path -LiteralPath $exe)) { throw "The app was not found at $exe." }

    Set-PhPasswordLess 0
    Write-Host 'Password sign-in is allowed.'
    Enable-PhAutoSignIn $account $password $Native
    Write-Host "Auto sign-in is on for $($account.Domain)\$($account.User)."
    if (Set-PhAppSettings $resolved.Sid) { Write-Host "Turned on the app's Fallback display and Keep screen on for $($resolved.Name)." }
    Register-PhParsecTask $TaskName $exe $resolved.Name
    Write-Host "Registered the task '$TaskName': it starts the app at sign-in and restarts it within a minute."
    try { Start-ScheduledTask -TaskName $TaskName } catch { Write-Warning "The task was not started now ($($_.Exception.Message)); it starts at the next sign-in." }

    if ($Resolution) { Write-Host "Saved the resolution $(Set-PhSavedResolution $Resolution)." }
    $copy = Save-PhScriptCopy (Split-Path -Parent $exe)
    Register-PhResolutionTask $ResolutionTaskName $copy $resolved.Name
    $saved = Get-PhSavedResolution
    Write-Host "Registered the task '$ResolutionTaskName': it sets $(if ($saved) { $saved } else { 'the saved resolution' }) on the virtual display at sign-in."

    if ($KeepHyperVVideo) {
        if ((Get-PhHyperVVideoState (Get-PhHyperVVideo)) -eq 'On') { Write-Warning 'The Hyper-V Video adapter stays on, so the app adds no virtual display by itself.' }
    } elseif ((Set-PhHyperVVideo $false) -eq 'Off') {
        Write-Host 'Turned off the Hyper-V Video adapter: the Parsec virtual display is the only monitor now. Remote Desktop and Enhanced Session still work; the basic Hyper-V console stays black.'
    }
    if ($saved) {
        try { Start-ScheduledTask -TaskName $ResolutionTaskName } catch { Write-Warning "The resolution task was not started now ($($_.Exception.Message)); it runs at the next sign-in." }
    }
}

if ($MyInvocation.InvocationName -ne '.') { Invoke-PhMain @PSBoundParameters }
