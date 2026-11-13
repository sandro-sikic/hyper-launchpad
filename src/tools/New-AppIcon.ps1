<#
.SYNOPSIS
    Draws the Hyper-V Manager icon (three stacked windows in the theme's amber accent) and writes assets\icon.ico.
.DESCRIPTION
    Only needed to change the icon; the finished assets\icon.ico is committed. The .ico holds PNG images at
    16, 24, 32, 48, 64, 128 and 256 pixels.
#>
param([string]$OutFile = (Join-Path $PSScriptRoot '..\assets\icon.ico'))
Add-Type -AssemblyName System.Drawing

function Brush($hex) { New-Object System.Drawing.SolidBrush ([System.Drawing.ColorTranslator]::FromHtml($hex)) }
function RoundRect($x, $y, $w, $h, $r) {
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = 2 * $r
    $p.AddArc($x, $y, $d, $d, 180, 90); $p.AddArc($x + $w - $d, $y, $d, $d, 270, 90)
    $p.AddArc($x + $w - $d, $y + $h - $d, $d, $d, 0, 90); $p.AddArc($x, $y + $h - $d, $d, $d, 90, 90)
    $p.CloseFigure()
    $p
}

# the 256x256 master
$master = New-Object System.Drawing.Bitmap 256, 256
$g = [System.Drawing.Graphics]::FromImage($master)
$g.SmoothingMode = 'AntiAlias'
$bg = New-Object System.Drawing.Drawing2D.LinearGradientBrush (New-Object System.Drawing.RectangleF 8, 8, 240, 240), ([System.Drawing.ColorTranslator]::FromHtml('#FAB544')), ([System.Drawing.ColorTranslator]::FromHtml('#D98A0C')), 90
$g.FillPath($bg, (RoundRect 8 8 240 240 56))
$g.FillPath((Brush '#FFD98A'), (RoundRect 36 40 140 100 14))
$g.FillPath((Brush '#FFE9BD'), (RoundRect 62 78 140 100 14))
$g.FillPath((Brush '#FFF8EA'), (RoundRect 88 116 132 100 14))
$points = [System.Drawing.PointF[]]@((New-Object System.Drawing.PointF(138, 142)), (New-Object System.Drawing.PointF(138, 192)), (New-Object System.Drawing.PointF(182, 167)))
$g.FillPolygon((Brush '#2A1C00'), $points)
$g.Dispose()

# one PNG per size
$sizes = 16, 24, 32, 48, 64, 128, 256
$images = foreach ($s in $sizes) {
    $bmp = New-Object System.Drawing.Bitmap $s, $s
    $sg = [System.Drawing.Graphics]::FromImage($bmp)
    $sg.InterpolationMode = 'HighQualityBicubic'; $sg.PixelOffsetMode = 'HighQuality'; $sg.SmoothingMode = 'AntiAlias'
    $sg.DrawImage($master, 0, 0, $s, $s)
    $sg.Dispose()
    $ms = New-Object System.IO.MemoryStream
    $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    , $ms.ToArray()
}

# the .ico container: header, one directory entry per image, then the PNG data
$dir = Split-Path -Parent $OutFile
New-Item -ItemType Directory -Path $dir -Force | Out-Null
$out = New-Object System.IO.MemoryStream
$w = New-Object System.IO.BinaryWriter $out
$w.Write([uint16]0); $w.Write([uint16]1); $w.Write([uint16]$sizes.Count)
$offset = 6 + 16 * $sizes.Count
for ($i = 0; $i -lt $sizes.Count; $i++) {
    $dim = if ($sizes[$i] -ge 256) { 0 } else { $sizes[$i] }
    $w.Write([byte]$dim); $w.Write([byte]$dim); $w.Write([byte]0); $w.Write([byte]0)
    $w.Write([uint16]1); $w.Write([uint16]32)
    $w.Write([uint32]$images[$i].Length); $w.Write([uint32]$offset)
    $offset += $images[$i].Length
}
foreach ($img in $images) { $w.Write($img) }
$w.Flush()
[System.IO.File]::WriteAllBytes([System.IO.Path]::GetFullPath($OutFile), $out.ToArray())
$master.Dispose()
Write-Host "Wrote $OutFile"
