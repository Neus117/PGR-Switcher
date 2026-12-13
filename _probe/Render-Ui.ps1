# 界面离屏渲染验证：不显示任何窗口，直接渲染成 PNG 供检查
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

$tool = 'D:\Coding\MyGitHub\PGR-Switcher\PGRSwitcher.ps1'
. $tool -LoadOnly

$window = Build-Ui

# 填成真实会显示的内容，避免渲染出「检测中」
$window.FindName('TxtCurrent').Text   = '当前：官方服'
$window.FindName('TxtVersion').Text   = 'v4.9.1'
$window.FindName('TxtStateOfficial').Text = '已就绪 · 采集于 2026-12-13 15:05:12'
$window.FindName('TxtStateBilibili').Text = '尚未采集 · 需要先在启动器里修复一次'
$window.FindName('TxtStatus').Text    = '就绪'

$w = 760; $h = 372

# 离屏布局
$window.Width = $w
$window.Height = $h
$window.Measure((New-Object System.Windows.Size($w, $h)))
$window.Arrange((New-Object System.Windows.Rect(0, 0, $w, $h)))
$window.UpdateLayout()

$content = $window.Content
$content.Measure((New-Object System.Windows.Size($w, $h)))
$content.Arrange((New-Object System.Windows.Rect(0, 0, $w, $h)))
$content.UpdateLayout()

# 背景色铺底（窗口背景不会随 Content 渲染出来）
$host_ = New-Object System.Windows.Controls.Border
$host_.Background = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString('#0E1015'))
$window.Content = $null
$host_.Child = $content
$host_.Measure((New-Object System.Windows.Size($w, $h)))
$host_.Arrange((New-Object System.Windows.Rect(0, 0, $w, $h)))
$host_.UpdateLayout()

$rtb = New-Object System.Windows.Media.Imaging.RenderTargetBitmap($w, $h, 96, 96, ([System.Windows.Media.PixelFormats]::Pbgra32))
$rtb.Render($host_)

$enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
$enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
$out = 'D:\Coding\MyGitHub\PGR-Switcher\_probe\shots\ui_offscreen.png'
New-Item -ItemType Directory -Path (Split-Path -Parent $out) -Force | Out-Null
$fs = [System.IO.File]::Open($out, [System.IO.FileMode]::Create)
$enc.Save($fs)
$fs.Close()

"渲染完成: $out"
"尺寸: $($rtb.PixelWidth)x$($rtb.PixelHeight)"
