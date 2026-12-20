# Maakt de app-iconen (PNG) in app\icons: groene achtergrond, koraalrode zon en de Martinitoren.
# Gebruik: powershell -NoProfile -ExecutionPolicy Bypass -File tools\make-icons.ps1
# Het ontwerp is getekend in een raster van 512 x 512 en blijft binnen de 'veilige zone'
# (cirkel van 80%), zodat het ook als maskable icoon (Android) bruikbaar is.
Add-Type -AssemblyName System.Drawing

$out = Join-Path (Split-Path -Parent $PSScriptRoot) 'app\icons'
New-Item -ItemType Directory -Force -Path $out | Out-Null

function New-PointList { return New-Object 'System.Collections.Generic.List[System.Drawing.PointF]' }
function Add-Pt($list, [double]$x, [double]$y) { $list.Add((New-Object System.Drawing.PointF([single]$x, [single]$y))) }

function Add-Bezier($list, [double[]]$p0, [double[]]$p1, [double[]]$p2, [double[]]$p3, [int]$n = 14) {
  for ($i = 1; $i -le $n; $i++) {
    $t = $i / $n; $u = 1 - $t
    $x = $u * $u * $u * $p0[0] + 3 * $u * $u * $t * $p1[0] + 3 * $u * $t * $t * $p2[0] + $t * $t * $t * $p3[0]
    $y = $u * $u * $u * $p0[1] + 3 * $u * $u * $t * $p1[1] + 3 * $u * $t * $t * $p2[1] + $t * $t * $t * $p3[1]
    Add-Pt $list $x $y
  }
}

function Add-Window($path, [double]$x1, [double]$x2, [double]$yBottom, [double]$ySide, [double]$yApex) {
  # spitsboogvenster (gat in het silhouet)
  $pts = New-PointList
  Add-Pt $pts $x1 $yBottom; Add-Pt $pts $x1 $ySide; Add-Pt $pts (($x1 + $x2) / 2) $yApex; Add-Pt $pts $x2 $ySide; Add-Pt $pts $x2 $yBottom
  $path.AddPolygon($pts.ToArray())
}

function New-TowerPath {
  $c = 256.0
  # (halve breedte, y) van onder naar boven: voet, drie geledingen met lijsten, open lantaarn
  $steps = @(
    @(66, 446), @(66, 432), @(60, 432), @(60, 318), @(64, 318), @(64, 308), @(56, 308), @(56, 216),
    @(60, 216), @(60, 206), @(50, 206), @(50, 150), @(54, 150), @(54, 142), @(38, 142), @(38, 104),
    @(42, 104), @(42, 98)
  )
  $pts = New-PointList
  foreach ($s in $steps) { Add-Pt $pts ($c + $s[0]) $s[1] }
  # rechterhelft van de koepel, lantaarntje en naald
  Add-Pt $pts ($c + 36) 98
  Add-Bezier $pts @(($c + 36), 98) @(($c + 36), 80) @(($c + 18), 72) @(($c + 8), 72)
  Add-Pt $pts ($c + 8) 58
  Add-Pt $pts ($c + 4) 58
  Add-Pt $pts ($c + 1.5) 32
  Add-Pt $pts ($c - 1.5) 32
  Add-Pt $pts ($c - 4) 58
  Add-Pt $pts ($c - 8) 58
  Add-Pt $pts ($c - 8) 72
  Add-Bezier $pts @(($c - 8), 72) @(($c - 18), 72) @(($c - 36), 80) @(($c - 36), 98)
  # linkerkant naar beneden (spiegelbeeld)
  for ($i = $steps.Count - 1; $i -ge 0; $i--) { Add-Pt $pts ($c - $steps[$i][0]) $steps[$i][1] }

  $path = New-Object System.Drawing.Drawing2D.GraphicsPath([System.Drawing.Drawing2D.FillMode]::Alternate)
  $path.AddPolygon($pts.ToArray())
  # gaten: deur/venster onderin, twee vensters, klok, twee lantaarnbogen
  Add-Window $path 242 270 424 360 340
  Add-Window $path 228 246 296 246 232
  Add-Window $path 266 284 296 246 232
  $path.AddEllipse([single]239, [single]161, [single]34, [single]34)
  Add-Window $path 234 250 136 118 110
  Add-Window $path 262 278 136 118 110
  return $path
}

function New-Icon([int]$size, [string]$file) {
  $bmp = New-Object System.Drawing.Bitmap($size, $size)
  $g = [System.Drawing.Graphics]::FromImage($bmp)
  $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
  $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
  $k = $size / 512.0

  # achtergrond: diagonaal verloop in Gronings groen
  $rect = New-Object System.Drawing.Rectangle(0, 0, $size, $size)
  $light = [System.Drawing.Color]::FromArgb(255, 21, 128, 82)
  $dark = [System.Drawing.Color]::FromArgb(255, 8, 69, 44)
  $bg = New-Object System.Drawing.Drawing2D.LinearGradientBrush($rect, $light, $dark, [single]45)
  $g.FillRectangle($bg, $rect)

  # zelfde schaal voor zon en toren: iets verkleind rond het midden, dan naar de icoongrootte
  $m = New-Object System.Drawing.Drawing2D.Matrix
  $m.Translate(-256, -250, [System.Drawing.Drawing2D.MatrixOrder]::Append)
  $m.Scale(0.92, 0.92, [System.Drawing.Drawing2D.MatrixOrder]::Append)
  $m.Translate(256, 254, [System.Drawing.Drawing2D.MatrixOrder]::Append)
  $m.Scale($k, $k, [System.Drawing.Drawing2D.MatrixOrder]::Append)

  # zon achter de toren
  $sun = New-Object System.Drawing.Drawing2D.GraphicsPath
  $sun.AddEllipse([single](342 - 64), [single](176 - 64), [single]128, [single]128)
  $sun.Transform($m)
  $sunBrush = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::FromArgb(255, 255, 90, 54))
  $g.FillPath($sunBrush, $sun)

  # Martinitoren
  $tower = New-TowerPath
  $tower.Transform($m)
  $g.FillPath([System.Drawing.Brushes]::White, $tower)

  $bmp.Save((Join-Path $out $file), [System.Drawing.Imaging.ImageFormat]::Png)
  $g.Dispose()
  $bmp.Dispose()
}

New-Icon 512 'icon-512.png'
New-Icon 192 'icon-192.png'
New-Icon 180 'apple-touch-icon.png'
Get-ChildItem $out | Select-Object Name, Length
