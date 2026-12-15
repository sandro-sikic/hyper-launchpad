#Requires -Version 5.1
<#
.SYNOPSIS
    Hyper Launchpad Helper: a small window, run INSIDE a VM, to set it up for Parsec.

.DESCRIPTION
    - Parsec: downloads the installer from parsec.app and runs it (only when it is signed by Parsec).
    - Virtual speakers: downloads VB-CABLE (VB-Audio Virtual Cable, donationware by VB-Audio Software / Vincent Burel,
      https://vb-cable.com) from vb-audio.com, runs its setup in its own window, and makes its CABLE Input the default
      playback device, so Parsec has sound to stream.
    - Virtual display switch: on = installs ParsecVDA - Always Connected (a service that adds a Parsec virtual display
      at boot, before anybody signs in) with the Parsec Virtual Display driver, and makes that display the main one;
      off = uninstalls it (the driver stays). See Enable-ParsecHeadless.ps1, which does the work.

    Start it with "Hyper Launchpad Helper.bat" next to this file. It asks for administrator rights itself.

.PARAMETER Shot
    Draw the window into this PNG file and exit (no administrator rights needed; nothing is changed).
#>
param([string]$Shot)

$guestScript = Join-Path $PSScriptRoot 'Enable-ParsecHeadless.ps1'
. $guestScript

# Installing the service and the driver needs administrator rights: start again elevated
if (-not $Shot -and -not (Test-PhAdmin)) {
    try {
        Start-Process -FilePath (Get-Process -Id $PID).Path -Verb RunAs -ArgumentList @(
            '-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', "`"$PSCommandPath`"")
    } catch { }                                                      # the user said no to the elevation prompt
    return
}

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

if (-not ('PhSwitch' -as [type])) {
    Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Runtime.InteropServices;
using System.Windows.Forms;

public static class PhWin {
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);
    public static void DarkTitle(IntPtr hwnd) { int on = 1; DwmSetWindowAttribute(hwnd, 20, ref on, 4); }
}

// An on/off switch. Clicking it does not flip it: the owner sets Checked once the change is really made.
public class PhSwitch : Control {
    public bool Checked;
    public Color OnColor = Color.Orange, OffColor = Color.Gray, KnobColor = Color.White;
    public PhSwitch() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer |
                 ControlStyles.ResizeRedraw | ControlStyles.SupportsTransparentBackColor, true);
        Cursor = Cursors.Hand;
        Size = new Size(46, 24);
    }
    protected override void OnEnabledChanged(EventArgs e) { base.OnEnabledChanged(e); Invalidate(); }
    protected override void OnPaint(PaintEventArgs e) {
        var g = e.Graphics;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        var r = new RectangleF(0.5f, 0.5f, Width - 1.5f, Height - 1.5f);
        float d = r.Height;
        using (var path = new GraphicsPath()) {
            path.AddArc(r.X, r.Y, d, d, 90, 180);
            path.AddArc(r.Right - d, r.Y, d, d, 270, 180);
            path.CloseFigure();
            Color track = Checked ? OnColor : OffColor;
            if (!Enabled) track = Color.FromArgb(110, track);
            using (var b = new SolidBrush(track)) g.FillPath(b, path);
        }
        float k = d - 6;
        float x = Checked ? r.Right - k - 3 : r.X + 3;
        using (var b = new SolidBrush(Enabled ? KnobColor : Color.FromArgb(160, KnobColor))) g.FillEllipse(b, x, r.Y + 3, k, k);
    }
}
'@
}
if (-not $Shot) { [void][PhWin]::SetProcessDPIAware() }

# Single instance
$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, 'Global\HyperLaunchpadHelper-GUI', [ref]$createdNew)
if (-not $createdNew -and -not $Shot) { return }

function Clr([string]$Hex) { [System.Drawing.ColorTranslator]::FromHtml($Hex) }
# Amber Charcoal, like Hyper Launchpad
$T = @{
    Back = (Clr '#161411'); Surface = (Clr '#1f1c17'); Surface2 = (Clr '#2d2921'); Border = (Clr '#36312a'); Field = (Clr '#12100d')
    Text = (Clr '#f1ece2'); Muted = (Clr '#9a917f'); Accent = (Clr '#f5a524'); AccentFg = (Clr '#2a1c00'); Off = (Clr '#4a443a')
}
$font = New-Object System.Drawing.Font('Segoe UI', 9)
$fontBold = New-Object System.Drawing.Font('Segoe UI Semibold', 10)
$fontTitle = New-Object System.Drawing.Font('Segoe UI Semibold', 14)
$fontLog = New-Object System.Drawing.Font('Consolas', 8.5)

$form = New-Object System.Windows.Forms.Form
$form.SuspendLayout()
$form.AutoScaleDimensions = New-Object System.Drawing.SizeF(96, 96)
$form.AutoScaleMode = 'Dpi'
$form.Text = 'Hyper Launchpad Helper'
$form.ClientSize = New-Object System.Drawing.Size(460, 560)
$form.FormBorderStyle = 'FixedSingle'
$form.MaximizeBox = $false
$form.StartPosition = 'CenterScreen'
$form.BackColor = $T.Back
$form.ForeColor = $T.Text
$form.Font = $font

function New-Label([string]$Text, [int]$X, [int]$Y, [int]$W, [int]$H, $Font, $Color, $Parent) {
    $l = New-Object System.Windows.Forms.Label
    $l.Text = $Text; $l.SetBounds($X, $Y, $W, $H); $l.Font = $Font; $l.ForeColor = $Color; $l.BackColor = [System.Drawing.Color]::Transparent
    $l.AutoEllipsis = $true
    $Parent.Controls.Add($l)
    $l
}

function New-Card([int]$Top, [string]$Title, [int]$Height = 78) {
    $p = New-Object System.Windows.Forms.Panel
    $p.SetBounds(16, $Top, 428, $Height); $p.BackColor = $T.Surface
    $p.Add_Paint({ param($s, $e)
        $pen = New-Object System.Drawing.Pen($T.Border)
        $e.Graphics.DrawRectangle($pen, 0, 0, $s.Width - 1, $s.Height - 1); $pen.Dispose() })
    $form.Controls.Add($p)
    [void](New-Label $Title 14 12 232 22 $fontBold $T.Text $p)      # ends before the button at x 254, or it covers its corner
    $status = New-Label '' 14 38 232 34 $font $T.Muted $p
    @{ Panel = $p; Status = $status }
}

function New-ActionButton([string]$Text, $Card) {
    $b = New-Object System.Windows.Forms.Button
    $b.Text = $Text; $b.SetBounds(254, 23, 160, 32)
    $b.FlatStyle = 'Flat'; $b.FlatAppearance.BorderSize = 0
    $b.BackColor = $T.Accent; $b.ForeColor = $T.AccentFg; $b.Font = $fontBold; $b.Cursor = 'Hand'
    $b.FlatAppearance.MouseOverBackColor = (Clr '#ffb83d'); $b.FlatAppearance.MouseDownBackColor = (Clr '#d98e14')
    $Card.Panel.Controls.Add($b)
    $b
}

[void](New-Label 'Hyper Launchpad Helper' 16 14 300 30 $fontTitle $T.Text $form)
[void](New-Label 'Parsec, sound and a virtual display for this VM' 17 44 400 20 $font $T.Muted $form)

$parsecCard = New-Card 76 'Parsec'
$parsecButton = New-ActionButton 'Download and install' $parsecCard

# Virtual speakers, with the attribution VB-CABLE's license asks for (its origin, and that it is donationware)
$speakersCard = New-Card 164 'Virtual speakers' 114
$speakersButton = New-ActionButton 'Download and install' $speakersCard
$credit = New-Object System.Windows.Forms.LinkLabel
$credit.Text = 'VB-CABLE by VB-Audio Software (Vincent Burel), vb-cable.com. Donationware: support the author.'
$credit.SetBounds(14, 70, 400, 38); $credit.Font = $font; $credit.BackColor = [System.Drawing.Color]::Transparent
$credit.ForeColor = $T.Muted; $credit.LinkColor = $T.Accent; $credit.ActiveLinkColor = (Clr '#ffb83d'); $credit.VisitedLinkColor = $T.Accent
$credit.LinkArea = New-Object System.Windows.Forms.LinkArea($credit.Text.IndexOf('vb-cable.com'), 'vb-cable.com'.Length)
$credit.Add_LinkClicked({ Start-Process 'https://vb-cable.com' })
$speakersCard.Panel.Controls.Add($credit)

$displayCard = New-Card 290 'Virtual display' 108
$switch = New-Object PhSwitch
$switch.SetBounds(368, 27, 46, 24)
$switch.OnColor = $T.Accent; $switch.OffColor = $T.Off; $switch.KnobColor = $T.Text
$displayCard.Panel.Controls.Add($switch)
$displayCard.Status.Width = 340
$displayStatus = New-Label '' 14 76 400 22 $font $T.Muted $displayCard.Panel

$log = New-Object System.Windows.Forms.TextBox
$log.Multiline = $true; $log.ReadOnly = $true; $log.ScrollBars = 'Vertical'; $log.BorderStyle = 'None'
$log.BackColor = $T.Field; $log.ForeColor = $T.Muted; $log.Font = $fontLog
$log.SetBounds(16, 414, 428, 130)
$form.Controls.Add($log)
$form.ResumeLayout($false)

function Add-Log([string]$Line) {
    $log.AppendText(("[{0:HH:mm:ss}] {1}" -f (Get-Date), $Line) + [Environment]::NewLine)
}

function Update-Status {
    $text = Format-PhStatus (Get-PhStatus)
    $parsecCard.Status.Text = $text.Parsec
    $speakersCard.Status.Text = $text.Speakers
    $script:SpeakersAction = $text.SpeakersAction
    $speakersButton.Text = if ($text.SpeakersAction -eq 'default') { 'Make default' } else { 'Download and install' }
    $speakersButton.Visible = [bool]$text.SpeakersAction
    $displayCard.Status.Text = $text.VirtualDisplay
    $displayStatus.Text = $text.Display
    $switch.Checked = $text.VirtualDisplay.StartsWith('On')
    $switch.Invalidate()
}

function Set-Busy([bool]$Busy) {
    $script:Busy = $Busy
    foreach ($c in $parsecButton, $speakersButton, $switch) { $c.Enabled = -not $Busy }
    $form.UseWaitCursor = $Busy
}

# Runs one action of Enable-ParsecHeadless.ps1 in the background, so the window stays responsive, and copies what it
# prints into the log.
$script:Job = $null
function Start-PhJob([string]$Title, [string]$Action, [hashtable]$Params = @{}) {
    Set-Busy $true
    Add-Log $Title
    $runner = {
        param($GuestScript, $Action, $Params)
        $ErrorActionPreference = 'Stop'
        $ProgressPreference = 'SilentlyContinue'              # Invoke-WebRequest is much slower with its progress bar
        . $GuestScript
        & ([scriptblock]::Create($Action)) @Params
    }
    $ps = [powershell]::Create()
    [void]$ps.AddScript($runner.ToString()).AddArgument($guestScript).AddArgument($Action).AddArgument($Params)
    $script:Job = @{ Ps = $ps; Handle = $ps.BeginInvoke(); Info = 0; Warn = 0 }
    $timer.Start()
}

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 200
$timer.Add_Tick({
    $j = $script:Job
    if (-not $j) { $timer.Stop(); return }
    $s = $j.Ps.Streams
    while ($j.Info -lt $s.Information.Count) { Add-Log "$($s.Information[$j.Info].MessageData)"; $j.Info++ }
    while ($j.Warn -lt $s.Warning.Count) { Add-Log "Warning: $($s.Warning[$j.Warn].Message)"; $j.Warn++ }
    if (-not $j.Handle.IsCompleted) { return }
    $timer.Stop()
    try {
        [void]$j.Ps.EndInvoke($j.Handle)
        Add-Log 'Done.'
    } catch {
        $e = $_.Exception; while ($e.InnerException) { $e = $e.InnerException }
        Add-Log "Failed: $($e.Message)"
    } finally {
        $j.Ps.Dispose()
        $script:Job = $null
        try { Update-Status } catch { Add-Log "Could not read the status: $($_.Exception.Message)" }
        Set-Busy $false
    }
})

$parsecButton.Add_Click({
    Start-PhJob 'Downloading Parsec from parsec.app...' 'Install-PhParsecClient'
})

$speakersButton.Add_Click({
    if ($script:SpeakersAction -eq 'default') { Start-PhJob 'Making CABLE Input the default playback device...' 'Set-PhSpeakersDefault | Out-Null' }
    else { Start-PhJob 'Installing VB-CABLE (VB-Audio Software, vb-cable.com)...' 'Install-PhVbCable' }
})

$switch.Add_Click({
    if ($script:Busy) { return }
    if ($switch.Checked) {
        $answer = [System.Windows.Forms.MessageBox]::Show($form,
            "Turn the virtual display off?`n`nParsecVDA - Always Connected is uninstalled, so there is no Parsec virtual display after the next restart. The driver stays installed.",
            'Hyper Launchpad Helper', 'YesNo', 'Question')
        if ($answer -ne 'Yes') { return }
        Start-PhJob 'Turning the virtual display off...' 'Invoke-PhMain -Remove'
    } else {
        Start-PhJob 'Turning the virtual display on...' 'Invoke-PhMain'
    }
})

$form.Add_HandleCreated({ try { [PhWin]::DarkTitle($form.Handle) } catch { } })
$form.Add_Shown({
    try { Update-Status } catch { Add-Log "Could not read the status: $($_.Exception.Message)" }
    Add-Log 'Ready.'
})

if ($Shot) {
    $form.StartPosition = 'Manual'; $form.Location = New-Object System.Drawing.Point(-3000, -3000)
    $form.ShowInTaskbar = $false
    $form.Show(); [System.Windows.Forms.Application]::DoEvents()
    $bmp = New-Object System.Drawing.Bitmap($form.Width, $form.Height)
    $form.DrawToBitmap($bmp, (New-Object System.Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
    $bmp.Save($Shot, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose(); $form.Close()
} else {
    [void]$form.ShowDialog()
}
$mutex.ReleaseMutex()
