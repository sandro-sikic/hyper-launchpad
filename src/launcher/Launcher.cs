// The launcher of Hyper-V Manager: "Hyper-V Manager.exe". It only exists so that shortcuts, the taskbar and Explorer
// show the app's icon (a .bat file cannot have one). It starts src\HyperVManager.ps1 next to it the same way
// "Hyper-V Manager.bat" does, and exits. Build it with src\tools\Build-Launcher.ps1.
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
        string script = Path.Combine(root, "src", "HyperVManager.ps1");
        if (!File.Exists(script))
        {
            MessageBox.Show("Could not find " + script + "\n\nKeep Hyper-V Manager.exe next to the src folder.",
                "Hyper-V Manager", MessageBoxButtons.OK, MessageBoxIcon.Warning);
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
            MessageBox.Show("Could not start Windows PowerShell.\n\n" + ex.Message, "Hyper-V Manager", MessageBoxButtons.OK, MessageBoxIcon.Warning);
        }
    }
}
