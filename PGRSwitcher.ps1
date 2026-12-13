<#
    PGR Switcher - 战双帕弥什 PC 官服 / B 服 快速切换
    ------------------------------------------------------------------
    原理：
      两服共用一个游戏目录，游戏本体（PGR.exe / GameAssembly.dll / 资源）完全相同，
      真正的差异只有渠道 SDK 那几个文件，身份由
        PGR_Data\Plugins\KRSDKRes\KRSDKConfig.json
      里的 KR_PackageName / KR_ProductId / KR_ChannelId 决定，
      并且 B 服登录依赖启动器写入的 oauthCode。
      所以「换服」= 把那几个文件换成目标渠道的版本。

    因此本工具：
      1) 每个渠道采集一次（在对应启动器里点「修复游戏」，工具自动识别修复完成并采集）
      2) 之后切换 = 复制那十几个文件，约 1 秒
    游戏本体更新后需要重新采集两套（版本号变了）。

    兼容 PowerShell 5.1。
#>

[CmdletBinding()]
param(
    [switch]$SelfTest,
    [switch]$LoadOnly,
    [switch]$SmokeTest
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

# =====================================================================
# 常量与定义
# =====================================================================

$script:Root        = if ($PSScriptRoot) { $PSScriptRoot } else { Split-Path -Parent $MyInvocation.MyCommand.Path }
$script:ProfileDir  = Join-Path $script:Root 'profiles'
$script:BackupRoot  = Join-Path $script:Root '_backup'
$script:ConfigFile  = Join-Path $script:Root 'config.json'
$script:LogFile     = Join-Path $script:Root 'switcher.log'

# 渠道定义：身份三元组 + 显示名
$script:Channels = [ordered]@{
    'official' = @{
        Label     = '官方服'
        Short     = '官服'
        Package   = 'com.kurogame.haru.hero'
        ProductId = 'A1393'
        ChannelId = '19'
        Accent    = '#4C8DFF'
    }
    'bilibili' = @{
        Label     = 'B 服'
        Short     = 'B服'
        Package   = 'com.kurogame.haru.bilibili'
        ProductId = 'A1508'
        ChannelId = '46'
        Accent    = '#FF6699'
    }
}

# 采集清单：渠道差异文件（相对游戏根目录）
# 说明：KRSDKWebView / KRSDKWebViewOSR 是完整的 Chromium 运行时（约 500MB），
#       两服同名同尺寸，判定为渠道无关，默认不采集。若某次切换失败，
#       可在界面里勾选「完整采集」把它们也纳入。
$script:CaptureCore = @(
    'PGR_Data\Plugins\KRSDKEx.dll'
    'PGR_Data\Plugins\KRSDKExternal.exe'
    'PGR_Data\Plugins\KRShmq.dll'
    'PGR_Data\Plugins\kurodata.dll'
    'PGR_Data\Plugins\KRSDKRes\KRSDKConfig.json'
    'PGR_Data\Plugins\KRSDKRes\KRSDKWebView\KRShmq.dll'
    'LocalGameResources.json'
)

$script:CaptureFullExtra = @(
    'PGR_Data\Plugins\KRSDKRes\KRSDKWebView'
    'PGR_Data\Plugins\KRSDKRes\KRSDKWebViewOSR'
)

# =====================================================================
# 日志
# =====================================================================

function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    try {
        $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
        Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8
    }
    catch { }
}

# =====================================================================
# 路径检测
# =====================================================================

function Read-ConfigFile {
    if (-not (Test-Path -LiteralPath $script:ConfigFile)) { return $null }
    try {
        $raw = [System.IO.File]::ReadAllText($script:ConfigFile, [System.Text.Encoding]::UTF8)
        if ([string]::IsNullOrWhiteSpace($raw)) { return $null }
        return ($raw | ConvertFrom-Json)
    }
    catch { return $null }
}

function Save-ConfigFile {
    param($Config)
    $json = $Config | ConvertTo-Json -Depth 6
    [System.IO.File]::WriteAllText($script:ConfigFile, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Find-LauncherFromRegistry {
    # 单游启动器会把安装路径写在 HKCU\Software\kurogame\KRLauncher\<gameKey>\SingleLauncherInstallPath
    param([string]$PlatformId)
    $base = 'HKCU:\Software\kurogame\KRLauncher'
    if (-not (Test-Path $base)) { return $null }
    foreach ($key in (Get-ChildItem $base -ErrorAction SilentlyContinue)) {
        if ($PlatformId -and ($key.PSChildName -notlike "*_$PlatformId")) { continue }
        $p = (Get-ItemProperty $key.PSPath -ErrorAction SilentlyContinue).SingleLauncherInstallPath
        if ($p) {
            $exe = Join-Path $p 'launcher.exe'
            if (Test-Path -LiteralPath $exe) { return $exe }
        }
    }
    return $null
}

function Find-MultiLauncher {
    # 多游戏启动器（KuroGames Launcher）：按常见根目录找
    $roots = @('D:\Games', 'C:\Games', 'E:\Games')
    foreach ($r in $roots) {
        if (-not (Test-Path -LiteralPath $r)) { continue }
        $hit = Get-ChildItem -LiteralPath $r -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match 'Kuro.*Launcher' } |
            ForEach-Object { Join-Path $_.FullName 'launcher.exe' } |
            Where-Object { Test-Path -LiteralPath $_ } |
            Select-Object -First 1
        if ($hit) { return $hit }
    }
    return $null
}

function Find-GameDir {
    param([string]$Hint)
    if ($Hint -and (Test-Path -LiteralPath (Join-Path $Hint 'PGR.exe'))) { return $Hint }

    # 从启动器安装目录推：<install>\Punishing Gray Raven Game
    $installs = @()
    $reg = Find-LauncherFromRegistry -PlatformId '10011'
    if ($reg) { $installs += (Split-Path -Parent $reg) }

    $candidates = @()
    foreach ($i in $installs) {
        $candidates += (Join-Path $i 'Punishing Gray Raven Game')
        $candidates += (Join-Path $i 'Punishing Gray Raven\Punishing Gray Raven Game')
        foreach ($sub in (Get-ChildItem -LiteralPath $i -Directory -ErrorAction SilentlyContinue)) {
            $candidates += (Join-Path $sub.FullName 'Punishing Gray Raven Game')
        }
    }
    $candidates += 'D:\Games\Punishing Gray Raven bilibili\Punishing Gray Raven Game'
    $candidates += 'D:\Games\Punishing Gray Raven\Punishing Gray Raven Game'

    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath (Join-Path $c 'PGR.exe'))) {
            return (Resolve-Path -LiteralPath $c).Path
        }
    }
    return $null
}

function Get-Settings {
    $cfg = Read-ConfigFile
    $gameDir = $null
    if ($cfg -and $cfg.GameDir) { $gameDir = Find-GameDir -Hint $cfg.GameDir }
    if (-not $gameDir) { $gameDir = Find-GameDir }

    $bili = $null; $off = $null
    if ($cfg) {
        if ($cfg.LauncherB -and (Test-Path -LiteralPath $cfg.LauncherB)) { $bili = $cfg.LauncherB }
        if ($cfg.LauncherO -and (Test-Path -LiteralPath $cfg.LauncherO)) { $off = $cfg.LauncherO }
    }
    if (-not $bili) { $bili = Find-LauncherFromRegistry -PlatformId '10011' }
    if (-not $off) { $off = Find-MultiLauncher }

    return [pscustomobject]@{
        GameDir   = $gameDir
        LauncherB = $bili
        LauncherO = $off
    }
}

# =====================================================================
# 渠道状态
# =====================================================================

function Get-ChannelConfigPath {
    param([string]$GameDir)
    return (Join-Path $GameDir 'PGR_Data\Plugins\KRSDKRes\KRSDKConfig.json')
}

function Get-CurrentChannel {
    param([string]$GameDir)
    if (-not $GameDir) { return $null }
    $p = Get-ChannelConfigPath -GameDir $GameDir
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    $txt = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8)
    $m = [regex]::Match($txt, '"KR_PackageName"\s*:\s*"([^"]+)"')
    if (-not $m.Success) { return $null }
    $pkg = $m.Groups[1].Value
    foreach ($k in $script:Channels.Keys) {
        if ($script:Channels[$k].Package -eq $pkg) { return $k }
    }
    return 'unknown'
}

function Get-GameVersion {
    param([string]$GameDir)
    $p = Get-ChannelConfigPath -GameDir $GameDir
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    $txt = [System.IO.File]::ReadAllText($p, [System.Text.Encoding]::UTF8)
    $m = [regex]::Match($txt, '"KR_GameVersion"\s*:\s*"([^"]+)"')
    if ($m.Success) { return $m.Groups[1].Value }
    return $null
}

function Get-ProfileMeta {
    param([string]$Channel)
    $metaFile = Join-Path $script:ProfileDir "$Channel.json"
    if (-not (Test-Path -LiteralPath $metaFile)) { return $null }
    try {
        $raw = [System.IO.File]::ReadAllText($metaFile, [System.Text.Encoding]::UTF8)
        return ($raw | ConvertFrom-Json)
    }
    catch { return $null }
}

function Test-ProfileReady {
    param([string]$Channel)
    $meta = Get-ProfileMeta -Channel $Channel
    if (-not $meta) { return $false }
    if (-not $meta.Files -or $meta.Files.Count -eq 0) { return $false }
    # 抽查：清单里每个文件都必须真实存在
    foreach ($f in $meta.Files) {
        $p = Join-Path (Join-Path $script:ProfileDir $Channel) $f.Rel
        if (-not (Test-Path -LiteralPath $p)) { return $false }
    }
    return $true
}

# =====================================================================
# 采集 / 切换
# =====================================================================

function Get-CaptureTargets {
    param([string]$GameDir, [switch]$Full)
    $out = @()
    foreach ($rel in $script:CaptureCore) {
        $p = Join-Path $GameDir $rel
        if (Test-Path -LiteralPath $p) { $out += $rel }
    }
    if ($Full) {
        foreach ($relDir in $script:CaptureFullExtra) {
            $p = Join-Path $GameDir $relDir
            if (Test-Path -LiteralPath $p) {
                Get-ChildItem -LiteralPath $p -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object {
                    $out += $_.FullName.Substring($GameDir.Length).TrimStart('\')
                }
            }
        }
    }
    return $out
}

function Invoke-Capture {
    param(
        [string]$GameDir,
        [string]$Channel,
        [switch]$Full
    )
    $dest = Join-Path $script:ProfileDir $Channel
    if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Recurse -Force }
    New-Item -ItemType Directory -Path $dest -Force | Out-Null

    $rels = Get-CaptureTargets -GameDir $GameDir -Full:$Full
    if ($rels.Count -eq 0) { throw '没有找到任何可采集的渠道文件。' }

    $records = @()
    foreach ($rel in $rels) {
        $src = Join-Path $GameDir $rel
        $dst = Join-Path $dest $rel
        $dstDir = Split-Path -Parent $dst
        if (-not (Test-Path -LiteralPath $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
        Copy-Item -LiteralPath $src -Destination $dst -Force
        $records += [pscustomobject]@{
            Rel    = $rel
            Size   = (Get-Item -LiteralPath $src).Length
            Sha256 = (Get-FileHash -LiteralPath $src -Algorithm SHA256).Hash
        }
    }

    $meta = [pscustomobject]@{
        Channel     = $Channel
        Package     = $script:Channels[$Channel].Package
        ProductId   = $script:Channels[$Channel].ProductId
        GameVersion = (Get-GameVersion -GameDir $GameDir)
        CapturedAt  = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        Full        = [bool]$Full
        Files       = $records
    }
    $json = $meta | ConvertTo-Json -Depth 6
    [System.IO.File]::WriteAllText(
        (Join-Path $script:ProfileDir "$Channel.json"),
        $json,
        (New-Object System.Text.UTF8Encoding($false))
    )
    Write-Log ("采集完成 channel=$Channel files=$($records.Count) version=$($meta.GameVersion) full=$([bool]$Full)")
    return $meta
}

function Invoke-Switch {
    param([string]$GameDir, [string]$Target)

    if (-not (Test-ProfileReady -Channel $Target)) {
        throw ("{$Target} 还没有采集过，无法切换。")
    }
    $meta = Get-ProfileMeta -Channel $Target
    $curVer = Get-GameVersion -GameDir $GameDir
    if ($meta.GameVersion -and $curVer -and $meta.GameVersion -ne $curVer) {
        throw ("采集时的游戏版本是 $($meta.GameVersion)，当前是 $curVer。游戏更新后需要重新采集该渠道。")
    }

    # 1) 备份当前同名文件
    $stamp = Get-Date -Format 'yyyyMMdd_HHmmss_fff'
    $backupDir = Join-Path $script:BackupRoot $stamp
    New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
    $fromChannel = Get-CurrentChannel -GameDir $GameDir
    $backupManifest = @()
    foreach ($f in $meta.Files) {
        $src = Join-Path $GameDir $f.Rel
        if (Test-Path -LiteralPath $src) {
            $dst = Join-Path $backupDir $f.Rel
            $dstDir = Split-Path -Parent $dst
            if (-not (Test-Path -LiteralPath $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
            Copy-Item -LiteralPath $src -Destination $dst -Force
            $backupManifest += [pscustomobject]@{ Rel = $f.Rel; Sha256 = (Get-FileHash -LiteralPath $src -Algorithm SHA256).Hash }
        }
    }
    $bm = [pscustomobject]@{ Channel = $fromChannel; At = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'); Files = $backupManifest }
    [System.IO.File]::WriteAllText(
        (Join-Path $backupDir '_manifest.json'),
        ($bm | ConvertTo-Json -Depth 5),
        (New-Object System.Text.UTF8Encoding($false))
    )

    # 2) 写入目标渠道文件
    $switched = 0
    foreach ($f in $meta.Files) {
        $src = Join-Path (Join-Path $script:ProfileDir $Target) $f.Rel
        $dst = Join-Path $GameDir $f.Rel
        $dstDir = Split-Path -Parent $dst
        if (-not (Test-Path -LiteralPath $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
        # 先写临时文件再替换，避免游戏/启动器读到半个文件
        $tmp = "$dst.switching"
        Copy-Item -LiteralPath $src -Destination $tmp -Force
        Move-Item -LiteralPath $tmp -Destination $dst -Force
        $switched++
    }

    # 3) 校验
    $nowChannel = Get-CurrentChannel -GameDir $GameDir
    if ($nowChannel -ne $Target) {
        throw ("切换后校验失败：期望 $Target，实际 $nowChannel。备份在 $backupDir")
    }
    foreach ($f in $meta.Files) {
        $p = Join-Path $GameDir $f.Rel
        $h = (Get-FileHash -LiteralPath $p -Algorithm SHA256).Hash
        if ($h -ne $f.Sha256) {
            throw ("文件校验失败：$($f.Rel)（备份在 $backupDir）")
        }
    }
    Write-Log ("切换完成 -> $Target 写入 $switched 个文件，备份 $backupDir")
    return $backupDir
}

function Start-ChannelLauncher {
    param([string]$Channel, [pscustomobject]$Settings)
    $exe = $null
    if ($Channel -eq 'bilibili') { $exe = $Settings.LauncherB }
    elseif ($Channel -eq 'official') { $exe = $Settings.LauncherO }
    if (-not $exe -or -not (Test-Path -LiteralPath $exe)) {
        throw ('找不到 {0} 的启动器路径。请在 config.json 里填写。' -f $script:Channels[$Channel].Label)
    }
    # 已在运行就不重复开
    $name = [System.IO.Path]::GetFileNameWithoutExtension($exe)
    $running = Get-Process -Name $name, 'launcher_main' -ErrorAction SilentlyContinue
    if (-not $running) {
        Start-Process -FilePath $exe -WorkingDirectory (Split-Path -Parent $exe) | Out-Null
        Write-Log "启动启动器 $exe"
    }
    return $exe
}

# =====================================================================
# 等待「修复游戏」完成并自动采集
# =====================================================================

function Wait-RepairThenCapture {
    param(
        [string]$GameDir,
        [string]$Channel,
        [int]$TimeoutSec = 1800,
        [scriptblock]$OnProgress
    )
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    $cfgPath = Get-ChannelConfigPath -GameDir $GameDir

    # 阶段一：等渠道切换过去
    $switched = $false
    while ((Get-Date) -lt $deadline) {
        $cur = Get-CurrentChannel -GameDir $GameDir
        if ($OnProgress) { & $OnProgress "等待启动器修复到 $($script:Channels[$Channel].Label)…（当前：$cur）" }
        if ($cur -eq $Channel) { $switched = $true; break }
        Start-Sleep -Milliseconds 1500
    }
    if (-not $switched) { throw '等待超时：启动器没有把渠道改为目标渠道。' }

    # 阶段二：等文件稳定（连续 4 秒没有变化）
    $rels = Get-CaptureTargets -GameDir $GameDir
    $lastSig = $null
    $stableSince = Get-Date
    while ((Get-Date) -lt $deadline) {
        $sig = ($rels | ForEach-Object {
                $p = Join-Path $GameDir $_
                if (Test-Path -LiteralPath $p) { '{0}|{1}' -f (Get-Item -LiteralPath $p).Length, (Get-Item -LiteralPath $p).LastWriteTimeUtc.Ticks }
            }) -join ';'
        if ($sig -ne $lastSig) {
            $lastSig = $sig
            $stableSince = Get-Date
        }
        elseif (((Get-Date) - $stableSince).TotalSeconds -ge 4) {
            break
        }
        if ($OnProgress) { & $OnProgress '修复进行中，等待文件稳定…' }
        Start-Sleep -Milliseconds 1500
    }
    if ($OnProgress) { & $OnProgress '文件已稳定，正在采集…' }
    return (Invoke-Capture -GameDir $GameDir -Channel $Channel)
}

# =====================================================================
# 界面
# =====================================================================

function Show-ErrorBox {
    param([string]$Message, [string]$Title = '出错了')
    [void][System.Windows.MessageBox]::Show($Message, $Title, 'OK', 'Warning')
}

function ConvertTo-Brush {
    param([string]$Hex)
    return (New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString($Hex)))
}

function Build-Ui {
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

    $xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="战双帕弥什 · 换服器"
        Width="760" SizeToContent="Height" MinHeight="340"
        WindowStartupLocation="CenterScreen"
        ResizeMode="NoResize"
        Background="#0E1015"
        FontFamily="Microsoft YaHei UI"
        UseLayoutRounding="True">

  <Window.Resources>
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="#171A21"/>
      <Setter Property="CornerRadius" Value="10"/>
      <Setter Property="Padding" Value="20"/>
    </Style>
    <Style x:Key="PrimaryButton" TargetType="Button">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="BorderThickness" Value="0"/>
      <Setter Property="FontSize" Value="15"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Height" Value="44"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="{TemplateBinding Background}" CornerRadius="8">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Opacity" Value="0.86"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="bd" Property="Opacity" Value="0.70"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="bd" Property="Opacity" Value="0.35"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="SecondaryButton" TargetType="Button">
      <Setter Property="Foreground" Value="#C3CBD8"/>
      <Setter Property="FontSize" Value="12.5"/>
      <Setter Property="Height" Value="32"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="HorizontalAlignment" Value="Left"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="#1E232C" BorderBrush="#2F3745" BorderThickness="1"
                    CornerRadius="6" Padding="11,0">
              <StackPanel Orientation="Horizontal" VerticalAlignment="Center">
                <Path x:Name="ico" Width="12" Height="12" Stretch="Uniform"
                      Fill="#8B95A6" VerticalAlignment="Center"
                      Data="M17.65 6.35A7.958 7.958 0 0 0 12 4c-4.42 0-7.99 3.58-7.99 8s3.57 8 7.99 8c3.73 0 6.84-2.55 7.73-6h-2.08A5.99 5.99 0 0 1 12 18c-3.31 0-6-2.69-6-6s2.69-6 6-6c1.66 0 3.14.69 4.22 1.78L13 11h7V4l-2.35 2.35z"/>
                <ContentPresenter Margin="6,0,0,0" VerticalAlignment="Center"/>
              </StackPanel>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#272E3A"/>
                <Setter TargetName="bd" Property="BorderBrush" Value="#46536A"/>
                <Setter TargetName="ico" Property="Fill" Value="#C8D2E2"/>
                <Setter Property="Foreground" Value="#EDF1F7"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#171B23"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="bd" Property="Opacity" Value="0.4"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <Grid Margin="28,24,28,20">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>

    <!-- 标题 -->
    <StackPanel Grid.Row="0" Orientation="Horizontal">
      <TextBlock Text="战双帕弥什" FontSize="19" FontWeight="Bold" Foreground="#F0F3F8"/>
      <TextBlock Text="· 换服器" FontSize="19" Foreground="#6B7382" Margin="8,0,0,0"/>
    </StackPanel>

    <!-- 当前状态 -->
    <Border Grid.Row="1" Style="{StaticResource Card}" Margin="0,16,0,0" Padding="16,12">
      <StackPanel Orientation="Horizontal">
        <Ellipse x:Name="DotCurrent" Width="9" Height="9" Fill="#4C8DFF" VerticalAlignment="Center"/>
        <TextBlock x:Name="TxtCurrent" Text="正在检测…" FontSize="14" Foreground="#C8CFDB"
                   Margin="10,0,0,0" VerticalAlignment="Center"/>
        <TextBlock x:Name="TxtVersion" Text="" FontSize="12" Foreground="#6B7382"
                   Margin="12,0,0,0" VerticalAlignment="Center"/>
      </StackPanel>
    </Border>

    <!-- 两张渠道卡 -->
    <Grid Grid.Row="2" Margin="0,14,0,0">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="14"/>
        <ColumnDefinition Width="*"/>
      </Grid.ColumnDefinitions>

      <Border Grid.Column="0" Style="{StaticResource Card}">
        <StackPanel>
          <TextBlock Text="官方服" FontSize="17" FontWeight="SemiBold" Foreground="#DDE3ED"/>
          <TextBlock x:Name="TxtStateOfficial" Text="检测中…" FontSize="12.5" Foreground="#6B7382" Margin="0,6,0,0"/>
          <Button x:Name="BtnOfficial" Style="{StaticResource PrimaryButton}" Background="#4C8DFF"
                  Content="切到官方服并启动" Margin="0,18,0,0"/>
          <Button x:Name="BtnRecapOfficial" Style="{StaticResource SecondaryButton}"
                  Content="重新采集" Margin="0,10,0,0"/>
        </StackPanel>
      </Border>

      <Border Grid.Column="2" Style="{StaticResource Card}">
        <StackPanel>
          <TextBlock Text="B 服" FontSize="17" FontWeight="SemiBold" Foreground="#DDE3ED"/>
          <TextBlock x:Name="TxtStateBilibili" Text="检测中…" FontSize="12.5" Foreground="#6B7382" Margin="0,6,0,0"/>
          <Button x:Name="BtnBilibili" Style="{StaticResource PrimaryButton}" Background="#E8557F"
                  Content="切到 B 服并启动" Margin="0,18,0,0"/>
          <Button x:Name="BtnRecapBilibili" Style="{StaticResource SecondaryButton}"
                  Content="重新采集" Margin="0,10,0,0"/>
        </StackPanel>
      </Border>
    </Grid>

    <!-- 状态栏 -->
    <TextBlock Grid.Row="3" x:Name="TxtStatus" Text="就绪"
               FontSize="12" Foreground="#6B7382" Margin="0,16,0,0"
               TextWrapping="Wrap"
               LineHeight="18" LineStackingStrategy="BlockLineHeight"/>
  </Grid>
</Window>
'@

    $reader = New-Object System.Xml.XmlNodeReader ([xml]$xaml)
    $window = [System.Windows.Markup.XamlReader]::Load($reader)
    return $window
}

# ---- 界面状态（脚本级，避免依赖闭包作用域） ----
$script:Ui = $null
$script:UiBusy = $false

function Set-UiStatus {
    param([string]$Text)
    if ($null -eq $script:Ui) { return }
    $script:Ui['TxtStatus'].Text = $Text
    [System.Windows.Forms.Application]::DoEvents()
}

function Set-UiBusy {
    param([bool]$On)
    $script:UiBusy = $On
    if ($null -ne $script:Ui) {
        foreach ($n in @('BtnOfficial', 'BtnBilibili', 'BtnRecapOfficial', 'BtnRecapBilibili')) {
            $script:Ui[$n].IsEnabled = -not $On
        }
        if ($On) { $script:Ui['TxtStatus'].Text = '处理中…' }
    }
    [System.Windows.Forms.Application]::DoEvents()
}

function Update-UiView {
    if ($null -eq $script:Ui) { return }
    $s = Get-Settings
    if (-not $s.GameDir) {
        $script:Ui['TxtCurrent'].Text = '没有找到游戏目录'
        $script:Ui['TxtVersion'].Text = ''
        Set-UiStatus '请在 config.json 里填写 GameDir（指向含 PGR.exe 的文件夹）'
        return
    }

    $cur = Get-CurrentChannel -GameDir $s.GameDir
    $ver = Get-GameVersion -GameDir $s.GameDir

    if ($cur -and $script:Channels.Contains($cur)) {
        $script:Ui['TxtCurrent'].Text = '当前：' + $script:Channels[$cur].Label
        $script:Ui['DotCurrent'].Fill = ConvertTo-Brush $script:Channels[$cur].Accent
    }
    else {
        $script:Ui['TxtCurrent'].Text = '当前：未知渠道'
    }
    $script:Ui['TxtVersion'].Text = if ($ver) { 'v' + $ver } else { '' }

    foreach ($ch in @('official', 'bilibili')) {
        $label = if ($ch -eq 'official') { 'Official' } else { 'Bilibili' }
        $ready = Test-ProfileReady -Channel $ch
        $meta = Get-ProfileMeta -Channel $ch
        if (-not $ready) {
            $txt = '尚未采集 · 需要先在启动器里修复一次'
        }
        elseif ($meta.GameVersion -and $ver -and $meta.GameVersion -ne $ver) {
            $txt = '采集于 v' + $meta.GameVersion + ' · 版本不符，请重新采集'
        }
        else {
            $txt = '已就绪 · 采集于 ' + $meta.CapturedAt
        }
        $script:Ui["TxtState$label"].Text = $txt
    }
}

# 切换并启动（全部参数显式传入，不依赖闭包）
function Invoke-ChannelSwitch {
    param([string]$Channel)
    if ($script:UiBusy) { return }
    Set-UiBusy $true
    try {
        $s = Get-Settings
        if (-not $s.GameDir) { throw '找不到游戏目录。请检查 config.json。' }
        if (-not (Test-ProfileReady -Channel $Channel)) {
            throw ('{0} 还没采集过。请先点该卡片下方的「重新采集」。' -f $script:Channels[$Channel].Label)
        }
        Set-UiStatus '正在切换文件…'
        $backup = Invoke-Switch -GameDir $s.GameDir -Target $Channel
        Set-UiStatus '切换完成，正在启动启动器…'
        $null = Start-ChannelLauncher -Channel $Channel -Settings $s
        Set-UiStatus ('已切换到 {0}。请在启动器里点「进入游戏」。备份：{1}' -f $script:Channels[$Channel].Label, (Split-Path -Leaf $backup))
    }
    catch {
        Write-Log ('切换失败: ' + $_.Exception.Message) 'ERROR'
        Set-UiStatus $_.Exception.Message
        Show-ErrorBox $_.Exception.Message
    }
    finally {
        Set-UiBusy $false
        try { Update-UiView } catch { }
    }
}

# 采集（若当前不在该渠道，先拉起启动器并等修复完成）
function Invoke-ChannelCapture {
    param([string]$Channel)
    if ($script:UiBusy) { return }
    Set-UiBusy $true
    try {
        $s = Get-Settings
        if (-not $s.GameDir) { throw '找不到游戏目录。请检查 config.json。' }

        $cur = Get-CurrentChannel -GameDir $s.GameDir
        if ($cur -ne $Channel) {
            $label = $script:Channels[$Channel].Label
            $msg = "采集 $label 需要先把游戏切到 $label。`n`n" +
                   "工具会打开 $label 的启动器，请在启动器里点「修复游戏」。`n" +
                   '修复完成后工具会自动采集，不需要回来点任何按钮。'
            [void][System.Windows.MessageBox]::Show($msg, '开始采集', 'OK', 'Information')

            Set-UiStatus "正在启动 $label 启动器…"
            $null = Start-ChannelLauncher -Channel $Channel -Settings $s
            Set-UiStatus '等待修复完成…（请勿关闭启动器）'

            $meta = Wait-RepairThenCapture -GameDir $s.GameDir -Channel $Channel -OnProgress {
                param($t)
                Set-UiStatus $t
            }
        }
        else {
            Set-UiStatus '当前就是该渠道，正在采集…'
            $meta = Invoke-Capture -GameDir $s.GameDir -Channel $Channel
        }

        Set-UiStatus ('采集完成：{0} 个文件，版本 v{1}' -f $meta.Files.Count, $meta.GameVersion)
    }
    catch {
        Write-Log ('采集失败: ' + $_.Exception.Message) 'ERROR'
        Set-UiStatus $_.Exception.Message
        Show-ErrorBox $_.Exception.Message
    }
    finally {
        Set-UiBusy $false
        try { Update-UiView } catch { }
    }
}

function Start-Ui {
    param([switch]$NoShow)

    $window = Build-Ui

    $script:Ui = @{}
    foreach ($n in @('DotCurrent', 'TxtCurrent', 'TxtVersion',
                     'TxtStateOfficial', 'TxtStateBilibili',
                     'BtnOfficial', 'BtnBilibili',
                     'BtnRecapOfficial', 'BtnRecapBilibili', 'TxtStatus')) {
        $script:Ui[$n] = $window.FindName($n)
    }

    # 渠道通过 Tag 传递，回调只依赖脚本级函数
    $script:Ui['BtnOfficial'].Tag = 'official'
    $script:Ui['BtnBilibili'].Tag = 'bilibili'
    $script:Ui['BtnRecapOfficial'].Tag = 'official'
    $script:Ui['BtnRecapBilibili'].Tag = 'bilibili'

    $script:Ui['BtnOfficial'].Add_Click({ param($btn, $evt) Invoke-ChannelSwitch -Channel $btn.Tag })
    $script:Ui['BtnBilibili'].Add_Click({ param($btn, $evt) Invoke-ChannelSwitch -Channel $btn.Tag })
    $script:Ui['BtnRecapOfficial'].Add_Click({ param($btn, $evt) Invoke-ChannelCapture -Channel $btn.Tag })
    $script:Ui['BtnRecapBilibili'].Add_Click({ param($btn, $evt) Invoke-ChannelCapture -Channel $btn.Tag })

    # 首帧即终态，避免「检测中…」闪一下
    Update-UiView
    $window.Add_ContentRendered({ Update-UiView })

    if ($NoShow) { return $window }

    $null = $window.ShowDialog()
}
# =====================================================================
# 自检（不弹窗，供自动化验证）
# =====================================================================

function Invoke-SelfTest {
    $s = Get-Settings
    [pscustomobject]@{
        Root          = $script:Root
        GameDir       = $s.GameDir
        LauncherB     = $s.LauncherB
        LauncherO     = $s.LauncherO
        CurrentChannel = (Get-CurrentChannel -GameDir $s.GameDir)
        GameVersion   = (Get-GameVersion -GameDir $s.GameDir)
        OfficialReady = (Test-ProfileReady -Channel 'official')
        BilibiliReady = (Test-ProfileReady -Channel 'bilibili')
    } | Format-List | Out-String
}

# =====================================================================
# 入口
# =====================================================================

Add-Type -AssemblyName System.Windows.Forms

if ($SelfTest) {
    Invoke-SelfTest
    exit 0
}

if ($SmokeTest) {
    # 不弹窗：建界面 + 绑事件 + 刷一次视图，验证接线无误
    $w = Start-Ui -NoShow
    'SmokeTest OK: window="{0}" size={1}x{2}' -f $w.Title, $w.Width, $w.Height
    '  当前状态: ' + $w.FindName('TxtCurrent').Text
    '  官方服: ' + $w.FindName('TxtStateOfficial').Text
    '  B 服   : ' + $w.FindName('TxtStateBilibili').Text
    '  状态栏: ' + $w.FindName('TxtStatus').Text
    exit 0
}

if ($LoadOnly) {
    return
}

try {
    Start-Ui
}
catch {
    Write-Log ("界面启动失败: " + $_.Exception.Message) 'ERROR'
    Add-Type -AssemblyName System.Windows.Forms
    [void][System.Windows.Forms.MessageBox]::Show(
        ("换服器启动失败：`n`n" + $_.Exception.Message + "`n`n日志：`n" + $script:LogFile),
        'PGR Switcher',
        'OK',
        'Error'
    )
}
