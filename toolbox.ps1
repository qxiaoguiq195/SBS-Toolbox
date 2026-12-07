param(
    [string]$ScreenshotDir = "",
    [switch]$SelfTest
)

$ErrorActionPreference = "Stop"
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$script:ToolDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:SettingsPath = Join-Path $script:ToolDir "toolbox-settings.json"
$script:LogPath = Join-Path $script:ToolDir "toolbox.log"
$script:ServerDir = ""
$script:Primary = "http://127.0.0.1:8080"
$script:Extras = New-Object System.Collections.ArrayList
$script:BaseConfig = $null
$script:BaseConfigPath = ""

function Write-ToolLog([string]$msg) {
    try {
        $line = "{0}  {1}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $msg
        Add-Content -LiteralPath $script:LogPath -Value $line -Encoding UTF8
    } catch { }
}

function Load-Settings {
    $result = @{ serverDir = ""; lastConfig = "" }
    if (Test-Path -LiteralPath $script:SettingsPath) {
        try {
            $j = Get-Content -LiteralPath $script:SettingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($j.serverDir) { $result.serverDir = [string]$j.serverDir }
            if ($j.lastConfig) { $result.lastConfig = [string]$j.lastConfig }
        } catch { }
    }
    return $result
}

function Save-Settings {
    $obj = [ordered]@{ serverDir = $script:ServerDir; lastConfig = $script:BaseConfigPath }
    try {
        $json = $obj | ConvertTo-Json
        [System.IO.File]::WriteAllText($script:SettingsPath, $json, (New-Object System.Text.UTF8Encoding($false)))
    } catch { }
}

function Test-ServerDir([string]$dir) {
    if (-not $dir) { return $false }
    return (Test-Path -LiteralPath (Join-Path $dir "start.ps1")) -and
           (Test-Path -LiteralPath (Join-Path $dir "app\config.json"))
}

function Get-DbSize([string]$dir) {
    $db = Join-Path $dir "data\sponsorTimes.db"
    if (Test-Path -LiteralPath $db) {
        try { return (Get-Item -LiteralPath $db).Length } catch { return 0 }
    }
    return 0
}

function Find-ServerDir([hashtable]$settings) {
    if ($settings.ContainsKey("serverDir") -and $settings["serverDir"] -and (Test-ServerDir $settings["serverDir"])) {
        return $settings["serverDir"]
    }
    $candidates = New-Object System.Collections.ArrayList
    $null = $candidates.Add((Join-Path $script:ToolDir "SponsorBlockServer-local"))
    $null = $candidates.Add((Join-Path (Split-Path -Parent $script:ToolDir) "SponsorBlockServer-local"))

    $valid = New-Object System.Collections.ArrayList
    foreach ($c in $candidates) {
        if (-not (Test-ServerDir $c)) { continue }
        $full = (Get-Item -LiteralPath $c).FullName
        $dup = $false
        foreach ($v in $valid) { if ($v -ieq $full) { $dup = $true } }
        if (-not $dup) { $null = $valid.Add($full) }
    }
    if ($valid.Count -eq 0) { return "" }

    # 优先选择真正带数据的那个部署（数据库最大）
    $best = $valid[0]
    $bestSize = Get-DbSize $best
    foreach ($v in $valid) {
        $size = Get-DbSize $v
        if ($size -gt $bestSize) { $best = $v; $bestSize = $size }
    }
    return $best
}

function Get-ServerPort {
    $cfgPath = Join-Path $script:ServerDir "app\config.json"
    if (Test-Path -LiteralPath $cfgPath) {
        try {
            $j = Get-Content -LiteralPath $cfgPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($j.port) { return [int]$j.port }
        } catch { }
    }
    return 8080
}

function Get-PidFromFile {
    if (-not $script:ServerDir) { return $null }
    $pidFile = Join-Path $script:ServerDir "logs\server.pid"
    if (-not (Test-Path -LiteralPath $pidFile)) { return $null }
    $text = Get-Content -LiteralPath $pidFile -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $text) { return $null }
    $procId = 0
    if (-not [int]::TryParse([string]$text, [ref]$procId)) { return $null }
    return $procId
}

function Test-ProcessAlive([int]$procId) {
    try {
        $null = Get-Process -Id $procId -ErrorAction Stop
        return $true
    } catch {
        return $false
    }
}

function Get-ServerPid {
    $procId = Get-PidFromFile
    if ($procId -and (Test-ProcessAlive $procId)) { return $procId }
    return $null
}

function Remove-Ansi([string]$text) {
    if (-not $text) { return $text }
    return [regex]::Replace($text, "\x1B\[[0-9;]*[A-Za-z]", "")
}

function Invoke-ServerScript([string]$scriptName) {
    $path = Join-Path $script:ServerDir $scriptName
    if (-not (Test-Path -LiteralPath $path)) { throw ("找不到 " + $scriptName) }
    $output = & powershell -NoProfile -ExecutionPolicy Bypass -File $path 2>&1 | Out-String
    return $output.Trim()
}

function Get-ApiStatus([int]$port) {
    try {
        $uri = "http://127.0.0.1:{0}/api/status" -f $port
        return (Invoke-RestMethod -Uri $uri -TimeoutSec 2)
    } catch {
        return $null
    }
}

function Get-LogTail([int]$lines) {
    $log = Join-Path $script:ServerDir "logs\server.log"
    if (-not (Test-Path -LiteralPath $log)) { return "（还没有日志）" }
    try {
        $content = Get-Content -LiteralPath $log -Tail $lines -ErrorAction SilentlyContinue
        if (-not $content) { return "（日志为空）" }
        $clean = @()
        foreach ($line in $content) { $clean += (Remove-Ansi $line) }
        return ($clean -join [Environment]::NewLine)
    } catch {
        return "（读取日志失败：" + $_.Exception.Message + "）"
    }
}

function Normalize-Address([string]$value) {
    if (-not $value) { return "" }
    return $value.Trim().TrimEnd("/")
}

function Test-Address([string]$value) {
    return ($value -match '^https?://[^\s/]+') -and ($value -notmatch '\s')
}

# ---------------------------------------------------------------------------
# 界面
# ---------------------------------------------------------------------------
$script:settings = Load-Settings
$script:ServerDir = Find-ServerDir $script:settings

$form = New-Object System.Windows.Forms.Form
$form.Text = "小电视空降助手 · 本地工具箱"
$form.Size = New-Object System.Drawing.Size(820, 700)
$form.StartPosition = "CenterScreen"
$form.FormBorderStyle = "FixedSingle"
$form.MaximizeBox = $false
$form.Font = New-Object System.Drawing.Font("Microsoft YaHei UI", 9)
$form.BackColor = [System.Drawing.Color]::FromArgb(246, 247, 249)

$header = New-Object System.Windows.Forms.Label
$header.Text = "小电视空降助手 · 本地工具箱"
$header.Font = New-Object System.Drawing.Font("Microsoft YaHei UI", 14, [System.Drawing.FontStyle]::Bold)
$header.ForeColor = [System.Drawing.Color]::FromArgb(28, 32, 38)
$header.Location = New-Object System.Drawing.Point(16, 12)
$header.Size = New-Object System.Drawing.Size(560, 32)
$form.Controls.Add($header)

$subHeader = New-Object System.Windows.Forms.Label
$subHeader.Text = "服务器启停 + 扩展服务器地址配置，二合一"
$subHeader.ForeColor = [System.Drawing.Color]::FromArgb(110, 118, 128)
$subHeader.Location = New-Object System.Drawing.Point(18, 44)
$subHeader.Size = New-Object System.Drawing.Size(560, 20)
$form.Controls.Add($subHeader)

$tabs = New-Object System.Windows.Forms.TabControl
$tabs.Location = New-Object System.Drawing.Point(14, 70)
$tabs.Size = New-Object System.Drawing.Size(780, 556)
$form.Controls.Add($tabs)

# ---------------- 服务器页 ----------------
$tabServer = New-Object System.Windows.Forms.TabPage
$tabServer.Text = "服务器"
$tabServer.BackColor = [System.Drawing.Color]::FromArgb(246, 247, 249)
$tabs.TabPages.Add($tabServer) | Out-Null

$gbDir = New-Object System.Windows.Forms.GroupBox
$gbDir.Text = "服务端目录"
$gbDir.Location = New-Object System.Drawing.Point(12, 12)
$gbDir.Size = New-Object System.Drawing.Size(740, 78)
$tabServer.Controls.Add($gbDir)

$script:txtServerDir = New-Object System.Windows.Forms.TextBox
$script:txtServerDir.Location = New-Object System.Drawing.Point(14, 30)
$script:txtServerDir.Size = New-Object System.Drawing.Size(590, 24)
$script:txtServerDir.ReadOnly = $true
$script:txtServerDir.Text = $script:ServerDir
$gbDir.Controls.Add($script:txtServerDir)

$btnBrowse = New-Object System.Windows.Forms.Button
$btnBrowse.Text = "选择目录…"
$btnBrowse.Location = New-Object System.Drawing.Point(616, 28)
$btnBrowse.Size = New-Object System.Drawing.Size(108, 28)
$gbDir.Controls.Add($btnBrowse)

$btnStart = New-Object System.Windows.Forms.Button
$btnStart.Text = "启动服务"
$btnStart.Location = New-Object System.Drawing.Point(12, 100)
$btnStart.Size = New-Object System.Drawing.Size(110, 34)
$btnStart.BackColor = [System.Drawing.Color]::FromArgb(24, 128, 88)
$btnStart.ForeColor = [System.Drawing.Color]::White
$btnStart.FlatStyle = "Flat"
$tabServer.Controls.Add($btnStart)

$btnStop = New-Object System.Windows.Forms.Button
$btnStop.Text = "停止服务"
$btnStop.Location = New-Object System.Drawing.Point(130, 100)
$btnStop.Size = New-Object System.Drawing.Size(110, 34)
$btnStop.FlatStyle = "Flat"
$tabServer.Controls.Add($btnStop)

$btnRefresh = New-Object System.Windows.Forms.Button
$btnRefresh.Text = "刷新状态"
$btnRefresh.Location = New-Object System.Drawing.Point(248, 100)
$btnRefresh.Size = New-Object System.Drawing.Size(110, 34)
$btnRefresh.FlatStyle = "Flat"
$tabServer.Controls.Add($btnRefresh)

$btnOpenApi = New-Object System.Windows.Forms.Button
$btnOpenApi.Text = "打开接口"
$btnOpenApi.Location = New-Object System.Drawing.Point(366, 100)
$btnOpenApi.Size = New-Object System.Drawing.Size(100, 34)
$btnOpenApi.FlatStyle = "Flat"
$tabServer.Controls.Add($btnOpenApi)

$btnOpenLog = New-Object System.Windows.Forms.Button
$btnOpenLog.Text = "打开日志"
$btnOpenLog.Location = New-Object System.Drawing.Point(474, 100)
$btnOpenLog.Size = New-Object System.Drawing.Size(100, 34)
$btnOpenLog.FlatStyle = "Flat"
$tabServer.Controls.Add($btnOpenLog)

$btnOpenData = New-Object System.Windows.Forms.Button
$btnOpenData.Text = "数据目录"
$btnOpenData.Location = New-Object System.Drawing.Point(582, 100)
$btnOpenData.Size = New-Object System.Drawing.Size(100, 34)
$btnOpenData.FlatStyle = "Flat"
$tabServer.Controls.Add($btnOpenData)

$gbStatus = New-Object System.Windows.Forms.GroupBox
$gbStatus.Text = "运行状态"
$gbStatus.Location = New-Object System.Drawing.Point(12, 144)
$gbStatus.Size = New-Object System.Drawing.Size(740, 96)
$tabServer.Controls.Add($gbStatus)

$script:lblProc = New-Object System.Windows.Forms.Label
$script:lblProc.Text = "进程：未检测"
$script:lblProc.Location = New-Object System.Drawing.Point(14, 26)
$script:lblProc.Size = New-Object System.Drawing.Size(340, 22)
$gbStatus.Controls.Add($script:lblProc)

$script:lblApi = New-Object System.Windows.Forms.Label
$script:lblApi.Text = "接口：未检测"
$script:lblApi.Location = New-Object System.Drawing.Point(14, 50)
$script:lblApi.Size = New-Object System.Drawing.Size(340, 22)
$gbStatus.Controls.Add($script:lblApi)

$script:lblUptime = New-Object System.Windows.Forms.Label
$script:lblUptime.Text = "运行时长：—"
$script:lblUptime.Location = New-Object System.Drawing.Point(380, 26)
$script:lblUptime.Size = New-Object System.Drawing.Size(340, 22)
$gbStatus.Controls.Add($script:lblUptime)

$script:lblHint = New-Object System.Windows.Forms.Label
$script:lblHint.Text = "提示：首次启动约 10–20 秒"
$script:lblHint.ForeColor = [System.Drawing.Color]::FromArgb(110, 118, 128)
$script:lblHint.Location = New-Object System.Drawing.Point(380, 50)
$script:lblHint.Size = New-Object System.Drawing.Size(340, 22)
$gbStatus.Controls.Add($script:lblHint)

$script:txtLog = New-Object System.Windows.Forms.TextBox
$script:txtLog.Location = New-Object System.Drawing.Point(12, 250)
$script:txtLog.Size = New-Object System.Drawing.Size(740, 268)
$script:txtLog.Multiline = $true
$script:txtLog.ScrollBars = "Vertical"
$script:txtLog.ReadOnly = $true
$script:txtLog.WordWrap = $false
$script:txtLog.Font = New-Object System.Drawing.Font("Consolas", 8.5)
$script:txtLog.BackColor = [System.Drawing.Color]::FromArgb(250, 250, 252)
$tabServer.Controls.Add($script:txtLog)

# ---------------- 配置页 ----------------
$tabConfig = New-Object System.Windows.Forms.TabPage
$tabConfig.Text = "服务器地址配置"
$tabConfig.BackColor = [System.Drawing.Color]::FromArgb(246, 247, 249)
$tabs.TabPages.Add($tabConfig) | Out-Null

$gbBase = New-Object System.Windows.Forms.GroupBox
$gbBase.Text = "扩展配置文件（可选，载入后保存会保留其它设置）"
$gbBase.Location = New-Object System.Drawing.Point(12, 12)
$gbBase.Size = New-Object System.Drawing.Size(740, 74)
$tabConfig.Controls.Add($gbBase)

$script:txtBase = New-Object System.Windows.Forms.TextBox
$script:txtBase.Location = New-Object System.Drawing.Point(14, 28)
$script:txtBase.Size = New-Object System.Drawing.Size(590, 24)
$script:txtBase.ReadOnly = $true
$script:txtBase.Text = "（未载入：将只生成服务器相关字段）"
$gbBase.Controls.Add($script:txtBase)

$btnLoadBase = New-Object System.Windows.Forms.Button
$btnLoadBase.Text = "载入…"
$btnLoadBase.Location = New-Object System.Drawing.Point(616, 26)
$btnLoadBase.Size = New-Object System.Drawing.Size(108, 28)
$gbBase.Controls.Add($btnLoadBase)

$gbServers = New-Object System.Windows.Forms.GroupBox
$gbServers.Text = "服务器地址（主站优先，备用按顺序降级）"
$gbServers.Location = New-Object System.Drawing.Point(12, 96)
$gbServers.Size = New-Object System.Drawing.Size(740, 336)
$tabConfig.Controls.Add($gbServers)

$script:lvServers = New-Object System.Windows.Forms.ListView
$script:lvServers.Location = New-Object System.Drawing.Point(14, 26)
$script:lvServers.Size = New-Object System.Drawing.Size(478, 292)
$script:lvServers.View = "Details"
$script:lvServers.FullRowSelect = $true
$script:lvServers.MultiSelect = $false
$script:lvServers.HideSelection = $false
$script:lvServers.HeaderStyle = "Nonclickable"
$script:lvServers.GridLines = $true
$null = $script:lvServers.Columns.Add("角色", 60)
$null = $script:lvServers.Columns.Add("地址", 390)
$gbServers.Controls.Add($script:lvServers)

$script:txtNewAddress = New-Object System.Windows.Forms.TextBox
$script:txtNewAddress.Location = New-Object System.Drawing.Point(508, 26)
$script:txtNewAddress.Size = New-Object System.Drawing.Size(216, 24)
$gbServers.Controls.Add($script:txtNewAddress)

$btnAdd = New-Object System.Windows.Forms.Button
$btnAdd.Text = "添加"
$btnAdd.Location = New-Object System.Drawing.Point(508, 58)
$btnAdd.Size = New-Object System.Drawing.Size(104, 30)
$btnAdd.FlatStyle = "Flat"
$gbServers.Controls.Add($btnAdd)

$btnDel = New-Object System.Windows.Forms.Button
$btnDel.Text = "删除"
$btnDel.Location = New-Object System.Drawing.Point(620, 58)
$btnDel.Size = New-Object System.Drawing.Size(104, 30)
$btnDel.FlatStyle = "Flat"
$gbServers.Controls.Add($btnDel)

$btnUp = New-Object System.Windows.Forms.Button
$btnUp.Text = "上移"
$btnUp.Location = New-Object System.Drawing.Point(508, 94)
$btnUp.Size = New-Object System.Drawing.Size(104, 30)
$btnUp.FlatStyle = "Flat"
$gbServers.Controls.Add($btnUp)

$btnDown = New-Object System.Windows.Forms.Button
$btnDown.Text = "下移"
$btnDown.Location = New-Object System.Drawing.Point(620, 94)
$btnDown.Size = New-Object System.Drawing.Size(104, 30)
$btnDown.FlatStyle = "Flat"
$gbServers.Controls.Add($btnDown)

$btnPrimary = New-Object System.Windows.Forms.Button
$btnPrimary.Text = "设为当前主站"
$btnPrimary.Location = New-Object System.Drawing.Point(508, 130)
$btnPrimary.Size = New-Object System.Drawing.Size(216, 30)
$btnPrimary.FlatStyle = "Flat"
$gbServers.Controls.Add($btnPrimary)

$lblCfgHint = New-Object System.Windows.Forms.Label
$lblCfgHint.Text = "保存后，在扩展「其他 → 备份/恢复」里导入生成的 JSON。"
$lblCfgHint.ForeColor = [System.Drawing.Color]::FromArgb(110, 118, 128)
$lblCfgHint.Location = New-Object System.Drawing.Point(508, 172)
$lblCfgHint.Size = New-Object System.Drawing.Size(216, 72)
$gbServers.Controls.Add($lblCfgHint)

$btnSaveCfg = New-Object System.Windows.Forms.Button
$btnSaveCfg.Text = "保存为可导入配置…"
$btnSaveCfg.Location = New-Object System.Drawing.Point(12, 444)
$btnSaveCfg.Size = New-Object System.Drawing.Size(220, 36)
$btnSaveCfg.BackColor = [System.Drawing.Color]::FromArgb(36, 110, 200)
$btnSaveCfg.ForeColor = [System.Drawing.Color]::White
$btnSaveCfg.FlatStyle = "Flat"
$tabConfig.Controls.Add($btnSaveCfg)

$btnResetCfg = New-Object System.Windows.Forms.Button
$btnResetCfg.Text = "恢复默认地址"
$btnResetCfg.Location = New-Object System.Drawing.Point(240, 444)
$btnResetCfg.Size = New-Object System.Drawing.Size(180, 36)
$btnResetCfg.FlatStyle = "Flat"
$tabConfig.Controls.Add($btnResetCfg)

$script:lblCfgStatus = New-Object System.Windows.Forms.Label
$script:lblCfgStatus.Text = ""
$script:lblCfgStatus.Location = New-Object System.Drawing.Point(12, 488)
$script:lblCfgStatus.Size = New-Object System.Drawing.Size(736, 24)
$tabConfig.Controls.Add($script:lblCfgStatus)

$statusStrip = New-Object System.Windows.Forms.StatusStrip
$statusLabel = New-Object System.Windows.Forms.ToolStripStatusLabel
$statusLabel.Text = "就绪"
$statusStrip.Items.Add($statusLabel) | Out-Null
$form.Controls.Add($statusStrip)
$script:statusLabel = $statusLabel

# ---------------------------------------------------------------------------
# 逻辑
# ---------------------------------------------------------------------------
function Update-ServerList {
    $script:lvServers.BeginUpdate()
    try {
        $script:lvServers.Items.Clear()
        $item = New-Object System.Windows.Forms.ListViewItem("主站")
        $null = $item.SubItems.Add($script:Primary)
        $item.Tag = "primary"
        $null = $script:lvServers.Items.Add($item)
        foreach ($addr in $script:Extras) {
            $it = New-Object System.Windows.Forms.ListViewItem("备用")
            $null = $it.SubItems.Add($addr)
            $it.Tag = "extra"
            $null = $script:lvServers.Items.Add($it)
        }
    } finally {
        $script:lvServers.EndUpdate()
    }
}

function Set-CfgStatus([string]$text, [bool]$isError) {
    $script:lblCfgStatus.Text = $text
    if ($isError) {
        $script:lblCfgStatus.ForeColor = [System.Drawing.Color]::FromArgb(180, 40, 40)
    } else {
        $script:lblCfgStatus.ForeColor = [System.Drawing.Color]::FromArgb(24, 128, 88)
    }
}

function Update-StatusUi {
    if (-not $script:ServerDir) {
        $script:lblProc.Text = "进程：未找到服务端目录"
        $script:lblApi.Text = "接口：—"
        return
    }
    $port = Get-ServerPort
    $pidFromFile = Get-PidFromFile
    $status = Get-ApiStatus $port

    if ($status) {
        if ($pidFromFile) {
            $script:lblProc.Text = "进程：运行中（PID $pidFromFile，端口 $port）"
        } else {
            $script:lblProc.Text = "进程：运行中（端口 $port）"
        }
        $script:lblProc.ForeColor = [System.Drawing.Color]::FromArgb(24, 128, 88)
        $script:lblApi.Text = "接口：正常 /api/status 200，数据库 $($status.db) ms"
        $script:lblApi.ForeColor = [System.Drawing.Color]::FromArgb(24, 128, 88)
        $uptime = [double]$status.uptime
        $script:lblUptime.Text = ("运行时长：{0:N0} 分钟" -f ($uptime / 60))
        return
    }

    if ($pidFromFile -and (Test-ProcessAlive $pidFromFile)) {
        $script:lblProc.Text = "进程：启动中（PID $pidFromFile，端口 $port）"
        $script:lblProc.ForeColor = [System.Drawing.Color]::FromArgb(180, 120, 20)
    } else {
        $script:lblProc.Text = "进程：已停止（端口 $port）"
        $script:lblProc.ForeColor = [System.Drawing.Color]::FromArgb(150, 120, 20)
    }
    $script:lblApi.Text = "接口：无响应"
    $script:lblApi.ForeColor = [System.Drawing.Color]::FromArgb(150, 120, 20)
    $script:lblUptime.Text = "运行时长：—"
}

# ---- 事件：服务器页 ----
$btnBrowse.Add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = "选择 SponsorBlockServer-local 文件夹"
    if ($script:ServerDir) { $dlg.SelectedPath = $script:ServerDir }
    if ($dlg.ShowDialog() -eq "OK") {
        $dir = $dlg.SelectedPath
        if (-not (Test-ServerDir $dir)) {
            [System.Windows.Forms.MessageBox]::Show("这个目录里找不到 start.ps1 或 app\config.json，请选择部署出来的服务端文件夹。", "目录无效", "OK", "Warning") | Out-Null
            return
        }
        $script:ServerDir = $dir
        $script:txtServerDir.Text = $dir
        Save-Settings
        Update-StatusUi
        $script:statusLabel.Text = "服务端目录已更新"
    }
})

$btnStart.Add_Click({
    if (-not $script:ServerDir) {
        [System.Windows.Forms.MessageBox]::Show("请先选择服务端目录。", "提示", "OK", "Warning") | Out-Null
        return
    }
    if ((Get-ServerPid) -or (Get-ApiStatus (Get-ServerPort))) {
        [System.Windows.Forms.MessageBox]::Show("服务已经在运行了。", "提示", "OK", "Information") | Out-Null
        return
    }
    $form.Cursor = "WaitCursor"
    $btnStart.Enabled = $false
    try {
        $out = Invoke-ServerScript "start.ps1"
        Write-ToolLog ("start: " + $out)
        $script:statusLabel.Text = ($out -split "`r?`n" | Select-Object -First 1)
    } catch {
        Write-ToolLog ("start error: " + $_.Exception.Message)
        [System.Windows.Forms.MessageBox]::Show(("启动失败：" + $_.Exception.Message), "错误", "OK", "Error") | Out-Null
    } finally {
        $btnStart.Enabled = $true
        $form.Cursor = "Default"
        Update-StatusUi
        $script:txtLog.Text = Get-LogTail 40
    }
})

$btnStop.Add_Click({
    if (-not $script:ServerDir) { return }
    $form.Cursor = "WaitCursor"
    try {
        $out = Invoke-ServerScript "stop.ps1"
        Write-ToolLog ("stop: " + $out)
        $script:statusLabel.Text = ($out -split "`r?`n" | Select-Object -First 1)
    } catch {
        Write-ToolLog ("stop error: " + $_.Exception.Message)
    } finally {
        $form.Cursor = "Default"
        Update-StatusUi
    }
})

$btnRefresh.Add_Click({
    Update-StatusUi
    if ($script:ServerDir) { $script:txtLog.Text = Get-LogTail 40 }
    $script:statusLabel.Text = "已刷新"
})

$btnOpenApi.Add_Click({
    if (-not $script:ServerDir) { return }
    $port = Get-ServerPort
    Start-Process ("http://127.0.0.1:{0}/api/status" -f $port)
})

$btnOpenLog.Add_Click({
    if (-not $script:ServerDir) { return }
    $log = Join-Path $script:ServerDir "logs\server.log"
    if (Test-Path -LiteralPath $log) { Start-Process notepad.exe $log } else { [System.Windows.Forms.MessageBox]::Show("还没有日志文件。", "提示", "OK", "Information") | Out-Null }
})

$btnOpenData.Add_Click({
    if (-not $script:ServerDir) { return }
    $data = Join-Path $script:ServerDir "data"
    if (Test-Path -LiteralPath $data) { Start-Process explorer.exe $data } else { [System.Windows.Forms.MessageBox]::Show("还没有 data 目录。", "提示", "OK", "Information") | Out-Null }
})

# ---- 事件：配置页 ----
$btnLoadBase.Add_Click({
    $dlg = New-Object System.Windows.Forms.OpenFileDialog
    $dlg.Title = "选择扩展导出的 Config JSON"
    $dlg.Filter = "JSON 文件 (*.json)|*.json|所有文件 (*.*)|*.*"
    $dlg.InitialDirectory = [Environment]::GetFolderPath("UserProfile") + "\Downloads"
    if ($script:BaseConfigPath) { $dlg.InitialDirectory = Split-Path -Parent $script:BaseConfigPath }
    if ($dlg.ShowDialog() -ne "OK") { return }
    try {
        $json = Get-Content -LiteralPath $dlg.FileName -Raw -Encoding UTF8 | ConvertFrom-Json
        $primary = ""
        $extras = New-Object System.Collections.ArrayList
        if ($json.serverPreferences) {
            if ($json.serverPreferences.primary) { $primary = [string]$json.serverPreferences.primary }
            if ($json.serverPreferences.added) {
                foreach ($a in $json.serverPreferences.added) { $null = $extras.Add([string]$a) }
            }
        }
        if (-not $primary -and $json.serverAddress) { $primary = [string]$json.serverAddress }
        if ($json.mirrorServerAddresses) {
            foreach ($a in $json.mirrorServerAddresses) { $null = $extras.Add([string]$a) }
        }
        $primary = Normalize-Address $primary
        $clean = New-Object System.Collections.ArrayList
        foreach ($a in $extras) {
            $n = Normalize-Address $a
            if ($n -and $n -ne $primary -and -not $clean.Contains($n)) { $null = $clean.Add($n) }
        }
        $script:BaseConfig = ConvertTo-Hashtable $json
        $script:BaseConfigPath = $dlg.FileName
        if ($primary) { $script:Primary = $primary }
        $script:Extras = $clean
        $script:txtBase.Text = $dlg.FileName
        Save-Settings
        Update-ServerList
        Set-CfgStatus ("已载入 " + (Split-Path -Leaf $dlg.FileName) + "，共 " + (1 + $script:Extras.Count) + " 个地址") $false
    } catch {
        Set-CfgStatus ("载入失败：" + $_.Exception.Message) $true
    }
})

$btnAdd.Add_Click({
    $addr = Normalize-Address $script:txtNewAddress.Text
    if (-not (Test-Address $addr)) {
        Set-CfgStatus "地址必须以 http:// 或 https:// 开头" $true
        return
    }
    if ($addr -eq $script:Primary -or $script:Extras.Contains($addr)) {
        Set-CfgStatus "这个地址已经在列表里了" $true
        return
    }
    $null = $script:Extras.Add($addr)
    $script:txtNewAddress.Clear()
    Update-ServerList
    Set-CfgStatus ("已添加 " + $addr) $false
})

$btnDel.Add_Click({
    if ($script:lvServers.SelectedItems.Count -eq 0) { return }
    $sel = $script:lvServers.SelectedItems[0]
    if ($sel.Tag -eq "primary") {
        Set-CfgStatus "主站不能删除，可以先把别的地址设为主站" $true
        return
    }
    $addr = $sel.SubItems[1].Text
    $script:Extras.Remove($addr)
    Update-ServerList
    Set-CfgStatus ("已删除 " + $addr) $false
})

$btnUp.Add_Click({
    if ($script:lvServers.SelectedItems.Count -eq 0) { return }
    $sel = $script:lvServers.SelectedItems[0]
    if ($sel.Tag -ne "extra") { return }
    $addr = $sel.SubItems[1].Text
    $idx = $script:Extras.IndexOf($addr)
    if ($idx -gt 0) {
        $script:Extras.RemoveAt($idx)
        $script:Extras.Insert($idx - 1, $addr)
        Update-ServerList
        $script:lvServers.Items[$idx].Selected = $true
    }
})

$btnDown.Add_Click({
    if ($script:lvServers.SelectedItems.Count -eq 0) { return }
    $sel = $script:lvServers.SelectedItems[0]
    if ($sel.Tag -ne "extra") { return }
    $addr = $sel.SubItems[1].Text
    $idx = $script:Extras.IndexOf($addr)
    if ($idx -ge 0 -and $idx -lt $script:Extras.Count - 1) {
        $script:Extras.RemoveAt($idx)
        $script:Extras.Insert($idx + 1, $addr)
        Update-ServerList
        $script:lvServers.Items[$idx + 2].Selected = $true
    }
})

$btnPrimary.Add_Click({
    if ($script:lvServers.SelectedItems.Count -eq 0) { return }
    $sel = $script:lvServers.SelectedItems[0]
    if ($sel.Tag -eq "primary") { return }
    $addr = $sel.SubItems[1].Text
    $old = $script:Primary
    $script:Extras.Remove($addr)
    $script:Primary = $addr
    if ($old) { $script:Extras.Insert(0, $old) }
    Update-ServerList
    Set-CfgStatus ("主站已切换为 " + $addr) $false
})

$btnResetCfg.Add_Click({
    $script:Primary = "http://127.0.0.1:8080"
    $script:Extras = New-Object System.Collections.ArrayList
    Update-ServerList
    Set-CfgStatus "已恢复为默认：仅本地主站 127.0.0.1:8080" $false
})

$btnSaveCfg.Add_Click({
    if (-not $script:Primary) {
        Set-CfgStatus "还没有主站地址" $true
        return
    }
    $dlg = New-Object System.Windows.Forms.SaveFileDialog
    $dlg.Title = "保存扩展配置"
    $dlg.Filter = "JSON 文件 (*.json)|*.json"
    $dlg.FileName = "BilibiliSponsorBlockConfig_servers.json"
    $dlg.InitialDirectory = [Environment]::GetFolderPath("UserProfile") + "\Downloads"
    if ($dlg.ShowDialog() -ne "OK") { return }
    try {
        $cfg = $script:BaseConfig
        if ($null -eq $cfg) { $cfg = @{} }
        $mirrors = @()
        foreach ($a in $script:Extras) { $mirrors += $a }
        $cfg["serverAddress"] = $script:Primary
        $cfg["mirrorServerAddresses"] = $mirrors
        $cfg["serverPreferences"] = [ordered]@{
            migratedFrom = "0.16.0"
            primary = $script:Primary
            followOfficial = $false
            excludedIds = @()
            added = $mirrors
        }
        $json = $cfg | ConvertTo-Json -Depth 20
        [System.IO.File]::WriteAllText($dlg.FileName, $json, (New-Object System.Text.UTF8Encoding($false)))
        Write-ToolLog ("saved config: " + $dlg.FileName)
        Set-CfgStatus ("已保存到 " + $dlg.FileName + "，去扩展里导入即可") $false
        $script:statusLabel.Text = "配置已保存"
    } catch {
        Set-CfgStatus ("保存失败：" + $_.Exception.Message) $true
    }
})

function ConvertTo-Hashtable($obj) {
    if ($null -eq $obj) { return $null }
    if ($obj -is [System.Collections.IDictionary]) { return $obj }
    if ($obj -is [System.Management.Automation.PSCustomObject]) {
        $h = [ordered]@{}
        foreach ($p in $obj.PSObject.Properties) { $h[$p.Name] = $p.Value }
        return $h
    }
    return $obj
}

# ---------------------------------------------------------------------------
# 定时刷新 & 启动
# ---------------------------------------------------------------------------
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 4000
$timer.Add_Tick({ Update-StatusUi })
$timer.Start()

$form.Add_Shown({
    Update-StatusUi
    if ($script:ServerDir) { $script:txtLog.Text = Get-LogTail 40 }
})

$form.Add_FormClosed({
    $timer.Stop()
    $timer.Dispose()
})

Update-ServerList

if ($SelfTest) {
    $results = New-Object System.Collections.ArrayList
    $null = $results.Add("serverDir=" + $script:ServerDir)
    $null = $results.Add("primary=" + $script:Primary)
    $null = $results.Add("extras=" + ($script:Extras -join ","))
    $null = $results.Add("address test 1=" + (Test-Address "https://example.com"))
    $null = $results.Add("address test 2=" + (Test-Address "127.0.0.1:8080"))

    # 配置合并 / 往返测试，验证“载入基础配置 + 只改服务器字段”的逻辑
    $testCfg = [ordered]@{ someOtherSetting = 123; nested = [ordered]@{ a = 1 } }
    $mirrorList = @()
    foreach ($a in $script:Extras) { $mirrorList += $a }
    $testCfg["serverAddress"] = $script:Primary
    $testCfg["mirrorServerAddresses"] = $mirrorList
    $testCfg["serverPreferences"] = [ordered]@{
        migratedFrom = "0.16.0"; primary = $script:Primary; followOfficial = $false
        excludedIds = @(); added = $mirrorList
    }
    $tmp = Join-Path $env:TEMP "sbs-toolbox-selftest.json"
    [System.IO.File]::WriteAllText($tmp, ($testCfg | ConvertTo-Json -Depth 20), (New-Object System.Text.UTF8Encoding($false)))
    $back = Get-Content -LiteralPath $tmp -Raw -Encoding UTF8 | ConvertFrom-Json
    $null = $results.Add("roundtrip primary=" + $back.serverPreferences.primary)
    $null = $results.Add("roundtrip mirrors=" + ($back.serverPreferences.added -join ","))
    $null = $results.Add("roundtrip keeps other key=" + $back.someOtherSetting)
    Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue

    $results | ForEach-Object { Write-Output $_ }
    exit 0
}

if ($ScreenshotDir) {
    if (-not (Test-Path -LiteralPath $ScreenshotDir)) { New-Item -ItemType Directory -Path $ScreenshotDir -Force | Out-Null }
    $form.Show()
    [System.Windows.Forms.Application]::DoEvents()
    Start-Sleep -Milliseconds 600
    [System.Windows.Forms.Application]::DoEvents()
    $bmp1 = New-Object System.Drawing.Bitmap($form.Width, $form.Height)
    $form.DrawToBitmap($bmp1, (New-Object System.Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
    $bmp1.Save((Join-Path $ScreenshotDir "tab-server.png"), [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp1.Dispose()

    $tabs.SelectedIndex = 1
    [System.Windows.Forms.Application]::DoEvents()
    Start-Sleep -Milliseconds 400
    [System.Windows.Forms.Application]::DoEvents()
    $bmp2 = New-Object System.Drawing.Bitmap($form.Width, $form.Height)
    $form.DrawToBitmap($bmp2, (New-Object System.Drawing.Rectangle(0, 0, $form.Width, $form.Height)))
    $bmp2.Save((Join-Path $ScreenshotDir "tab-config.png"), [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp2.Dispose()

    $form.Close()
    exit 0
}

[System.Windows.Forms.Application]::Run($form)
