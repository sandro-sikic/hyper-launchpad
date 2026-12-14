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

## Parsec in a VM (headless)

[Parsec VDD](https://github.com/nomi-san/parsec-vdd) gives a VM virtual displays for Parsec, but its app only runs once a
user is signed in ("Headless before user login" in its README). `src\guest\Enable-ParsecHeadless.ps1` sets a VM up for
that. Run it **inside the VM**, from an elevated PowerShell:

```powershell
.\Enable-ParsecHeadless.ps1                                # asks for the account to sign in automatically
.\Enable-ParsecHeadless.ps1 -Resolution 2560x1440@60       # also sets the resolution of the virtual display
.\Enable-ParsecHeadless.ps1 -Remove                        # undo it (the app and the driver stay installed)
```

It:

1. installs the dependency, Parsec VDD (the pinned release below), to `Program Files\ParsecVDisplay`, and its driver;
2. allows password sign-in (turns off "only allow Windows Hello sign-in", which blocks auto sign-in);
3. turns on auto sign-in for the account; the password is kept as an LSA secret, as Sysinternals Autologon does, not in
   plain text in the registry;
4. registers the Task Scheduler task *Parsec VDD (headless)*. It starts the app in the tray when that user signs in, and
   starts it again within a minute if it stops. It also turns on the app's *Fallback display* and *Keep screen on*;
5. turns off the **Microsoft Hyper-V Video** adapter inside Windows. The app's *Fallback display* only adds a virtual
   display when Windows has no monitor at all, and the Hyper-V monitor always counts as one, so without this step no
   virtual display is ever added. With it off, the Parsec virtual display is the only monitor from sign-in on, whether
   or not anybody connects, and Parsec finds it ready;
6. saves the resolution given with `-Resolution` (one of the driver's built-in modes, `WIDTHxHEIGHT@HZ`, e.g.
   `1920x1080@60` or `3840x2160@144`) and registers the task *Parsec VDD (resolution)*. At each sign-in it runs a copy
   of the script saved next to the app with `-ApplyResolution`: it waits for the virtual display and sets that mode.
   Without `-Resolution`, a resolution saved before is kept (it is in `HKLM\SOFTWARE\HyperLaunchpad\ParsecVdd`).

**What still works with Hyper-V Video off:** Remote Desktop (Hyper Launchpad's Connect button) and Hyper-V Enhanced
Session bring their own display and are not affected. Only the basic Hyper-V console (VMConnect without Enhanced
Session) stays black once Windows has started; the boot screen still shows. Use `-KeepHyperVVideo` to leave the adapter
on (then no virtual display is added by itself). `-Remove` turns it back on. If Windows cannot be reached any other
way, turn it back on from the host:
`Invoke-Command -VMName <vm> -Credential (Get-Credential) { Get-PnpDevice -FriendlyName 'Microsoft Hyper-V Video' | Enable-PnpDevice -Confirm:$false }`.

Keep Parsec's *Privacy Mode* off: Parsec VDD does not work with it (see the Parsec VDD README).

From the host it can also run through PowerShell Direct:
`Invoke-Command -VMName <vm> -Credential (Get-Credential) -FilePath .\src\guest\Enable-ParsecHeadless.ps1 -ArgumentList (Get-Credential)`.
The first credential signs in to the VM, and the second is the account to sign in automatically.

### Hyper Launchpad Helper (window)

`src\guest\Hyper Launchpad Helper.bat` opens a small window that does the same with buttons. Install it with the [guest command](#install), or copy the `src\guest` folder into the VM
and run the .bat file there. It asks for administrator rights itself.

- **Parsec > Download and install:** downloads the installer from `builds.parsec.app` and runs it, but only when it is validly
  signed by Parsec (its publisher is Unity Technologies SF, which owns Parsec).
- **Parsec VDD > Download and install:** installs the newest Parsec VDD release from GitHub. It uses the SHA-256 that GitHub
  publishes when there is one. A newer copy that is already installed is never replaced by an older one.
- **Headless mode switch:** on runs the steps above and asks for the account to sign in automatically; off undoes them.
- **Resolution and Hz lists:** the resolutions and refresh rates the Parsec VDD driver has. Turning headless mode on uses
  the chosen one. While it is on, a new choice is saved and set on the virtual display in the background.

Each card shows what is installed and set up (the headless card also shows the virtual display's current mode and
whether Hyper-V Video is on), and a log at the bottom shows each step.
Auto sign-in means anyone who can open the VM's console gets that user's desktop. On a Hyper-V host, only the host's
administrators can open it.

### Dependencies

| Dependency | Version | Pinned in |
|------------|---------|-----------|
| [Parsec VDD](https://github.com/nomi-san/parsec-vdd) (`ParsecVDisplay-v0.45-portable.zip`: the app and the signed driver setup `parsec-vdd-0.45.0.0.exe`) | 0.45.1 | `Get-PhDependency` in `src\guest\Enable-ParsecHeadless.ps1` (URL and SHA-256; the download is refused if it does not match) |

To update it, change the version, URL, file names and SHA-256 there together.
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
