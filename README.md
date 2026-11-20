# Hyper-V Manager

A small desktop window (PowerShell + Windows Forms) for Hyper-V virtual machines and saved remote connections.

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
- **System tray:** closing the window only hides it; right-click the tray icon and choose Quit to exit.

## Requirements

- Windows 10/11 Pro, Enterprise or Education with the Hyper-V feature on; a GPU that supports GPU-P for pass-through.
- Windows PowerShell 5.1 (built in). The app asks for administrator rights itself (Hyper-V needs them).
- For SSH: the Windows "OpenSSH Client" optional feature (`ssh.exe`).

## Running it

Double-click `Hyper-V Manager.exe` (or `Hyper-V Manager.bat`, which does the same). Starting it again brings the running
window to the front.

To make a shortcut with the app icon (Desktop, taskbar, Start), make it from `Hyper-V Manager.exe`: a shortcut to the
`.bat` always shows the generic batch-file icon. The `.exe` is only a launcher; it starts `src\HyperVManager.ps1` and
must stay next to the `src` folder. Rebuild it after changing the icon with `src\tools\Build-Launcher.ps1`.

## Settings and data

Everything is in one file, `config.json`, in the repository root next to `Hyper-V Manager.bat` (created on first run). It is written by the window;
you can also edit it by hand while the app is closed.

| Section       | What it holds |
|---------------|---------------|
| `Version`     | the file format version |
| `Settings`    | every tunable value (GPU filter, Remote Desktop options, SSH defaults and terminal, timeouts, ...) |
| `Vms`         | per VM: `PreLaunchScript`, `Gpu` switch, `SshUser`/`SshPort`/`SshKeyFile`/`SshForwardAgent`, the Remote Desktop options (`RdpUser`, `Fullscreen`, `Multimon`, `Clipboard`, `Microphone`, `Printers`, `Smartcards`, `Webauthn`, `Drives`), `Hidden`, `Order` |
| `Connections` | the saved custom connections |
| `GpuCache`    | the host GPU driver file scan, refreshed when the driver changes |

Problems that the window cannot show right away are logged to `%TEMP%\hvm-ui-error.log`.

## Security

The app runs as administrator, and so does everything it loads: its scripts, `config.json` and the pre-launch scripts
named in it. In a folder your normal account can write to, any program running as you could change those files and
have its code run as administrator.

- **Install it protected:** from an elevated PowerShell run `src\tools\Install-HyperVManager.ps1`. It copies the program to
  `Program Files\HyperVManager` and keeps `config.json` in `%ProgramData%\HyperVManager`; both can only be changed by
  administrators. `src\tools\Uninstall-HyperVManager.ps1` undoes it (`-RemoveSettings`, `-RemoveCertificate`).
- **Settings > Security** shows whether this copy is protected, and has *Only run protected pre-launch scripts*
  (refuses a script, or a script folder, that non-administrators can change).
- **Remote Desktop signing** makes this PC trust a local certificate (`CN=GPU-P Launcher (local RDP signing)`) so
  Windows skips its publisher warning. *Settings > Security > Signing certificate > Remove* undoes that.
- Host names, user names and key paths are checked for characters that a shell or terminal could misread before an
  SSH session starts.

## Tests

The tests need **PowerShell 7** (`pwsh`) and **Pester 5** (Windows ships Pester 3):

```powershell
Install-Module Pester -MinimumVersion 5.0 -Scope CurrentUser -SkipPublisherCheck
pwsh -File src\tests\Run-Tests.ps1
```

All tests must pass and coverage of `HyperVManager.Core.ps1`, `HyperVManager.Platform.ps1` and
`HyperVManager.UiLogic.ps1` must be 100%. To enforce that when committing: `git config core.hooksPath .githooks`.

## Layout

The repository root holds only `Hyper-V Manager.exe` and `.bat` (the launchers), this README, `config.json` (your settings,
not committed), the git files (`.gitignore`, `.gitattributes`, `.githooks\`) and the `src` folder:

| Path (in `src\`) | What it is |
|------|------------|
| `HyperVManager.ps1` | entry point: elevation, single instance, theme |
| `HyperVManager.Core.ps1` | the logic without a window: config, GPU-P, VM start/stop, Remote Desktop, SSH, terminals |
| `HyperVManager.Platform.ps1` | thin wrappers around Windows-only .NET calls (so the rest can be tested) |
| `HyperVManager.UiLogic.ps1` | the window's logic without Windows Forms: model, buttons, validation |
| `ui\Ui.Base.ps1`, `ui\Ui.MainWindow.ps1` | controls, background jobs, the window, Settings and the edit dialogs |
| `assets\icon.ico` | the app icon (`tools\New-AppIcon.ps1` draws it) |
| `launcher\Launcher.cs` | the source of `Hyper-V Manager.exe` (`tools\Build-Launcher.ps1` builds it) |
| `tools\` | install, uninstall, icon and launcher scripts |
| `tests\` | Pester tests |
