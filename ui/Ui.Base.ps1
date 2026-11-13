# Base of the Hyper-V Manager window: custom controls, data model, actions and the app loop (no layout in here).
#
# Model:   Hyper-V group  = VMs from Get-VM        -> buttons: Start/Connect (key 'on'), SSH ('ssh'), Stop (key 'off'), Edit
#          Custom group   = saved connections (RDP + SSH) -> buttons: Connect ('connect' = RDP), SSH ('ssh'), Edit (Edit has Delete)
#          Create button  = key 'create' (opens the "new connection" dialog)
# Saved connections and per-VM settings live in config.json (see HyperVManager.Core.ps1).
# Ui.MainWindow.ps1 defines `function Render($model)` and calls Start-UiApp.
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$script:UiRoot = Split-Path -Parent $PSScriptRoot
. (Join-Path $script:UiRoot 'HyperVManager.Platform.ps1')
. (Join-Path $script:UiRoot 'HyperVManager.Core.ps1')

if (-not ('HvmButton' -as [type])) {
    Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Windows.Forms;

public static class HvmGfx {
    public static GraphicsPath Round(Rectangle r, int rad) {
        GraphicsPath p = new GraphicsPath();
        if (rad <= 0) { p.AddRectangle(r); return p; }
        int d = rad * 2;
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }
}

public class HvmButton : Control {
    public Color Fill = Color.FromArgb(70, 70, 70);
    public Color TextColor = Color.White;
    public Color BorderColor = Color.Empty;
    public Color DisabledFill = Color.FromArgb(220, 220, 220);
    public Color DisabledText = Color.Gray;
    public Color CornerColor = Color.Empty;
    public int Radius = 6;
    public bool LeftAlign = false;
    public int PadLeft = 10;
    public string Icon = "";
    public Font IconFont = null;
    public int IconGap = 8;
    bool hover, down;

    public HvmButton() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                 ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        Cursor = Cursors.Hand;
    }
    protected override void OnMouseEnter(EventArgs e) { hover = true; Invalidate(); base.OnMouseEnter(e); }
    protected override void OnMouseLeave(EventArgs e) { hover = false; down = false; Invalidate(); base.OnMouseLeave(e); }
    protected override void OnMouseDown(MouseEventArgs e) { down = true; Invalidate(); base.OnMouseDown(e); }
    protected override void OnMouseUp(MouseEventArgs e) { down = false; Invalidate(); base.OnMouseUp(e); }
    protected override void OnEnabledChanged(EventArgs e) { Invalidate(); base.OnEnabledChanged(e); }

    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics;
        Color corner = CornerColor.IsEmpty ? (Parent != null ? Parent.BackColor : BackColor) : CornerColor;
        using (SolidBrush b = new SolidBrush(corner)) g.FillRectangle(b, ClientRectangle);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        Color f = !Enabled ? DisabledFill : (down ? ControlPaint.Dark(Fill, 0.1f) : (hover ? ControlPaint.Light(Fill, 0.25f) : Fill));
        Rectangle r = new Rectangle(0, 0, Width - 1, Height - 1);
        using (GraphicsPath path = HvmGfx.Round(r, Radius)) {
            using (SolidBrush b = new SolidBrush(f)) g.FillPath(b, path);
            if (!BorderColor.IsEmpty) using (Pen pen = new Pen(BorderColor)) g.DrawPath(pen, path);
        }
        if (!string.IsNullOrEmpty(Icon) && IconFont != null) {
            // icon (optionally followed by text), centered as one group
            TextFormatFlags m = TextFormatFlags.NoPadding | TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine | TextFormatFlags.VerticalCenter | TextFormatFlags.Left;
            Size big = new Size(1000, 1000);
            Size isz = TextRenderer.MeasureText(g, Icon, IconFont, big, m);
            bool hasText = !string.IsNullOrEmpty(Text);
            Size tsz = hasText ? TextRenderer.MeasureText(g, Text, Font, big, m) : Size.Empty;
            int total = isz.Width + (hasText ? IconGap + tsz.Width : 0);
            int x0 = LeftAlign ? PadLeft : (Width - total) / 2;
            Color tc = Enabled ? TextColor : DisabledText;
            TextRenderer.DrawText(g, Icon, IconFont, new Rectangle(x0, 0, isz.Width + 2, Height), tc, m);
            if (hasText) TextRenderer.DrawText(g, Text, Font, new Rectangle(x0 + isz.Width + IconGap, 0, tsz.Width + 4, Height), tc, m);
            return;
        }
        TextFormatFlags fl = TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix;
        Rectangle tr = ClientRectangle;
        if (LeftAlign) { fl |= TextFormatFlags.Left; tr = new Rectangle(PadLeft, 0, Math.Max(1, Width - PadLeft - 4), Height); }
        else fl |= TextFormatFlags.HorizontalCenter;
        TextRenderer.DrawText(g, Text, Font, tr, Enabled ? TextColor : DisabledText, fl);
    }
}

// On/off switch with a text label to its right
public class HvmToggle : Control {
    public Color OnColor = Color.FromArgb(139, 92, 246);
    public Color OffColor = Color.FromArgb(90, 84, 104);
    public Color KnobColor = Color.White;
    public Color TextColor = Color.White;
    bool isChecked;
    public event EventHandler CheckedChanged;
    public bool Checked {
        get { return isChecked; }
        set { if (isChecked != value) { isChecked = value; Invalidate(); if (CheckedChanged != null) CheckedChanged(this, EventArgs.Empty); } }
    }
    public HvmToggle() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                 ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw | ControlStyles.Selectable | ControlStyles.StandardClick, true);
        Cursor = Cursors.Hand;
    }
    protected override void OnClick(EventArgs e) { Checked = !Checked; base.OnClick(e); }
    protected override void OnKeyDown(KeyEventArgs e) { if (e.KeyCode == Keys.Space) { Checked = !Checked; e.Handled = true; } base.OnKeyDown(e); }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics;
        using (SolidBrush b = new SolidBrush(Parent != null ? Parent.BackColor : BackColor)) g.FillRectangle(b, ClientRectangle);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        int tw = 36, th = 20, ty = (Height - th) / 2;
        Rectangle track = new Rectangle(0, ty, tw, th);
        using (GraphicsPath p = HvmGfx.Round(track, th / 2))
        using (SolidBrush b = new SolidBrush(isChecked ? OnColor : OffColor)) g.FillPath(b, p);
        int k = th - 6;
        int kx = isChecked ? tw - k - 3 : 3;
        using (SolidBrush b = new SolidBrush(KnobColor)) g.FillEllipse(b, kx, ty + 3, k, k);
        Rectangle tr = new Rectangle(tw + 10, 0, Math.Max(1, Width - tw - 10), Height);
        TextRenderer.DrawText(g, Text, Font, tr, TextColor, TextFormatFlags.Left | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
        if (Focused && ShowFocusCues) ControlPaint.DrawFocusRectangle(g, new Rectangle(0, 0, Width, Height));
    }
    protected override void OnGotFocus(EventArgs e) { Invalidate(); base.OnGotFocus(e); }
    protected override void OnLostFocus(EventArgs e) { Invalidate(); base.OnLostFocus(e); }
}

// Rounded text field: a borderless TextBox inside a painted rounded frame (the border turns to FocusColor while typing)
public class HvmField : Control {
    public TextBox Inner = new TextBox();
    public Color Fill = Color.Black;
    public Color BorderColor = Color.Gray;
    public Color FocusColor = Color.RoyalBlue;
    public Color TextColor = Color.White;
    public int Radius = 8;
    public HvmField() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                 ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
        Inner.BorderStyle = BorderStyle.None;
        Controls.Add(Inner);
        Inner.GotFocus += delegate { Invalidate(); };
        Inner.LostFocus += delegate { Invalidate(); };
    }
    public override string Text { get { return Inner.Text; } set { Inner.Text = value; } }
    public void Apply() { Inner.BackColor = Fill; Inner.ForeColor = TextColor; Inner.Font = Font; LayoutInner(); Invalidate(); }
    // A borderless TextBox does not grow with its font (it stays at the default-font height, ~13 px), which clipped
    // the bottom of every line. So the height is set explicitly from the font and the box is centered in the frame.
    void LayoutInner() {
        Inner.AutoSize = false;
        int h = Math.Max(Inner.PreferredHeight, Inner.Font.Height + 2);
        Inner.SetBounds(12, Math.Max(0, (Height - h) / 2), Math.Max(10, Width - 24), h);
    }
    protected override void OnResize(EventArgs e) { base.OnResize(e); LayoutInner(); }
    protected override void OnFontChanged(EventArgs e) { Inner.Font = Font; LayoutInner(); base.OnFontChanged(e); }
    protected override void OnClick(EventArgs e) { Inner.Focus(); base.OnClick(e); }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics;
        using (SolidBrush b = new SolidBrush(Parent != null ? Parent.BackColor : BackColor)) g.FillRectangle(b, ClientRectangle);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        Rectangle r = new Rectangle(0, 0, Width - 1, Height - 1);
        using (GraphicsPath p = HvmGfx.Round(r, Radius)) {
            using (SolidBrush b = new SolidBrush(Fill)) g.FillPath(b, p);
            using (Pen pen = new Pen(Inner.Focused ? FocusColor : BorderColor, Inner.Focused ? 1.6f : 1f)) g.DrawPath(pen, p);
        }
    }
}

// VM thumbnail with rounded corners; Cover = fill the box and crop the overflow, otherwise fit inside it
public class HvmThumb : Control {
    Image img;
    public Image Image { get { return img; } set { img = value; Invalidate(); } }
    public string Placeholder = "";
    public Color Fill = Color.Black;
    public Color PlaceholderColor = Color.Gray;
    public Color BorderColor = Color.Empty;
    public int Radius = 8;
    public bool Cover = true;
    public HvmThumb() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                 ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
    }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics;
        using (SolidBrush b = new SolidBrush(Parent != null ? Parent.BackColor : BackColor)) g.FillRectangle(b, ClientRectangle);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.InterpolationMode = InterpolationMode.HighQualityBicubic;
        Rectangle r = new Rectangle(0, 0, Width - 1, Height - 1);
        using (GraphicsPath p = HvmGfx.Round(r, Radius)) {
            using (SolidBrush b = new SolidBrush(Fill)) g.FillPath(b, p);
            if (img != null) {
                float sx = (float)Width / img.Width, sy = (float)Height / img.Height;
                float s = Cover ? Math.Max(sx, sy) : Math.Min(sx, sy);
                float x = (Width - img.Width * s) / 2f, y = (Height - img.Height * s) / 2f;
                using (TextureBrush tb = new TextureBrush(img, System.Drawing.Drawing2D.WrapMode.Clamp)) {
                    tb.Transform = new System.Drawing.Drawing2D.Matrix(s, 0, 0, s, x, y);
                    g.FillPath(tb, p);
                }
            } else {
                TextRenderer.DrawText(g, Placeholder, Font, ClientRectangle, PlaceholderColor,
                    TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.SingleLine | TextFormatFlags.NoPrefix);
            }
            if (!BorderColor.IsEmpty) using (Pen pen = new Pen(BorderColor)) g.DrawPath(pen, p);
        }
    }
}

// One line of two figures, each with its icon, joined by a dot:   [icon] text  ·  [icon] text
// Painted in one go so updating the numbers every second does not flicker or re-create controls.
public class HvmStat : Control {
    public string Icon1 = "", Text1 = "", Icon2 = "", Text2 = "", Separator = "·";
    public Font IconFont = null;
    public Color IconColor = Color.Gray, TextColor = Color.White, SepColor = Color.Gray;
    public int IconGap = 5, SepGap = 7;
    public HvmStat() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                 ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
    }
    public void SetValues(string i1, string t1, string i2, string t2) {
        if (i1 == Icon1 && t1 == Text1 && i2 == Icon2 && t2 == Text2) return;
        Icon1 = i1; Text1 = t1; Icon2 = i2; Text2 = t2;
        Invalidate();
    }
    int Part(Graphics g, string text, Font font, Color color, int x) {
        if (string.IsNullOrEmpty(text) || font == null) return x;
        TextFormatFlags f = TextFormatFlags.NoPadding | TextFormatFlags.NoPrefix | TextFormatFlags.SingleLine | TextFormatFlags.VerticalCenter | TextFormatFlags.Left;
        Size s = TextRenderer.MeasureText(g, text, font, new Size(1000, 1000), f);
        TextRenderer.DrawText(g, text, font, new Rectangle(x, 0, s.Width + 2, Height), color, f);
        return x + s.Width;
    }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics;
        using (SolidBrush b = new SolidBrush(BackColor)) g.FillRectangle(b, ClientRectangle);
        int x = Part(g, Icon1, IconFont, IconColor, 0);
        if (Icon1.Length > 0) x += IconGap;
        x = Part(g, Text1, Font, TextColor, x);
        if (Text2.Length > 0) {
            x += SepGap; x = Part(g, Separator, Font, SepColor, x); x += SepGap;
            x = Part(g, Icon2, IconFont, IconColor, x);
            if (Icon2.Length > 0) x += IconGap;
            Part(g, Text2, Font, TextColor, x);
        }
    }
}

// Colors for the tray context menu (a flat dark/light menu instead of the default blue-grey one)
public class HvmMenuColors : ProfessionalColorTable {
    public Color Back = Color.Black, Hover = Color.Gray, Edge = Color.DimGray, Line = Color.DimGray;
    public override Color ToolStripDropDownBackground { get { return Back; } }
    public override Color ImageMarginGradientBegin { get { return Back; } }
    public override Color ImageMarginGradientMiddle { get { return Back; } }
    public override Color ImageMarginGradientEnd { get { return Back; } }
    public override Color MenuItemSelected { get { return Hover; } }
    public override Color MenuItemSelectedGradientBegin { get { return Hover; } }
    public override Color MenuItemSelectedGradientEnd { get { return Hover; } }
    public override Color MenuItemBorder { get { return Hover; } }
    public override Color MenuBorder { get { return Edge; } }
    public override Color SeparatorDark { get { return Line; } }
    public override Color SeparatorLight { get { return Line; } }
}

public class HvmCard : Panel {
    public Color Fill = Color.White;
    public Color BorderColor = Color.Gainsboro;
    public int Radius = 10;

    public HvmCard() {
        SetStyle(ControlStyles.UserPaint | ControlStyles.AllPaintingInWmPaint |
                 ControlStyles.OptimizedDoubleBuffer | ControlStyles.ResizeRedraw, true);
    }
    protected override void OnPaint(PaintEventArgs e) {
        Graphics g = e.Graphics;
        using (SolidBrush b = new SolidBrush(BackColor)) g.FillRectangle(b, ClientRectangle);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        Rectangle r = new Rectangle(0, 0, Width - 1, Height - 1);
        using (GraphicsPath p = HvmGfx.Round(r, Radius)) {
            using (SolidBrush b = new SolidBrush(Fill)) g.FillPath(b, p);
            if (!BorderColor.IsEmpty) using (Pen pen = new Pen(BorderColor)) g.DrawPath(pen, p);
        }
    }
}
'@
}

# ---------- small helpers ----------

function Clr([string]$Hex) { [System.Drawing.ColorTranslator]::FromHtml($Hex) }

function New-UiFont([string]$Name = 'Segoe UI', [double]$Size = 9, [string]$Style = 'Regular') {
    New-Object System.Drawing.Font($Name, [single]$Size, [System.Drawing.FontStyle]$Style)
}

function Get-UiMix($A, $B, [double]$T) {
    [System.Drawing.Color]::FromArgb(
        [int]($A.R + ($B.R - $A.R) * $T), [int]($A.G + ($B.G - $A.G) * $T), [int]($A.B + ($B.B - $A.B) * $T))
}

function New-UiForm([string]$Title, [int]$W, [int]$H, $Back, $Font) {
    $f = New-Object System.Windows.Forms.Form
    $f.Text = $Title
    $f.ClientSize = New-Object System.Drawing.Size($W, $H)
    $f.StartPosition = 'CenterScreen'
    $f.BackColor = $Back
    if ($Font) { $f.Font = $Font }
    $f
}

function New-UiLabel([string]$Text, [int]$X, [int]$Y, [int]$W, [int]$H, $Font = $null, $Fore = $null, $Back = $null, [string]$Align = 'MiddleLeft') {
    $l = New-Object System.Windows.Forms.Label
    $l.AutoSize = $false
    $l.SetBounds($X, $Y, $W, $H)
    $l.Text = $Text
    $l.AutoEllipsis = $true
    $l.TextAlign = $Align
    if ($Font) { $l.Font = $Font }
    if ($null -ne $Fore) { $l.ForeColor = $Fore }
    if ($null -ne $Back) { $l.BackColor = $Back }
    $l
}

function New-UiLine([int]$X, [int]$Y, [int]$W, $Color) {
    $p = New-Object System.Windows.Forms.Panel
    $p.SetBounds($X, $Y, $W, 1)
    $p.BackColor = $Color
    $p
}

# Rounded flat button. With -Key it is wired to Invoke-UiAction (Item + Key are kept in Tag).
function New-UiBtn {
    param([string]$Text, [int]$X, [int]$Y, [int]$W, [int]$H, $Fill, $Fore, [int]$Radius = 6, [bool]$Enabled = $true,
          $Font = $null, $Border = $null, $Corner = $null, $DisabledFill = $null, $DisabledText = $null,
          $Item = $null, [string]$Key = '', [switch]$Left)
    $b = New-Object HvmButton
    $b.Text = $Text
    $b.SetBounds($X, $Y, $W, $H)
    $b.Fill = $Fill
    $b.TextColor = $Fore
    $b.Radius = $Radius
    if ($Font) { $b.Font = $Font }
    if ($null -ne $Border) { $b.BorderColor = $Border }
    if ($null -ne $Corner) { $b.CornerColor = $Corner }
    $dis = if ($null -ne $DisabledFill) { $DisabledFill }
           elseif ($null -ne $Corner) { Get-UiMix $Fill $Corner 0.65 }
           else { Get-UiMix $Fill $script:UiTheme.Back 0.65 }
    $b.DisabledFill = $dis
    $b.DisabledText = if ($null -ne $DisabledText) { $DisabledText } else { Get-UiMix $Fore $dis 0.55 }
    if ($Left) { $b.LeftAlign = $true }
    $b.Enabled = $Enabled
    if ($Key) {
        $b.Tag = @{ Item = $Item; Key = $Key }
        $b.Add_Click({ Invoke-UiAction $this.Tag.Item $this.Tag.Key })
    }
    $b
}

function Clear-UiPanel($Panel) {
    $Panel.SuspendLayout()
    while ($Panel.Controls.Count -gt 0) { $Panel.Controls[0].Dispose() }
    $Panel.ResumeLayout()
}

function Get-UiEmptyText($Model, [string]$Group) {
    if ($Group -eq 'hv') { if ($Model.Error) { 'Hyper-V is not available on this PC' } else { 'No virtual machines' } }
    else { 'No connections yet. Use Create to add one.' }
}

# ---------- saved custom RDP connections (Connections section of config.json) ----------

function Initialize-Ui([string]$ConfigFile, $Theme) {
    $script:UiConfig = if ($ConfigFile) { $ConfigFile } else { Get-HvmConfigPath }
    $script:UiTheme = $Theme
    $script:UiJobs = @{}
    $script:UiSig = $null
    Initialize-HvmConfigFile $script:UiConfig     # a first run creates config.json with every setting listed
}

function Get-UiCustom { @((Read-HvmConfigFile $script:UiConfig).Connections) }

function Save-UiCustom($Items) {
    $list = @($Items)
    Update-HvmConfigFile $script:UiConfig { param($data) $data.Connections = $list }.GetNewClosure()
}

function Remove-UiCustom($Item) {
    Save-UiCustom @(Get-UiCustom | Where-Object { $_.Name -ne $Item.Name })
}
# ---------- model ----------

function Get-UiModel {
    $hv = @(); $err = $null
    # VMs the user hid (Hidden in their Vms entry of config.json); a VM without an entry, such as a new one, is shown
    $hidden = @((Read-HvmConfigFile $script:UiConfig).Vms | Where-Object { $_.Hidden -eq $true } | ForEach-Object { "$($_.Name)" })
    try {
        $hv = @(Get-HvmVmList | ForEach-Object {
            [pscustomobject]@{
                Kind = 'hv'; Name = $_.Name; State = $_.State; Detail = $_.State; Hidden = ($hidden -contains $_.Name); Busy = $false; BusyOn = $false; BusySsh = $false; BusyOff = $false
                Cpus = $_.Cpus; RamBytes = $_.RamBytes; CpuUsage = $_.CpuUsage; RamUsedBytes = $_.RamUsedBytes; RamDemandBytes = $_.RamDemandBytes
            }
        })
    } catch { $err = $_.Exception.Message }
    foreach ($i in $hv) {                       # one background job per VM and button, so Connect and SSH run independently
        $i.BusyOn = $script:UiJobs.ContainsKey("hv:$($i.Name):On")
        $i.BusySsh = $script:UiJobs.ContainsKey("hv:$($i.Name):Ssh")
        $i.BusyOff = $script:UiJobs.ContainsKey("hv:$($i.Name):Off")
        $i.Busy = $i.BusyOn -or $i.BusySsh -or $i.BusyOff
    }
    $global = Get-HvmConfig $script:UiConfig        # the sharing options of a connection that has not set them yet follow the Settings page
    $cu = @(Get-UiCustom | ForEach-Object {
        [pscustomobject]@{
            Kind = 'rdp'; Name = "$($_.Name)"; State = 'RDP/SSH'; Detail = "$($_.Address)"; Address = "$($_.Address)"; User = "$($_.User)"; Busy = $false
            Port = $(if ($_.Port) { [int]$_.Port } else { 0 }); KeyFile = "$($_.KeyFile)"
            Fullscreen = if ($null -ne $_.Fullscreen) { [bool]$_.Fullscreen } else { $true }
            Multimon   = if ($null -ne $_.Multimon)   { [bool]$_.Multimon }   else { $true }
            Clipboard  = if ($null -ne $_.Clipboard)  { [bool]$_.Clipboard }  else { $true }
            Microphone = if ($null -ne $_.Microphone) { [bool]$_.Microphone } else { [bool]$global.RdpMicrophone }
            Printers   = if ($null -ne $_.Printers)   { [bool]$_.Printers }   else { [bool]$global.RdpPrinters }
            Smartcards = if ($null -ne $_.Smartcards) { [bool]$_.Smartcards } else { [bool]$global.RdpSmartcards }
            Webauthn   = if ($null -ne $_.Webauthn)   { [bool]$_.Webauthn }   else { [bool]$global.RdpWebauthn }
            Drives     = if ($null -ne $_.Drives)     { "$($_.Drives)" }      else { "$($global.RdpDrives)" }
            ForwardAgent = if ($null -ne $_.ForwardAgent) { [bool]$_.ForwardAgent } else { [bool]$global.SshForwardAgent }
        }
    })
    [pscustomobject]@{ HyperV = $hv; Custom = $cu; Error = $err }
}

function Get-UiSignature($Model) {
    ((@($Model.HyperV) | ForEach-Object { "$($_.Name)|$($_.State)|$($_.Hidden)|$($_.BusyOn)|$($_.BusySsh)|$($_.BusyOff)" }) -join ';') + '#' +
    ((@($Model.Custom) | ForEach-Object { "$($_.Name)|$($_.Address)|$($_.User)|$($_.Port)|$($_.KeyFile)" }) -join ';') + '#' + $Model.Error
}

# The buttons of a row: Hyper-V = Start/Connect + SSH + Stop + Edit, Custom = Connect (RDP) + SSH + Edit (Edit also holds Delete)
function Get-UiRowActions($Item) {
    if ($Item.Kind -eq 'hv') {
        $first = if ($Item.State -eq 'Running') { 'Connect' } else { 'Start' }
        # Each button is disabled only by its own running job, so after Connect you can still SSH and the other way round.
        # While the VM is still Off a pending start owns the boot (pre-launch script, GPU setup), so then both stay disabled.
        $booting = ($Item.State -eq 'Off' -and ($Item.BusyOn -or $Item.BusySsh))
        $usable = (($Item.State -in 'Off', 'Running') -and -not $Item.BusyOff -and -not $booting)
        @(
            @{ Key = 'on';  Text = $first; Enabled = ($usable -and -not $Item.BusyOn) },
            @{ Key = 'ssh'; Text = 'SSH';  Enabled = ($usable -and -not $Item.BusySsh) },
            @{ Key = 'off'; Text = 'Stop'; Enabled = ($Item.State -ne 'Off' -and -not $Item.BusyOff) },     # also while a Start / SSH is busy: Stop cancels it
            @{ Key = 'edit'; Text = 'Edit'; Enabled = (-not $Item.Busy) }
        )
    } else {
        @(
            @{ Key = 'connect'; Text = 'Connect'; Enabled = $true },
            @{ Key = 'ssh';     Text = 'SSH';     Enabled = $true },
            @{ Key = 'edit';    Text = 'Edit';    Enabled = $true }
        )
    }
}

# ---------- actions ----------

function Start-UiJob($Item, [string]$Action) {
    $key = "hv:$($Item.Name):$Action"
    if ($script:UiJobs.ContainsKey($key)) { return }
    if ($Action -eq 'Off') {
        # Stop while a Start / SSH is still waiting for the VM: cancel those jobs first so they cannot open a session afterwards
        foreach ($other in @('On', 'Ssh')) {
            $otherKey = "hv:$($Item.Name):$other"
            if ($script:UiJobs.ContainsKey($otherKey)) {
                Stop-Job $script:UiJobs[$otherKey]; Remove-Job $script:UiJobs[$otherKey] -Force
                $script:UiJobs.Remove($otherKey)
            }
        }
    }
    $script:UiJobs[$key] = Start-Job -ArgumentList $script:UiRoot, $Item.Name, $Action, $script:UiConfig -ScriptBlock {
        param($root, $name, $action, $configFile)
        . (Join-Path $root 'HyperVManager.Platform.ps1')
        . (Join-Path $root 'HyperVManager.Core.ps1')
        # settings, per-VM settings (pre-launch script, GPU switch) and the driver cache all come from config.json
        if ($action -eq 'On') { Start-HvmVm $name (Get-HvmConfig $configFile) }
        elseif ($action -eq 'Ssh') { Start-HvmVm $name (Get-HvmConfig $configFile) 'ssh' }    # same start, but attach over SSH
        else { Stop-HvmVm $name }
    }
}
function Update-UiJobs {
    foreach ($key in @($script:UiJobs.Keys)) {
        $job = $script:UiJobs[$key]
        if ($job.State -in 'Completed', 'Failed', 'Stopped') {
            $err = $null
            if ($job.State -eq 'Failed') { $err = $job.ChildJobs[0].JobStateInfo.Reason.Message }
            Remove-Job $job -Force
            $script:UiJobs.Remove($key)
            if ($err) { Show-UiError $err }
        }
    }
}

# An error from a background Start/Stop: a message box, or a tray balloon while the window is hidden in the tray
function Show-UiError([string]$Message) {
    if ($script:MTray -and $script:UiForm -and -not $script:UiForm.Visible) {
        $script:MTray.ShowBalloonTip(8000, 'Hyper-V Manager', $Message, [System.Windows.Forms.ToolTipIcon]::Error)
    } else {
        [void][System.Windows.Forms.MessageBox]::Show($Message, 'Hyper-V Manager', 'OK', 'Error')
    }
}

function Connect-UiCustomSsh($Item) {
    if ("$($Item.User)" -match '[\s"@]') { throw "The user name '$($Item.User)' cannot be used for SSH (no spaces, quotes or @). Edit the connection." }
    Connect-HvmSsh $Item.Address $Item.User $Item.Port $Item.KeyFile ([bool]$Item.ForwardAgent) (Get-HvmConfig $script:UiConfig).SshTerminal
}

function Connect-UiCustom($Item) {
    $cfg = Get-HvmConfig $script:UiConfig          # Settings page values (font smoothing, 60 fps, audio, signing, ...)
    $cfg.RdpUser = "$($Item.User)"
    $cfg.RdpFullscreen = [bool]$Item.Fullscreen; $cfg.RdpMultimon = [bool]$Item.Multimon; $cfg.RdpClipboard = [bool]$Item.Clipboard
    $cfg.RdpMicrophone = [bool]$Item.Microphone; $cfg.RdpPrinters = [bool]$Item.Printers
    $cfg.RdpSmartcards = [bool]$Item.Smartcards; $cfg.RdpWebauthn = [bool]$Item.Webauthn; $cfg.RdpDrives = "$($Item.Drives)"
    $file = Join-Path $env:TEMP ('RDP-' + ($Item.Name -replace '[^\w\.-]', '_') + '.rdp')
    # remote hosts: keep Windows' normal certificate check instead of the local-VM "connect anyway" level
    Get-HvmRdpLines $Item.Address $cfg | Where-Object { $_ -notmatch '^authentication level' } |
        Set-Content -LiteralPath $file -Encoding Unicode
    # a signed file from a trusted local certificate skips the "publisher can't be identified" security warning;
    # if signing is off or fails the connection still opens, Windows just shows its prompt
    if ($cfg.RdpSign) { try { [void](Add-HvmRdpSignature $file) } catch { } }
    Start-Process mstsc.exe -ArgumentList "`"$file`""
}

# ---------- per-VM settings (Vms section of config.json) ----------

# Pre-launch script and GPU pass-through switch of a Hyper-V VM (defaults: no script, GPU on)
function Get-UiVmSetting([string]$Name) { Get-HvmVmSettings $Name $script:UiConfig }

# Saves the settings under the (possibly new) name and drops the entry of the old name
function Set-UiVmSetting([string]$OldName, [string]$NewName, [string]$Script, [bool]$Gpu, [string]$SshUser = '', [int]$SshPort = 0, [string]$SshKeyFile = '', [bool]$SshForwardAgent = $false) {
    $entry = [pscustomobject]@{ Name = $NewName; PreLaunchScript = $Script; Gpu = $Gpu; SshUser = $SshUser; SshPort = $SshPort; SshKeyFile = $SshKeyFile; SshForwardAgent = $SshForwardAgent }
    Update-HvmConfigFile $script:UiConfig {
        param($data)
        $previous = @($data.Vms | Where-Object { $_.Name -eq $OldName })[0]      # a renamed VM stays hidden if it was hidden
        if ($previous -and $previous.Hidden -eq $true) { $entry | Add-Member -NotePropertyName Hidden -NotePropertyValue $true }
        $data.Vms = @(@($data.Vms | Where-Object { $_.Name -ne $OldName -and $_.Name -ne $NewName }) + $entry)
    }.GetNewClosure()
}

# Hides or shows a Hyper-V VM in the list (kept in its Vms entry; no entry = shown)
function Set-UiVmHidden([string]$Name, [bool]$Hidden) {
    Update-HvmConfigFile $script:UiConfig {
        param($data)
        $entry = @($data.Vms | Where-Object { $_.Name -eq $Name })[0]
        if ($entry) { $entry | Add-Member -NotePropertyName Hidden -NotePropertyValue $Hidden -Force }
        else { $data.Vms = @(@($data.Vms) + [pscustomobject]@{ Name = $Name; Hidden = $Hidden }) }
    }.GetNewClosure()
}
function Invoke-UiAction($Item, [string]$Key) {
    try {
        switch ($Key) {
            'on'      { Start-UiJob $Item 'On' }
            'ssh'     { if ($Item.Kind -eq 'hv') { Start-UiJob $Item 'Ssh' } else { Connect-UiCustomSsh $Item } }
            'off'     { Start-UiJob $Item 'Off' }
            'connect' { Connect-UiCustom $Item }
            'create'  { [void](Show-UiEditDialog $null) }
            'edit'    { [void](Show-UiEditDialog $Item) }
        }
    } catch { [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Hyper-V Manager', 'OK', 'Error') }
    Update-Ui -Force
}

# ---------- live VM thumbnails (Hyper-V framebuffer) ----------

# Frame buffer of a running VM as a Bitmap, or $null (VM off, no display yet, or no access).
# Uses Msvm_VirtualSystemManagementService.GetVirtualSystemThumbnailImage, which returns raw RGB565 pixels.
# The height follows the VM's real screen resolution so the picture is not stretched.
#
# The WMI lookups (VM, its realized settings, its screen size) cost ~0.6 s with the CIM cmdlets, the thumbnail
# call itself only ~30 ms. So the lookups are cached per VM for 30 s and only redone when the call fails.
$script:UiThumbCache = @{}
function Get-HvmThumbTarget([string]$VMName) {
    $ns = 'root\virtualization\v2'
    $c = $script:UiThumbCache[$VMName]
    if ($c -and ((Get-Date) - $c.Stamp).TotalSeconds -lt 30) { return $c }
    $vm = Get-CimInstance -Namespace $ns -ClassName Msvm_ComputerSystem -Filter "ElementName='$($VMName -replace "'", "''")'" | Select-Object -First 1
    if (-not $vm -or $vm.EnabledState -ne 2) { $script:UiThumbCache.Remove($VMName); return $null }
    $vssd = Get-CimAssociatedInstance -InputObject $vm -ResultClassName Msvm_VirtualSystemSettingData |
        Where-Object VirtualSystemType -eq 'Microsoft:Hyper-V:System:Realized' | Select-Object -First 1
    if (-not $vssd) { return $null }
    $rw = 4.0; $rh = 3.0
    $head = Get-CimAssociatedInstance -InputObject $vm -ResultClassName Msvm_VideoHead -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($head -and $head.CurrentHorizontalResolution -gt 0 -and $head.CurrentVerticalResolution -gt 0) {
        $rw = [double]$head.CurrentHorizontalResolution; $rh = [double]$head.CurrentVerticalResolution
    }
    if (-not $script:UiVmms) { $script:UiVmms = Get-CimInstance -Namespace $ns -ClassName Msvm_VirtualSystemManagementService }
    $script:UiThumbCache[$VMName] = @{ Stamp = Get-Date; Vssd = $vssd; Ratio = ($rh / $rw) }
    $script:UiThumbCache[$VMName]
}

function Get-HvmThumbnail([string]$VMName, [int]$Width = 160, [int]$MaxHeight = 0) {
    try {
        $Width = [Math]::Max(16, $Width - ($Width % 2))     # even width keeps rows 4-byte aligned
        $r = $null
        foreach ($attempt in 1, 2) {
            $t = Get-HvmThumbTarget $VMName
            if (-not $t) { return $null }
            $useW = $Width
            if ($MaxHeight -gt 0 -and $Width * $t.Ratio -gt $MaxHeight) {   # fit inside the box, keep the aspect ratio
                $useW = [Math]::Max(16, [int]($MaxHeight / $t.Ratio)); $useW -= $useW % 2
            }
            $height = [Math]::Max(8, [int][Math]::Round($useW * $t.Ratio))
            try {
                $r = Invoke-CimMethod -InputObject $script:UiVmms -MethodName GetVirtualSystemThumbnailImage -ErrorAction Stop -Arguments @{
                    TargetSystem = $t.Vssd; WidthPixels = [uint16]$useW; HeightPixels = [uint16]$height }
            } catch { $r = $null }
            if ($r -and $r.ReturnValue -eq 0 -and $r.ImageData) { break }
            $script:UiThumbCache.Remove($VMName)             # stale lookup: redo it once
            $r = $null
        }
        if (-not $r) { return $null }
        $Width = $useW
        $bytes = [byte[]]$r.ImageData
        $rowBytes = $Width * 2
        if ($bytes.Length -lt $rowBytes * $height) { return $null }
        $bmp = New-Object System.Drawing.Bitmap($Width, $height, [System.Drawing.Imaging.PixelFormat]::Format16bppRgb565)
        $rect = New-Object System.Drawing.Rectangle(0, 0, $Width, $height)
        $data = $bmp.LockBits($rect, [System.Drawing.Imaging.ImageLockMode]::WriteOnly, [System.Drawing.Imaging.PixelFormat]::Format16bppRgb565)
        try {
            for ($row = 0; $row -lt $height; $row++) {
                [System.Runtime.InteropServices.Marshal]::Copy($bytes, $row * $rowBytes, [IntPtr]($data.Scan0.ToInt64() + $row * $data.Stride), $rowBytes)
            }
        } finally { $bmp.UnlockBits($data) }
        return $bmp
    } catch { return $null }
}

function Update-UiThumbs {
    foreach ($pb in @($script:UiThumbs)) {
        if ($pb.IsDisposed) { continue }
        $maxH = if ($pb.Tag.Cover) { 0 } else { $pb.Height }      # "cover" thumbnails fill the box, so no height limit
        $bmp = Get-HvmThumbnail $pb.Tag.Item.Name $pb.Width $maxH
        if ($bmp) { $old = $pb.Image; $pb.Image = $bmp; if ($old) { $old.Dispose() } }
    }
}

# ---------- app loop ----------

function Update-Ui([switch]$Force) {
    try {
        Update-UiJobs
        $m = Get-UiModel
        $sig = Get-UiSignature $m
        if ($Force -or $sig -ne $script:UiSig) {
            $script:UiSig = $sig
            $script:UiThumbs = @()
            Render $m
            Update-UiThumbs
        } else {
            Update-Live $m      # same layout: only refresh the changing numbers (CPU / RAM usage)
        }
    } catch {
        Add-Content -LiteralPath (Join-Path $env:TEMP 'hvm-ui-error.log') -Value "$(Get-Date -Format s) $($_.Exception.Message)`n$($_.ScriptStackTrace)"
    }
}

function Assert-UiAdmin([string]$ScriptPath, [string]$ConfigFile) {
    $p = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    if ($p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { return }
    $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-WindowStyle', 'Hidden', '-File', "`"$ScriptPath`"")
    if ($ConfigFile) { $argList += @('-ConfigFile', "`"$ConfigFile`"") }
    Start-Process powershell.exe -Verb RunAs -ArgumentList $argList
    exit
}

# -Shot <png>: after the first render, saves a screenshot of the window to that file and exits
function Start-UiApp($Form, [string]$Shot) {
    $script:UiForm = $Form
    $script:UiShot = $Shot
    $script:UiTimer = New-Object System.Windows.Forms.Timer
    $script:UiTimer.Interval = 1500
    $script:UiTick = 0
    $script:UiTimer.Add_Tick({
        Update-Ui
        $script:UiTick++
        if ($script:UiTick % 2 -eq 0 -and $script:UiForm.Visible) { Update-UiThumbs }   # live previews refresh every ~3 s, not while hidden in the tray
    })
    $Form.Add_Shown({
        Update-Ui -Force
        $script:UiTimer.Start()
        if ($script:UiShot) {
            $script:UiForm.TopMost = $true
            $script:UiForm.Activate()
            $script:ShotTimer = New-Object System.Windows.Forms.Timer
            $script:ShotTimer.Interval = 1500
            $script:ShotTimer.Add_Tick({
                $script:ShotTimer.Stop()
                $f = $script:UiForm
                $bmp = New-Object System.Drawing.Bitmap($f.Width, $f.Height)
                $g = [System.Drawing.Graphics]::FromImage($bmp)
                $g.CopyFromScreen($f.Location, [System.Drawing.Point]::Empty, $f.Size)
                $bmp.Save($script:UiShot, [System.Drawing.Imaging.ImageFormat]::Png)
                $g.Dispose(); $bmp.Dispose()
                $f.Close()
            })
            $script:ShotTimer.Start()
        }
    })
    $Form.Add_FormClosed({ $script:UiTimer.Stop(); foreach ($j in $script:UiJobs.Values) { Remove-Job $j -Force } })
    [System.Windows.Forms.Application]::Run($Form)
}
