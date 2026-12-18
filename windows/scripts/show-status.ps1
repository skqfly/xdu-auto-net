$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$RootDir = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'common.ps1')
$Paths  = Get-AutoNetPaths -RootDir $RootDir
$Config = Read-AutoNetConfig -Paths $Paths
$TaskName = if ($Config.taskName) { [string]$Config.taskName } else { 'XDU-AutoNet' }

Write-Host ""
Write-Host "================ xdu-auto-net 状态总览 (Windows) ================" -ForegroundColor Cyan
Write-Host "工作目录   : $RootDir"
Write-Host "工作模式   : $($Config.mode) | 网关: $($Config.portal.url)"

Write-Host ""
Write-Host "--- [1] Windows 计划任务 ---" -ForegroundColor Yellow
$task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
if ($task) {
    $info = Get-ScheduledTaskInfo -TaskName $TaskName
    Write-Host "任务名称   : $TaskName (Principal=$($task.Principal.UserId))"
    Write-Host "当前状态   : $($task.State)"
    Write-Host "上次运行   : $($info.LastRunTime) (LastTaskResult: $($info.LastTaskResult))"
    Write-Host "下次运行   : $($info.NextRunTime)"
    Write-Host "触发器列表 :"
    foreach ($t in $task.Triggers) {
        $typeName = $t.CimClass.CimClassName
        $rep = if ($t.Repetition -and $t.Repetition.Interval) { " 重复=$($t.Repetition.Interval)" } else { "" }
        Write-Host "  - $typeName (Enabled=$($t.Enabled)$rep)"
    }
} else {
    if (-not (Test-IsAdmin)) {
        Write-Host "当前为非管理员权限，Windows UAC 默认隐藏 SYSTEM 账户计划任务（任务实际运行不受影响）；请右键「以管理员身份运行」4-查看状态与日志.bat 查看完整任务状态。" -ForegroundColor Yellow
    } else {
        Write-Host "任务未注册（请右键管理员运行 2-一键安装恢复.bat）。" -ForegroundColor Red
    }
}

Write-Host ""
Write-Host "--- [2] 凭据与网络接口状态 ---" -ForegroundColor Yellow
Write-Host ("加密凭据   : {0} (存在={1})" -f $Paths.SecretPath, (Test-Path -LiteralPath $Paths.SecretPath))

$ethCfgName = if ($Config.portal -and $Config.portal.ethernetInterface) { [string]$Config.portal.ethernetInterface } else { 'auto' }
$eth = Resolve-EthernetAdapter -ConfiguredName $ethCfgName
if ($eth) {
    $ethIp = (Get-NetIPAddress -InterfaceIndex $eth.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty IPAddress)
    Write-Host ("有线网卡   : {0} | Status={1} | Speed={2} | IPv4={3}" -f $eth.Name, $eth.Status, $eth.LinkSpeed, $(if ($ethIp) { $ethIp } else { '(无)' }))
} else {
    Write-Host "有线网卡   : 未检测到可用有线网卡（配置=$ethCfgName）"
}

$wifiCfgName = if ($Config.portal -and $Config.portal.wifiInterface) { [string]$Config.portal.wifiInterface } else { 'auto' }
$wifi = Resolve-WifiConnection -ConfiguredName $wifiCfgName
if ($wifi) {
    $allowed = if ($Config.portal -and $Config.portal.wifiSsids) { @($Config.portal.wifiSsids | ForEach-Object { [string]$_ }) } else { @('stu-xdwlan', 'tea-xdwlan', 'xdwlan', 'stu-wlan') }
    $matched = if ($wifi.Ssid) { Test-WifiSsidAllowed -Ssid $wifi.Ssid -AllowedSsids $allowed } else { $false }
    $ssidText = if ($wifi.Ssid) { "$($wifi.Ssid) (校园网白名单=$matched)" } else { '(未连接)' }
    $wIp = if ($wifi.CampusIp) { $wifi.CampusIp } elseif ($wifi.AnyIp) { $wifi.AnyIp } else { '(无)' }
    Write-Host ("无线网卡   : {0} | Status={1} | SSID={2} | IPv4={3}" -f $wifi.Name, $wifi.Status, $ssidText, $wIp)
} else {
    Write-Host "无线网卡   : 未检测到可用无线网卡"
}

$pppoeEntry = if ($Config.pppoe -and $Config.pppoe.entryName) { [string]$Config.pppoe.entryName } else { 'XDU-PPPoE' }
$pppoe = Get-ActivePppoeStatus -EntryName $pppoeEntry
$pbkPath = Get-AllUsersPbkPath
$pbkReady = (Test-Path -LiteralPath $pbkPath) -and ([System.IO.File]::ReadAllText($pbkPath, [System.Text.UTF8Encoding]::new($false)) -match "(?m)^\[$([regex]::Escape($pppoeEntry))\]\s*$")
Write-Host ("PPPoE 拨号 : 条目='$pppoeEntry' (已建=$pbkReady) | 已连接=$($pppoe.Connected) | IPv4=$($pppoe.IPv4) | IPv6=$($pppoe.IPv6)")

Write-Host ""
Write-Host "--- [3] 检查模式探测 (Dry-Run) ---" -ForegroundColor Yellow
& (Join-Path $PSScriptRoot 'auto-net.ps1') -DryRun

Write-Host ""
Write-Host "--- [4] 本地状态缓存 (state\last-state.json) ---" -ForegroundColor Yellow
if (Test-Path -LiteralPath $Paths.StatePath) {
    [System.IO.File]::ReadAllText($Paths.StatePath, [System.Text.UTF8Encoding]::new($false)).Trim()
} else {
    Write-Host "尚无状态缓存文件。"
}

Write-Host ""
Write-Host "--- [5] 最近日志（末尾 25 行） ---" -ForegroundColor Yellow
$latestLog = Get-ChildItem -LiteralPath $Paths.LogsDir -Filter 'autonet-*.log' -File -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending |
    Select-Object -First 1
if ($latestLog) {
    Write-Host "日志文件: $($latestLog.FullName)"
    Get-Content -LiteralPath $latestLog.FullName -Tail 25 -Encoding UTF8
} else {
    Write-Host "暂无日志文件。"
}
Write-Host "================================================================" -ForegroundColor Cyan
