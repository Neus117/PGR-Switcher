param(
    [int]$Handle = 0,
    [string]$ImagePattern = "launcher_main|launcher",
    [string]$OutFile = ""
)

Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

# 关键：让本进程成为 per-monitor DPI aware，否则 GetWindowRect 返回虚拟化坐标，
# 与 CopyFromScreen 使用的物理像素不一致，截出来的区域会整体错位。
if (-not ("W32Dpi" -as [type])) {
    Add-Type @"
using System;
using System.Runtime.InteropServices;
public class W32Dpi {
  [DllImport("user32.dll")] public static extern bool SetProcessDpiAwarenessContext(IntPtr ctx);
  [DllImport("shcore.dll")] public static extern int SetProcessDpiAwareness(int v);
  [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
}
"@
}
try { [void][W32Dpi]::SetProcessDpiAwarenessContext([IntPtr](-4)) } catch {}
try { [void][W32Dpi]::SetProcessDpiAwareness(2) } catch {}
try { [void][W32Dpi]::SetProcessDPIAware() } catch {}

if (-not ("W32Cap2" -as [type])) {
    Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public class W32Cap2 {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint processId);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int n);
  [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr hdc, uint flags);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, IntPtr p);
  [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
  [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);
  [DllImport("kernel32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr OpenProcess(uint a, bool i, uint processId);
  [DllImport("kernel32.dll", CharSet=CharSet.Unicode)] public static extern bool QueryFullProcessImageNameW(IntPtr p, uint f, StringBuilder s, ref uint n);
  [DllImport("kernel32.dll")] public static extern bool CloseHandle(IntPtr p);
  public struct RECT { public int Left, Top, Right, Bottom; }
  public static string ImageName(uint processId) {
    IntPtr h = OpenProcess(0x1000, false, processId);
    if (h == IntPtr.Zero) return "";
    try {
      var sb = new StringBuilder(1024); uint n = 1024;
      if (!QueryFullProcessImageNameW(h, 0, sb, ref n)) return "";
      return sb.ToString();
    } finally { CloseHandle(h); }
  }
  public static void ForceForeground(IntPtr hwnd) {
    IntPtr fg = GetForegroundWindow();
    uint fgThread = GetWindowThreadProcessId(fg, IntPtr.Zero);
    uint myThread = GetCurrentThreadId();
    uint targetThread = GetWindowThreadProcessId(hwnd, IntPtr.Zero);
    AttachThreadInput(myThread, targetThread, true);
    AttachThreadInput(myThread, fgThread, true);
    ShowWindow(hwnd, 5);
    BringWindowToTop(hwnd);
    SetForegroundWindow(hwnd);
    SetWindowPos(hwnd, new IntPtr(-1), 0, 0, 0, 0, 0x0001 | 0x0002 | 0x0040);
    AttachThreadInput(myThread, targetThread, false);
    AttachThreadInput(myThread, fgThread, false);
  }
}
"@
}

function Get-TargetWindow {
    param([int]$Want, [string]$Pattern)
    if ($Want -ne 0) { return [IntPtr]$Want }
    $script:found = [IntPtr]::Zero
    $script:score = -1
    $cb = [W32Cap2+EnumProc] {
        param($hwnd, $l)
        if (-not [W32Cap2]::IsWindowVisible($hwnd)) { return $true }
        $sb = New-Object System.Text.StringBuilder 512
        [void][W32Cap2]::GetWindowTextW($hwnd, $sb, 512)
        if ([string]::IsNullOrWhiteSpace($sb.ToString())) { return $true }
        $procId = [uint32]0
        [void][W32Cap2]::GetWindowThreadProcessId($hwnd, [ref]$procId)
        $img = ""
        try { $img = [W32Cap2]::ImageName($procId) } catch { }
        $leaf = if ($img) { Split-Path $img -Leaf } else { "" }
        if ($leaf -match $Pattern) {
            $r = New-Object W32Cap2+RECT
            [void][W32Cap2]::GetWindowRect($hwnd, [ref]$r)
            $area = ($r.Right - $r.Left) * ($r.Bottom - $r.Top)
            if ($area -gt $script:score) { $script:score = $area; $script:found = $hwnd }
        }
        return $true
    }
    [void][W32Cap2]::EnumWindows($cb, [IntPtr]::Zero)
    return $script:found
}

$hwnd = Get-TargetWindow -Want $Handle -Pattern $ImagePattern
if ($hwnd -eq [IntPtr]::Zero) { "TARGET NOT FOUND ($ImagePattern)"; exit 1 }

if ([W32Cap2]::IsIconic($hwnd)) { [void][W32Cap2]::ShowWindow($hwnd, 9) }
[W32Cap2]::ForceForeground($hwnd)
Start-Sleep -Milliseconds 1200

$r = New-Object W32Cap2+RECT
[void][W32Cap2]::GetWindowRect($hwnd, [ref]$r)
$w = $r.Right - $r.Left
$h = $r.Bottom - $r.Top
"HWND=$hwnd Size=${w}x${h} Foreground=$([W32Cap2]::GetForegroundWindow())"

$dir = Join-Path $PSScriptRoot "shots"
New-Item -ItemType Directory -Path $dir -Force | Out-Null
if ($OutFile -eq "") { $OutFile = Join-Path $dir ("win_" + (Get-Date -Format 'yyyyMMdd_HHmmss') + ".png") }

# 路线 A：PrintWindow（不受遮挡影响）
$bmpA = New-Object System.Drawing.Bitmap $w, $h
$gA = [System.Drawing.Graphics]::FromImage($bmpA)
$hdc = $gA.GetHdc()
$okA = [W32Cap2]::PrintWindow($hwnd, $hdc, 2)
$gA.ReleaseHdc($hdc)
$gA.Dispose()
$fileA = [System.IO.Path]::ChangeExtension($OutFile, $null).TrimEnd('.') + "_printwindow.png"
$bmpA.Save($fileA, [System.Drawing.Imaging.ImageFormat]::Png)
$gA.Dispose(); $bmpA.Dispose()
"PrintWindow ok=$okA -> $fileA"

# 路线 B：屏幕抓取
$bmpB = New-Object System.Drawing.Bitmap $w, $h
$gB = [System.Drawing.Graphics]::FromImage($bmpB)
$gB.CopyFromScreen($r.Left, $r.Top, 0, 0, (New-Object System.Drawing.Size $w, $h))
$gB.Dispose()
$bmpB.Save($OutFile, [System.Drawing.Imaging.ImageFormat]::Png)
$bmpB.Dispose()
"ScreenGrab -> $OutFile"
