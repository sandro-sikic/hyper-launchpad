# The Hyper Launchpad window: accordion with side cards (Hyper-V group and Custom group) and the edit / create dialog.
# The look comes from a theme (colors, radii, font) passed to Start-MainWindow; all behaviour is in Ui.Base.ps1.
#   - title bar is themed through DWM (dark/light, caption + border color, rounded window)
#   - Segoe Fluent Icons (outline glyphs), Segoe UI Variable text
#   - rounded text fields with a focus ring, rounded thumbnails, icon + text Create button
#   - section headers are titles with a count pill, cards use a hairline border
. "$PSScriptRoot\Ui.Base.ps1"


if (-not ('HvmDwm' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class HvmDwm {
    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int val, int size);
    [DllImport("uxtheme.dll", CharSet = CharSet.Unicode)] static extern int SetWindowTheme(IntPtr hwnd, string subApp, string subIdList);
    static void Set(IntPtr h, int attr, int v) { try { DwmSetWindowAttribute(h, attr, ref v, 4); } catch { } }
    // dark (or light) native scroll bars for a control: the visual style Windows uses for its own dark controls
    public static void ScrollBars(IntPtr h, bool dark) { try { SetWindowTheme(h, dark ? "DarkMode_Explorer" : "Explorer", null); } catch { } }
    // colors are 0x00BBGGRR
    public static void Apply(IntPtr h, bool dark, int caption, int text, int border) {
        Set(h, 20, dark ? 1 : 0);   // immersive dark mode
        Set(h, 33, 2);              // rounded corners
        Set(h, 35, caption);        // caption color
        Set(h, 36, text);           // caption text color
        Set(h, 34, border);         // window border color
    }
}
'@
}

$script:Collapsed = @{}
$script:MManage = $false     # the edit mode of the list is on: every row is a checkbox and a drag handle instead of a card
$script:MDragCards = @{}     # group -> its rows in the edit mode, first to last (what a drag moves around)
$script:MDrag = $null        # the row being dragged, while the mouse button is down
$script:Glyph = @{ Start = 0xE768; Connect = 0xE7F4; Parsec = 0xE7FC; SSH = 0xE756; List = 0xE9D5; Check = 0xE73E; Stop = 0xE71A; Remove = 0xE74D; Edit = 0xE70F; Add = 0xE710; Down = 0xE70D; Right = 0xE76C; Settings = 0xE713; Grip = 0xE700 }

# The scroll bars of a scrolling panel follow the theme (the native ones are white otherwise)
function Set-MainScrollTheme($Panel) {
    $Panel.Add_HandleCreated({ [HvmDwm]::ScrollBars($this.Handle, [bool]$script:MT.Dark) })
    if ($Panel.IsHandleCreated) { [HvmDwm]::ScrollBars($Panel.Handle, [bool]$script:MT.Dark) }
}

function Get-MainBgr($C) { [int]($C.R + ($C.G * 256) + ($C.B * 65536)) }

function Set-MainChrome($Form) {
    $Form.Add_HandleCreated({
        param($s, $e)
        $T = $script:MT
        [HvmDwm]::Apply($s.Handle, [bool]$T.Dark, (Get-MainBgr $T.Back), (Get-MainBgr $T.Text), (Get-MainBgr $T.Border))
    })
}

function Get-MainFont([string]$Family, [double]$Size, [string]$Style = 'Regular') {
    $installed = (New-Object System.Drawing.Text.InstalledFontCollection).Families.Name
    if ($installed -notcontains $Family) { $Family = 'Segoe UI' }
    $scale = if ($script:MT.Scale) { [double]$script:MT.Scale } else { 1.0 }     # wide fonts (monospace) can be scaled down by the theme
    New-UiFont $Family ($Size * $scale) $Style
}

function ConvertTo-MainGlyph([int]$Code) { [string][char]$Code }

# A checkbox: a small rounded square, amber with a check mark when on
function New-MainCheck([bool]$On, [int]$X, [int]$Y) {
    $T = $script:MT
    $b = New-UiBtn '' $X $Y 22 22 $(if ($On) { $T.Accent } else { $T.Field }) $T.AccentFg 6 $true $script:MfBody $(if ($On) { $null } else { $T.Muted }) $T.Surface
    if ($On) { $b.Icon = ConvertTo-MainGlyph $script:Glyph.Check; $b.IconFont = $script:MfIconSmall }
    $b
}

# ---------- home window ----------

function New-MainIcon($Spec, $Item, [int]$X, [int]$Y, [int]$W, [int]$H, [bool]$Primary) {
    $T = $script:MT
    if ($Spec.Key -eq 'parsec') {          # Parsec: its own red, so it stands apart from Remote Desktop
        $fill = $T.Parsec; $fore = $T.ParsecFg; $border = $null
        $disFill = Get-UiMix $T.Surface2 $T.Surface 0.4
    } elseif ($Primary) {
        $fill = $T.Accent; $fore = $T.AccentFg; $border = $null
        $disFill = Get-UiMix $T.Surface2 $T.Surface 0.4
    } elseif ($T.Outline) {
        $fill = $T.Surface; $fore = $T.Text; $border = $T.Border
        $disFill = $T.Surface
    } else {
        $fill = $T.Surface2; $fore = $T.Text; $border = $null
        $disFill = Get-UiMix $T.Surface2 $T.Surface 0.55
    }
    $b = New-UiBtn '' $X $Y $W $H $fill $fore $T.RadiusBtn $Spec.Enabled $script:MfBody $border $T.Surface $disFill (Get-UiMix $T.Muted $T.Surface 0.5) -Item $Item -Key $Spec.Key
    $b.Icon = ConvertTo-MainGlyph $script:Glyph[$Spec.Text]
    $b.IconFont = $script:MfIcon
    $script:MTip.SetToolTip($b, $(if ($Spec.Key -eq 'parsec') { "Connect to $($Item.Name) with Parsec" } else { "$($Spec.Text) $($Item.Name)" }))
    $b
}

function New-MainThumb($Item, [int]$X, [int]$Y, [int]$W, [int]$H, [string]$Placeholder) {
    $T = $script:MT
    $thumb = New-Object HvmThumb
    $thumb.SetBounds($X, $Y, $W, $H)
    $thumb.Fill = $T.ThumbBack; $thumb.PlaceholderColor = Get-UiMix $T.Muted $T.ThumbBack 0.2; $thumb.Radius = $T.RadiusThumb
    $thumb.Font = $script:MfSmall; $thumb.Placeholder = $Placeholder
    $thumb.BackColor = $T.Surface
    $key = if ($Item.Kind -eq 'hv' -and $Item.State -eq 'Running') { 'on' } else { '' }
    $thumb.Tag = @{ Item = $Item; Cover = $true; Key = $key }
    if ($key) {
        $thumb.Cursor = [System.Windows.Forms.Cursors]::Hand
        $thumb.Add_Click({ Invoke-UiAction $this.Tag.Item $this.Tag.Key })
        $script:UiThumbs += , $thumb
        $script:MTip.SetToolTip($thumb, "Connect to $($Item.Name)")
    }
    $thumb
}

# Section title: chevron, name, count pill. The Custom section also gets the Create button.
function Add-MainHeader([string]$Title, [int]$Count, [string]$Which, [ref]$Y) {
    $T = $script:MT; $X = $script:MX; $W = $script:MW
    $open = -not $script:Collapsed[$Which]
    $label = if ($T.HeaderCaps) { $Title.ToUpper() } else { $Title }
    $font = if ($T.HeaderCaps) { $script:MfCaps } else { $script:MfHead }
    $tw = [System.Windows.Forms.TextRenderer]::MeasureText($label, $font).Width
    $hw = 30 + $tw
    $h = New-UiBtn $label $X $Y.Value $hw 30 $T.Back $(if ($T.HeaderCaps) { $T.Muted } else { $T.Text }) 6 $true $font $null $T.Back
    $h.Icon = ConvertTo-MainGlyph $(if ($open) { $script:Glyph.Down } else { $script:Glyph.Right })
    $h.IconFont = $script:MfIconSmall; $h.IconGap = 8; $h.LeftAlign = $true; $h.PadLeft = 2
    $h.Tag = @{ Which = $Which }
    $h.Add_Click({ $script:Collapsed[$this.Tag.Which] = -not $script:Collapsed[$this.Tag.Which]; Update-Ui -Force })
    $script:MTip.SetToolTip($h, 'Click to collapse or expand')
    $script:MPanel.Controls.Add($h)
    $pw = if ($Count -ge 10) { 28 } else { 22 }
    $pill = New-UiBtn "$Count" ($X + $hw + 2) ($Y.Value + 6) $pw 18 $T.Surface2 $T.Muted 9 $false $script:MfPill $null $T.Back $T.Surface2 $T.Muted
    $script:MPanel.Controls.Add($pill)
    if ($Which -eq 'hv') {       # the gear opens the Settings window; it sits at the right end of the first title row
        $gear = New-UiBtn '' ($X + $W - 34) $Y.Value 34 30 $T.Back $T.Muted $T.RadiusBtn $true $script:MfBody $null $T.Back
        $gear.Icon = ConvertTo-MainGlyph $script:Glyph.Settings; $gear.IconFont = $script:MfIcon
        $gear.Add_Click({ Show-MainSettings })
        $script:MTip.SetToolTip($gear, 'Settings')
        $script:MPanel.Controls.Add($gear)
        # next to it: the edit button, which turns the list into rows to show, hide and reorder
        $list = if ($script:MManage) { New-UiBtn '' ($X + $W - 72) $Y.Value 34 30 $T.Accent $T.AccentFg $T.RadiusBtn $true $script:MfBody $null $T.Back }
                else { New-UiBtn '' ($X + $W - 72) $Y.Value 34 30 $T.Back $T.Muted $T.RadiusBtn $true $script:MfBody $null $T.Back }
        $list.Icon = ConvertTo-MainGlyph $script:Glyph.List; $list.IconFont = $script:MfIcon
        $list.Add_Click({ $script:MManage = -not $script:MManage; Update-Ui -Force })
        $script:MTip.SetToolTip($list, $(if ($script:MManage) { 'Done editing the list' } else { 'Edit the list: show or hide, and drag to reorder' }))
        $script:MPanel.Controls.Add($list)
    }
    if ($Which -eq 'custom') {
        $c = New-UiBtn 'Create' ($X + $W - 92) ($Y.Value + 1) 92 28 $T.Surface2 $T.Text $T.RadiusBtn $true $script:MfBody $(if ($T.Outline) { $T.Border } else { $null }) $T.Back -Key 'create'
        $c.Icon = ConvertTo-MainGlyph $script:Glyph.Add; $c.IconFont = $script:MfIconSmall; $c.IconGap = 7
        $script:MTip.SetToolTip($c, 'Create a custom RDP or SSH connection')
        $script:MPanel.Controls.Add($c)
    }
    $Y.Value += 36
    $open
}

function Format-MainRam([long]$Bytes) {
    if ($Bytes -le 0) { return '0 MB' }
    $gb = $Bytes / 1GB
    if ($gb -lt 1) { return '{0:0} MB' -f ($Bytes / 1MB) }
    if ([Math]::Abs($gb - [Math]::Round($gb)) -lt 0.05) { return '{0:0} GB' -f $gb }
    '{0:0.0} GB' -f $gb
}

# The two figures shown under a Hyper-V VM's name: its configuration (RAM and CPUs) while it is off, the RAM in use
# and the CPU usage while it runs. Other states (starting, saved...) show their name instead ($null).
# RAM in use = what the guest reports it needs (memory demand, through the integration services). A VM that does not
# report it (no integration services yet, fixed memory) falls back to the RAM the host has assigned to it.
function Get-MainVmStat($It) {
    $cpu = ConvertTo-MainGlyph 0xE950; $ram = ConvertTo-MainGlyph 0xE964
    # RAM first, CPU second: the CPU figure changes width most often, and as the last item it moves nothing
    if ($It.State -eq 'Running') {
        $reported = $It.RamDemandBytes -gt 0
        $bytes = if ($reported) { $It.RamDemandBytes } else { $It.RamUsedBytes }
        $tip = if ($reported) { 'RAM in use by the VM (reported by the guest) and CPU usage' }
               else { 'RAM assigned to the VM and CPU usage. This VM does not report how much RAM it really uses: turn on Dynamic Memory in its settings and make sure the integration services run inside it to see real usage.' }
        @{ Icon1 = $ram; Text1 = (Format-MainRam $bytes); Icon2 = $cpu; Text2 = "$($It.CpuUsage)%"; Tip = $tip }
    } elseif ($It.State -eq 'Off') {
        @{ Icon1 = $ram; Text1 = (Format-MainRam $It.RamBytes); Icon2 = $cpu; Text2 = "$($It.Cpus) core$(if ($It.Cpus -ne 1) { 's' })"; Tip = 'Configured RAM and number of CPU cores' }
    }
}

# Shows the figures and keeps the tooltip in step (only touched when its text changes)
function Set-MainStat($Stat, $Values) {
    $Stat.SetValues($Values.Icon1, $Values.Text1, $Values.Icon2, $Values.Text2)
    if ($Stat.Tag -ne $Values.Tip) { $Stat.Tag = $Values.Tip; $script:MTip.SetToolTip($Stat, $Values.Tip) }
}

function New-MainStat($It, [int]$X, [int]$Y, [int]$W, [int]$H) {
    $T = $script:MT
    $stat = New-Object HvmStat
    $stat.SetBounds($X, $Y, $W, $H)
    $stat.BackColor = $T.Surface; $stat.Font = $script:MfSmall; $stat.IconFont = $script:MfIconSmall
    $live = $It.State -eq 'Running'
    $stat.IconColor = if ($live) { $T.Run } else { $T.Muted }
    $stat.TextColor = if ($live) { $T.Run } else { $T.Muted }
    $stat.SepColor = $T.Off
    Set-MainStat $stat (Get-MainVmStat $It)
    $script:MStats[$It.Name] = $stat
    $stat
}

# Same layout as before: just refresh the numbers that change from second to second
function Update-Live($m) {
    foreach ($it in @($m.HyperV)) {
        $stat = $script:MStats[$it.Name]
        if ($stat -and -not $stat.IsDisposed) {
            $v = Get-MainVmStat $it
            if ($v) { Set-MainStat $stat $v }
        }
        # what a running Start / SSH / Stop says: a new message must not rebuild the list, only change this text
        $note = $script:MStatusLabels[$it.Name]
        if ($note -and -not $note.IsDisposed) {
            $text = if ($it.Status) { $it.Status } else { 'Working...' }
            if ($note.Text -ne $text) { $note.Text = $text; $script:MTip.SetToolTip($note, $text) }       # the tooltip has what the narrow card cuts off
        }
    }
}
# The window starts half as tall as the screen it is on (title bar included); the user can drag the height from there,
# and a longer list scrolls inside it
function Get-MainClientHeight {
    $form = $script:UiForm
    $screen = [System.Windows.Forms.Screen]::FromControl($form).Bounds.Height
    $frame = $form.Height - $form.ClientSize.Height
    [Math]::Max(110, [int]($screen / 2) - $frame)
}
# ---------- edit mode: show, hide and drag to reorder ----------

function Set-MainItemShown($Tag) {
    if ($Tag.Group -eq 'hv') { Set-UiVmHidden $Tag.Name $Tag.Shown } else { Set-UiCustomHidden $Tag.Name $Tag.Shown }
    Update-Ui -Force
}

# The row a mouse event belongs to: the row itself, or the label on it
function Get-MainDragRow($Sender) { if ($Sender -is [HvmCard]) { $Sender } else { $Sender.Parent } }

function Get-MainPointerY { [System.Windows.Forms.Cursor]::Position.Y }      # one place to ask, so a test can move the pointer

function Start-MainDrag($Sender, $E) {
    if ($E.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
    $row = Get-MainDragRow $Sender
    $rows = @($script:MDragCards[$row.Tag.Group])
    $script:MDrag = @{
        Row = $row; Rows = $rows; From = [array]::IndexOf($rows, $row); To = [array]::IndexOf($rows, $row)
        Tops = @($rows | ForEach-Object { $_.Top }); StartY = Get-MainPointerY; Moving = $false
    }
    $Sender.Capture = $true         # the moves and the release arrive here even when the pointer leaves the control
}

# While the button is down: the row follows the pointer (kept inside its group), the other rows make room for it
function Move-MainDrag($Sender, $E) {
    $d = $script:MDrag
    if (-not $d -or $d.Row.IsDisposed) { return }
    $dy = (Get-MainPointerY) - $d.StartY
    if (-not $d.Moving) {
        if ([Math]::Abs($dy) -lt 5) { return }            # a small shake of a click is not a drag
        $d.Moving = $true
        $d.Row.BringToFront(); $d.Row.Fill = $script:MT.Surface2; $d.Row.BorderColor = $script:MT.Accent        # lifted: lighter, with an amber edge
        foreach ($part in $d.Row.Controls) { if ($part -is [System.Windows.Forms.Label]) { $part.BackColor = $script:MT.Surface2 } }
        $d.Row.Invalidate()
    }
    $count = $d.Rows.Count
    $d.Row.Top = [Math]::Max($d.Tops[0], [Math]::Min($d.Tops[$count - 1], $d.Tops[$d.From] + $dy))
    $slot = if ($count -gt 1) { $d.Tops[1] - $d.Tops[0] } else { 52 }
    $d.To = Get-UiDropIndex ($d.Row.Top + $d.Row.Height / 2) $d.Tops[0] $slot $count
    $order = @(Move-UiListItem @(0..($count - 1) | ForEach-Object { "$_" }) $d.From $d.To)       # which row is in which place now
    for ($place = 0; $place -lt $count; $place++) {
        $row = $d.Rows[[int]$order[$place]]
        if ($row -ne $d.Row) { $row.Top = $d.Tops[$place] }
    }
}

# Button released: a drag saves the new order; a click on a name toggles it
function Stop-MainDrag($Sender, $E) {
    $d = $script:MDrag
    if (-not $d) { return }
    $script:MDrag = $null
    $Sender.Capture = $false
    if ($d.Row.IsDisposed) { return }
    if ($d.Moving) {
        if ($d.To -ne $d.From) {
            $names = @(Move-UiListItem @($d.Rows | ForEach-Object { $_.Tag.Name }) $d.From $d.To)
            if ($d.Row.Tag.Group -eq 'hv') { Set-UiVmOrder $names } else { Set-UiCustomOrder $names }
        }
        Update-Ui -Force
    } elseif ($Sender -is [System.Windows.Forms.Label] -and $Sender.Tag -and
              $Sender.ClientRectangle.Contains($Sender.PointToClient([System.Windows.Forms.Cursor]::Position))) {
        Set-MainItemShown $d.Row.Tag
    }
}

# After the window got taller (more VMs): slide it up so it never hangs off the bottom of the screen
function Move-MainWindowOnScreen {
    $form = $script:UiForm
    $area = [System.Windows.Forms.Screen]::FromControl($form).WorkingArea
    $top = [Math]::Max($area.Top, [Math]::Min($form.Top, $area.Bottom - $form.Height))
    if ($top -ne $form.Top) { $form.Top = $top }
}

function Render($m) {
    $T = $script:MT; $X = $script:MX; $W = $script:MW; $CardH = 96
    Clear-UiPanel $script:MPanel
    $script:MDrag = $null
    $script:MStats = @{}; $script:MStatusLabels = @{}
    $y = 10
    foreach ($g in @(@('Hyper-V', $m.HyperV, 'hv'), @('Custom', $m.Custom, 'custom'))) {
        $items = @($g[1])
        $total = $items.Count
        if (-not $script:MManage) { $items = @($items | Where-Object { -not $_.Hidden }) }    # hidden ones only show in the edit mode
        $script:MDragCards[$g[2]] = @()
        if (-not (Add-MainHeader $g[0] $items.Count $g[2] ([ref]$y))) { continue }
        if (-not $items.Count) {
            $empty = if ($total -gt 0) { "All $(if ($g[2] -eq 'hv') { 'VMs' } else { 'connections' }) are hidden. Use the edit button to show them." } else { Get-UiEmptyText $m $g[2] }
            $script:MPanel.Controls.Add((New-UiLabel $empty ($X + 4) $y ($W - 8) 22 $script:MfSmall $T.Muted $T.Back))
            $y += 30
        }
        foreach ($it in $items) {
            if ($script:MManage) {          # edit row: a drag handle, a checkbox (shown or hidden), the name and the state
                $c = New-Object HvmCard
                $c.SetBounds($X, $y, $W, 44)
                $c.BackColor = $T.Back; $c.Fill = $T.Surface; $c.BorderColor = $T.Border; $c.Radius = $T.RadiusCard
                $tag = @{ Name = $it.Name; Group = $g[2]; Shown = (-not $it.Hidden) }
                $c.Tag = $tag
                $grip = New-UiLabel (ConvertTo-MainGlyph $script:Glyph.Grip) 8 11 26 22 $script:MfIcon $T.Muted $T.Surface 'MiddleCenter'
                $grip.Cursor = [System.Windows.Forms.Cursors]::SizeNS
                $script:MTip.SetToolTip($grip, 'Drag to reorder')
                $c.Controls.Add($grip)
                $box = New-MainCheck (-not $it.Hidden) 40 11
                $box.Tag = $tag
                $box.Add_Click({ Set-MainItemShown $this.Tag })        # shown -> hide, hidden -> show
                $c.Controls.Add($box)
                $nameLabel = New-UiLabel $it.Name 74 11 ($W - 74 - 100) 22 $script:MfName $(if ($it.Hidden) { $T.Muted } else { $T.Text }) $T.Surface
                $nameLabel.Tag = $tag; $nameLabel.Cursor = [System.Windows.Forms.Cursors]::Hand       # a click on the name toggles it like the checkbox
                $c.Controls.Add($nameLabel)
                $stateLabel = New-UiLabel $(if ($it.Hidden) { 'Hidden' } else { $it.State }) ($W - 12 - 88) 11 88 22 $script:MfSmall $T.Muted $T.Surface 'MiddleRight'
                $c.Controls.Add($stateLabel)
                foreach ($grab in @($c, $grip, $nameLabel, $stateLabel)) {       # the row is dragged by any part of it but the checkbox
                    $grab.Add_MouseDown({ param($s, $e) Start-MainDrag $s $e })
                    $grab.Add_MouseMove({ param($s, $e) Move-MainDrag $s $e })
                    $grab.Add_MouseUp({ param($s, $e) Stop-MainDrag $s $e })
                }
                $script:MDragCards[$g[2]] += , $c
                $script:MPanel.Controls.Add($c)
                $y += 44 + 8
                continue
            }
            $c = New-Object HvmCard
            $c.SetBounds($X, $y, $W, $CardH)
            $c.BackColor = $T.Back; $c.Fill = $T.Surface; $c.BorderColor = $T.Border; $c.Radius = $T.RadiusCard
            $place = switch ($it.State) { 'Running' { 'No signal' } default { $it.State } }     # Off / RDP/SSH show their own name
            $c.Controls.Add((New-MainThumb $it 12 12 112 72 $place))
            $dotColor = if ($it.State -eq 'Running' -or $it.Online) { $T.Run } elseif ($it.State -in 'Off', 'RDP', 'SSH', 'RDP/SSH') { $T.Off } else { $T.Warn }
            $dot = [string][char]0x25CF
            $c.Controls.Add((New-UiLabel $dot 136 11 16 22 $script:MfDot $dotColor $T.Surface))
            $c.Controls.Add((New-UiLabel $it.Name 152 11 ($W - 152 - 12) 22 $script:MfName $T.Text $T.Surface))
            if ($it.Kind -eq 'hv' -and $it.Busy) {       # what a running Start / SSH / Stop is doing right now (kept current by Update-Live)
                $note = New-UiLabel $(if ($it.Status) { $it.Status } else { 'Working...' }) 152 33 ($W - 152 - 12) 18 $script:MfSmall $T.Warn $T.Surface
                $c.Controls.Add($note)
                $script:MStatusLabels[$it.Name] = $note
                $script:MTip.SetToolTip($note, $note.Text)
            } elseif ($it.Kind -eq 'hv' -and (Get-MainVmStat $it)) {
                $c.Controls.Add((New-MainStat $it 152 33 ($W - 152 - 12) 18))
            } else {
                $c.Controls.Add((New-UiLabel $it.Detail 152 33 ($W - 152 - 12) 18 $script:MfSmall $T.Muted $T.Surface))
            }
            $a = @(Get-UiRowActions $it)
            $bx = 136; $gap = 6; $bw = [int](($W - 12 - $bx - ($a.Count - 1) * $gap) / $a.Count)
            for ($i = 0; $i -lt $a.Count; $i++) {
                $c.Controls.Add((New-MainIcon $a[$i] $it ($bx + $i * ($bw + $gap)) 58 $bw 26 ($i -eq 0)))
            }
            $script:MPanel.Controls.Add($c)
            $y += $CardH + 8
        }
        $y += 8
    }
    # A list taller than the window scrolls vertically, and the scroll bar takes some of the width. Narrow the cards
    # then (and widen them again once it fits) so the panel never needs a horizontal scroll bar.
    if (-not $script:MHeightSet) {          # the starting height is set once: after that it belongs to the user
        $script:MHeightSet = $true
        $script:UiForm.ClientSize = New-Object System.Drawing.Size($script:UiForm.ClientSize.Width, (Get-MainClientHeight))
    }
    $h = $script:UiForm.ClientSize.Height
    $needsScroll = ($y + 4) -gt $h
    $fit = $script:UiForm.ClientSize.Width - 2 * $X - $(if ($needsScroll) { [System.Windows.Forms.SystemInformation]::VerticalScrollBarWidth } else { 0 })
    if ($script:MW -ne $fit) { $script:MW = $fit; Render $m; return }
    Move-MainWindowOnScreen
}

# ---------- settings window ----------
# The Settings window: the Settings section of config.json as switches, fields and a choice.
# Every change is saved as soon as it is made (switches/choice at once, fields when you leave them or press Enter).

$script:MSettingFields = @()
$script:MSettingChoices = @{}
$script:MPresetCustom = @{}      # setting key -> $true while its "Custom" button is chosen and the text field is shown

# What the page shows. Type: toggle | text | number (Min/Max) | choice (Options = value, caption) | dropdown |
# presets (Options = value, caption buttons plus a Custom button that shows a text field; the value is saved as text).
# A toggle with Get and Set keeps its state outside config.json: Get reads it, Set applies it, and Reset leaves it alone.
$script:MSettingGroups = @(
    @{ Title = 'Startup'; Items = @(
        @{ Key = 'RunAtStartup'; Type = 'toggle'; Label = 'Run at startup'; Desc = 'Starts Hyper Launchpad when you sign in to Windows, with a Task Scheduler task that gives it administrator rights without a UAC prompt. Anything that can change this copy''s files then runs as administrator at every sign-in, so install it protected first (see Security).'; Get = { Test-HvmStartupTask }; Set = { param($On) Set-HvmStartupTask $On -ConfigFile $script:MConfigArg } }
    ) },
    @{ Title = 'GPU pass-through'; Items = @(
        @{ Key = 'GpuFilter'; Type = 'presets'; Label = 'Graphics card'; Desc = 'Only host GPUs whose name contains this text are shared with the VMs. Pick your GPU maker, or Custom to type part of the GPU name (for example RTX 4070). Leave the Custom field empty to use every GPU.'; Options = @(@('NVIDIA', 'NVIDIA'), @('AMD', 'AMD'), @('Intel', 'Intel')) },
        @{ Key = 'SetupGpuAdapter'; Type = 'toggle'; Label = 'Add the GPU adapter automatically'; Desc = 'If a VM has no GPU partition yet, add and configure one before it starts.' },
        @{ Key = 'CleanOldDrivers'; Type = 'toggle'; Label = 'Remove old drivers first'; Desc = 'Wipe the GPU drivers copied earlier into the VM before copying the current ones.' }
    ) },
    @{ Title = 'Starting a VM'; Items = @(
        @{ Key = 'PreLaunchTimeoutSeconds'; Type = 'number'; Min = 5; Max = 3600; Label = 'Pre-launch script time limit (seconds)'; Desc = 'A pre-launch script that runs longer than this is stopped and the VM is not started.' },
        @{ Key = 'ConnectMode'; Type = 'choice'; Label = 'After the VM has started'; Desc = 'RDP opens Remote Desktop, SSH opens a terminal, Console opens the Hyper-V console window, Nothing only starts the VM.'; Options = @(@('rdp', 'RDP'), @('ssh', 'SSH'), @('console', 'Console'), @('none', 'Nothing')) },
        @{ Key = 'RdpWaitSeconds'; Type = 'number'; Min = 10; Max = 1800; Label = 'Wait for the VM to boot (seconds)'; Desc = 'How long to wait for Remote Desktop or SSH to answer before giving up.' }
    ) },
    @{ Title = 'SSH'; Items = @(
        @{ Key = 'SshTerminal'; Type = 'dropdown'; Label = 'Terminal'; Desc = 'The terminal the SSH button opens. Only the terminals found on this computer are listed. They open with this app''s administrator rights, so Windows Terminal shows Administrator in its title.' },
        @{ Key = 'SshUser'; Type = 'text'; Label = 'User name'; Desc = 'Default SSH user. Leave empty to let ssh use your Windows user name. A VM can have its own (Edit).' },
        @{ Key = 'SshPort'; Type = 'number'; Min = 1; Max = 65535; Label = 'Port'; Desc = 'Default SSH port, normally 22.' },
        @{ Key = 'SshKeyFile'; Type = 'text'; Label = 'Private key file'; Desc = 'Optional key passed to ssh -i. Leave empty to use your default keys or ssh-agent.' },
        @{ Key = 'SshForwardAgent'; Type = 'toggle'; Label = 'Forward my ssh-agent (-A)'; Desc = 'Lets the remote host use your ssh-agent, and so your keys, to log in onward. The key itself is never copied. Only for hosts you trust. A VM or connection can override it (Edit).' }
    ) },
    @{ Title = 'Custom connections'; Items = @(
        @{ Key = 'ConnectionCheckSeconds'; Type = 'number'; Min = 0; Max = 3600; Label = 'Check if online every (seconds)'; Desc = 'How often the saved connections are checked for answering on their Remote Desktop or SSH port, while the window is shown. Nothing is checked while it is hidden in the tray or minimized. 0 turns the check off.' }
    ) },
    @{ Title = 'Remote Desktop'; Items = @(
        @{ Key = 'RdpFontSmoothing'; Type = 'toggle'; Label = 'Smooth fonts'; Desc = '' },
        @{ Key = 'Rdp60Fps'; Type = 'toggle'; Label = 'Smooth 60 fps display'; Desc = 'Sets the desktop frame rate inside the VM to 60 fps.' },
        @{ Key = 'RdpHighAudio'; Type = 'toggle'; Label = 'High quality audio'; Desc = '' },
        @{ Key = 'RdpPerVmNote'; Type = 'info'; Label = 'Per VM and connection'; Desc = 'The user name, full screen, all monitors and what is shared (clipboard, microphone, printers, smart cards, security keys, drives) are set in the Edit window of each VM and each connection.' }
    ) },
    @{ Title = 'Security'; Items = @(
        @{ Key = 'RdpSign'; Type = 'toggle'; Label = 'Sign the Remote Desktop file'; Desc = 'Signs the connection file with a local certificate so Windows skips its security prompt.' },
        @{ Key = 'AllowBlankPasswordRdp'; Type = 'toggle'; Label = 'Allow a blank password'; Desc = 'Lets Remote Desktop sign in to VM accounts without a password. Refused automatically when the VM is on an external switch.' },
        @{ Key = 'RequireSecurePreLaunch'; Type = 'toggle'; Label = 'Only run protected pre-launch scripts'; Desc = 'This app runs as administrator, so a pre-launch script that any user can edit is a way to get code run as administrator. With this on, a script is only run when only administrators can change it and its folder.' },
        @{ Key = 'RemoveSigningCert'; Type = 'action'; Label = 'Signing certificate'; Button = 'Remove'; Desc = 'Signing Remote Desktop files makes this PC trust a local certificate. Remove it from the certificate stores here; it is created again the next time a file is signed unless signing is off.'; Run = { Invoke-MainRemoveSigningCert } },
        @{ Key = 'InstallStatus'; Type = 'info'; Label = 'Where this copy runs'; Desc = { Get-MainInstallNote } }
    ) },
    @{ Title = 'Info'; Items = @(
        @{ Key = 'AppVersion'; Type = 'info'; Label = 'Version'; Desc = { Get-HvmAppVersion } }
    ) }
)

function Get-MainTextHeight([string]$Text, $Font, [int]$Width) {
    if (-not $Text) { return 0 }
    $flags = [System.Windows.Forms.TextFormatFlags]::WordBreak -bor [System.Windows.Forms.TextFormatFlags]::NoPadding
    [System.Windows.Forms.TextRenderer]::MeasureText($Text, $Font, (New-Object System.Drawing.Size($Width, 0)), $flags).Height + 2
}

function New-MainNote([string]$Text, [int]$X, [int]$Y, [int]$W, $Font, $Fore) {
    $label = New-UiLabel $Text $X $Y $W (Get-MainTextHeight $Text $Font $W) $Font $Fore $script:MT.Back 'TopLeft'
    $label.UseCompatibleTextRendering = $false
    $label
}

function Set-MainStatus([string]$Text, [bool]$Bad = $false) {
    if (-not $script:MStatus -or $script:MStatus.IsDisposed) { return }
    $script:MStatus.Text = $Text
    $script:MStatus.ForeColor = if ($Bad) { $script:MT.Warn } else { $script:MT.Run }
    $script:MStatusTimer.Stop(); $script:MStatusTimer.Start()
}

function Save-MainSetting([string]$Key, $Value) {
    try {
        Update-HvmConfigFile $script:UiConfig { param($data) $data.Settings[$Key] = $Value }.GetNewClosure()
        Set-MainStatus 'Saved'
    } catch { Set-MainStatus "Could not save: $($_.Exception.Message)" $true }
}

# Saves the value of a text or number field if it is valid and changed; an invalid entry goes back to the saved value
function Save-MainField($Field) {
    $meta = $Field.Tag
    $text = $Field.Text.Trim()
    $current = (Get-HvmConfig $script:UiConfig)[$meta.Key]
    if ($meta.Type -eq 'number') {
        $n = 0
        if (-not [int]::TryParse($text, [ref]$n) -or $n -lt $meta.Min -or $n -gt $meta.Max) {
            $Field.Text = "$current"
            Set-MainStatus "Enter a whole number from $($meta.Min) to $($meta.Max)." $true
            return
        }
        if ($n -ne $current) { Save-MainSetting $meta.Key $n }
        $Field.Text = "$n"
    } else {
        if ($text -match '[\r\n]') { $Field.Text = "$current"; Set-MainStatus 'This setting must be a single line.' $true; return }
        if ($text -cne $current) { Save-MainSetting $meta.Key $text }
        $Field.Text = $text
    }
}

# Fields that were typed in but not left yet (for example when you press Back or close the window right away)
function Save-MainPendingFields {
    foreach ($field in $script:MSettingFields) { if (-not $field.IsDisposed) { Save-MainField $field } }
}

# A drop-down in the theme colors: a button showing the chosen caption that opens a list of the options.
# $Options are @(value, caption); $OnChange gets the chosen value. Returns the button (its Tag holds the current Value).
function New-MainDropdown([int]$X, [int]$Y, [int]$W, $Options, [string]$Selected, [scriptblock]$OnChange) {
    $T = $script:MT
    $hit = @($Options | Where-Object { $_[0] -eq $Selected })[0]
    if (-not $hit) { $hit = @($Options)[0] }
    $border = if ($T.Outline) { $T.Border } else { $T.Border }
    $face = New-UiBtn $hit[1] $X $Y $W 36 $T.Field $T.Text $T.RadiusInput $true $script:MfBody $border $T.Back -Left
    $face.Icon = ConvertTo-MainGlyph $script:Glyph.Down
    $face.IconFont = $script:MfIconSmall
    $face.Tag = @{ Value = $hit[0]; Options = @($Options); OnChange = $OnChange }
    $face.Add_Click({
        $button = $this
        $theme = $script:MT
        $options = $button.Tag.Options
        $rowH = 32
        $pop = New-Object System.Windows.Forms.Form
        $pop.FormBorderStyle = 'None'; $pop.ShowInTaskbar = $false; $pop.StartPosition = 'Manual'
        $pop.BackColor = $theme.Border; $pop.Padding = New-Object System.Windows.Forms.Padding(1)
        $pop.Size = New-Object System.Drawing.Size($button.Width, ($options.Count * $rowH + 2))
        $below = $button.PointToScreen((New-Object System.Drawing.Point(0, ($button.Height + 2))))
        $area = [System.Windows.Forms.Screen]::FromControl($button).WorkingArea
        # open upwards when the list would run off the bottom of the screen
        $pop.Location = if ($below.Y + $pop.Height -gt $area.Bottom) { $button.PointToScreen((New-Object System.Drawing.Point(0, (-2 - $pop.Height)))) } else { $below }
        $y = 1
        foreach ($option in $options) {
            $on = ($option[0] -eq $button.Tag.Value)
            $fill = if ($on) { $theme.Accent } else { $theme.Field }
            $fore = if ($on) { $theme.AccentFg } else { $theme.Text }
            $row = New-UiBtn $option[1] 1 $y ($button.Width - 2) $rowH $fill $fore 0 $true $script:MfBody $null $theme.Field -Left
            $row.Tag = @{ Face = $button; Option = $option; Pop = $pop }
            $row.Add_Click({
                $t = $this.Tag
                $t.Face.Text = $t.Option[1]; $t.Face.Tag.Value = $t.Option[0]; $t.Face.Invalidate()
                $t.Pop.Close()
                & $t.Face.Tag.OnChange $t.Option[0]
            })
            $pop.Controls.Add($row)
            $y += $rowH
        }
        $pop.Add_Deactivate({ $this.Close() })       # a click anywhere else closes the list
        $pop.Show($button.FindForm())
    })
    $face
}

function Set-MainChoiceLook($Button, [bool]$On) {
    $T = $script:MT
    if ($On) { $Button.Fill = $T.Accent; $Button.TextColor = $T.AccentFg; $Button.BorderColor = [System.Drawing.Color]::Empty }
    else { $Button.Fill = $T.Surface2; $Button.TextColor = $T.Text; $Button.BorderColor = $(if ($T.Outline) { $T.Border } else { [System.Drawing.Color]::Empty }) }
    $Button.Invalidate()
}

# A switch whose state lives outside config.json (Run at startup): applies it at once, and flips back if that fails
function Set-MainLiveToggle($Toggle) {
    if ($Toggle.Tag.Undoing) { return }
    try { & $Toggle.Tag.Set $Toggle.Checked; Set-MainStatus 'Saved' }
    catch {
        $Toggle.Tag.Undoing = $true
        try { $Toggle.Checked = -not $Toggle.Checked } finally { $Toggle.Tag.Undoing = $false }
        Set-MainStatus "Could not change it: $($_.Exception.Message)" $true
    }
}

function Select-MainChoice([string]$Key, [string]$Value) {
    Save-MainSetting $Key $Value
    foreach ($button in $script:MSettingChoices[$Key]) { Set-MainChoiceLook $button ($button.Tag.Value -eq $Value) }
}

# The "Remove" button of the signing certificate setting
function Invoke-MainRemoveSigningCert {
    $answer = [System.Windows.Forms.MessageBox]::Show("Remove the local certificate that signs Remote Desktop files from this PC's certificate stores?`n`nWindows shows its security prompt for Remote Desktop files again until a file is signed with a new certificate.", 'Hyper Launchpad', 'YesNo', 'Question')
    if ($answer -ne 'Yes') { return }
    try { Set-MainStatus $(if ((Remove-HvmSigningCert) -gt 0) { 'Certificate removed' } else { 'There was no certificate to remove' }) }
    catch { Set-MainStatus "Could not remove it: $($_.Exception.Message)" $true }
}

# The note of the "Where this copy runs" setting: is what runs as administrator protected from normal-user programs?
function Get-MainInstallNote {
    $s = Get-HvmInstallStatus
    if ($s.ScriptsSafe -and $s.ConfigSafe) { return 'This copy and its settings file can only be changed by administrators.' }
    'This copy or its settings file can be changed without administrator rights, and this app runs them as administrator. To protect them, install it with src\tools\Install-HyperLaunchpad.ps1.'
}

# A preset button of a 'presets' setting: a preset saves its value, Custom only shows the text field (the saved value
# stays as it is until something is typed). The page is rebuilt to show or hide the field, keeping the scroll position.
function Select-MainPreset([string]$Key, [string]$Value, [bool]$Custom) {
    Save-MainPendingFields
    $scroll = -$script:MSettingsPanel.AutoScrollPosition.Y
    $script:MPresetCustom[$Key] = $Custom
    if (-not $Custom) { Save-MainSetting $Key $Value }
    Update-MainSettingsPage $script:MSettingsPanel $script:MSettingsX $script:MSettingsW
    $script:MSettingsPanel.AutoScrollPosition = New-Object System.Drawing.Point(0, $scroll)
}

function Reset-MainSettings {
    $answer = [System.Windows.Forms.MessageBox]::Show('Reset all settings on this page to their defaults?', 'Hyper Launchpad', 'YesNo', 'Question')
    if ($answer -eq 'Yes') { Restore-MainDefaults }
}

function Restore-MainDefaults {
    $defaults = Get-HvmTunableSettings
    $keys = @($script:MSettingGroups | ForEach-Object { $_.Items } | Where-Object { $_.Type -notin "action", "info" -and -not $_.Set } | ForEach-Object { $_.Key })    # buttons, notes and Run at startup hold no value in config.json
    try {
        Update-HvmConfigFile $script:UiConfig { param($data) foreach ($k in $keys) { $data.Settings[$k] = $defaults[$k] } }.GetNewClosure()
        $script:MPresetCustom = @{}
        Update-MainSettingsPage $script:MSettingsPanel $script:MSettingsX $script:MSettingsW
        Set-MainStatus 'Defaults restored'
    } catch { Set-MainStatus "Could not reset: $($_.Exception.Message)" $true }
}

# Fills a panel with the settings: a short note, status + reset, then every group. $cx / $cw = left edge and width.
function Update-MainSettingsPage($Panel, [int]$cx, [int]$cw) {
    $T = $script:MT
    Clear-UiPanel $Panel
    $Panel.SuspendLayout()
    $script:MSettingFields = @(); $script:MSettingChoices = @{}
    $cfg = Get-HvmConfig $script:UiConfig
    $line = if ($T.Outline) { $T.Border } else { Get-UiMix $T.Back $T.Text 0.12 }
    $border = if ($T.Outline) { $T.Border } else { $null }

    $cy = 18
    $intro = 'Changes are saved as you make them. These settings apply to the Hyper-V VMs; custom connections have their own options (Edit).'
    $Panel.Controls.Add((New-MainNote $intro $cx $cy $cw $script:MfSmall $T.Muted))
    $cy += (Get-MainTextHeight $intro $script:MfSmall $cw) + 10
    $script:MStatus = New-UiLabel '' $cx ($cy + 4) ($cw - 136) 20 $script:MfSmall $T.Run $T.Back
    $Panel.Controls.Add($script:MStatus)
    $reset = New-UiBtn 'Reset to defaults' ($cx + $cw - 126) $cy 126 28 $T.Surface2 $T.Muted $T.RadiusBtn $true $script:MfSmall $border $T.Back
    $reset.Add_Click({ Reset-MainSettings })
    $Panel.Controls.Add($reset)
    $cy += 44

    foreach ($group in $script:MSettingGroups) {
        $title = if ($T.HeaderCaps) { $group.Title.ToUpper() } else { $group.Title }
        $Panel.Controls.Add((New-UiLabel $title $cx $cy $cw 22 $(if ($T.HeaderCaps) { $script:MfCaps } else { $script:MfHead }) $(if ($T.HeaderCaps) { $T.Muted } else { $T.Text }) $T.Back))
        $cy += 24
        $Panel.Controls.Add((New-UiLine $cx $cy $cw $line))
        $cy += 14
        foreach ($item in $group.Items) {
            $value = if ($item.Get) {
                try { & $item.Get } catch { Write-UiLog "Settings: could not read $($item.Key): $($_.Exception.Message)"; $false }
            } else { $cfg[$item.Key] }
            $desc =if ($item.Desc -is [scriptblock]) { & $item.Desc } else { $item.Desc }     # a note can be worked out when the page is built
            if ($item.Type -eq 'toggle') {
                $toggle = New-MainToggle $item.Label $cx $cy $cw ([bool]$value)
                $toggle.Tag = @{ Key = $item.Key; Set = $item.Set; Undoing = $false }
                $toggle.Add_CheckedChanged({ if ($this.Tag.Set) { Set-MainLiveToggle $this } else { Save-MainSetting $this.Tag.Key $this.Checked } })
                $Panel.Controls.Add($toggle)
                $cy += 28
                if ($desc) {
                    $note = New-MainNote $desc ($cx + 46) $cy ($cw - 46) $script:MfSmall $T.Muted
                    $Panel.Controls.Add($note); $cy += $note.Height + 2
                }
                $cy += 12
            } else {
                $Panel.Controls.Add((New-UiLabel $item.Label $cx $cy $cw 20 $script:MfLabel $T.Text $T.Back))
                $cy += 21
                if ($desc) {
                    $note = New-MainNote $desc $cx $cy $cw $script:MfSmall $T.Muted
                    $Panel.Controls.Add($note); $cy += $note.Height + 6
                }
                if ($item.Type -eq 'info') {
                    $cy += 10                                   # a note only: nothing to click or type
                } elseif ($item.Type -eq 'action') {
                    $act = New-UiBtn $item.Button $cx $cy 110 34 $T.Surface2 $T.Text $T.RadiusBtn $true $script:MfBody $border $T.Back
                    $act.Tag = @{ Run = $item.Run }
                    $act.Add_Click({ & $this.Tag.Run })
                    $Panel.Controls.Add($act)
                    $cy += 34 + 16
                } elseif ($item.Type -eq 'choice') {
                    $gap = 6; $bw = [int](($cw - $gap * ($item.Options.Count - 1)) / $item.Options.Count)
                    $buttons = @(); $i = 0
                    foreach ($option in $item.Options) {
                        $b = New-UiBtn $option[1] ($cx + $i * ($bw + $gap)) $cy $bw 34 $T.Surface2 $T.Text $T.RadiusBtn $true $script:MfBody $null $T.Back
                        $b.Tag = @{ Key = $item.Key; Value = $option[0] }
                        $b.Add_Click({ Select-MainChoice $this.Tag.Key $this.Tag.Value })
                        Set-MainChoiceLook $b ($option[0] -eq $value)
                        $Panel.Controls.Add($b); $buttons += $b; $i++
                    }
                    $script:MSettingChoices[$item.Key] = $buttons
                    $cy += 34 + 16
                } elseif ($item.Type -eq 'presets') {
                    # a saved value that matches no preset (or Custom just clicked) means Custom
                    $isCustom = Test-UiPresetCustom $item.Options "$value" ([bool]$script:MPresetCustom[$item.Key])
                    $all = @($item.Options) + , @('', 'Custom')
                    $gap = 6; $bw = [int](($cw - $gap * ($all.Count - 1)) / $all.Count)
                    $i = 0
                    foreach ($option in $all) {
                        $b = New-UiBtn $option[1] ($cx + $i * ($bw + $gap)) $cy $bw 34 $T.Surface2 $T.Text $T.RadiusBtn $true $script:MfBody $null $T.Back
                        $b.Tag = @{ Key = $item.Key; Value = $option[0]; Custom = ($option[1] -eq 'Custom') }
                        $b.Add_Click({ Select-MainPreset $this.Tag.Key $this.Tag.Value $this.Tag.Custom })
                        Set-MainChoiceLook $b $(if ($option[1] -eq 'Custom') { $isCustom } else { (-not $isCustom) -and ($option[0] -eq $value) })
                        $Panel.Controls.Add($b); $i++
                    }
                    $cy += 34 + 16
                    if ($isCustom) {
                        $field = New-MainField $cx $cy $cw "$value"
                        $field.Tag = @{ Key = $item.Key; Type = 'text' }
                        $field.Inner.Add_Leave({ Save-MainField $this.Parent })
                        $field.Inner.Add_KeyDown({ param($s, $e) if ($e.KeyCode -eq 'Enter') { $e.SuppressKeyPress = $true; Save-MainField $s.Parent; $s.SelectAll() } })
                        $Panel.Controls.Add($field); $script:MSettingFields += $field
                        $cy += 36 + 16
                    }
                } elseif ($item.Type -eq 'dropdown') {
                    $settingKey = $item.Key
                    $dropdown = New-MainDropdown $cx $cy ($cw - 96) (Get-UiTerminalOptions "$value") "$value" ({ param($v) Save-MainSetting $settingKey $v }.GetNewClosure())
                    $Panel.Controls.Add($dropdown)
                    $rescan = New-UiBtn 'Rescan' ($cx + $cw - 88) $cy 88 $dropdown.Height $T.Surface2 $T.Text $T.RadiusBtn $true $script:MfBody $border $T.Back
                    $rescan.Add_Click({ Update-MainSettingsPage $script:MSettingsPanel $script:MSettingsX $script:MSettingsW; Set-MainStatus 'Terminals scanned' })
                    $Panel.Controls.Add($rescan)
                    $cy += $dropdown.Height + 16
                } else {
                    $field = New-MainField $cx $cy $cw "$value"
                    $field.Tag = @{ Key = $item.Key; Type = $item.Type; Min = $item.Min; Max = $item.Max }
                    $field.Inner.Add_Leave({ Save-MainField $this.Parent })
                    $field.Inner.Add_KeyDown({ param($s, $e) if ($e.KeyCode -eq 'Enter') { $e.SuppressKeyPress = $true; Save-MainField $s.Parent; $s.SelectAll() } })
                    $Panel.Controls.Add($field); $script:MSettingFields += $field
                    $cy += 36 + 16
                }
            }
        }
        $cy += 6
    }
    $Panel.Controls.Add((New-UiLine $cx $cy 1 $T.Back))     # bottom margin under the last row
    $Panel.ResumeLayout($true)
    $Panel.AutoScrollPosition = New-Object System.Drawing.Point(0, 0)
    $Panel.Invalidate($true); $Panel.Update()               # without this the first view can stay half painted until it is scrolled
}

# The Settings window: opens over the main window like the Edit dialog (also when the main window is hidden in the tray)
function Show-MainSettings {
    $T = $script:MT
    $d = New-Object System.Windows.Forms.Form
    $d.Text = 'Settings'
    $d.FormBorderStyle = 'FixedDialog'; $d.MaximizeBox = $false; $d.MinimizeBox = $false; $d.ShowInTaskbar = $false
    $d.StartPosition = 'CenterParent'; $d.BackColor = $T.Back; $d.ForeColor = $T.Text; $d.Font = $script:MfBody
    Set-MainChrome $d
    $work = [System.Windows.Forms.Screen]::FromControl($script:UiForm).WorkingArea.Height
    $d.ClientSize = New-Object System.Drawing.Size(380, ([Math]::Min(660, [Math]::Max(420, $work - 110))))
    $panel = New-Object System.Windows.Forms.Panel
    $panel.Dock = 'Fill'; $panel.AutoScroll = $true; $panel.BackColor = $T.Back
    Set-MainScrollTheme $panel
    $d.Controls.Add($panel)
    # 22 px margins; the right one also leaves room for the scroll bar
    $script:MSettingsPanel = $panel; $script:MSettingsX = 22; $script:MSettingsW = 318
    Update-MainSettingsPage $panel 22 318
    try { [void]$d.ShowDialog($script:UiForm) }
    finally {
        Save-MainPendingFields                     # a field typed in but not left yet
        $script:MSettingFields = @(); $script:MSettingChoices = @{}; $script:MPresetCustom = @{}; $script:MStatus = $null
        $d.Dispose()
    }
}
# ---------- form controls of the edit dialogs ----------

function New-MainField([int]$X, [int]$Y, [int]$W, [string]$Text) {
    $T = $script:MT
    $f = New-Object HvmField
    $f.SetBounds($X, $Y, $W, 36)
    $f.Font = $script:MfInput
    $f.Fill = $T.Field; $f.BorderColor = $T.Border; $f.FocusColor = $T.Accent; $f.TextColor = $T.Text; $f.Radius = $T.RadiusInput
    $f.BackColor = $T.Back
    $f.Text = $Text
    $f.Apply()
    $f
}

function New-MainToggle([string]$Text, [int]$X, [int]$Y, [int]$W, [bool]$Checked) {
    $T = $script:MT
    $tg = New-Object HvmToggle
    $tg.SetBounds($X, $Y, $W, 26)
    $tg.Text = $Text; $tg.Font = $script:MfBody
    $tg.OnColor = $T.Accent; $tg.OffColor = Get-UiMix $T.Surface2 $T.Muted 0.4; $tg.KnobColor = [System.Drawing.Color]::White; $tg.TextColor = $T.Text
    $tg.BackColor = $T.Back
    $tg.Checked = $Checked
    $tg
}
# The SSH inputs of the edit dialog: a port field (next to a user field when -WithUser) and the key file with a
# Browse button. Returns the boxes plus every control added (so the caller can show / hide them) and the height used.
function Add-MainSshFields($Dialog, [int]$X, [int]$Y, [int]$W, [bool]$WithUser, [string]$User, [int]$Port, [string]$KeyFile, [bool]$ForwardAgent = $false) {
    $T = $script:MT
    $controls = @()
    $outline = if ($T.Outline) { $T.Border } else { $null }
    $caption = {
        param($text, $cx, $cy, $cw)
        $label = if ($T.HeaderCaps) { $text.ToUpper() } else { $text }
        New-UiLabel $label $cx $cy $cw 18 $(if ($T.HeaderCaps) { $script:MfCaps } else { $script:MfLabel }) $T.Muted $T.Back
    }
    $portW = if ($WithUser) { 92 } else { 120 }
    $boxUser = $null
    if ($WithUser) {
        $controls += & $caption 'SSH user (optional)' $X $Y ($W - $portW - 8)
        $boxUser = New-MainField $X ($Y + 22) ($W - $portW - 8) $User
        $controls += $boxUser
    }
    $portX = if ($WithUser) { $X + $W - $portW } else { $X }
    $controls += & $caption 'SSH port' $portX $Y $portW
    $boxPort = New-MainField $portX ($Y + 22) $portW $(if ($Port -gt 0) { "$Port" } else { '' })
    $controls += $boxPort
    $Y += 70
    $controls += & $caption 'SSH key file (optional)' $X $Y $W
    $boxKey = New-MainField $X ($Y + 22) ($W - 92) $KeyFile
    $controls += $boxKey
    $browse = New-UiBtn 'Browse' ($X + $W - 84) ($Y + 22) 84 36 $T.Surface2 $T.Text $T.RadiusBtn $true $script:MfBody $outline $T.Back
    $browse.Add_Click({
        $ofd = New-Object System.Windows.Forms.OpenFileDialog
        $ofd.Filter = 'All files (*.*)|*.*'
        $sshDir = Join-Path $env:USERPROFILE '.ssh'
        if (Test-Path -LiteralPath $sshDir) { $ofd.InitialDirectory = $sshDir }
        if ($ofd.ShowDialog() -eq 'OK') { $boxKey.Text = $ofd.FileName }
    }.GetNewClosure())
    $controls += $browse
    $tForward = New-MainToggle 'Forward my ssh-agent (-A)' $X ($Y + 70) $W $ForwardAgent
    $tip = 'Lets the remote host use your ssh-agent, and so your keys, to log in onward (git, other servers) while you are connected. The key itself is never copied. Only turn it on for hosts you trust.'
    $script:MTip.SetToolTip($tForward, $tip)
    $controls += $tForward
    foreach ($c in $controls) { $Dialog.Controls.Add($c) }
    [pscustomobject]@{ User = $boxUser; Port = $boxPort; Key = $boxKey; Forward = $tForward; Controls = $controls; Height = 172 }
}

# ---------- the edit dialogs ----------
# One dialog for a Hyper-V VM (Show-UiVmDialog) and one for a saved connection (Show-UiConnectionDialog), built from
# the same parts. What may be typed in is checked by the functions of HyperLaunchpad.UiLogic.ps1.

# Metrics shared by the dialogs: left edge, width, height of a captioned field, of a toggle row, and the space
# above and below a divider line
$script:MDlg = @{ X = 22; W = 336; Field = 70; Toggle = 36; Pad = 18 }

function New-MainDialogForm([string]$Title) {
    $T = $script:MT
    $d = New-Object System.Windows.Forms.Form
    $d.Text = $Title
    $d.FormBorderStyle = 'FixedDialog'; $d.MaximizeBox = $false; $d.MinimizeBox = $false; $d.ShowInTaskbar = $false
    $d.StartPosition = 'CenterParent'; $d.BackColor = $T.Back; $d.ForeColor = $T.Text; $d.Font = $script:MfBody
    Set-MainChrome $d
    $d
}

function Add-MainCaption($Dialog, [string]$Text, [int]$Y) {
    $T = $script:MT
    $label = if ($T.HeaderCaps) { $Text.ToUpper() } else { $Text }
    $Dialog.Controls.Add((New-UiLabel $label $script:MDlg.X $Y $script:MDlg.W 18 $(if ($T.HeaderCaps) { $script:MfCaps } else { $script:MfLabel }) $T.Muted $T.Back))
}

function Add-MainDivider($Dialog, [int]$Y) {
    $Dialog.Controls.Add((New-UiLine $script:MDlg.X $Y $script:MDlg.W $script:MT.Border))
}

# A caption with a text field below it; returns the field
function Add-MainTextRow($Dialog, [string]$Caption, [string]$Text, [int]$Y) {
    Add-MainCaption $Dialog $Caption $Y
    $box = New-MainField $script:MDlg.X ($Y + 22) $script:MDlg.W $Text
    $Dialog.Controls.Add($box)
    $box
}

# The Parsec peer ID field of an edit dialog with a note under it; moves $Y below them and returns the field
function Add-MainParsecRow($Dialog, [string]$PeerId, [ref]$Y) {
    $T = $script:MT
    $box = Add-MainTextRow $Dialog 'Parsec peer ID (optional)' $PeerId $Y.Value
    $note = 'The red Parsec button is shown only when this is set. The peer ID of the Parsec host, for example from parsec.app or the host''s Parsec log.'
    $Dialog.Controls.Add((New-UiLabel $note $script:MDlg.X ($Y.Value + 62) $script:MDlg.W 50 $script:MfSmall $T.Muted $T.Back 'TopLeft'))
    $Y.Value += 118
    $box
}

# Two toggles side by side; returns the left one and the right one
function Add-MainTogglePair($Dialog, [string]$LeftText, $Left, [string]$RightText, $Right, [int]$Y) {
    $half = [int](($script:MDlg.W - 8) / 2)
    $a = New-MainToggle $LeftText $script:MDlg.X $Y $half ([bool]$Left)         # a value a saved entry does not have counts as off
    $b = New-MainToggle $RightText ($script:MDlg.X + $script:MDlg.W - $half) $Y $half ([bool]$Right)
    $Dialog.Controls.Add($a); $Dialog.Controls.Add($b)
    $a, $b
}

# The Remote Desktop options of an edit dialog, from a divider down: full screen and all monitors, then what is shared
# with the remote computer (clipboard, microphone, printers, smart cards, security keys) and the drives to share.
# $Options has Fullscreen, Multimon, Clipboard, Microphone, Printers, Smartcards, Webauthn and Drives. Moves $Y down
# below the fields and returns them, to be read with Get-MainRdpValues.
function Add-MainRdpFields($Dialog, [ref]$Y, $Options, [string]$ShareCaption) {
    $x = $script:MDlg.X; $w = $script:MDlg.W; $row = $script:MDlg.Field; $tog = $script:MDlg.Toggle; $pad = $script:MDlg.Pad
    Add-MainDivider $Dialog $Y.Value; $Y.Value += $pad
    $tFull, $tMulti = Add-MainTogglePair $Dialog 'Full screen' $Options.Fullscreen 'All monitors' $Options.Multimon $Y.Value; $Y.Value += $tog
    Add-MainDivider $Dialog $Y.Value; $Y.Value += $pad
    Add-MainCaption $Dialog $ShareCaption $Y.Value; $Y.Value += 28
    $tClip, $tMic = Add-MainTogglePair $Dialog 'Clipboard' $Options.Clipboard 'Microphone' $Options.Microphone $Y.Value; $Y.Value += $tog
    $tPrint, $tCards = Add-MainTogglePair $Dialog 'Printers' $Options.Printers 'Smart cards' $Options.Smartcards $Y.Value; $Y.Value += $tog
    $tKeys = New-MainToggle 'Security keys' $x $Y.Value ([int](($w - 8) / 2)) ([bool]$Options.Webauthn); $Dialog.Controls.Add($tKeys); $Y.Value += $tog + 8
    $boxDrives = Add-MainTextRow $Dialog 'Drives to share (for example C:;D:)' "$($Options.Drives)" $Y.Value; $Y.Value += $row
    [pscustomobject]@{ Fullscreen = $tFull; Multimon = $tMulti; Clipboard = $tClip; Microphone = $tMic; Printers = $tPrint; Smartcards = $tCards; Webauthn = $tKeys; Drives = $boxDrives }
}

# What the fields of Add-MainRdpFields say now, named like the options of a VM entry (RdpUser is the given user)
function Get-MainRdpValues($Fields, [string]$User = '') {
    [pscustomobject]@{
        RdpUser = $User; Fullscreen = $Fields.Fullscreen.Checked; Multimon = $Fields.Multimon.Checked
        Clipboard = $Fields.Clipboard.Checked; Microphone = $Fields.Microphone.Checked; Printers = $Fields.Printers.Checked
        Smartcards = $Fields.Smartcards.Checked; Webauthn = $Fields.Webauthn.Checked; Drives = $Fields.Drives.Text.Trim()
    }
}

# The Cancel and Save buttons (and Delete, when asked) at height $Y, the size of the dialog, and the cursor at the end
# of the name. The Delete button asks first; when confirmed it closes the dialog with Tag = 'delete'. A dialog taller
# than the screen has room for keeps its buttons at the bottom and scrolls the fields above them.
function Complete-MainDialog($Dialog, $NameBox, [int]$Y, [string]$OkText, [string]$DeleteQuestion = '') {
    $T = $script:MT; $x = $script:MDlg.X; $w = $script:MDlg.W
    $outline = if ($T.Outline) { $T.Border } else { $null }
    $work = [System.Windows.Forms.Screen]::FromControl($script:UiForm).WorkingArea.Height
    $maxHeight = [Math]::Max(420, $work - 110)                    # the title bar and a margin
    $scrolls = ($Y + 38 + 22) -gt $maxHeight
    if ($scrolls) {
        $panel = New-Object System.Windows.Forms.Panel
        $panel.SetBounds(0, 0, 380, $maxHeight - 70); $panel.AutoScroll = $true; $panel.BackColor = $T.Back
        Set-MainScrollTheme $panel
        $fields = @($Dialog.Controls | ForEach-Object { $_ })
        foreach ($c in $fields) { $panel.Controls.Add($c) }
        $Dialog.Controls.Add($panel)
        $Y = $maxHeight - 60
    }
    if ($DeleteQuestion) {
        $del = New-UiBtn 'Delete' $x $Y 100 38 $T.Surface2 $T.Warn $T.RadiusBtn $true $script:MfButton $outline $T.Back
        $del.Add_Click({
            if ([System.Windows.Forms.MessageBox]::Show($Dialog, $DeleteQuestion, $Dialog.Text, 'YesNo', 'Question') -eq 'Yes') {
                $Dialog.Tag = 'delete'; $Dialog.DialogResult = 'OK'; $Dialog.Close()
            }
        }.GetNewClosure())
        $Dialog.Controls.Add($del)
    }
    $save = New-UiBtn $OkText ($x + $w - 100) $Y 100 38 $T.Accent $T.AccentFg $T.RadiusBtn $true $script:MfButton $null $T.Back
    $save.Add_Click({ $Dialog.DialogResult = 'OK'; $Dialog.Close() }.GetNewClosure())
    $cancel = New-UiBtn 'Cancel' ($x + $w - 100 - 10 - 100) $Y 100 38 $T.Surface2 $T.Text $T.RadiusBtn $true $script:MfButton $outline $T.Back
    $cancel.Add_Click({ $Dialog.DialogResult = 'Cancel'; $Dialog.Close() }.GetNewClosure())
    $Dialog.Controls.Add($cancel); $Dialog.Controls.Add($save)
    $Dialog.ClientSize = New-Object System.Drawing.Size(380, ($Y + 38 + 22))      # (the scrolling kind ends up exactly $maxHeight)
    $Dialog.Add_Shown({ $NameBox.Inner.SelectionStart = $NameBox.Inner.Text.Length; $NameBox.Inner.SelectionLength = 0 }.GetNewClosure())
}

# The dialog of a Hyper-V VM: name, pre-launch script, GPU pass-through, the Remote Desktop options and the SSH login
function Show-UiVmDialog($Item) {
    $T = $script:MT; $x = $script:MDlg.X; $w = $script:MDlg.W; $row = $script:MDlg.Field; $pad = $script:MDlg.Pad
    $d = New-MainDialogForm "Edit $($Item.Name)"
    $s = Get-UiVmSetting $Item.Name
    $y = 20
    $boxName = Add-MainTextRow $d 'Name' $Item.Name $y; $y += $row

    Add-MainCaption $d 'Pre-launch script' $y
    $boxScript = New-MainField $x ($y + 22) ($w - 92) $s.PreLaunchScript; $d.Controls.Add($boxScript)
    $browse = New-UiBtn 'Browse' ($x + $w - 84) ($y + 22) 84 36 $T.Surface2 $T.Text $T.RadiusBtn $true $script:MfBody $(if ($T.Outline) { $T.Border } else { $null }) $T.Back
    $browse.Add_Click({
        $ofd = New-Object System.Windows.Forms.OpenFileDialog
        $ofd.Filter = 'Scripts (*.ps1;*.bat;*.cmd)|*.ps1;*.bat;*.cmd|All files (*.*)|*.*'
        if ($ofd.ShowDialog() -eq 'OK') { $boxScript.Text = $ofd.FileName }
    }.GetNewClosure())
    $d.Controls.Add($browse)
    $d.Controls.Add((New-UiLabel 'Runs as administrator before the VM boots and gets the VM name as its argument. If it fails, the VM is not started. Leave empty for none.' $x ($y + 62) $w 50 $script:MfSmall $T.Muted $T.Back 'TopLeft'))
    $y += 122
    Add-MainDivider $d $y; $y += $pad
    $tGpu = New-MainToggle 'Enable GPU pass-through' $x $y $w $s.Gpu; $d.Controls.Add($tGpu)
    $d.Controls.Add((New-UiLabel 'On: adds a GPU partition and copies the host GPU drivers into the VM before each start. Off: removes the partition and leaves the drivers alone.' ($x + 46) ($y + 30) ($w - 46) 52 $script:MfSmall $T.Muted $T.Back 'TopLeft'))
    $y += 98
    Add-MainDivider $d $y; $y += $pad
    $boxRdpUser = Add-MainTextRow $d 'Remote Desktop user (optional)' $s.RdpUser $y; $y += $row
    $rdpFields = Add-MainRdpFields $d ([ref]$y) $s 'Share with the VM'
    Add-MainDivider $d $y; $y += $pad
    $boxParsec = Add-MainParsecRow $d $s.ParsecPeerId ([ref]$y)
    Add-MainDivider $d $y; $y += $pad
    $forward = if ($null -ne $s.SshForwardAgent) { [bool]$s.SshForwardAgent } else { [bool](Get-HvmConfig $script:UiConfig).SshForwardAgent }
    $sshBoxes = Add-MainSshFields $d $x $y $w $true $s.SshUser $s.SshPort $s.SshKeyFile $forward
    $d.Controls.Add((New-UiLabel 'Used by the SSH button. Empty fields fall back to the SSH settings in Settings.' $x ($y + $sshBoxes.Height) $w 36 $script:MfSmall $T.Muted $T.Back 'TopLeft'))
    $y += $sshBoxes.Height + 44
    Complete-MainDialog $d $boxName $y 'Save'

    try {
        while ($true) {
            if ($d.ShowDialog($script:UiForm) -ne 'OK') { return $false }
            $name = $boxName.Text.Trim(); $scriptPath = $boxScript.Text.Trim()
            $sshUser = $sshBoxes.User.Text.Trim(); $sshPort = $sshBoxes.Port.Text.Trim(); $sshKey = $sshBoxes.Key.Text.Trim()
            $rdp = Get-MainRdpValues $rdpFields $boxRdpUser.Text.Trim()
            $parsecPeer = $boxParsec.Text.Trim()
            $problem = Get-UiVmProblem $name $Item.Name $scriptPath $rdp.RdpUser $rdp.Drives $parsecPeer
            if (-not $problem) { $problem = Get-UiSshInputProblem $sshUser $sshPort $sshKey }
            if ($problem) { [void][System.Windows.Forms.MessageBox]::Show($d, $problem, $d.Text, 'OK', 'Warning'); continue }
            if ($name -ne $Item.Name) {
                try { Rename-VM -Name $Item.Name -NewName $name -ErrorAction Stop }
                catch { [void][System.Windows.Forms.MessageBox]::Show($d, "Could not rename the VM:`n$($_.Exception.Message)", $d.Text, 'OK', 'Error'); continue }
            }
            Set-UiVmSetting $Item.Name $name $scriptPath $tGpu.Checked $sshUser $(if ($sshPort) { [int]$sshPort } else { 0 }) $sshKey $sshBoxes.Forward.Checked $rdp $parsecPeer
            return $true
        }
    } finally { $d.Dispose() }
}

# The dialog of a saved connection ($null = a new one): address, user, the Remote Desktop options (screen and
# sharing) and the SSH options. An existing connection can be deleted here.
function Show-UiConnectionDialog($Item) {
    $T = $script:MT; $x = $script:MDlg.X; $w = $script:MDlg.W; $row = $script:MDlg.Field; $tog = $script:MDlg.Toggle; $pad = $script:MDlg.Pad
    $isNew = -not $Item
    $d = New-MainDialogForm $(if ($isNew) { 'New connection' } else { "Edit $($Item.Name)" })
    # a new connection starts from the defaults (and the SSH agent option of the Settings page); a saved one already carries its own (see Get-UiModel)
    $g = Get-HvmConfig $script:UiConfig
    $rdpOptions = if ($isNew) { Get-HvmRdpDefaults } else { $Item }
    $pick = { param($saved, $fallback) if ($isNew) { $fallback } else { $saved } }
    $y = 20
    $boxName = Add-MainTextRow $d 'Name' $(if ($isNew) { '' } else { $Item.Name }) $y; $y += $row
    $boxAddr = Add-MainTextRow $d 'Address (host name or IP)' $(if ($isNew) { '' } else { $Item.Address }) $y; $y += $row
    $boxUser = Add-MainTextRow $d 'User (optional)' $(if ($isNew) { '' } else { $Item.User }) $y; $y += $row
    $rdpFields = Add-MainRdpFields $d ([ref]$y) $rdpOptions 'Share with the remote computer'
    Add-MainDivider $d $y; $y += $pad
    $boxParsec = Add-MainParsecRow $d $(if ($isNew) { '' } else { $Item.ParsecPeerId }) ([ref]$y)
    Add-MainDivider $d $y; $y += $pad
    $sshBoxes = Add-MainSshFields $d $x $y $w $false '' ([int](& $pick $Item.Port 0)) ([string](& $pick $Item.KeyFile '')) ([bool](& $pick $Item.ForwardAgent ([bool]$g.SshForwardAgent)))
    $y += $sshBoxes.Height + 8
    Complete-MainDialog $d $boxName $y $(if ($isNew) { 'Create' } else { 'Save' }) $(if ($isNew) { '' } else { "Delete the connection '$($Item.Name)'?" })

    try {
        while ($true) {
            if ($d.ShowDialog($script:UiForm) -ne 'OK') { return $false }
            if ($d.Tag -eq 'delete') { Remove-UiCustom $Item; return $true }
            $name = $boxName.Text.Trim(); $addr = $boxAddr.Text.Trim(); $user = $boxUser.Text.Trim(); $rdp = Get-MainRdpValues $rdpFields $user; $drives = $rdp.Drives
            $sshPort = $sshBoxes.Port.Text.Trim(); $sshKey = $sshBoxes.Key.Text.Trim()
            $existing = @(Get-UiCustom)
            $parsecPeer = $boxParsec.Text.Trim()
            $problem = Get-UiConnectionProblem $name $addr $user $drives $existing $(if ($isNew) { '' } else { $Item.Name }) $parsecPeer
            # the user is shared with Remote Desktop, which allows spaces: it is checked when SSH connects
            if (-not $problem) { $problem = Get-UiSshInputProblem '' $sshPort $sshKey }
            if ($problem) { [void][System.Windows.Forms.MessageBox]::Show($d, $problem, $d.Text, 'OK', 'Warning'); continue }
            $entry = [pscustomobject]@{
                Name = $name; Address = $addr; User = $user
                Port = $(if ($sshPort) { [int]$sshPort } else { 0 }); KeyFile = $sshKey; ForwardAgent = $sshBoxes.Forward.Checked
                Fullscreen = $rdp.Fullscreen; Multimon = $rdp.Multimon; Clipboard = $rdp.Clipboard
                Microphone = $rdp.Microphone; Printers = $rdp.Printers; Smartcards = $rdp.Smartcards; Webauthn = $rdp.Webauthn; Drives = $drives
                ParsecPeerId = $parsecPeer
            }
            if (-not $isNew -and $Item.Hidden) { $entry | Add-Member -NotePropertyName Hidden -NotePropertyValue $true }      # and stays hidden if it was
            if ($isNew) { Save-UiCustom (@($existing) + $entry) }
            else { Save-UiCustom @($existing | ForEach-Object { if ($_.Name -eq $Item.Name) { $entry } else { $_ } }) }
            return $true
        }
    } finally { $d.Dispose() }
}

# The edit dialog of a card: the VM dialog for a Hyper-V VM, the connection dialog for a saved connection or a new one
function Show-UiEditDialog($Item) {
    if ($Item -and $Item.Kind -eq 'hv') { Show-UiVmDialog $Item } else { Show-UiConnectionDialog $Item }
}

# ---------- system tray ----------
# Closing the window only hides it; the app keeps running in the tray until Quit is chosen in the tray menu.

$script:MExiting = $false
$script:MHintShown = $false

# The app icon (assets\icon.ico, three stacked windows): the window gets the full icon, the tray the size it displays
function Get-MainAppIcon([bool]$Small) {
    $file = Join-Path $script:UiRoot 'assets\icon.ico'
    if (-not (Test-Path -LiteralPath $file)) { return [System.Drawing.SystemIcons]::Application }
    if ($Small) { New-Object System.Drawing.Icon $file, ([System.Windows.Forms.SystemInformation]::SmallIconSize) } else { New-Object System.Drawing.Icon $file }
}

# Brings the window back from the tray (or the taskbar) to the front
function Show-MainWindow {
    $script:UiForm.Show()
    $script:UiForm.WindowState = 'Normal'
    $script:UiForm.Activate()
    Update-UiThumbs
}

# The "still running in the tray" notice is shown only the very first time, ever: it is remembered in config.json
function Test-MainTrayHintShown {
    $saved = (Read-HvmConfigFile $script:UiConfig).Settings
    $saved.Contains('TrayHintShown') -and [bool]$saved['TrayHintShown']
}

function Set-MainTrayHintShown {
    Update-HvmConfigFile $script:UiConfig { param($data) $data.Settings['TrayHintShown'] = $true }
}

function Exit-MainWindow {
    if ($script:UiJobs.Count -gt 0) {
        $answer = [System.Windows.Forms.MessageBox]::Show(
            'A VM is still being started or stopped. Quitting now could interrupt it (for example while its disk is mounted). Quit anyway?',
            'Hyper Launchpad', 'YesNo', 'Warning')
        if ($answer -ne 'Yes') { return }
    }
    $script:MExiting = $true
    $script:UiForm.Close()
}

function Initialize-MainTray($Form, $T) {
    $Form.Icon = Get-MainAppIcon $false

    $colors = New-Object HvmMenuColors
    $colors.Back = $T.Surface; $colors.Hover = $T.Surface2; $colors.Edge = $T.Border; $colors.Line = $T.Border
    $menu = New-Object System.Windows.Forms.ContextMenuStrip
    $menu.Renderer = New-Object System.Windows.Forms.ToolStripProfessionalRenderer($colors)
    $menu.Renderer.RoundedEdges = $false
    $menu.ShowImageMargin = $false
    $menu.Font = $script:MfBody
    $menu.ForeColor = $T.Text
    $open = New-Object System.Windows.Forms.ToolStripMenuItem('Open Hyper Launchpad')
    $open.Font = New-Object System.Drawing.Font($script:MfBody, [System.Drawing.FontStyle]::Bold)
    $open.Add_Click({ Show-MainWindow })
    $settings = New-Object System.Windows.Forms.ToolStripMenuItem('Settings')
    $settings.Add_Click({ Show-MainSettings })
    $quit = New-Object System.Windows.Forms.ToolStripMenuItem('Quit')
    $quit.Add_Click({ Exit-MainWindow })
    [void]$menu.Items.Add($open)
    [void]$menu.Items.Add($settings)
    [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    [void]$menu.Items.Add($quit)
    foreach ($item in $menu.Items) { $item.ForeColor = $T.Text }

    $tray = New-Object System.Windows.Forms.NotifyIcon
    $tray.Icon = Get-MainAppIcon $true
    $tray.Text = 'Hyper Launchpad'
    $tray.ContextMenuStrip = $menu
    $tray.Add_MouseClick({ param($s, $e) if ($e.Button -eq 'Left') { Show-MainWindow } })
    $tray.Visible = $true
    $script:MTray = $tray

    # every "close the window" request only hides it: the X button and Alt+F4 (UserClosing), and a plain close message
    # from the taskbar or another program (TaskManagerClosing). Windows shutting down and Quit really close the app.
    $Form.Add_FormClosing({
        param($s, $e)
        if (-not $script:MExiting -and $e.CloseReason -in 'UserClosing', 'TaskManagerClosing') {
            $e.Cancel = $true
            $s.Hide()
            if (-not $script:MHintShown) {              # look at the saved flag only on the first close of this run
                $script:MHintShown = $true
                try {
                    if (-not (Test-MainTrayHintShown)) {
                        $script:MTray.ShowBalloonTip(3000, 'Hyper Launchpad', 'Still running in the system tray. Right-click the icon and choose Quit to exit.', [System.Windows.Forms.ToolTipIcon]::Info)
                        Set-MainTrayHintShown
                    }
                } catch { }                             # a settings problem must never stop the window from closing
            }
        }
    })
    $Form.Add_FormClosed({ $script:MTray.Visible = $false; $script:MTray.Dispose() })
}

# ---------- entry point ----------

# fonts, tooltip and metrics shared by the window and the dialog
function Initialize-MainWindow($Theme, [string]$ConfigFile) {
    $T = $Theme
    $script:MT = $T
    $script:MfBody = Get-MainFont $T.Font 9.5
    $script:MfInput = Get-MainFont $T.Font 10.5
    $script:MfName = Get-MainFont $T.FontBold 10.5 'Bold'
    $script:MfHead = Get-MainFont $T.FontBold 11.5 'Bold'
    $script:MfCaps = Get-MainFont $T.FontBold 8.5 'Bold'
    $script:MfLabel = Get-MainFont $T.FontBold 9 'Bold'
    $script:MfButton = Get-MainFont $T.FontBold 10 'Bold'
    $script:MfSmall = Get-MainFont $T.Font 9
    $script:MfPill = Get-MainFont $T.FontBold 8.5 'Bold'
    $script:MfDot = New-UiFont 'Segoe UI Symbol' 8
    $script:MfIcon = New-UiFont 'Segoe Fluent Icons' 11
    $script:MfIconSmall = New-UiFont 'Segoe Fluent Icons' 9
    $script:MTip = New-Object System.Windows.Forms.ToolTip
    $script:MX = 14; $script:MW = 332
    $script:MStats = @{}; $script:MStatusLabels = @{}
    $script:MStatusTimer = New-Object System.Windows.Forms.Timer
    $script:MStatusTimer.Interval = 2500
    $script:MStatusTimer.Add_Tick({ $script:MStatusTimer.Stop(); if ($script:MStatus -and -not $script:MStatus.IsDisposed) { $script:MStatus.Text = '' } })
    Initialize-Ui $ConfigFile @{ Back = $T.Back; Fore = $T.Text; Font = $script:MfBody; Accent = $T.Accent }
}

# -Shot <png> (development): saves a screenshot of the window after the first render and exits
function Start-MainWindow($Theme, [string]$ScriptPath, [string]$ConfigFile, [string]$Shot) {
    $T = $Theme
    if (-not $Shot) { Assert-UiAdmin $ScriptPath $ConfigFile }
    $script:MConfigArg = $ConfigFile      # passed on to the startup task, so it opens the same settings file
    Initialize-MainWindow $T $ConfigFile
    $form = New-UiForm $(if ($T.Title) { $T.Title } else { 'Hyper-V' }) 360 300 $T.Back $script:MfBody
    $form.FormBorderStyle = 'Sizable'; $form.MaximizeBox = $false
    # only the height can be dragged: the width is locked once the window has its real size (frame included)
    $form.Add_Load({ param($s, $e) $s.MinimumSize = New-Object System.Drawing.Size($s.Width, 220); $s.MaximumSize = New-Object System.Drawing.Size($s.Width, 10000) })
    # a taller or shorter window may need (or no longer need) the scroll bar, which changes the width of the cards
    $form.Add_ResizeEnd({ Update-Ui -Force })
    Set-MainChrome $form
    $panel = New-Object System.Windows.Forms.Panel
    $panel.Dock = 'Fill'; $panel.AutoScroll = $true; $panel.BackColor = $T.Back
    Set-MainScrollTheme $panel
    $form.Controls.Add($panel)
    $script:MPanel = $panel
    if (-not $Shot) { Initialize-MainTray $form $T }     # tray mode; the screenshot mode must really close
    Start-UiApp $form $Shot
}