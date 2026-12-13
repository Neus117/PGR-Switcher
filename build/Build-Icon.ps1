# 由「黑底 + 白色徽标」的源图生成可用的应用图标：
#   把黑色背景转成透明（用亮度当 alpha），再合成到深色圆角底板上，输出多分辨率 ICO
param(
    [string]$Logo,                        # 256x256、黑底白徽标的 PNG
    [string]$Out,
    [string]$PlateColor = '#171A21',
    [double]$LogoRatio = 0.74
)
Add-Type -AssemblyName System.Drawing

$sizes = @(16, 20, 24, 28, 32, 40, 48, 56, 64, 96, 128, 256)

# ---- 1) 黑底转透明：alpha = 亮度，颜色统一为白 ----
$src = [System.Drawing.Bitmap]::FromFile((Resolve-Path $Logo).Path)
$mask = New-Object System.Drawing.Bitmap $src.Width, $src.Height, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
for ($y = 0; $y -lt $src.Height; $y++) {
    for ($x = 0; $x -lt $src.Width; $x++) {
        $c = $src.GetPixel($x, $y)
        # 黑背景 -> alpha 0；白徽标 -> alpha 255；抗锯齿边缘平滑过渡
        $a = [int](0.2126 * $c.R + 0.7152 * $c.G + 0.0722 * $c.B)
        if ($c.A -eq 0) { $a = 0 }
        if ($a -lt 8) { $a = 0 }           # 压掉底色噪点
        $mask.SetPixel($x, $y, [System.Drawing.Color]::FromArgb($a, 255, 255, 255))
    }
}
$src.Dispose()

function New-RoundedPath {
    param([double]$x, [double]$y, [double]$w, [double]$h, [double]$r)
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $d = $r * 2
    $p.AddArc([single]$x, [single]$y, [single]$d, [single]$d, 180, 90)
    $p.AddArc([single]($x + $w - $d), [single]$y, [single]$d, [single]$d, 270, 90)
    $p.AddArc([single]($x + $w - $d), [single]($y + $h - $d), [single]$d, [single]$d, 0, 90)
    $p.AddArc([single]$x, [single]($y + $h - $d), [single]$d, [single]$d, 90, 90)
    $p.CloseFigure()
    return $p
}

$plate = [System.Drawing.ColorTranslator]::FromHtml($PlateColor)
$frames = @()

foreach ($s in $sizes) {
    $bmp = New-Object System.Drawing.Bitmap $s, $s, ([System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
    $g.CompositingQuality = [System.Drawing.Drawing2D.CompositingQuality]::HighQuality
    $g.Clear([System.Drawing.Color]::Transparent)

    # 深色圆角底板
    $inset = [Math]::Max(0.0, $s * 0.02)
    $bw = $s - 2 * $inset
    $radius = $bw * 0.23
    $path = New-RoundedPath $inset $inset $bw $bw $radius
    $brush = New-Object System.Drawing.SolidBrush $plate
    $g.FillPath($brush, $path)
    $brush.Dispose(); $path.Dispose()

    # 白色徽标居中缩放
    $target = $s * $LogoRatio
    $dx = ($s - $target) / 2.0
    $dy = ($s - $target) / 2.0
    $dest = New-Object System.Drawing.RectangleF ([single]$dx), ([single]$dy), ([single]$target), ([single]$target)
    $srcRect = New-Object System.Drawing.RectangleF 0, 0, ([single]$mask.Width), ([single]$mask.Height)
    $g.DrawImage($mask, $dest, $srcRect, [System.Drawing.GraphicsUnit]::Pixel)
    $g.Dispose()

    $ms = New-Object System.IO.MemoryStream
    $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    $frames += [pscustomobject]@{ Size = $s; Bytes = $ms.ToArray() }
    $ms.Dispose(); $bmp.Dispose()
}
$mask.Dispose()

# ---- 2) 组装 ICO ----
$fs = [System.IO.File]::Create($Out)
$bw2 = New-Object System.IO.BinaryWriter $fs
$bw2.Write([uint16]0); $bw2.Write([uint16]1); $bw2.Write([uint16]$frames.Count)
$offset = 6 + 16 * $frames.Count
foreach ($f in $frames) {
    $dim = if ($f.Size -ge 256) { 0 } else { $f.Size }
    $bw2.Write([byte]$dim); $bw2.Write([byte]$dim)
    $bw2.Write([byte]0); $bw2.Write([byte]0)
    $bw2.Write([uint16]1); $bw2.Write([uint16]32)
    $bw2.Write([uint32]$f.Bytes.Length); $bw2.Write([uint32]$offset)
    $offset += $f.Bytes.Length
}
foreach ($f in $frames) { $bw2.Write($f.Bytes) }
$bw2.Flush(); $bw2.Close(); $fs.Close()

"已写出: $Out  ($((Get-Item $Out).Length) 字节)"
"帧: $(($frames | ForEach-Object { $_.Size }) -join '/')"

# ---- 3) 自查：结构 + 导出预览（按 PNG 直接解帧，绕开 System.Drawing 对 256 帧的兼容问题）----
$b = [System.IO.File]::ReadAllBytes($Out)
$cnt = [BitConverter]::ToUInt16($b, 4)
$preview = Join-Path (Split-Path -Parent (Split-Path -Parent $Out)) '_probe\shots'
if (-not (Test-Path $preview)) { $preview = Split-Path -Parent $Out }
$maxEnd = 0
for ($i = 0; $i -lt $cnt; $i++) {
    $o = 6 + 16 * $i
    $w = $b[$o]
    $len = [BitConverter]::ToUInt32($b, $o + 8)
    $off = [BitConverter]::ToUInt32($b, $o + 12)
    $end = $off + $len
    if ($end -gt $maxEnd) { $maxEnd = $end }
    if ($end -gt $b.Length) { throw "帧 $i 越界：end=$end > file=$($b.Length)" }
    $dim = if ($w -eq 0) { 256 } else { $w }
    if ($dim -in @(256, 48, 24, 16)) {
        $png = New-Object byte[] $len
        [Array]::Copy($b, $off, $png, 0, $len)
        $ms2 = New-Object System.IO.MemoryStream(, $png)
        $img = [System.Drawing.Image]::FromStream($ms2)
        $img.Save((Join-Path $preview "app_icon_$dim.png"), [System.Drawing.Imaging.ImageFormat]::Png)
        $img.Dispose(); $ms2.Dispose()
    }
}
"结构自查通过：最后一段结束于 $maxEnd，文件长度 $($b.Length)"
"预览已导出到 $preview"
