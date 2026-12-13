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
