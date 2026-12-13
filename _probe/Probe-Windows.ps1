param(
    [string]$OutDir = "$env:TEMP\pgr_probe",
    [string]$FilterImage = ""
)

Add-Type -AssemblyName System.Drawing
Add-Type -AssemblyName System.Windows.Forms

if (-not ("W32Probe" -as [type])) {
    Add-Type @"
using System;
using System.Text;
using System.Runtime.InteropServices;
public class W32Probe {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint processId);
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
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

New-Item -ItemType Directory -Path $OutDir -Force | Out-Null
$rows = New-Object System.Collections.ArrayList

$callback = [W32Probe+EnumProc] {
    param($hwnd, $lparam)
    if (-not [W32Probe]::IsWindowVisible($hwnd)) { return $true }

    $sb = New-Object System.Text.StringBuilder 512
    [void][W32Probe]::GetWindowTextW($hwnd, $sb, 512)
    $title = $sb.ToString()
    if ([string]::IsNullOrWhiteSpace($title)) { return $true }

    $procId = [uint32]0
    [void][W32Probe]::GetWindowThreadProcessId($hwnd, [ref]$procId)

    $img = ""
    try { $img = [W32Probe]::ImageName($procId) } catch { }
    $leaf = if ($img) { Split-Path $img -Leaf } else { "" }

    if ($FilterImage -and ($leaf -notmatch $FilterImage)) { return $true }

    $rect = New-Object W32Probe+RECT
    [void][W32Probe]::GetWindowRect($hwnd, [ref]$rect)

    [void]$rows.Add([pscustomobject]@{
            Handle = $hwnd
            ProcId = $procId
            Image  = $leaf
            Title  = $title
            Rect   = "$($rect.Left),$($rect.Top),$($rect.Right),$($rect.Bottom)"
        })
    return $true
}

[void][W32Probe]::EnumWindows($callback, [IntPtr]::Zero)

if ($rows.Count -eq 0) {
    "NO MATCHING WINDOWS (filter='$FilterImage')"
}
else {
    $rows | Format-Table -AutoSize | Out-String -Width 220
}

if ($rows.Count -gt 0) {
    $vs = [System.Windows.Forms.SystemInformation]::VirtualScreen
    $bmp = New-Object System.Drawing.Bitmap $vs.Width, $vs.Height
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($vs.Left, $vs.Top, 0, 0, $bmp.Size)
    $file = Join-Path $OutDir ("desktop_" + (Get-Date -Format 'yyyyMMdd_HHmmss') + ".png")
    $bmp.Save($file, [System.Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose(); $bmp.Dispose()
    "SCREENSHOT: $file"
}
