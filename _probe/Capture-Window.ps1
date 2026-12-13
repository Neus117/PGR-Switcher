param(
    [int]$Handle = 0,
    [string]$ImagePattern = "launcher_main|KRWeb|PGR",
    [string]$OutFile = "",
    [int]$Pad = 0
)

Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

if (-not ("W32Cap" -as [type])) {
    Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public class W32Cap {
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
  [DllImport("user32.dll")] public static extern bool PrintWindow(IntPtr h, IntPtr hdc, uint flags);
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
}
"@
}

function Get-TargetWindow {
    param([int]$Want, [string]$Pattern)
    if ($Want -ne 0) { return [IntPtr]$Want }
    $script:found = [IntPtr]::Zero
    $script:score = -1
    $cb = [W32Cap+EnumProc] {
        param($hwnd, $l)
        if (-not [W32Cap]::IsWindowVisible($hwnd)) { return $true }
        $sb = New-Object System.Text.StringBuilder 512
        [void][W32Cap]::GetWindowTextW($hwnd, $sb, 512)
        if ([string]::IsNullOrWhiteSpace($sb.ToString())) { return $true }
        $procId = [uint32]0
        [void][W32Cap]::GetWindowThreadProcessId($hwnd, [ref]$procId)
        $img = ""
        try { $img = [W32Cap]::ImageName($procId) } catch { }
        $leaf = if ($img) { Split-Path $img -Leaf } else { "" }
        if ($leaf -match $Pattern) {
            $r = New-Object W32Cap+RECT
            [void][W32Cap]::GetWindowRect($hwnd, [ref]$r)
            $area = ($r.Right - $r.Left) * ($r.Bottom - $r.Top)
            if ($area -gt $script:score) { $script:score = $area; $script:found = $hwnd }
        }
        return $true
    }
    [void][W32Cap]::EnumWindows($cb, [IntPtr]::Zero)
    return $script:found
}

$hwnd = Get-TargetWindow -Want $Handle -Pattern $ImagePattern
if ($hwnd -eq [IntPtr]::Zero) {
    "TARGET WINDOW NOT FOUND (pattern='$ImagePattern')"
    exit 1
}

if ([W32Cap]::IsIconic($hwnd)) { [void][W32Cap]::ShowWindow($hwnd, 9) }
[void][W32Cap]::ShowWindow($hwnd, 5)
[void][W32Cap]::BringWindowToTop($hwnd)
[void][W32Cap]::SetForegroundWindow($hwnd)
Start-Sleep -Milliseconds 900

$r = New-Object W32Cap+RECT
[void][W32Cap]::GetWindowRect($hwnd, [ref]$r)
$w = $r.Right - $r.Left
$h = $r.Bottom - $r.Top
"HWND=$hwnd  Rect=$($r.Left),$($r.Top),$($r.Right),$($r.Bottom)  Size=${w}x${h}"

if ($OutFile -eq "") {
    $dir = Join-Path $PSScriptRoot "shots"
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    $OutFile = Join-Path $dir ("win_" + (Get-Date -Format 'yyyyMMdd_HHmmss') + ".png")
}

$bmp = New-Object System.Drawing.Bitmap $w, $h
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.CopyFromScreen($r.Left, $r.Top, 0, 0, (New-Object System.Drawing.Size $w, $h))
$g.Dispose()
$bmp.Save($OutFile, [System.Drawing.Imaging.ImageFormat]::Png)
$bmp.Dispose()
"CAPTURED: $OutFile"
