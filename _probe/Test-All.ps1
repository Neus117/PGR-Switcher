# 自包含回归门禁：不依赖"游戏当前在哪个服"，全部用真实采集到的档案搭沙箱
# 覆盖：采集 / 双向切换 / 哈希校验 / 备份唯一性 / 版本守卫 / 篡改检测
$ErrorActionPreference = 'Stop'
$repoRoot = Split-Path -Parent $PSScriptRoot
$tool = Join-Path $repoRoot 'PGRSwitcher.ps1'
$realProfiles = Join-Path $env:LOCALAPPDATA 'PGRSwitcher\profiles'
$iso = Join-Path $env:TEMP 'pgr_test_data'
$sandboxRoot = Join-Path $env:TEMP 'pgr_switch_sandbox'
$sand = Join-Path $sandboxRoot 'Punishing Gray Raven Game'

$results = New-Object System.Collections.ArrayList
function Assert-That {
    param([string]$Name, [bool]$Ok, [string]$Detail = '')
    [void]$results.Add([pscustomobject]@{ Name = $Name; Ok = $Ok; Detail = $Detail })
    if ($Ok) { "  PASS  $Name  $Detail" } else { "  FAIL  $Name  $Detail" }
}

# ---------- 准备隔离环境 ----------
foreach ($d in @($iso, $sandboxRoot)) {
    if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force }
}
New-Item -ItemType Directory -Path $iso -Force | Out-Null
$env:PGRSW_DATA = $iso

if (-not (Test-Path -LiteralPath $realProfiles)) { throw "找不到真实档案目录：$realProfiles（请先采集过）" }

# 把真实档案复制进隔离目录，测试全程只读写隔离目录
Copy-Item -LiteralPath $realProfiles -Destination (Join-Path $iso 'profiles') -Recurse -Force

. $tool -LoadOnly
Initialize-DataDirs

"档案目录: $script:ProfileDir"
"official 就绪: $(Test-ProfileReady -Channel 'official')"
"bilibili 就绪: $(Test-ProfileReady -Channel 'bilibili')"

$metaOfficial = Get-ProfileMeta -Channel 'official'
$metaBilibili = Get-ProfileMeta -Channel 'bilibili'
if (-not $metaOfficial -or -not $metaBilibili) { throw '两个渠道的档案都必须存在才能跑这个门禁' }

# ---------- 用 official 档案搭沙箱（得到确定的初始状态） ----------
foreach ($f in $metaOfficial.Files) {
    $src = Join-Path (Join-Path $script:ProfileDir 'official') $f.Rel
    $dst = Join-Path $sand $f.Rel
    $dir = Split-Path -Parent $dst
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    Copy-Item -LiteralPath $src -Destination $dst -Force
}
# PGR.exe 只需存在，用于目录识别
$gameRoot = $null
$cfg = Read-ConfigFile
if ($cfg -and $cfg.GameDir) { $gameRoot = $cfg.GameDir }
if ($gameRoot) { Copy-Item -LiteralPath (Join-Path $gameRoot 'PGR.exe') -Destination (Join-Path $sand 'PGR.exe') -Force }
else {
    [System.IO.File]::WriteAllText((Join-Path $sand 'PGR.exe'), 'stub', (New-Object System.Text.UTF8Encoding($false)))
}

"`n===== 1. 沙箱初始状态应为 official ====="
Assert-That '沙箱初始渠道 = official' ((Get-CurrentChannel -GameDir $sand) -eq 'official') (Get-CurrentChannel -GameDir $sand)

"`n===== 2. 采集一致性（对沙箱再采一次，哈希应与档案一致）====="
$re = Invoke-Capture -GameDir $sand -Channel 'official'
$same = $true
foreach ($f in $metaOfficial.Files) {
    $n = $re.Files | Where-Object { $_.Rel -eq $f.Rel } | Select-Object -First 1
    if (-not $n -or $n.Sha256 -ne $f.Sha256) { $same = $false }
}
Assert-That '重新采集的哈希与档案一致' $same ("$($re.Files.Count) 个文件")

"`n===== 3. 切到 bilibili ====="
$b1 = Invoke-Switch -GameDir $sand -Target 'bilibili'
Assert-That '切换后渠道 = bilibili' ((Get-CurrentChannel -GameDir $sand) -eq 'bilibili') (Get-CurrentChannel -GameDir $sand)
$allOk = $true
foreach ($f in $metaBilibili.Files) {
    $h = (Get-FileHash -LiteralPath (Join-Path $sand $f.Rel) -Algorithm SHA256).Hash
    if ($h -ne $f.Sha256) { $allOk = $false }
}
Assert-That '切换后每个文件哈希与档案一致' $allOk
Assert-That '备份目录含清单' (Test-Path -LiteralPath (Join-Path $b1 '_manifest.json'))

"`n===== 4. 切回 official ====="
$b2 = Invoke-Switch -GameDir $sand -Target 'official'
Assert-That '切回后渠道 = official' ((Get-CurrentChannel -GameDir $sand) -eq 'official') (Get-CurrentChannel -GameDir $sand)
Assert-That '两次备份目录不同' ($b1 -ne $b2) "$(Split-Path $b1 -Leaf) / $(Split-Path $b2 -Leaf)"

"`n===== 5. 篡改档案哈希必须报错 ====="
$mp = Join-Path $script:ProfileDir 'bilibili.json'
$m = [System.IO.File]::ReadAllText($mp, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
$origSha = $m.Files[0].Sha256
$m.Files[0].Sha256 = ('0' * 64)
[System.IO.File]::WriteAllText($mp, ($m | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false)))
$threw = $false
try { $null = Invoke-Switch -GameDir $sand -Target 'bilibili' } catch { $threw = $true }
Assert-That '篡改哈希后拒绝切换' $threw
$m.Files[0].Sha256 = $origSha
[System.IO.File]::WriteAllText($mp, ($m | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false)))

"`n===== 6. 版本不符必须拒绝 ====="
$m2 = [System.IO.File]::ReadAllText($mp, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
$origVer = $m2.GameVersion
$m2.GameVersion = '0.0.0'
[System.IO.File]::WriteAllText($mp, ($m2 | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false)))
$threw2 = $false
try { $null = Invoke-Switch -GameDir $sand -Target 'bilibili' } catch { $threw2 = $true }
Assert-That '版本不符时拒绝切换' $threw2
$m2.GameVersion = $origVer
[System.IO.File]::WriteAllText($mp, ($m2 | ConvertTo-Json -Depth 6), (New-Object System.Text.UTF8Encoding($false)))

"`n===== 7. 备份保留上限 ====="
$before = @(Get-ChildItem -LiteralPath $script:BackupRoot -Directory -ErrorAction SilentlyContinue).Count
$null = Invoke-Switch -GameDir $sand -Target 'bilibili'
$after = @(Get-ChildItem -LiteralPath $script:BackupRoot -Directory -ErrorAction SilentlyContinue).Count
Assert-That '备份数量不超过上限' ($after -le 8) "前 $before / 后 $after"

"`n===== 8. B 服启动器扫描兜底（不查注册表）====="
$scanRoot = Join-Path $env:TEMP 'pgr_scan_case'
if (Test-Path -LiteralPath $scanRoot) { Remove-Item -LiteralPath $scanRoot -Recurse -Force }
$biliDir = Join-Path $scanRoot 'E\Punishing Gray Raven bilibili'
$kuroDir = Join-Path $scanRoot 'E\KuroGames Launcher'
New-Item -ItemType Directory -Path $biliDir -Force | Out-Null
New-Item -ItemType Directory -Path $kuroDir -Force | Out-Null
[System.IO.File]::WriteAllBytes((Join-Path $biliDir 'launcher.exe'), [byte[]](1, 2))
[System.IO.File]::WriteAllBytes((Join-Path $kuroDir 'launcher.exe'), [byte[]](1, 2))
$hit = Find-BilibiliLauncher -Roots @((Join-Path $scanRoot 'E')) -NoRegistry
Assert-That '目录扫描能找到 B 服启动器' ($hit -eq (Join-Path $biliDir 'launcher.exe')) $hit
Remove-Item -LiteralPath $scanRoot -Recurse -Force -ErrorAction SilentlyContinue

"`n===== 9. 手写 config.json 只填部分字段 ====="
$cfgPath = $script:ConfigFile
$origCfg = $null
if (Test-Path -LiteralPath $cfgPath) { $origCfg = [System.IO.File]::ReadAllText($cfgPath, [System.Text.Encoding]::UTF8) }
[System.IO.File]::WriteAllText($cfgPath, '{}', (New-Object System.Text.UTF8Encoding($false)))
$cfgOk = $false
try { $st = Get-Settings; $cfgOk = $true } catch { $cfgOk = $false }
Assert-That '空 config.json 不报错（缺字段容错）' $cfgOk
if ($origCfg) {
    [System.IO.File]::WriteAllText($cfgPath, $origCfg, (New-Object System.Text.UTF8Encoding($false)))
}
else {
    Remove-Item -LiteralPath $cfgPath -Force -ErrorAction SilentlyContinue
}

"`n===== 10. 手填的 GameDir 不会被重扫覆盖 ====="
$origCfg2 = $null
if (Test-Path -LiteralPath $cfgPath) { $origCfg2 = [System.IO.File]::ReadAllText($cfgPath, [System.Text.Encoding]::UTF8) }
$manualCfg = [ordered]@{ GameDir = $sand; Onboarded = $true } | ConvertTo-Json
[System.IO.File]::WriteAllText($cfgPath, $manualCfg, (New-Object System.Text.UTF8Encoding($false)))
$s10 = Get-Settings
Assert-That '配置里的 GameDir 优先于自动扫描' ($s10.GameDir -eq $sand) $s10.GameDir
$st10 = Get-PrerequisiteState
Save-DiscoveredPaths -Settings $st10.Settings -Onboarded
$saved10 = [System.IO.File]::ReadAllText($cfgPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
Assert-That '保存后手填的 GameDir 未被覆盖' ($saved10.GameDir -eq $sand) $saved10.GameDir
if ($origCfg2) {
    [System.IO.File]::WriteAllText($cfgPath, $origCfg2, (New-Object System.Text.UTF8Encoding($false)))
}
else {
    Remove-Item -LiteralPath $cfgPath -Force -ErrorAction SilentlyContinue
}

"`n========== 汇总 =========="
$fail = @($results | Where-Object { -not $_.Ok })
"总用例: $($results.Count)  通过: $($results.Count - $fail.Count)  失败: $($fail.Count)"

# 清理
foreach ($d in @($iso, $sandboxRoot)) {
    if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue }
}
if ($fail.Count -gt 0) { exit 1 } else { exit 0 }
