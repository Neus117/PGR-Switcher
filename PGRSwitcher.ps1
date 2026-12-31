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
    [switch]$SmokeTest,
    # 仅用于自动化验证：界面显示若干毫秒后自动关闭，用来确认退出流程
    [int]$AutoCloseMs = 0
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0

# =====================================================================
# 常量与定义
# =====================================================================

# 根目录：编译成 exe 后 $PSScriptRoot 可能为空或不可靠，优先取可执行文件所在目录
function Resolve-AppRoot {
    $cands = New-Object System.Collections.ArrayList

    # 1) 环境变量（测试用）
    if ($env:PGRSW_ROOT) { [void]$cands.Add($env:PGRSW_ROOT) }
    # 2) 脚本目录（直接跑 .ps1 时最准）
    if ($PSScriptRoot) { [void]$cands.Add($PSScriptRoot) }
    # 3) 编译后的入口程序目录
    try {
        $asm = [System.Reflection.Assembly]::GetEntryAssembly()
        if ($asm -and $asm.Location) { [void]$cands.Add((Split-Path -Parent $asm.Location)) }
    }
    catch { }
    # 4) 进程映像目录
    try { [void]$cands.Add((Split-Path -Parent ([System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName))) }
    catch { }

    # 优先选已经有本工具痕迹的目录；都没有就取第一个存在的
    foreach ($c in $cands) {
        if (-not $c) { continue }
        if (Test-Path -LiteralPath (Join-Path $c 'PGRSwitcher.ps1')) { return (Resolve-Path -LiteralPath $c).Path }
    }
    foreach ($c in $cands) {
        if ($c -and (Test-Path -LiteralPath $c)) { return (Resolve-Path -LiteralPath $c).Path }
    }
    return (Split-Path -Parent $MyInvocation.MyCommand.Path)
}

$script:Root        = Resolve-AppRoot
$script:IconFile    = Join-Path $script:Root 'app.ico'

# 持久状态（档案 / 备份 / 配置 / 日志）是「这台机器上那份游戏」的属性，
# 不是程序本身的属性，所以放用户数据目录，不能放程序旁边：
# 否则换个版本解压到新文件夹，档案就"消失"了，用户得再跑一遍「修复游戏」。
# 设置环境变量 PGRSW_DATA 可覆盖（测试用；也可用于把数据放到 U 盘）。
function Resolve-DataRoot {
    if ($env:PGRSW_DATA) { return $env:PGRSW_DATA }
    if ($env:LOCALAPPDATA) { return (Join-Path $env:LOCALAPPDATA 'PGRSwitcher') }
    # 极少数情况下没有 LOCALAPPDATA，退回程序目录
    return $script:Root
}

$script:DataRoot    = Resolve-DataRoot
$script:ProfileDir  = Join-Path $script:DataRoot 'profiles'
$script:BackupRoot  = Join-Path $script:DataRoot '_backup'
$script:ConfigFile  = Join-Path $script:DataRoot 'config.json'
$script:LogFile     = Join-Path $script:DataRoot 'switcher.log'

# 启动器下载页
$script:DownloadUrls = [ordered]@{
    'official' = 'https://pns.kurogames-ads.com/'
    'bilibili' = 'https://www.biligame.com/detail/?id=114996'
}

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

# 退出程序。打包成 exe 后宿主有自己的消息循环，必须先 Application::Exit()
# 让宿主的消息泵返回，再 Environment::Exit 才真正结束进程，否则会留下隐形进程。
function Stop-App {
    param([int]$Code = 0)
    try { [System.Windows.Forms.Application]::Exit() } catch { }
    [Environment]::Exit($Code)
}

function Write-Log {    param([string]$Message, [string]$Level = 'INFO')
    try {
        if (-not (Test-Path -LiteralPath $script:DataRoot)) {
            New-Item -ItemType Directory -Path $script:DataRoot -Force | Out-Null
        }
        $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
        Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8
    }
    catch { }
}

# =====================================================================
# 数据目录
# =====================================================================

function Initialize-DataDirs {
    foreach ($d in @($script:DataRoot, $script:ProfileDir, $script:BackupRoot)) {
        if ($d -and -not (Test-Path -LiteralPath $d)) {
            New-Item -ItemType Directory -Path $d -Force | Out-Null
        }
    }
}

function Test-HasProfiles {
    param([string]$Dir)
    if (-not $Dir -or -not (Test-Path -LiteralPath $Dir)) { return $false }
    $n = (Get-ChildItem -LiteralPath $Dir -File -ErrorAction SilentlyContinue | Measure-Object).Count
    return ($n -gt 0)
}

# 旧版本把档案放在程序目录。升级后首次运行时把旧数据搬进数据目录，
# 避免用户为了已经采集过的档案再跑一遍「修复游戏」。
function Get-ProfileJsonCount {
    param([string]$Dir)
    if (-not $Dir -or -not (Test-Path -LiteralPath $Dir)) { return 0 }
    return (Get-ChildItem -LiteralPath $Dir -Filter '*.json' -File -ErrorAction SilentlyContinue | Measure-Object).Count
}

# 删除程序目录里的旧版数据（仅在确认新位置已完整后调用）
function Remove-LegacyData {
    $targets = @(
        (Join-Path $script:Root 'profiles'),
        (Join-Path $script:Root '_backup'),
        (Join-Path $script:Root 'config.json'),
        (Join-Path $script:Root 'switcher.log'),
        (Join-Path $script:Root 'selftest.txt'),
        (Join-Path $script:Root 'smoketest.txt')
    )
    foreach ($t in $targets) {
        if (Test-Path -LiteralPath $t) {
            try { Remove-Item -LiteralPath $t -Recurse -Force } catch { }
        }
    }
    Write-Log '已清理程序目录中的旧版数据'
}

# 旧版本把档案放在程序目录。升级后首次运行时把旧数据搬进数据目录，
# 避免用户为了已经采集过的档案再跑一遍「修复游戏」。
# 迁移后校验档案数量，确认完整才清理旧目录。
function Invoke-MigrateLegacy {
    $legacyProfiles = Join-Path $script:Root 'profiles'
    if ($legacyProfiles -eq $script:ProfileDir) { return $false }

    $legacyCount = Get-ProfileJsonCount $legacyProfiles
    $legacyHas = Test-HasProfiles $legacyProfiles

    # 情况一：新位置已有档案 —— 只清理旧残留
    if (Test-HasProfiles $script:ProfileDir) {
        if ($legacyHas -and (Get-ProfileJsonCount $script:ProfileDir) -ge $legacyCount) {
            Remove-LegacyData
        }
        return $false
    }

    # 情况二：需要迁移
    if (-not $legacyHas) { return $false }

    Initialize-DataDirs
    foreach ($item in (Get-ChildItem -LiteralPath $legacyProfiles -Force)) {
        Copy-Item -LiteralPath $item.FullName -Destination $script:ProfileDir -Recurse -Force
    }
    $srcCfg = Join-Path $script:Root 'config.json'
    if (Test-Path -LiteralPath $srcCfg) {
        Copy-Item -LiteralPath $srcCfg -Destination (Join-Path $script:DataRoot 'config.json') -Force
    }
    $legacyBackup = Join-Path $script:Root '_backup'
    if (Test-Path -LiteralPath $legacyBackup) {
        foreach ($item in (Get-ChildItem -LiteralPath $legacyBackup -Force)) {
            Copy-Item -LiteralPath $item.FullName -Destination $script:BackupRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
    Write-Log ("已从程序目录迁移旧档案 -> " + $script:DataRoot)

    if ((Get-ProfileJsonCount $script:ProfileDir) -ge $legacyCount) {
        Remove-LegacyData
        return $true
    }
    return $false
}

# 每次切换都会产生一份约 16MB 的备份，保留最近若干份即可
function Remove-OldBackups {
    param([int]$Keep = 8)
    if (-not (Test-Path -LiteralPath $script:BackupRoot)) { return }
    $dirs = @(Get-ChildItem -LiteralPath $script:BackupRoot -Directory -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending)
    if ($dirs.Count -le $Keep) { return }
    foreach ($d in ($dirs | Select-Object -Skip $Keep)) {
        try { Remove-Item -LiteralPath $d.FullName -Recurse -Force }
        catch { }
    }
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
    Initialize-DataDirs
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

function Get-ScanRoots {
    # 常见安装位置：各盘 Games / Program Files / 盘根
    $roots = New-Object System.Collections.ArrayList
    foreach ($d in ([System.IO.DriveInfo]::GetDrives())) {
        if (-not $d.IsReady) { continue }
        if ($d.DriveType -ne [System.IO.DriveType]::Fixed) { continue }
        $r = $d.RootDirectory.FullName
        foreach ($sub in @('Games', 'Program Files', 'Program Files (x86)', 'Game')) {
            [void]$roots.Add((Join-Path $r $sub))
        }
        [void]$roots.Add($r)
    }
    [void]$roots.Add((Join-Path $env:LOCALAPPDATA 'Programs'))
    return @($roots | Where-Object { Test-Path -LiteralPath $_ })
}

function Find-MultiLauncher {
    # 官服多游戏启动器（KuroGames Launcher）
    # 1) 注册表里所有 KRLauncher 记录（含其它平台号）
    $base = 'HKCU:\Software\kurogame\KRLauncher'
    if (Test-Path $base) {
        foreach ($key in (Get-ChildItem $base -ErrorAction SilentlyContinue)) {
            $p = (Get-ItemProperty $key.PSPath -ErrorAction SilentlyContinue).SingleLauncherInstallPath
            if (-not $p) { continue }
            $exe = Join-Path $p 'launcher.exe'
            if ((Test-Path -LiteralPath $exe) -and ($key.PSChildName -notlike '*_10011')) { return $exe }
        }
    }
    # 2) 扫常见根目录，目录名像 Kuro/Launcher 且含 launcher.exe
    foreach ($r in (Get-ScanRoots)) {
        $hit = Get-ChildItem -LiteralPath $r -Directory -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match 'Kuro' -and $_.Name -match 'Launcher' } |
            ForEach-Object { Join-Path $_.FullName 'launcher.exe' } |
            Where-Object { Test-Path -LiteralPath $_ } |
            Select-Object -First 1
        if ($hit) { return $hit }
    }
    return $null
}

function Find-BilibiliLauncher {
    # B 服是单游启动器。优先查注册表；查不到时按目录名扫常见安装位置。
    # 实际情况：装在 E:\Punishing Gray Raven bilibili\launcher.exe 但没有注册表记录，
    # 只查注册表会漏掉。
    param(
        [string[]]$Roots,
        [switch]$NoRegistry
    )

    if (-not $NoRegistry) {
        $reg = Find-LauncherFromRegistry -PlatformId '10011'
        if ($reg) { return $reg }
    }

    if (-not $Roots) { $Roots = Get-ScanRoots }
    foreach ($r in $Roots) {
        if (-not $r -or -not (Test-Path -LiteralPath $r)) { continue }
        foreach ($d in (Get-ChildItem -LiteralPath $r -Directory -ErrorAction SilentlyContinue)) {
            # 排除官服的多游戏启动器目录（名字里带 Kuro）
            if ($d.Name -match 'Kuro') { continue }
            if ($d.Name -notmatch 'Punishing|PGR|战双|Gray\s*Raven') { continue }
            $exe = Join-Path $d.FullName 'launcher.exe'
            if (Test-Path -LiteralPath $exe) { return $exe }
        }
    }
    return $null
}

function Find-GameDir {
    param([string]$Hint)
    if ($Hint -and (Test-Path -LiteralPath (Join-Path $Hint 'PGR.exe'))) { return $Hint }

    # 1) 从启动器安装目录推：<install>\Punishing Gray Raven Game 等
    $installs = New-Object System.Collections.ArrayList
    $reg = Find-LauncherFromRegistry -PlatformId '10011'
    if ($reg) { [void]$installs.Add((Split-Path -Parent $reg)) }

    $candidates = New-Object System.Collections.ArrayList
    foreach ($i in $installs) {
        [void]$candidates.Add((Join-Path $i 'Punishing Gray Raven Game'))
        [void]$candidates.Add((Join-Path $i 'Punishing Gray Raven\Punishing Gray Raven Game'))
        foreach ($sub in (Get-ChildItem -LiteralPath $i -Directory -ErrorAction SilentlyContinue)) {
            [void]$candidates.Add((Join-Path $sub.FullName 'Punishing Gray Raven Game'))
        }
    }

    # 2) 扫常见根目录，找 *\Punishing Gray Raven Game 与 *\*\Punishing Gray Raven Game
    foreach ($r in (Get-ScanRoots)) {
        foreach ($d1 in (Get-ChildItem -LiteralPath $r -Directory -ErrorAction SilentlyContinue |
                    Where-Object { $_.Name -match 'Punishing|PGR|战双' })) {
            [void]$candidates.Add((Join-Path $d1.FullName 'Punishing Gray Raven Game'))
            [void]$candidates.Add((Join-Path $d1.FullName 'Punishing Gray Raven\Punishing Gray Raven Game'))
            [void]$candidates.Add($d1.FullName)
            foreach ($d2 in (Get-ChildItem -LiteralPath $d1.FullName -Directory -ErrorAction SilentlyContinue)) {
                [void]$candidates.Add((Join-Path $d2.FullName 'Punishing Gray Raven Game'))
                [void]$candidates.Add($d2.FullName)
            }
        }
    }

    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath (Join-Path $c 'PGR.exe'))) {
            return (Resolve-Path -LiteralPath $c).Path
        }
    }
    return $null
}

function Get-ConfigValue {
    # 读配置字段时不要直接用 $cfg.X：手写 config.json 时可能只填了一两个字段，
    # StrictMode 2.0 下访问不存在的属性会直接抛异常。
    param($Config, [string]$Name)
    if ($null -eq $Config) { return $null }
    $prop = $Config.PSObject.Properties[$Name]
    if ($prop) { return $prop.Value }
    return $null
}

function Get-Settings {
    $cfg = Read-ConfigFile
    $gameDir = $null
    $gameHint = Get-ConfigValue -Config $cfg -Name 'GameDir'
    if ($gameHint) { $gameDir = Find-GameDir -Hint $gameHint }
    if (-not $gameDir) { $gameDir = Find-GameDir }

    $bili = $null; $off = $null
    $bHint = Get-ConfigValue -Config $cfg -Name 'LauncherB'
    $oHint = Get-ConfigValue -Config $cfg -Name 'LauncherO'
    if ($bHint -and (Test-Path -LiteralPath $bHint)) { $bili = $bHint }
    if ($oHint -and (Test-Path -LiteralPath $oHint)) { $off = $oHint }
    if (-not $bili) { $bili = Find-BilibiliLauncher }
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
    Remove-OldBackups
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

# 读 .ico 必须显式挑最大的那一帧。
# 用 BitmapImage 直接加载 .ico 只会拿到第一帧（通常是 16x16），
# 任务栏按 100%~200% DPI 需要 24~48px，被放大的 16px 图看起来就又小又糊。
function Get-IconSource {
    param([string]$Path)
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { return $null }
    try {
        $dec = New-Object System.Windows.Media.Imaging.IconBitmapDecoder(
            (New-Object System.Uri($Path)),
            [System.Windows.Media.Imaging.BitmapCreateOptions]::None,
            [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
        )
        $frames = @($dec.Frames)
        if ($frames.Count -eq 0) { return $null }
        return ($frames | Sort-Object { $_.PixelWidth } -Descending | Select-Object -First 1)
    }
    catch { return $null }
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
    <Style x:Key="OutlineButton" TargetType="Button">
      <Setter Property="Foreground" Value="#C3CBD8"/>
      <Setter Property="FontSize" Value="12.5"/>
      <Setter Property="Height" Value="30"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="#1E232C" BorderBrush="#2F3745" BorderThickness="1"
                    CornerRadius="6" Padding="12,0">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#272E3A"/>
                <Setter TargetName="bd" Property="BorderBrush" Value="#46536A"/>
                <Setter Property="Foreground" Value="#EDF1F7"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#171B23"/>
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
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>

    <!-- 标题 -->
    <Grid Grid.Row="0">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="Auto"/>
      </Grid.ColumnDefinitions>
      <StackPanel Grid.Column="0" Orientation="Horizontal" VerticalAlignment="Center">
        <TextBlock Text="战双帕弥什" FontSize="19" FontWeight="Bold" Foreground="#F0F3F8"/>
        <TextBlock Text="· 换服器" FontSize="19" Foreground="#6B7382" Margin="8,0,0,0"/>
      </StackPanel>
      <Button x:Name="BtnHelp" Grid.Column="1" Style="{StaticResource OutlineButton}"
              Content="使用说明"/>
    </Grid>

    <!-- 采集引导（默认隐藏，采集期间显示） -->
    <Border x:Name="BannerHost" Grid.Row="1" Visibility="Collapsed"
            Background="#18222F" BorderBrush="#2C4361" BorderThickness="1"
            CornerRadius="8" Padding="14,12" Margin="0,14,0,0">
      <StackPanel>
        <TextBlock x:Name="BannerTitle" Text="" FontSize="13.5" FontWeight="SemiBold"
                   Foreground="#CFE0F5" TextWrapping="Wrap"/>
        <TextBlock x:Name="BannerDetail" Text="" FontSize="12" Foreground="#8FA6C0"
                   TextWrapping="Wrap" Margin="0,5,0,0"
                   LineHeight="17" LineStackingStrategy="BlockLineHeight"/>
      </StackPanel>
    </Border>

    <!-- 当前状态 -->
    <Border Grid.Row="2" Style="{StaticResource Card}" Margin="0,14,0,0" Padding="16,12">
      <StackPanel Orientation="Horizontal">
        <Ellipse x:Name="DotCurrent" Width="9" Height="9" Fill="#4C8DFF" VerticalAlignment="Center"/>
        <TextBlock x:Name="TxtCurrent" Text="正在检测…" FontSize="14" Foreground="#C8CFDB"
                   Margin="10,0,0,0" VerticalAlignment="Center"/>
        <TextBlock x:Name="TxtVersion" Text="" FontSize="12" Foreground="#6B7382"
                   Margin="12,0,0,0" VerticalAlignment="Center"/>
      </StackPanel>
    </Border>

    <!-- 两张渠道卡 -->
    <Grid Grid.Row="3" Margin="0,14,0,0">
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
    <TextBlock Grid.Row="4" x:Name="TxtStatus" Text="就绪"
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

function Show-Notice {
    param([string]$Title, [string]$Detail)
    if ($null -eq $script:Ui) { return }
    try {
        $script:Ui['BannerTitle'].Text = $Title
        $script:Ui['BannerDetail'].Text = $Detail
        $script:Ui['BannerHost'].Visibility = [System.Windows.Visibility]::Visible
        [System.Windows.Forms.Application]::DoEvents()
    }
    catch { }
}

function Hide-Notice {
    if ($null -eq $script:Ui) { return }
    try {
        $script:Ui['BannerHost'].Visibility = [System.Windows.Visibility]::Collapsed
        [System.Windows.Forms.Application]::DoEvents()
    }
    catch { }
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
            $txt = '尚未采集 · 点下方「重新采集」开始'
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
            $exe = $null
            if ($Channel -eq 'bilibili') { $exe = $s.LauncherB } else { $exe = $s.LauncherO }
            if (-not $exe -or -not (Test-Path -LiteralPath $exe)) {
                throw ('没有找到{0}启动器，无法采集。请确认已安装；装好后点右上角「使用说明」→「重新扫描」。仍然找不到时，可在 config.json 里手动填写 LauncherB / LauncherO 的路径。' -f $label)
            }

            # 常驻横幅：启动器窗口大概率会盖住主界面，所以这里把话说全
            Show-Notice "下一步：在 ${label}启动器里点「修复游戏」" `
                ("工具已经打开 ${label}启动器。请在那个窗口里点「修复游戏」，等它跑完。" +
                "运行期间不要关闭启动器；修复完成后本工具会自动采集，不需要回到这里点任何按钮。" +
                "如果启动器被挡住了，从任务栏点它即可。")
            Set-UiStatus "已打开 ${label}启动器，等你在里面点「修复游戏」…"

            $null = Start-ChannelLauncher -Channel $Channel -Settings $s

            $meta = Wait-RepairThenCapture -GameDir $s.GameDir -Channel $Channel -OnProgress {
                param($t)
                Set-UiStatus $t
            }
            Hide-Notice
            Set-UiStatus ('采集完成：{0} 个文件，版本 v{1}' -f $meta.Files.Count, $meta.GameVersion)
        }
        else {
            Set-UiStatus '当前就是该渠道，正在采集…'
            $meta = Invoke-Capture -GameDir $s.GameDir -Channel $Channel
            Set-UiStatus ('采集完成：{0} 个文件，版本 v{1}' -f $meta.Files.Count, $meta.GameVersion)
        }
    }
    catch {
        Hide-Notice
        Write-Log ('采集失败: ' + $_.Exception.Message) 'ERROR'
        Set-UiStatus $_.Exception.Message
        Show-ErrorBox $_.Exception.Message
    }
    finally {
        Hide-Notice
        Set-UiBusy $false
        try { Update-UiView } catch { }
    }
}

function Get-PrerequisiteState {
    $s = Get-Settings
    $missing = @()
    if (-not $s.GameDir) { $missing += 'game' }
    if (-not $s.LauncherO) { $missing += 'official' }
    if (-not $s.LauncherB) { $missing += 'bilibili' }
    return [pscustomobject]@{
        Settings   = $s
        Missing    = $missing
        HasGame    = [bool]$s.GameDir
        HasOfficial = [bool]$s.LauncherO
        HasBilibili = [bool]$s.LauncherB
    }
}

function Save-DiscoveredPaths {
    param([pscustomobject]$Settings, [switch]$Onboarded)
    Initialize-DataDirs
    $obj = [ordered]@{
        GameDir   = $Settings.GameDir
        LauncherB = $Settings.LauncherB
        LauncherO = $Settings.LauncherO
        Onboarded = [bool]$Onboarded
    }
    $json = $obj | ConvertTo-Json
    [System.IO.File]::WriteAllText($script:ConfigFile, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Open-Url {
    param([string]$Url)
    try { Start-Process $Url | Out-Null } catch { }
}

# ---------------------------------------------------------------------
# 使用前准备（首次启动引导）
# ---------------------------------------------------------------------

function Build-Onboarding {
    Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

    $xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="战双帕弥什 · 换服器"
        Width="720" SizeToContent="Height" MinHeight="420"
        WindowStartupLocation="CenterScreen"
        ResizeMode="NoResize"
        Background="#0E1015"
        FontFamily="Microsoft YaHei UI"
        UseLayoutRounding="True">

  <Window.Resources>
    <Style x:Key="StepNum" TargetType="Border">
      <Setter Property="Width" Value="22"/>
      <Setter Property="Height" Value="22"/>
      <Setter Property="CornerRadius" Value="11"/>
      <Setter Property="Background" Value="#243044"/>
      <Setter Property="VerticalAlignment" Value="Top"/>
    </Style>
    <Style x:Key="SecondaryButton" TargetType="Button">
      <Setter Property="Foreground" Value="#C3CBD8"/>
      <Setter Property="FontSize" Value="12.5"/>
      <Setter Property="Height" Value="34"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="#1E232C" BorderBrush="#2F3745" BorderThickness="1"
                    CornerRadius="6" Padding="14,0">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#272E3A"/>
                <Setter TargetName="bd" Property="BorderBrush" Value="#46536A"/>
                <Setter Property="Foreground" Value="#EDF1F7"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="bd" Property="Background" Value="#171B23"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style x:Key="PrimaryButton" TargetType="Button">
      <Setter Property="Foreground" Value="White"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Height" Value="34"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="bd" Background="#4C8DFF" CornerRadius="6" Padding="22,0">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="bd" Property="Opacity" Value="0.86"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="bd" Property="Opacity" Value="0.7"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="bd" Property="Opacity" Value="0.35"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
  </Window.Resources>

  <Grid Margin="28,22,28,20">
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="Auto"/>
    </Grid.RowDefinitions>

    <!-- 标题 -->
    <StackPanel Grid.Row="0">
      <TextBlock Text="使用前准备" FontSize="20" FontWeight="Bold" Foreground="#F0F3F8"/>
      <TextBlock Text="确认下面三件事，之后一键换服" FontSize="12.5" Foreground="#6B7382" Margin="0,6,0,0"/>
    </StackPanel>

    <!-- 三步说明 -->
    <Border Grid.Row="1" Background="#171A21" CornerRadius="10" Padding="18" Margin="0,16,0,0">
      <StackPanel>

        <Grid>
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="*"/>
          </Grid.ColumnDefinitions>
          <Border Grid.Column="0" Style="{StaticResource StepNum}">
            <TextBlock Text="1" FontSize="12" Foreground="#9FB6D8" HorizontalAlignment="Center" VerticalAlignment="Center"/>
          </Border>
          <StackPanel Grid.Column="1" Margin="12,0,0,0">
            <TextBlock Text="磁盘上至少有一份游戏本体" FontSize="14" Foreground="#DDE3ED"/>
            <TextBlock Text="两个服共用同一份游戏数据，装过任意一个服即可。若一份都没有，请先装下面任一启动器并下载游戏。"
                       FontSize="12.5" Foreground="#7C8494" TextWrapping="Wrap" Margin="0,5,0,0"/>
          </StackPanel>
        </Grid>

        <Grid Margin="0,16,0,0">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="*"/>
          </Grid.ColumnDefinitions>
          <Border Grid.Column="0" Style="{StaticResource StepNum}">
            <TextBlock Text="2" FontSize="12" Foreground="#9FB6D8" HorizontalAlignment="Center" VerticalAlignment="Center"/>
          </Border>
          <StackPanel Grid.Column="1" Margin="12,0,0,0">
            <TextBlock Text="两个启动器都要装好" FontSize="14" Foreground="#DDE3ED"/>
            <TextBlock Text="官服与 B 服的登录分别在各自启动器里完成，缺一个就无法切换到那一服。"
                       FontSize="12.5" Foreground="#7C8494" TextWrapping="Wrap" Margin="0,5,0,0"/>
            <StackPanel Orientation="Horizontal" Margin="0,10,0,0">
              <Button x:Name="BtnDownloadO" Style="{StaticResource SecondaryButton}" Content="下载官服启动器"/>
              <Button x:Name="BtnDownloadB" Style="{StaticResource SecondaryButton}" Content="下载 B 服启动器" Margin="10,0,0,0"/>
            </StackPanel>
          </StackPanel>
        </Grid>

        <Grid Margin="0,16,0,0">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="*"/>
          </Grid.ColumnDefinitions>
          <Border Grid.Column="0" Style="{StaticResource StepNum}">
            <TextBlock Text="3" FontSize="12" Foreground="#9FB6D8" HorizontalAlignment="Center" VerticalAlignment="Center"/>
          </Border>
          <StackPanel Grid.Column="1" Margin="12,0,0,0">
            <TextBlock Text="工具会自动找到它们" FontSize="14" Foreground="#DDE3ED"/>
            <TextBlock Text="扫描结果显示在下面。装完启动器或挪动过游戏目录后，点「重新扫描」。"
                       FontSize="12.5" Foreground="#7C8494" TextWrapping="Wrap" Margin="0,5,0,0"/>
          </StackPanel>
        </Grid>

      </StackPanel>
    </Border>

    <!-- 扫描结果 -->
    <Border Grid.Row="2" Background="#171A21" CornerRadius="10" Padding="18,14" Margin="0,12,0,0">
      <StackPanel>
        <Grid>
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="96"/>
            <ColumnDefinition Width="*"/>
          </Grid.ColumnDefinitions>
          <Ellipse x:Name="DotGame" Grid.Column="0" Width="8" Height="8" Fill="#555C6B" VerticalAlignment="Center"/>
          <TextBlock Grid.Column="1" Text="游戏数据" FontSize="12.5" Foreground="#9AA2B1" Margin="10,0,0,0" VerticalAlignment="Center"/>
          <TextBlock x:Name="TxtGamePath" Grid.Column="2" Text="扫描中…" FontSize="12" Foreground="#6B7382"
                     TextTrimming="CharacterEllipsis" VerticalAlignment="Center"/>
        </Grid>
        <Grid Margin="0,9,0,0">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="96"/>
            <ColumnDefinition Width="*"/>
          </Grid.ColumnDefinitions>
          <Ellipse x:Name="DotO" Grid.Column="0" Width="8" Height="8" Fill="#555C6B" VerticalAlignment="Center"/>
          <TextBlock Grid.Column="1" Text="官服启动器" FontSize="12.5" Foreground="#9AA2B1" Margin="10,0,0,0" VerticalAlignment="Center"/>
          <TextBlock x:Name="TxtOPath" Grid.Column="2" Text="扫描中…" FontSize="12" Foreground="#6B7382"
                     TextTrimming="CharacterEllipsis" VerticalAlignment="Center"/>
        </Grid>
        <Grid Margin="0,9,0,0">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="96"/>
            <ColumnDefinition Width="*"/>
          </Grid.ColumnDefinitions>
          <Ellipse x:Name="DotB" Grid.Column="0" Width="8" Height="8" Fill="#555C6B" VerticalAlignment="Center"/>
          <TextBlock Grid.Column="1" Text="B 服启动器" FontSize="12.5" Foreground="#9AA2B1" Margin="10,0,0,0" VerticalAlignment="Center"/>
          <TextBlock x:Name="TxtBPath" Grid.Column="2" Text="扫描中…" FontSize="12" Foreground="#6B7382"
                     TextTrimming="CharacterEllipsis" VerticalAlignment="Center"/>
        </Grid>
      </StackPanel>
    </Border>

    <!-- 底部按钮 -->
    <Grid Grid.Row="3" Margin="0,16,0,0">
      <Grid.ColumnDefinitions>
        <ColumnDefinition Width="*"/>
        <ColumnDefinition Width="Auto"/>
      </Grid.ColumnDefinitions>
      <TextBlock x:Name="TxtHint" Grid.Column="0" Text="" FontSize="12" Foreground="#6B7382"
                 VerticalAlignment="Center" TextWrapping="Wrap"/>
      <StackPanel Grid.Column="1" Orientation="Horizontal">
        <Button x:Name="BtnRescan" Style="{StaticResource SecondaryButton}" Content="重新扫描"/>
        <Button x:Name="BtnStart" Style="{StaticResource PrimaryButton}" Content="开始使用" Margin="10,0,0,0"/>
      </StackPanel>
    </Grid>
  </Grid>
</Window>
'@

    $reader = New-Object System.Xml.XmlNodeReader ([xml]$xaml)
    return [System.Windows.Markup.XamlReader]::Load($reader)
}

function Show-Onboarding {
    $w = Build-Onboarding
    $ico = Get-IconSource $script:IconFile
    if ($ico) { $w.Icon = $ico }

    $el = @{}
    foreach ($n in @('DotGame', 'TxtGamePath', 'DotO', 'TxtOPath', 'DotB', 'TxtBPath',
                     'BtnRescan', 'BtnStart', 'BtnDownloadO', 'BtnDownloadB', 'TxtHint')) {
        $el[$n] = $w.FindName($n)
    }

    $okBrush = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString('#3FBF7F'))
    $badBrush = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString('#8A5A5A'))

    $refresh = {
        $state = Get-PrerequisiteState
        $s = $state.Settings

        if ($s.GameDir) {
            $el['DotGame'].Fill = $okBrush
            $el['TxtGamePath'].Text = $s.GameDir
            $el['TxtGamePath'].Foreground = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString('#B9C2D0'))
        }
        else {
            $el['DotGame'].Fill = $badBrush
            $el['TxtGamePath'].Text = '未找到 · 请先装任一启动器并下载游戏'
            $el['TxtGamePath'].Foreground = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString('#C98A8A'))
        }

        foreach ($pair in @(@('official', 'DotO', 'TxtOPath'), @('bilibili', 'DotB', 'TxtBPath'))) {
            $ch = $pair[0]
            $path = if ($ch -eq 'official') { $s.LauncherO } else { $s.LauncherB }
            if ($path) {
                $el[$pair[1]].Fill = $okBrush
                $el[$pair[2]].Text = $path
                $el[$pair[2]].Foreground = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString('#B9C2D0'))
            }
            else {
                $el[$pair[1]].Fill = $badBrush
                $el[$pair[2]].Text = '未找到 · 可点上方按钮下载后重新扫描'
                $el[$pair[2]].Foreground = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.ColorConverter]::ConvertFromString('#C98A8A'))
            }
        }

        if ($state.HasGame) {
            $el['BtnStart'].IsEnabled = $true
            if ($state.HasOfficial -and $state.HasBilibili) {
                $el['TxtHint'].Text = '三项都已就绪。'
            }
            else {
                $el['TxtHint'].Text = '游戏数据已找到；缺启动器的那个服暂时无法切换。'
            }
        }
        else {
            $el['BtnStart'].IsEnabled = $false
            $el['TxtHint'].Text = '还没找到游戏数据，需要先下载安装游戏。'
        }
    }

    $el['BtnRescan'].Add_Click({ param($btn, $evt) & $refresh })
    $el['BtnDownloadO'].Add_Click({ param($btn, $evt) Open-Url $script:DownloadUrls['official'] })
    $el['BtnDownloadB'].Add_Click({ param($btn, $evt) Open-Url $script:DownloadUrls['bilibili'] })

    $script:OnboardingAccepted = $false
    $el['BtnStart'].Add_Click({
            param($btn, $evt)
            $state = Get-PrerequisiteState
            Save-DiscoveredPaths -Settings $state.Settings -Onboarded
            $script:OnboardingAccepted = $true
            $w.Close()
        })

    $w.Add_ContentRendered({ & $refresh })
    [void]$w.ShowDialog()
    return $script:OnboardingAccepted
}

function Test-NeedOnboarding {
    $cfg = Read-ConfigFile
    $state = Get-PrerequisiteState
    if (-not $state.HasGame) { return $true }
    if (-not (Get-ConfigValue -Config $cfg -Name 'Onboarded')) { return $true }
    return $false
}

function Start-Ui {
    param([switch]$NoShow)

    $window = Build-Ui

    $script:Ui = @{}
    foreach ($n in @('DotCurrent', 'TxtCurrent', 'TxtVersion',
                     'TxtStateOfficial', 'TxtStateBilibili',
                     'BtnOfficial', 'BtnBilibili',
                     'BtnRecapOfficial', 'BtnRecapBilibili', 'BtnHelp',
                     'BannerHost', 'BannerTitle', 'BannerDetail', 'TxtStatus')) {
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
    $script:Ui['BtnHelp'].Add_Click({ param($btn, $evt) [void](Show-Onboarding) })

    try {
        # 取 ICO 里最大的一帧，任务栏/标题栏才不会用 16px 放大
        $ico = Get-IconSource $script:IconFile
        if ($ico) { $window.Icon = $ico }
    }
    catch { }

    # 首帧即终态，避免「检测中…」闪一下
    Update-UiView
    $window.Add_ContentRendered({ Update-UiView })

    if ($NoShow) { return $window }

    $script:MainWindow = $window
    if ($AutoCloseMs -gt 0) {
        $timer = New-Object System.Windows.Threading.DispatcherTimer
        $timer.Interval = [TimeSpan]::FromMilliseconds($AutoCloseMs)
        $timer.Add_Tick({ param($t, $e) $t.Stop(); $script:MainWindow.Close() })
        $timer.Start()
    }

    $null = $window.ShowDialog()
}
# =====================================================================
# 自检（不弹窗，供自动化验证）
# =====================================================================

function Invoke-SelfTest {
    $s = Get-Settings
    $cfg = Read-ConfigFile
    $lines = @(
        "Root           : $($script:Root)"
        "DataRoot       : $($script:DataRoot)"
        "ProfileDir     : $($script:ProfileDir)"
        "LegacyProfiles : $(Test-HasProfiles (Join-Path $script:Root 'profiles'))"
        "GameDir        : $($s.GameDir)"
        "LauncherB      : $($s.LauncherB)"
        "LauncherO      : $($s.LauncherO)"
        "CurrentChannel : $(Get-CurrentChannel -GameDir $s.GameDir)"
        "GameVersion    : $(Get-GameVersion -GameDir $s.GameDir)"
        "OfficialReady  : $(Test-ProfileReady -Channel 'official')"
        "BilibiliReady  : $(Test-ProfileReady -Channel 'bilibili')"
        "Onboarded      : $([bool](Get-ConfigValue -Config $cfg -Name 'Onboarded'))"
        "NeedOnboarding : $(Test-NeedOnboarding)"
        "IconExists     : $(Test-Path -LiteralPath $script:IconFile)"
    )
    # 无控制台窗口的 exe 也要能读结果，落一份文件
    try {
        [System.IO.File]::WriteAllLines(
            (Join-Path $script:DataRoot 'selftest.txt'),
            $lines,
            (New-Object System.Text.UTF8Encoding($false))
        )
    }
    catch { }
    return ($lines -join [Environment]::NewLine)
}

# =====================================================================
# 入口
# =====================================================================

Add-Type -AssemblyName System.Windows.Forms

# 数据目录就绪 + 旧版本数据迁移（仅在数据目录还没有档案时执行）
Initialize-DataDirs
$null = Invoke-MigrateLegacy

if ($SelfTest) {
    Invoke-SelfTest | Out-Null
    Stop-App
}

if ($SmokeTest) {
    # 不弹窗：建两个界面 + 绑事件 + 刷一次视图，验证接线无误
    $lines = New-Object System.Collections.ArrayList
    $ob = Build-Onboarding
    [void]$lines.Add(('Onboarding OK: title="{0}" width={1}' -f $ob.Title, $ob.Width))

    $w = Start-Ui -NoShow
    [void]$lines.Add(('Main OK: window="{0}" width={1}' -f $w.Title, $w.Width))
    [void]$lines.Add('  当前状态: ' + $w.FindName('TxtCurrent').Text)
    [void]$lines.Add('  官方服: ' + $w.FindName('TxtStateOfficial').Text)
    [void]$lines.Add('  B 服   : ' + $w.FindName('TxtStateBilibili').Text)
    [void]$lines.Add('  状态栏: ' + $w.FindName('TxtStatus').Text)
    [void]$lines.Add('  说明按钮: ' + $w.FindName('BtnHelp').Content)
    [void]$lines.Add('  窗口图标: ' + $(if ($w.Icon) { '已设置' } else { '未设置' }))
    if ($w.Icon) {
        $fr = $w.Icon
        [void]$lines.Add('  图标尺寸: ' + $fr.PixelWidth + 'x' + $fr.PixelHeight)
    }
    [void]$lines.Add('  引导横幅: ' + $w.FindName('BannerHost').Visibility.ToString())
    # 验证横幅显示/收起链路（不走真实采集，避免打开启动器）
    Show-Notice '测试标题' '测试正文'
    [void]$lines.Add('  横幅显示后: ' + $w.FindName('BannerHost').Visibility.ToString() + ' / ' + $w.FindName('BannerTitle').Text)
    Hide-Notice
    [void]$lines.Add('  横幅收起后: ' + $w.FindName('BannerHost').Visibility.ToString())

    try {
        [System.IO.File]::WriteAllLines((Join-Path $script:DataRoot 'smoketest.txt'), $lines, (New-Object System.Text.UTF8Encoding($false)))
    }
    catch { }
    Stop-App
}

if ($LoadOnly) {
    return
}

try {
    # 首次启动 / 缺前置条件 → 先弹使用前准备
    if (Test-NeedOnboarding) {
        $accepted = Show-Onboarding
        if (-not $accepted) { Stop-App }
    }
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
    Stop-App -Code 1
}

# 主界面关闭后同样要显式结束进程，否则 exe 会留下隐形进程
Stop-App
