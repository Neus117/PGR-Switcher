# 离屏渲染「使用前准备」窗口，不显示任何窗口
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms

$tool = Join-Path $repoRoot 'PGRSwitcher.ps1'
. $tool -LoadOnly

$w0 = Build-Onboarding

# 模拟一屏"部分缺失"的真实状态
$w0.FindName('DotGame').Fill = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString('#3FBF7F'))
$w0.FindName('TxtGamePath').Text = 'D:\Games\Punishing Gray Raven bilibili\Punishing Gray Raven Game'
$w0.FindName('TxtGamePath').Foreground = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString('#B9C2D0'))

$w0.FindName('DotO').Fill = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString('#3FBF7F'))
$w0.FindName('TxtOPath').Text = 'D:\Games\KuroGames Launcher\launcher.exe'
$w0.FindName('TxtOPath').Foreground = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString('#B9C2D0'))

$w0.FindName('DotB').Fill = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString('#8A5A5A'))
$w0.FindName('TxtBPath').Text = '未找到 · 可点上方按钮下载后重新扫描'
$w0.FindName('TxtBPath').Foreground = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString('#C98A8A'))

$w0.FindName('TxtHint').Text = '游戏数据已找到；缺启动器的那个服暂时无法切换。'

$w = 720
$content = $w0.Content
$content.Measure((New-Object System.Windows.Size($w, [double]::PositiveInfinity)))
$h = [int][Math]::Ceiling($content.DesiredSize.Height)
"内容自然高度: $h"

$content.Arrange((New-Object System.Windows.Rect(0, 0, $w, $h)))
$content.UpdateLayout()

$wrap = New-Object System.Windows.Controls.Border
$wrap.Background = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString('#0E1015'))
$w0.Content = $null
$wrap.Child = $content
$wrap.Measure((New-Object System.Windows.Size($w, $h)))
$wrap.Arrange((New-Object System.Windows.Rect(0, 0, $w, $h)))
$wrap.UpdateLayout()

$rtb = New-Object System.Windows.Media.Imaging.RenderTargetBitmap($w, $h, 96, 96, ([System.Windows.Media.PixelFormats]::Pbgra32))
$rtb.Render($wrap)

$enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
$enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($rtb))
$out = Join-Path $PSScriptRoot 'shots\onboarding.png'
New-Item -ItemType Directory -Path (Split-Path -Parent $out) -Force | Out-Null
$fs = [System.IO.File]::Open($out, [System.IO.FileMode]::Create)
$enc.Save($fs)
$fs.Close()

"渲染完成: $out  尺寸: $($rtb.PixelWidth)x$($rtb.PixelHeight)"
