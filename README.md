# Hyper Launchpad

A small desktop window (PowerShell + Windows Forms) for Hyper-V virtual machines and saved remote connections.

## Install

Each command downloads the [latest release](https://github.com/sandro-sikic/hyper-launchpad/releases/latest); nothing
else (no Git) is needed. Paste it into **PowerShell run as administrator**: both apps run as administrator, so they are
installed where only administrators can change them (see [Security](#security)). Run a command again to update. The
version you have is shown at the bottom of *Settings*.

**Hyper Launchpad (on the host).** Installs the app to `Program Files\HyperLaunchpad` with
`src\tools\Install-HyperLaunchpad.ps1` (settings in `%ProgramData%\HyperLaunchpad`, a Start Menu shortcut), then starts
it. Close the app before updating it.

```powershell
Set-ExecutionPolicy Bypass -Scope Process -Force; $ProgressPreference = 'SilentlyContinue'; $t = "$env:TEMP\hyper-launchpad-setup"; Remove-Item $t, "$t.zip" -Recurse -Force -ErrorAction SilentlyContinue; Invoke-WebRequest https://github.com/sandro-sikic/hyper-launchpad/releases/latest/download/hyper-launchpad.zip -OutFile "$t.zip" -UseBasicParsing; Expand-Archive "$t.zip" $t; & "$t\src\tools\Install-HyperLaunchpad.ps1"; Remove-Item $t, "$t.zip" -Recurse -Force; & "$env:ProgramFiles\HyperLaunchpad\Hyper Launchpad.exe"
```

**Hyper Launchpad Helper (inside a VM).** Installs only the guest window, the
[Hyper Launchpad Helper](#hyper-launchpad-helper-window), to `Program Files\HyperLaunchpadHelper` and starts it.

```powershell
$ProgressPreference = 'SilentlyContinue'; $d = "$env:ProgramFiles\HyperLaunchpadHelper"; $z = "$env:TEMP\hyper-launchpad-helper.zip"; Invoke-WebRequest https://github.com/sandro-sikic/hyper-launchpad/releases/latest/download/hyper-launchpad-helper.zip -OutFile $z -UseBasicParsing; Expand-Archive $z $d -Force; Remove-Item $z; & "$d\Hyper Launchpad Helper.bat"
```

Each release also has `SHA256SUMS.txt` with the SHA-256 of both zips.

## Features

- **Hyper-V VMs:** a live screen preview per VM, and Start / Connect, SSH, Stop and Edit.
  Start runs the VM's pre-launch script, prepares GPU pass-through (GPU partition adapter, a copy of the host GPU
  driver, Remote Desktop tweaks) while the VM is off, boots it, then attaches with Remote Desktop, SSH or the Hyper-V
  console. A checklist button next to the settings gear chooses which VMs are shown.
  Each VM has its own Remote Desktop options in its Edit window, like a saved connection: the user, full screen, all
  monitors, and what is shared (clipboard, microphone, printers, smart cards, security keys, drives).
- **Edit mode:** the button next to the settings gear turns the list into rows. Tick or untick a VM or connection to show
  or hide it, and drag a row by its handle (or anywhere on it but the checkbox) to put it in another place. The order is
  kept for each group, in `config.json`. Click the button again to leave the edit mode.
- **Custom connections:** saved Remote Desktop / SSH hosts with their own screen, sharing (clipboard, microphone,
  printers, drives, ...) and SSH (port, key, agent forwarding) options. Each shows whether it is online with its
  status dot: green when its Remote Desktop port or SSH port answers, grey otherwise. This is checked in the background every
  5 seconds (*Settings > Custom connections*, 0 turns it off), and only while the window is shown, not while it is hidden
  in the tray or minimized.
- **SSH:** opens in the terminal chosen in Settings (Windows Terminal, Command Prompt, PowerShell, WezTerm, ...).
- **Parsec:** a VM or custom connection with a *Parsec peer ID* set in its Edit window (`ParsecPeerId` in `config.json`;
  letters and digits only) gets a red button next to Connect (on a VM, once it is running). It opens
  [Parsec](https://parsec.app) (`parsecd.exe`, from `Program Files\Parsec`, `%APPDATA%\Parsec` or `PATH`) connected to
  that host. Without a peer ID there is no Parsec button.
- **System tray:** closing the window only hides it; right-click the tray icon and choose Quit to exit.
- **Run at startup:** *Settings > Startup* makes a Task Scheduler task, `Hyper Launchpad`, that starts the app with
  administrator rights (and so without a UAC prompt) when you sign in. Turning it off deletes the task. It starts the
  copy whose Settings turned it on; install the app protected first (see Security), since the task gives
  administrator rights to whatever is in that copy's folder.

## Requirements

- Windows 10/11 Pro, Enterprise or Education with the Hyper-V feature on; a GPU that supports GPU-P for pass-through.
- Windows PowerShell 5.1 (built in). The app asks for administrator rights itself (Hyper-V needs them).
- For SSH: the Windows "OpenSSH Client" optional feature (`ssh.exe`).

## Running it

Double-click `Hyper Launchpad.exe` (or `Hyper Launchpad.bat`, which does the same). Starting it again brings the running
window to the front.

To make a shortcut with the app icon (Desktop, taskbar, Start), make it from `Hyper Launchpad.exe`: a shortcut to the
`.bat` always shows the generic batch-file icon. The `.exe` is only a launcher; it starts `src\HyperLaunchpad.ps1` and
must stay next to the `src` folder. Rebuild it after changing the icon with `src\tools\Build-Launcher.ps1`.

## Settings and data

Everything is in one file, `config.json`, in the repository root next to `Hyper Launchpad.bat` (created on first run). It is written by the window;
you can also edit it by hand while the app is closed.

| Section       | What it holds |
|---------------|---------------|
| `Version`     | the file format version |
| `Settings`    | every tunable value (GPU filter, Remote Desktop options, SSH defaults and terminal, timeouts, ...) |
| `Vms`         | per VM: `PreLaunchScript`, `Gpu` switch, `ParsecPeerId`, `SshUser`/`SshPort`/`SshKeyFile`/`SshForwardAgent`, the Remote Desktop options (`RdpUser`, `Fullscreen`, `Multimon`, `Clipboard`, `Microphone`, `Printers`, `Smartcards`, `Webauthn`, `Drives`), `Hidden`, `Order` |
| `Connections` | the saved custom connections |
| `GpuCache`    | the host GPU driver file scan, refreshed when the driver changes |

Problems that the window cannot show right away are logged to `%TEMP%\hyper-launchpad-error.log`.

## Security

The app runs as administrator, and so does everything it loads: its scripts, `config.json` and the pre-launch scripts
named in it. In a folder your normal account can write to, any program running as you could change those files and
have its code run as administrator.

- **Install it protected:** from an elevated PowerShell run `src\tools\Install-HyperLaunchpad.ps1`. It copies the program to
  `Program Files\HyperLaunchpad` and keeps `config.json` in `%ProgramData%\HyperLaunchpad`; both can only be changed by
  administrators. `src\tools\Uninstall-HyperLaunchpad.ps1` undoes it (`-RemoveSettings`, `-RemoveCertificate`).
- **Settings > Security** shows whether this copy is protected, and has *Only run protected pre-launch scripts*
  (refuses a script, or a script folder, that non-administrators can change).
- **Remote Desktop signing** makes this PC trust a local certificate (`CN=GPU-P Launcher (local RDP signing)`) so
  Windows skips its publisher warning. *Settings > Security > Signing certificate > Remove* undoes that.
- Host names, user names and key paths are checked for characters that a shell or terminal could misread before an
  SSH session starts.

## Parsec in a VM (virtual display)

Parsec needs a display to show. A VM only has the Hyper-V monitor, whose resolution cannot follow the Parsec client.
[ParsecVDA - Always Connected](https://github.com/timminator/ParsecVDA-Always-Connected) is a Windows service that adds
a [Parsec VDD](https://github.com/nomi-san/parsec-vdd) virtual display at boot, before anybody signs in, next to the
Hyper-V monitor, and adds it again after sleep or a driver crash. `src\guest\Enable-ParsecHeadless.ps1` sets it up. Run
it **inside the VM**, from an elevated PowerShell:

```powershell
.\Enable-ParsecHeadless.ps1             # install it and make the Parsec display the main display
.\Enable-ParsecHeadless.ps1 -Remove     # uninstall it (the driver stays installed)
```

It:

1. removes what older versions of this script set up, when it is there: the tasks *Parsec VDD (headless)* and *Parsec
   VDD (resolution)*, auto sign-in and its saved password, and the "only allow Windows Hello sign-in" change. It turns
   the **Microsoft Hyper-V Video** adapter back on if they turned it off;
2. installs ParsecVDA - Always Connected (the pinned release below). Its installer is self-signed, so its signature
   proves nothing: the download is refused unless its SHA-256 matches. The installer also installs the Parsec Virtual
   Display driver; that step is skipped when the driver is there;
3. gives its folder (`Program Files\ParsecVDA - Always Connected`) the usual Program Files permissions. Its installer
   lets Everyone change that folder, while the service runs from it as SYSTEM;
4. makes sure the service *ParsecVDA - Always Connected* (`ParsecVDAAC`) starts with Windows and is running;
5. makes the Parsec virtual display the main display, so Parsec and the sign-in screen use it. This only works from a
   signed-in desktop (the helper window below); Windows keeps it for the next boots. Otherwise do it once in
   *Settings > Display*.

Nobody has to sign in: Parsec can connect at the Windows sign-in screen. Remote Desktop and the Hyper-V console keep
working as before. In Parsec on the VM, keep *Settings > Host > Fallback to Virtual Display* off (the service adds the
display) and *Privacy Mode* off (Parsec VDD does not work with it).

From the host it can also run through PowerShell Direct (step 5 is then skipped):
`Invoke-Command -VMName <vm> -Credential (Get-Credential) -FilePath .\src\guest\Enable-ParsecHeadless.ps1`.

### Hyper Launchpad Helper (window)

`src\guest\Hyper Launchpad Helper.bat` opens a small window that does the same with buttons. Install it with the [guest command](#install), or copy the `src\guest` folder into the VM
and run the .bat file there. It asks for administrator rights itself.

- **Parsec > Download and install:** downloads the installer from `builds.parsec.app` and runs it, but only when it is validly
  signed by Parsec (its publisher is Unity Technologies SF, which owns Parsec).
- **Virtual speakers > Download and install:** installs VB-CABLE for sound (see [Sound in Parsec](#sound-in-parsec-vb-cable)),
  then makes its *CABLE Input* the default playback device. When the device only shows after a restart, the button
  becomes **Make default**.
- **Virtual display switch:** on runs the steps above; off uninstalls ParsecVDA - Always Connected.

Each card shows what is installed (the virtual display card also shows the display's mode, whether it is the main
display, and whether Hyper-V Video is on), and a log at the bottom shows each step.

### Sound in Parsec (VB-CABLE)

Parsec streams what the VM's default playback device plays, and a Hyper-V VM has none that stays plugged in: *Remote
Audio* only exists inside a Remote Desktop session, *Parsec Virtual Audio* is only a microphone, and *Steam Streaming
Speakers* only work while Steam streams. A virtual audio cable gives it one.

**VB-CABLE** (VB-Audio Virtual Cable) is made by **VB-Audio Software (Vincent Burel)**: <https://vb-cable.com>. It is
**donationware**; if it is useful to you, please support the author there. Its license allows sharing the package as
is, but not building it into another installer, so Hyper Launchpad does not ship or silently install it: the helper
downloads the official package from `download.vb-audio.com` when you click, checks its SHA-256 and that its setup is
validly signed by the author (BUREL VINCENT), and runs that setup with its own window, where you install it. Afterwards
it makes *CABLE Input* the default playback device, so its sound goes to Parsec. VB-CABLE asks for a restart to finish
installing; if *CABLE Input* only shows after it, click **Make default** then. To remove it, run its setup again and
choose *Remove Driver*.

### Dependencies

| Dependency | Version | Pinned in |
|------------|---------|-----------|
| [ParsecVDA - Always Connected](https://github.com/timminator/ParsecVDA-Always-Connected) (`ParsecVDA.-.Always.Connected-v1.4.1-setup-x64.exe`, which brings the Parsec VDD driver setup) | 1.4.1 | `Get-PhDependency` in `src\guest\Enable-ParsecHeadless.ps1` (URL and SHA-256; the download is refused if it does not match) |
| [VB-CABLE](https://vb-cable.com) by VB-Audio Software (Vincent Burel), donationware (`VBCABLE_Driver_Pack46.zip`, setup signed by BUREL VINCENT) | Pack 46 | `Get-PhVbCable` in `src\guest\Enable-ParsecHeadless.ps1` (URL and SHA-256; the setup must also be signed by its author) |

To update one, change its version, URL, file name and SHA-256 there together.
## Tests

The tests need **PowerShell 7** (`pwsh`) and **Pester 5** (Windows ships Pester 3):

```powershell
Install-Module Pester -MinimumVersion 5.0 -Scope CurrentUser -SkipPublisherCheck
pwsh -File src\tests\Run-Tests.ps1
```

All tests must pass and coverage of `HyperLaunchpad.Core.ps1`, `HyperLaunchpad.Platform.ps1`,
`HyperLaunchpad.UiLogic.ps1`, `guest\Enable-ParsecHeadless.ps1` and `tools\Build-Release.ps1` must be 100%. To enforce that when committing: `git config core.hooksPath .githooks`.

## Releasing

The version is in the `VERSION` file (it starts at 1.0.0). To release a new one:

```powershell
Set-Content VERSION 1.1.0; git commit -am "chore: release 1.1.0"; git tag v1.1.0; git push origin main v1.1.0
```

Pushing the tag runs the *Release* workflow (`.github\workflows\release.yml`) on GitHub. It checks that the tag matches
`VERSION`, then runs the tests with coverage. If they all pass, it builds the files with `src\tools\Build-Release.ps1`
and publishes a GitHub release with `hyper-launchpad.zip`, `hyper-launchpad-helper.zip` and `SHA256SUMS.txt`. If the
tests fail, nothing is released. To build the same files locally: `pwsh -File src\tools\Build-Release.ps1` (into `dist\`).

## Layout

The repository root holds only `Hyper Launchpad.exe` and `.bat` (the launchers), this README, `VERSION`, `config.json`
(your settings, not committed), the git files (`.gitignore`, `.gitattributes`, `.githooks\`, `.github\` with the release
workflow) and the `src` folder:

| Path (in `src\`) | What it is |
|------|------------|
| `HyperLaunchpad.ps1` | entry point: elevation, single instance, theme |
| `HyperLaunchpad.Core.ps1` | the logic without a window: config, GPU-P, VM start/stop, Remote Desktop, SSH, terminals |
| `HyperLaunchpad.Platform.ps1` | thin wrappers around Windows-only .NET calls (so the rest can be tested) |
| `HyperLaunchpad.UiLogic.ps1` | the window's logic without Windows Forms: model, buttons, validation |
| `ui\Ui.Base.ps1`, `ui\Ui.MainWindow.ps1` | controls, background jobs, the window, Settings and the edit dialogs |
| `assets\icon.ico` | the app icon (`tools\New-AppIcon.ps1` draws it) |
| `launcher\Launcher.cs` | the source of `Hyper Launchpad.exe` (`tools\Build-Launcher.ps1` builds it) |
| `tools\` | install, uninstall, icon, launcher and release (`Build-Release.ps1`) scripts |
| `guest\` | scripts to run inside a VM: `Enable-ParsecHeadless.ps1` and the Hyper Launchpad Helper window (`HyperLaunchpadHelper.ps1`, `Hyper Launchpad Helper.bat`) |
| `tests\` | Pester tests |
