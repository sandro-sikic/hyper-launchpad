#Requires -Version 5.1
<#
.SYNOPSIS
    Gives a VM a Parsec virtual display that is always there, from boot on, without anybody signing in: installs
    ParsecVDA - Always Connected (https://github.com/timminator/ParsecVDA-Always-Connected).

.DESCRIPTION
    Run this INSIDE the VM (the guest), from an elevated PowerShell. It:

    1. Removes what older versions of this script set up, when it is there: the tasks "Parsec VDD (headless)" and
       "Parsec VDD (resolution)", auto sign-in and its saved password, and the "only allow Windows Hello sign-in"
       change. It turns the Microsoft Hyper-V Video adapter back on if they had turned it off.
    2. Installs ParsecVDA - Always Connected, the pinned release below, checked against its SHA-256 (the installer is
       self-signed, so its signature proves nothing). It is a Windows service that adds one Parsec virtual display at
       boot, before anybody signs in, also next to the Hyper-V monitor, and adds it again after sleep or a driver crash.
       Its installer also installs the Parsec Virtual Display driver; that step is skipped when the driver is there.
    3. Gives its folder the usual Program Files permissions: its installer lets Everyone change it, and the service runs
       as SYSTEM from there.
    4. Makes sure the service starts with Windows and is running.
    5. Makes the Parsec virtual display the main display, so Parsec shows it (only from a signed-in desktop session,
       such as the Hyper Launchpad Helper window; Windows keeps it for the next boots).

    Undo it with -Remove: uninstalls ParsecVDA - Always Connected (the driver stays installed).

    From the host you can also run it through PowerShell Direct (step 5 is then skipped):
        Invoke-Command -VMName <vm> -Credential (Get-Credential) -FilePath .\src\guest\Enable-ParsecHeadless.ps1

    In Parsec on the VM, keep Settings > Host > "Fallback to Virtual Display" off and Privacy Mode off.

.PARAMETER Remove
    Uninstall ParsecVDA - Always Connected.
#>
[CmdletBinding()]
param([switch]$Remove)

$script:PhServiceName = 'ParsecVDAAC'
$script:PhVddHardwareId = 'Root\Parsec\VDA'
$script:PhMonitorId = 'PSCCDD0'                                                 # the monitor of a Parsec virtual display
$script:PhHyperVVideoId = 'VMBUS\{DA0A7802-E377-4AAC-8E77-0558EB1073F8}'     # the hardware id of Hyper-V synthetic video
$script:PhUninstallKeys = @(                                                    # where its installer registers itself
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\{4EC2E655-53B0-4B4A-A3C9-42C445FA22CE}_is1',
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\{4EC2E655-53B0-4B4A-A3C9-42C445FA22CE}_is1')
$script:PhWinlogonKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
$script:PhPasswordLessKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\PasswordLess\Device'
$script:PhLegacySettingsKey = 'HKLM:\SOFTWARE\HyperLaunchpad\ParsecVdd'
$script:PhLegacyTasks = @('Parsec VDD (headless)', 'Parsec VDD (resolution)')

# The pinned dependency: the installer of ParsecVDA - Always Connected. To update it, change all of these together
# (Sha256 is Get-FileHash of the downloaded file; GitHub publishes none for it).
function Get-PhDependency {
    [pscustomobject]@{
        Name     = 'ParsecVDA - Always Connected'
        Version  = '1.4.1'
        Url      = 'https://github.com/timminator/ParsecVDA-Always-Connected/releases/download/v1.4.1/ParsecVDA.-.Always.Connected-v1.4.1-setup-x64.exe'
        FileName = 'ParsecVDA-Always-Connected-v1.4.1-setup-x64.exe'
        Sha256   = '76F25589CCA93F8E98C3D0782BB7D4225440CBD996796061895093A060FFD3F3'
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

# "0.45.1", "v0.46" or "1" -> a [version]; $null when it is not a version.
function ConvertTo-PhVersion([string]$Text) {
    $t = "$Text".Trim().TrimStart('v', 'V')
    if ($t -match '^\d+$') { $t += '.0' }
    $v = $null
    if ([version]::TryParse($t, [ref]$v)) { $v } else { $null }
}

function Test-PhDriverInstalled {
    $found = @(Get-PnpDevice -Class Display -ErrorAction SilentlyContinue | Where-Object {
        @($_.HardwareID) -contains $script:PhVddHardwareId -or "$($_.FriendlyName)" -like 'Parsec Virtual Display*' })
    $found.Count -gt 0
}

# ---------- ParsecVDA - Always Connected ----------

# Where it is installed: its version, folder and uninstaller; $null when it is not installed.
function Get-PhInstall {
    foreach ($key in $script:PhUninstallKeys) {
        $p = Get-ItemProperty -LiteralPath $key -ErrorAction SilentlyContinue
        if (-not $p) { continue }
        $uninstaller = "$($p.UninstallString)".Trim().Trim('"')
        $dir = "$($p.InstallLocation)".Trim().Trim('"').TrimEnd('\')
        if (-not $dir -and $uninstaller) { $dir = Split-Path -Parent $uninstaller }
        return [pscustomobject]@{ Version = ConvertTo-PhVersion $p.DisplayVersion; Dir = $dir; Uninstaller = $uninstaller }
    }
    $null
}

# 'Running', 'Stopped' (or another state of the service), or $null when there is no service.
function Get-PhServiceState {
    $s = Get-Service -Name $script:PhServiceName -ErrorAction SilentlyContinue
    if ($s) { "$($s.Status)" } else { $null }
}

# Waits up to TimeoutSeconds until the service is in that state ('Running', or $null for gone); returns whether it is.
function Wait-PhServiceState([AllowNull()][string]$State, [int]$TimeoutSeconds = 30) {
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ($true) {
        if ("$(Get-PhServiceState)" -eq "$State") { return $true }
        if ((Get-Date) -ge $deadline) { return $false }
        Start-Sleep -Seconds 1
    }
}

# The installer's command line: silent, no restart, and without its driver step when the driver is there already.
function Get-PhInstallerArguments([bool]$DriverInstalled) {
    $a = @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART')
    if ($DriverInstalled) { $a += '/MERGETASKS="!install_vdd"' }
    $a
}

# Gives the folder the permissions it inherits from Program Files (administrators and SYSTEM may change it, users may
# only read it), instead of the "Everyone: full control" its installer sets.
function Reset-PhFolderAccess([string]$Dir) {
    if (-not (Test-Path -LiteralPath $Dir -PathType Container)) { throw "The folder $Dir is missing." }
    & (Join-Path $env:SystemRoot 'System32\icacls.exe') $Dir /reset /T /Q 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "Could not reset the permissions of $Dir (icacls exit code $LASTEXITCODE)." }
}

# Installs the pinned release unless the same or a newer version is there. Returns the install.
function Install-PhAlwaysConnected($Dependency) {
    if (-not $Dependency) { $Dependency = Get-PhDependency }
    $installed = Get-PhInstall
    $wanted = ConvertTo-PhVersion $Dependency.Version
    if ($installed -and $installed.Version -and $installed.Version -ge $wanted -and (Get-PhServiceState)) {
        Write-Host "$($Dependency.Name) $($installed.Version) is already installed."
    } else {
        $work = Join-Path ([IO.Path]::GetTempPath()) ("parsec-vda-ac-" + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $work -Force | Out-Null
        try {
            $setup = Join-Path $work $Dependency.FileName
            Write-Host "Downloading $($Dependency.Name) $($Dependency.Version)..."
            Invoke-WebRequest -Uri $Dependency.Url -OutFile $setup -UseBasicParsing -ErrorAction Stop
            if (-not (Test-PhSha256 $setup $Dependency.Sha256)) { throw "The download of $($Dependency.Url) does not match its expected SHA-256; it was not run." }
            $driver = [bool](Test-PhDriverInstalled)
            Write-Host $(if ($driver) { "Installing $($Dependency.Name) (the driver is there already)..." } else { "Installing $($Dependency.Name) and the Parsec Virtual Display driver..." })
            $p = Start-Process -FilePath $setup -ArgumentList (Get-PhInstallerArguments $driver) -Wait -PassThru
            if ($p.ExitCode -ne 0) { throw "The installer of $($Dependency.Name) failed (exit code $($p.ExitCode))." }
        } finally {
            Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
        }
        $installed = Get-PhInstall
        if (-not $installed) { throw "The installer finished, but $($Dependency.Name) is not registered as installed." }
        Write-Host "Installed $($Dependency.Name) $($installed.Version) to $($installed.Dir)."
    }
    if (-not (Test-PhDriverInstalled)) { throw 'The Parsec Virtual Display driver is not installed. Restart the VM and try again.' }
    Reset-PhFolderAccess $installed.Dir
    Write-Host "Only administrators can change $($installed.Dir) now."
    $installed
}

# Makes sure the service starts with Windows and runs now.
function Start-PhService {
    if (-not (Get-PhServiceState)) { throw "The service $script:PhServiceName is missing." }
    Set-Service -Name $script:PhServiceName -StartupType Automatic -ErrorAction Stop
    if ((Get-PhServiceState) -ne 'Running') {
        Start-Service -Name $script:PhServiceName -ErrorAction Stop
        if (-not (Wait-PhServiceState 'Running' 30)) { throw "The service $script:PhServiceName did not start." }
    }
    Write-Host 'The ParsecVDA - Always Connected service is running and starts with Windows.'
}

# Uninstalls it with its own uninstaller (which stops and removes the service). Returns $false when it was not there.
function Uninstall-PhAlwaysConnected {
    $installed = Get-PhInstall
    if (-not $installed -or -not $installed.Uninstaller) { return $false }
    if (-not (Test-Path -LiteralPath $installed.Uninstaller)) { throw "The uninstaller $($installed.Uninstaller) is missing." }
    $p = Start-Process -FilePath $installed.Uninstaller -ArgumentList @('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART') -Wait -PassThru
    if ($p.ExitCode -ne 0) { throw "The uninstaller failed (exit code $($p.ExitCode))." }
    if (-not (Wait-PhServiceState $null 30)) { throw "The uninstaller finished, but the service $script:PhServiceName is still there." }
    $true
}

# ---------- Hyper-V Video ----------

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

# Turns the Hyper-V Video adapter back on when it is off. Returns $true when it did.
function Enable-PhHyperVVideo {
    $device = Get-PhHyperVVideo
    if ((Get-PhHyperVVideoState $device) -ne 'Off') { return $false }
    Enable-PnpDevice -InstanceId $device.InstanceId -Confirm:$false -ErrorAction Stop
    $true
}

# ---------- Displays ----------

# The Windows display calls PowerShell has no command for: find the display a monitor is on, read its mode, see which
# display is the main one and make one the main one. Returned as an object so the tests can hand in a fake one.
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
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int ChangeDisplaySettingsEx(string device, IntPtr mode, IntPtr hwnd, uint flags, IntPtr param);

        const int AttachedToDesktop = 1, PrimaryDevice = 4, CurrentSettings = -1, FieldPosition = 0x20;
        const uint UpdateRegistry = 1, SetPrimary = 0x10, NoReset = 0x10000000;

        // The displays (\\.\DISPLAYn) that are part of the desktop.
        string[] Attached() {
            var list = new System.Collections.Generic.List<string>();
            var adapter = new DisplayDevice(); adapter.cb = Marshal.SizeOf(adapter);
            for (uint i = 0; EnumDisplayDevices(null, i, ref adapter, 0); i++)
                if ((adapter.StateFlags & AttachedToDesktop) != 0) list.Add(adapter.DeviceName);
            return list.ToArray();
        }

        // The display showing a monitor whose id contains monitorId, or null.
        public string Find(string monitorId) {
            foreach (var name in Attached()) {
                var monitor = new DisplayDevice(); monitor.cb = Marshal.SizeOf(monitor);
                for (uint j = 0; EnumDisplayDevices(name, j, ref monitor, 0); j++)
                    if ((monitor.DeviceID ?? "").IndexOf(monitorId, StringComparison.OrdinalIgnoreCase) >= 0) return name;
            }
            return null;
        }

        // The main display, or null.
        public string Primary() {
            var adapter = new DisplayDevice(); adapter.cb = Marshal.SizeOf(adapter);
            for (uint i = 0; EnumDisplayDevices(null, i, ref adapter, 0); i++)
                if ((adapter.StateFlags & (AttachedToDesktop | PrimaryDevice)) == (AttachedToDesktop | PrimaryDevice)) return adapter.DeviceName;
            return null;
        }

        // { width, height, refresh rate } of a display, or null.
        public int[] GetMode(string device) {
            var m = new DevMode(); m.dmSize = (short)Marshal.SizeOf(m);
            if (!EnumDisplaySettings(device, CurrentSettings, ref m)) return null;
            return new int[] { m.dmPelsWidth, m.dmPelsHeight, m.dmDisplayFrequency };
        }

        // Makes a display the main one: moves it to 0,0 and the others by as much, so the layout stays the same.
        // Saved for the next boots. Returns the DISP_CHANGE code (0 = done).
        public int MakePrimary(string device) {
            var target = new DevMode(); target.dmSize = (short)Marshal.SizeOf(target);
            if (!EnumDisplaySettings(device, CurrentSettings, ref target)) return -1;
            int dx = target.dmPositionX, dy = target.dmPositionY;
            foreach (var name in Attached()) {
                var m = new DevMode(); m.dmSize = (short)Marshal.SizeOf(m);
                if (!EnumDisplaySettings(name, CurrentSettings, ref m)) continue;
                bool main = string.Equals(name, device, StringComparison.OrdinalIgnoreCase);
                m.dmPositionX = main ? 0 : m.dmPositionX - dx;
                m.dmPositionY = main ? 0 : m.dmPositionY - dy;
                m.dmFields = FieldPosition;
                int r = ChangeDisplaySettingsEx(name, ref m, IntPtr.Zero, UpdateRegistry | NoReset | (main ? SetPrimary : 0), IntPtr.Zero);
                if (r != 0) return r;
            }
            return ChangeDisplaySettingsEx(null, IntPtr.Zero, IntPtr.Zero, 0, IntPtr.Zero);
        }
    }
}
'@
    }
    New-Object ParsecHeadless.Screen
}

# The Parsec virtual display: its device, mode and whether it is the main display; $null when there is none.
function Get-PhVirtualDisplay($Screen) {
    if (-not $Screen) { $Screen = Get-PhScreen }
    $device = $Screen.Find($script:PhMonitorId)
    if (-not $device) { return $null }
    $m = $Screen.GetMode($device)
    if (-not $m) { return $null }
    [pscustomobject]@{ Device = $device; Width = $m[0]; Height = $m[1]; Hz = $m[2]; Primary = ("$($Screen.Primary())" -eq $device) }
}

# Makes the Parsec virtual display the main display, waiting up to TimeoutSeconds for it to appear (the service adds it a
# moment after it starts). Returns $true when it is the main display.
function Set-PhVirtualDisplayPrimary($Screen, [int]$TimeoutSeconds = 20) {
    if (-not $Screen) { $Screen = Get-PhScreen }
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while (-not ($display = Get-PhVirtualDisplay $Screen) -and (Get-Date) -lt $deadline) { Start-Sleep -Seconds 1 }
    if (-not $display) {
        Write-Warning 'There is no Parsec virtual display in this session, so it was not made the main display. Run this from the Hyper Launchpad Helper window, or make it the main display in Settings > Display.'
        return $false
    }
    if ($display.Primary) { Write-Host 'The Parsec virtual display is the main display.'; return $true }
    $code = $Screen.MakePrimary($display.Device)
    if ($code -ne 0) { Write-Warning "Windows did not make the Parsec virtual display the main display (code $code)."; return $false }
    Write-Host 'Made the Parsec virtual display the main display (Windows keeps it for the next boots).'
    $true
}

# ---------- What older versions set up ----------

# The Windows call PowerShell has no command for: deleting the LSA secret that held the auto sign-in password.
# Returned as an object so the tests can hand in a fake one.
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

        const uint PolicyCreateSecret = 0x20;
        const uint StatusObjectNameNotFound = 0xC0000034;

        // Deletes an LSA private secret; one that is not there is fine.
        public void DeleteSecret(string name) {
            var attributes = new LsaAttributes();
            attributes.Length = Marshal.SizeOf(typeof(LsaAttributes));
            IntPtr policy;
            uint status = LsaOpenPolicy(IntPtr.Zero, ref attributes, PolicyCreateSecret, out policy);
            if (status != 0) throw new Win32Exception(LsaNtStatusToWinError(status));
            var key = new LsaString();
            key.Buffer = Marshal.StringToHGlobalUni(name);
            key.Length = (ushort)(name.Length * 2);
            key.MaximumLength = (ushort)(name.Length * 2 + 2);
            try {
                status = LsaStorePrivateData(policy, ref key, IntPtr.Zero);
                if (status != 0 && status != StatusObjectNameNotFound) throw new Win32Exception(LsaNtStatusToWinError(status));
            } finally {
                Marshal.FreeHGlobal(key.Buffer);
                LsaClose(policy);
            }
        }
    }
}
'@
    }
    New-Object ParsecHeadless.Native
}

function Remove-PhWinlogonValues([string[]]$Names) {
    $props = Get-ItemProperty -LiteralPath $script:PhWinlogonKey -ErrorAction Stop
    foreach ($n in $Names) {
        if ($null -ne $props.$n) { Remove-ItemProperty -LiteralPath $script:PhWinlogonKey -Name $n }
    }
}

# Turns auto sign-in off and deletes its saved password (the LSA secret and any plain-text one).
function Disable-PhAutoSignIn($Native) {
    Set-ItemProperty -LiteralPath $script:PhWinlogonKey -Name 'AutoAdminLogon' -Value '0' -Type String
    $Native.DeleteSecret('DefaultPassword')
    Remove-PhWinlogonValues @('DefaultPassword')
}

# Sets "only allow Windows Hello sign-in" back to the Windows default (2).
function Restore-PhPasswordLess {
    if (-not (Test-Path -LiteralPath $script:PhPasswordLessKey)) { New-Item -Path $script:PhPasswordLessKey -Force | Out-Null }
    New-ItemProperty -LiteralPath $script:PhPasswordLessKey -Name 'DevicePasswordLessBuildVersion' -Value 2 -PropertyType DWord -Force | Out-Null
}

# The tasks older versions registered that are still there.
function Get-PhLegacyTasks { @($script:PhLegacyTasks | Where-Object { Get-ScheduledTask -TaskName $_ -ErrorAction SilentlyContinue }) }

# Undoes what older versions set up (the headless task is the sign that they did): deletes their tasks, stops the
# Parsec VDD app they kept running, turns auto sign-in off and allows Windows Hello-only sign-in again. Turns the
# Hyper-V Video adapter back on in any case. Returns $true when there was something to undo.
function Remove-PhLegacySetup($Native) {
    $tasks = Get-PhLegacyTasks
    $done = $false
    if ($tasks.Count) {
        foreach ($t in $tasks) { Unregister-ScheduledTask -TaskName $t -Confirm:$false -ErrorAction Stop }
        Write-Host "Deleted the old tasks: $($tasks -join ', ')."
        Get-Process -Name 'ParsecVDisplay' -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
        if (-not $Native) { $Native = Get-PhNative }
        Disable-PhAutoSignIn $Native
        Restore-PhPasswordLess
        Remove-Item -LiteralPath $script:PhLegacySettingsKey -Recurse -Force -ErrorAction SilentlyContinue
        Write-Host 'Turned off the auto sign-in the old setup used, deleted its saved password and allowed Windows Hello-only sign-in again.'
        $done = $true
    }
    if (Enable-PhHyperVVideo) { Write-Host 'Turned the Hyper-V Video adapter back on.'; $done = $true }
    $done
}

# ---------- Parsec itself ----------

# The organization (O=) of a certificate subject, without quotes; $null when it has none.
function Get-PhSubjectOrganization([string]$Subject) {
    if ("$Subject" -match '(?:^|,)\s*O=(?:"((?:[^"]|"")*)"|([^,]*))') {
        if ($Matches[1] -ne $null) { $Matches[1].Replace('""', '"') } else { $Matches[2].Trim() }
    } else { $null }
}

# True when the file is validly signed by Parsec: the Parsec installer is signed by Unity Technologies SF (Unity owns
# Parsec), older Parsec files by Parsec Cloud, Inc.
function Test-PhParsecSignature([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    $s = Get-AuthenticodeSignature -LiteralPath $Path
    "$($s.Status)" -eq 'Valid' -and (Get-PhSubjectOrganization "$($s.SignerCertificate.Subject)") -in @('Parsec Cloud, Inc.', 'Unity Technologies SF')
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

# ---------- Virtual speakers: VB-CABLE ----------
# A Hyper-V VM has no sound card: Remote Audio only exists inside a Remote Desktop session, and Parsec Virtual Audio is
# only a microphone. Parsec streams what the default playback device plays, so the VM needs one that is always plugged
# in. VB-CABLE (VB-Audio Virtual Cable) by VB-Audio Software (Vincent Burel), https://vb-cable.com, is a donationware
# virtual audio cable; its "CABLE Input" playback device is that device. Its license does not allow building it into
# another installer, so it is downloaded from vb-audio.com when asked for, and its own setup runs with its own window.

# The pinned package. To update it, change all of these together (Sha256 is Get-FileHash of the downloaded zip).
function Get-PhVbCable {
    [pscustomobject]@{
        Name     = 'VB-CABLE Virtual Audio Device'
        Author   = 'VB-Audio Software (Vincent Burel)'
        Website  = 'https://vb-cable.com'
        Version  = '46'
        Url      = 'https://download.vb-audio.com/Download_CABLE/VBCABLE_Driver_Pack46.zip'
        FileName = 'VBCABLE_Driver_Pack46.zip'
        Sha256   = 'BC44E8974191A5A2427D6C979E2DAB08DBB09925F3F435DFA2F0BA3E45B6EB90'
        Setup    = 'VBCABLE_Setup_x64.exe'
        Signer   = 'BUREL VINCENT Entrepreneur individuel'
        Device   = 'CABLE Input'                                     # its playback device
    }
}

# True when the file is validly signed by the author of VB-CABLE.
function Test-PhVbCableSignature([string]$Path, $Dependency) {
    if (-not $Dependency) { $Dependency = Get-PhVbCable }
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    $s = Get-AuthenticodeSignature -LiteralPath $Path
    "$($s.Status)" -eq 'Valid' -and (Get-PhSubjectOrganization "$($s.SignerCertificate.Subject)") -eq $Dependency.Signer
}

# True when the VB-CABLE driver is installed (its device may only show after a restart).
function Test-PhVbCableDriver {
    @(Get-PnpDevice -Class MEDIA -ErrorAction SilentlyContinue | Where-Object {
        @($_.HardwareID) -contains 'VBAudioVACWDM' -or "$($_.FriendlyName)" -like 'VB-Audio Virtual Cable*' }).Count -gt 0
}

# The Windows sound calls PowerShell has no command for: list the playback devices and make one the default. Returned
# as an object so the tests can hand in a fake one.
function Get-PhAudio {
    if (-not ('ParsecHeadless.Audio' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
namespace ParsecHeadless {
    public class PlaybackDevice { public string Id; public string Name; public bool IsDefault; }

    [StructLayout(LayoutKind.Sequential)] struct PropertyKey { public Guid Fmt; public int Pid; }
    [StructLayout(LayoutKind.Sequential)] struct PropVariant { public ushort Vt; public ushort R1, R2, R3; public IntPtr P; public IntPtr P2; }

    [ComImport, Guid("886d8eeb-8cf2-4446-8d02-cdba1dbdcf99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPropertyStore {
        [PreserveSig] int GetCount(out int count);
        [PreserveSig] int GetAt(int index, out PropertyKey key);
        [PreserveSig] int GetValue(ref PropertyKey key, out PropVariant value);
    }
    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDevice {
        [PreserveSig] int Activate(ref Guid iid, int context, IntPtr param, out IntPtr result);
        [PreserveSig] int OpenPropertyStore(int access, out IPropertyStore store);
        [PreserveSig] int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
    }
    [ComImport, Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceCollection {
        [PreserveSig] int GetCount(out int count);
        [PreserveSig] int Item(int index, out IMMDevice device);
    }
    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceEnumerator {
        [PreserveSig] int EnumAudioEndpoints(int flow, int stateMask, out IMMDeviceCollection devices);
        [PreserveSig] int GetDefaultAudioEndpoint(int flow, int role, out IMMDevice device);
    }
    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")] class MMDeviceEnumerator { }

    // The undocumented interface Windows' own sound settings use to set the default device.
    [ComImport, Guid("f8679f50-850a-41cf-9c72-430f290290c8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPolicyConfig {
        [PreserveSig] int GetMixFormat(IntPtr a, IntPtr b);
        [PreserveSig] int GetDeviceFormat(IntPtr a, int b, IntPtr c);
        [PreserveSig] int ResetDeviceFormat(IntPtr a);
        [PreserveSig] int SetDeviceFormat(IntPtr a, IntPtr b, IntPtr c);
        [PreserveSig] int GetProcessingPeriod(IntPtr a, int b, IntPtr c, IntPtr d);
        [PreserveSig] int SetProcessingPeriod(IntPtr a, IntPtr b);
        [PreserveSig] int GetShareMode(IntPtr a, IntPtr b);
        [PreserveSig] int SetShareMode(IntPtr a, IntPtr b);
        [PreserveSig] int GetPropertyValue(IntPtr a, IntPtr b, IntPtr c);
        [PreserveSig] int SetPropertyValue(IntPtr a, IntPtr b, IntPtr c);
        [PreserveSig] int SetDefaultEndpoint([MarshalAs(UnmanagedType.LPWStr)] string id, int role);
    }
    [ComImport, Guid("870af99c-171d-4f9e-af0d-e63df40c2bc9")] class PolicyConfigClient { }

    public class Audio {
        [DllImport("ole32.dll")] static extern int PropVariantClear(ref PropVariant value);
        const int Render = 0, Active = 1, Multimedia = 1, StringType = 31;

        static string Name(IMMDevice device) {
            IPropertyStore store;
            if (device.OpenPropertyStore(0, out store) != 0) return "";
            var key = new PropertyKey(); key.Fmt = new Guid("a45c254e-df1c-4efd-8020-67d146a850e0"); key.Pid = 14;
            PropVariant v;
            if (store.GetValue(ref key, out v) != 0) return "";
            try { return v.Vt == StringType ? Marshal.PtrToStringUni(v.P) : ""; } finally { PropVariantClear(ref v); }
        }

        // The playback devices that are plugged in, and which one is the default.
        public PlaybackDevice[] GetPlaybackDevices() {
            var list = new List<PlaybackDevice>();
            var e = (IMMDeviceEnumerator)new MMDeviceEnumerator();
            string def = null;
            IMMDevice d;
            if (e.GetDefaultAudioEndpoint(Render, Multimedia, out d) == 0) d.GetId(out def);
            IMMDeviceCollection all;
            if (e.EnumAudioEndpoints(Render, Active, out all) != 0) return list.ToArray();
            int n; all.GetCount(out n);
            for (int i = 0; i < n; i++) {
                IMMDevice x; if (all.Item(i, out x) != 0) continue;
                string id; x.GetId(out id);
                list.Add(new PlaybackDevice { Id = id, Name = Name(x), IsDefault = id == def });
            }
            return list.ToArray();
        }

        // Makes a device the default for every role (console, multimedia, communications); returns the HRESULT (0 = done).
        public int SetDefault(string id) {
            var p = (IPolicyConfig)new PolicyConfigClient();
            for (int role = 0; role < 3; role++) { int r = p.SetDefaultEndpoint(id, role); if (r != 0) return r; }
            return 0;
        }
    }
}
'@
    }
    New-Object ParsecHeadless.Audio
}

# The playback devices, each with Id, Name and IsDefault.
function Get-PhPlaybackDevices($Audio) {
    if (-not $Audio) { $Audio = Get-PhAudio }
    @($Audio.GetPlaybackDevices())
}

# The state of the virtual speakers: whether the driver is there, the CABLE Input device (or $null) and the default
# playback device (or $null).
function Get-PhSpeakers($Audio) {
    $devices = @(try { Get-PhPlaybackDevices $Audio } catch { })
    $name = (Get-PhVbCable).Device
    [pscustomobject]@{
        Driver  = [bool](Test-PhVbCableDriver)
        Cable   = @($devices | Where-Object { "$($_.Name)" -like "$name*" })[0]
        Default = @($devices | Where-Object { $_.IsDefault })[0]
    }
}

# Makes CABLE Input the default playback device. Returns $true when it is; $false when the device is not there yet.
function Set-PhSpeakersDefault($Audio) {
    if (-not $Audio) { $Audio = Get-PhAudio }
    $s = Get-PhSpeakers $Audio
    if (-not $s.Cable) {
        Write-Warning $(if ($s.Driver) { 'VB-CABLE is installed, but its CABLE Input device is not there yet. Restart the VM, then click Make default.' }
            else { 'VB-CABLE is not installed.' })
        return $false
    }
    if ($s.Cable.IsDefault) { Write-Host "$($s.Cable.Name) is the default playback device."; return $true }
    $code = $Audio.SetDefault($s.Cable.Id)
    if ($code -ne 0) { throw ("Windows did not make {0} the default playback device (0x{1:X8})." -f $s.Cable.Name, $code) }
    Write-Host "Made $($s.Cable.Name) the default playback device: Parsec now streams the VM's sound."
    $true
}

# Downloads VB-CABLE from vb-audio.com, checks the zip and the author's signature, and runs its setup with its own window
# (its license is shown there). Then makes CABLE Input the default playback device when it is already there.
function Install-PhVbCable($Dependency, $Audio) {
    if (-not $Dependency) { $Dependency = Get-PhVbCable }
    $work = Join-Path ([IO.Path]::GetTempPath()) ("vb-cable-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $work -Force | Out-Null
    try {
        $zip = Join-Path $work $Dependency.FileName
        Write-Host "Downloading $($Dependency.Name) (pack $($Dependency.Version)) by $($Dependency.Author) from vb-audio.com..."
        Invoke-WebRequest -Uri $Dependency.Url -OutFile $zip -UseBasicParsing -ErrorAction Stop
        if (-not (Test-PhSha256 $zip $Dependency.Sha256)) { throw "The download of $($Dependency.Url) does not match its expected SHA-256; it was not run." }
        $dir = Join-Path $work 'pack'
        Expand-Archive -LiteralPath $zip -DestinationPath $dir -Force
        $setup = Join-Path $dir $Dependency.Setup
        if (-not (Test-PhVbCableSignature $setup $Dependency)) { throw "$($Dependency.Setup) is not validly signed by $($Dependency.Signer); it was not run." }
        Write-Host "Running the VB-CABLE setup: click Install Driver in its window. VB-CABLE is donationware: $($Dependency.Website)"
        Start-Process -FilePath $setup -WorkingDirectory $dir -Wait | Out-Null
    } finally {
        Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    }
    if (-not (Test-PhVbCableDriver)) { throw 'The VB-CABLE setup finished, but its driver is not installed (was it cancelled?).' }
    Write-Host 'VB-CABLE is installed.'
    Set-PhSpeakersDefault $Audio | Out-Null
}

# ---------- Status ----------

# What is set up: Parsec, the virtual speakers, ParsecVDA - Always Connected and its service, the driver, the virtual
# display and Hyper-V Video.
function Get-PhStatus {
    $install = Get-PhInstall
    [pscustomobject]@{
        Parsec      = Get-PhParsecClientPath
        Speakers    = Get-PhSpeakers
        Version     = if ($install) { $install.Version } else { $null }
        Service     = Get-PhServiceState
        Driver      = [bool](Test-PhDriverInstalled)
        Display     = $(try { Get-PhVirtualDisplay } catch { $null })
        HyperVVideo = Get-PhHyperVVideoState (Get-PhHyperVVideo)
        Legacy      = (Get-PhLegacyTasks).Count -gt 0
    }
}

# The status lines the Hyper Launchpad Helper window shows. VirtualDisplay starts with "On" exactly when the service runs.
function Format-PhStatus($Status) {
    $parsec = if ($Status.Parsec) { 'Installed' } else { 'Not installed' }
    $name = 'ParsecVDA - Always Connected'
    $service = if ($Status.Service -eq 'Running') { (('On:', $name, $Status.Version, 'is running') | Where-Object { "$_" }) -join ' ' }
        elseif ($Status.Service) { "Off: $name is installed, but its service is $("$($Status.Service)".ToLowerInvariant())" }
        elseif ($Status.Version) { "Off: $name is installed, but its service is missing" }
        else { 'Off' }
    if ($Status.Legacy) { $service += ' (the old auto sign-in setup is still there)' }
    $d = $Status.Display
    $display = if ($d) { 'Virtual display {0}x{1}@{2}{3}' -f $d.Width, $d.Height, $d.Hz, $(if ($d.Primary) { ' (main)' } else { ' (not the main display)' }) }
        elseif ($Status.Driver) { 'No virtual display, driver ready' } else { 'No virtual display, no driver' }
    $display += switch ("$($Status.HyperVVideo)") { 'On' { ', Hyper-V Video on' } 'Off' { ', Hyper-V Video off' } default { '' } }
    $sp = $Status.Speakers
    # SpeakersAction: what the speakers button does ('install', 'default' or $null when there is nothing to do)
    if ($sp.Cable -and $sp.Cable.IsDefault) { $speakers = 'Installed, the default playback device'; $action = $null }
    elseif ($sp.Cable) {
        $speakers = 'Installed, but not the default playback device' + $(if ($sp.Default) { " (that is $($sp.Default.Name))" } else { '' })
        $action = 'default'
    }
    elseif ($sp.Driver) { $speakers = 'Installed: restart the VM, then click Make default'; $action = 'default' }
    else { $speakers = 'Not installed'; $action = 'install' }
    [pscustomobject]@{ Parsec = $parsec; Speakers = $speakers; SpeakersAction = $action; VirtualDisplay = $service; Display = $display }
}

# ---------- Main ----------

function Invoke-PhMain {
    param(
        [switch]$Remove,
        $Dependency,
        $Native,
        $Screen
    )
    $ErrorActionPreference = 'Stop'
    $ProgressPreference = 'SilentlyContinue'                  # Invoke-WebRequest is much slower with its progress bar
    if (-not (Test-PhAdmin)) { throw 'Run this from an elevated PowerShell (Run as administrator).' }

    if ($Remove) {
        if (Uninstall-PhAlwaysConnected) { Write-Host 'Uninstalled ParsecVDA - Always Connected. The Parsec Virtual Display driver is still installed.' }
        else { Write-Host 'ParsecVDA - Always Connected is not installed.' }
        return
    }

    Remove-PhLegacySetup $Native | Out-Null
    Install-PhAlwaysConnected $Dependency | Out-Null
    Start-PhService
    Set-PhVirtualDisplayPrimary $Screen | Out-Null
}

if ($MyInvocation.InvocationName -ne '.') { Invoke-PhMain @PSBoundParameters }
