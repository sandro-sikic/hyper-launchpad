// The launcher of Hyper Launchpad: "Hyper Launchpad.exe". It only exists so that shortcuts, the taskbar and Explorer
// show the app's icon (a .bat file cannot have one). It starts src\HyperLaunchpad.ps1 next to it the same way
// "Hyper Launchpad.bat" does, and exits. Build it with src\tools\Build-Launcher.ps1.
using System;
using System.Diagnostics;
using System.IO;
using System.Windows.Forms;

static class Launcher
{
    [STAThread]
    static void Main(string[] args)
    {
        string root = AppDomain.CurrentDomain.BaseDirectory;
        string script = Path.Combine(root, "src", "HyperLaunchpad.ps1");
        if (!File.Exists(script))
        {
            MessageBox.Show("Could not find " + script + "\n\nKeep Hyper Launchpad.exe next to the src folder.",
                "Hyper Launchpad", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            return;
        }
        ProcessStartInfo psi = new ProcessStartInfo("powershell.exe",
            "-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File \"" + script + "\"");
        psi.WorkingDirectory = root;
        psi.UseShellExecute = false;
        psi.CreateNoWindow = true;
        try { Process.Start(psi); }
        catch (Exception ex)
        {
            MessageBox.Show("Could not start Windows PowerShell.\n\n" + ex.Message, "Hyper Launchpad", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
    }
}
