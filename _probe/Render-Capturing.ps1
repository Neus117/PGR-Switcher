# 离屏渲染主界面「采集中」状态（含引导横幅），不显示任何窗口
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Windows.Forms

$tool = Join-Path $repoRoot 'PGRSwitcher.ps1'
. $tool -LoadOnly

$w0 = Build-Ui
$w0.FindName('TxtCurrent').Text       = '当前：官方服'
$w0.FindName('TxtVersion').Text       = 'v4.9.1'
$w0.FindName('TxtStateOfficial').Text = '已就绪 · 采集于 2026-12-13 15:15:11'
$w0.FindName('TxtStateBilibili').Text = '尚未采集 · 需要先在启动器里修复一次'
$w0.FindName('TxtStatus').Text        = '已打开 B 服启动器，等你在里面点「修复游戏」…'

# 模拟采集引导横幅
$w0.FindName('BannerTitle').Text = '下一步：在 B 服 启动器里点「修复游戏」'
$w0.FindName('BannerDetail').Text = '工具已经打开 B 服 启动器。请在那个窗口里点「修复游戏」，等它跑完。运行期间不要关闭启动器；修复完成后本工具会自动采集，不需要回到这里点任何按钮。如果启动器被挡住了，从任务栏点它即可。'
$w0.FindName('BannerHost').Visibility = [System.Windows.Visibility]::Visible

$w = 760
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
$out = Join-Path $PSScriptRoot 'shots\ui_capturing.png'
New-Item -ItemType Directory -Path (Split-Path -Parent $out) -Force | Out-Null
$fs = [System.IO.File]::Open($out, [System.IO.FileMode]::Create)
$enc.Save($fs)
$fs.Close()
"渲染完成: $out  尺寸: $($rtb.PixelWidth)x$($rtb.PixelHeight)"
