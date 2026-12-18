param(
    [switch]$FromBackup,
    [switch]$SkipTestRun
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$RootDir = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'common.ps1')

if (-not (Test-IsAdmin)) {
    Write-Host "需要管理员权限！请右键「2-一键安装恢复.bat」选择「以管理员身份运行」。" -ForegroundColor Red
    exit 1
}

$Paths      = Get-AutoNetPaths -RootDir $RootDir
$ScriptPath = Join-Path $PSScriptRoot 'auto-net.ps1'
$BackupXml  = Join-Path $Paths.BackupDir 'task-latest.xml'
$BackupCfg  = Join-Path $Paths.BackupDir 'config-latest.json'

if (-not (Test-Path -LiteralPath $ScriptPath)) { throw "找不到主调度脚本: $ScriptPath" }
if (-not (Test-Path -LiteralPath $Paths.BackupDir)) { New-Item -ItemType Directory -Path $Paths.BackupDir -Force | Out-Null }

$Config    = Read-AutoNetConfig -Paths $Paths
$TaskName  = if ($Config.taskName) { [string]$Config.taskName } else { 'XDU-AutoNet' }
$PsExe     = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$StartAt   = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ss')
$RepMin    = if ($Config.repeatIntervalMinutes) { [int]$Config.repeatIntervalMinutes } else { 5 }
$EvtDelay  = if ($Config.eventDelaySeconds) { [int]$Config.eventDelaySeconds } else { 4 }
$BootDelay = if ($Config.bootDelaySeconds) { [int]$Config.bootDelaySeconds } else { 12 }

function Build-SystemTaskXml {
    $xmlPsExe      = [System.Security.SecurityElement]::Escape($PsExe)
    $xmlScriptPath = [System.Security.SecurityElement]::Escape($ScriptPath)
    $xmlRootDir    = [System.Security.SecurityElement]::Escape($RootDir)
    return @"
<?xml version="1.0" encoding="UTF-16"?>
<Task version="1.3" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
  <RegistrationInfo>
    <Description>Unattended SYSTEM Xidian campus auto-net (Ethernet Portal / Wi-Fi Portal / PPPoE)</Description>
    <Author>NT AUTHORITY\SYSTEM</Author>
  </RegistrationInfo>
  <Triggers>
    <BootTrigger>
      <Enabled>true</Enabled>
      <Delay>PT${BootDelay}S</Delay>
    </BootTrigger>
    <EventTrigger>
      <Enabled>true</Enabled>
      <Delay>PT${EvtDelay}S</Delay>
      <Subscription>&lt;QueryList&gt;&lt;Query Id="0" Path="Microsoft-Windows-NetworkProfile/Operational"&gt;&lt;Select Path="Microsoft-Windows-NetworkProfile/Operational"&gt;*[System[EventID=10000]]&lt;/Select&gt;&lt;/Query&gt;&lt;/QueryList&gt;</Subscription>
    </EventTrigger>
    <TimeTrigger>
      <Repetition>
        <Interval>PT${RepMin}M</Interval>
        <StopAtDurationEnd>false</StopAtDurationEnd>
      </Repetition>
      <StartBoundary>$StartAt</StartBoundary>
      <Enabled>true</Enabled>
    </TimeTrigger>
  </Triggers>
  <Principals>
    <Principal id="Author">
      <UserId>S-1-5-18</UserId>
      <RunLevel>HighestAvailable</RunLevel>
    </Principal>
  </Principals>
  <Settings>
    <MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy>
    <DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries>
    <StopIfGoingOnBatteries>false</StopIfGoingOnBatteries>
    <AllowHardTerminate>true</AllowHardTerminate>
    <StartWhenAvailable>true</StartWhenAvailable>
    <RunOnlyIfNetworkAvailable>false</RunOnlyIfNetworkAvailable>
    <IdleSettings>
      <StopOnIdleEnd>false</StopOnIdleEnd>
      <RestartOnIdle>false</RestartOnIdle>
    </IdleSettings>
    <AllowStartOnDemand>true</AllowStartOnDemand>
    <Enabled>true</Enabled>
    <Hidden>false</Hidden>
    <RunOnlyIfIdle>false</RunOnlyIfIdle>
    <DisallowStartOnRemoteAppSession>false</DisallowStartOnRemoteAppSession>
    <UseUnifiedSchedulingEngine>true</UseUnifiedSchedulingEngine>
    <WakeToRun>false</WakeToRun>
    <ExecutionTimeLimit>PT5M</ExecutionTimeLimit>
    <Priority>7</Priority>
  </Settings>
  <Actions Context="Author">
    <Exec>
      <Command>$xmlPsExe</Command>
      <Arguments>-NoProfile -NonInteractive -WindowStyle Hidden -ExecutionPolicy Bypass -File "$xmlScriptPath"</Arguments>
      <WorkingDirectory>$xmlRootDir</WorkingDirectory>
    </Exec>
  </Actions>
</Task>
"@
}

if ($Config.mode -in @('auto', 'pppoe', 'hybrid')) {
    $entryName = if ($Config.pppoe -and $Config.pppoe.entryName) { [string]$Config.pppoe.entryName } else { 'XDU-PPPoE' }
    [void](Ensure-AllUsersPppoeEntry -EntryName $entryName)
}

$modeNote = ""
if ($FromBackup -and (Test-Path -LiteralPath $BackupXml)) {
    Write-Host "正在从备份恢复计划任务: $BackupXml" -ForegroundColor Yellow
    $xmlContent = [System.IO.File]::ReadAllText($BackupXml)
    Register-ScheduledTask -TaskName $TaskName -Xml $xmlContent -Force | Out-Null
    $modeNote = "从备份 XML 恢复"
} else {
    $xmlSystem = Build-SystemTaskXml
    Register-ScheduledTask -TaskName $TaskName -Xml $xmlSystem -Force | Out-Null
    $modeNote = "SYSTEM 无人值守模式（开机延迟 ${BootDelay}s + Event 10000 接网/连Wi-Fi触发 + 每 ${RepMin} 分钟兜底）"
}

$exported = Export-ScheduledTask -TaskName $TaskName
[System.IO.File]::WriteAllText($BackupXml, $exported, [System.Text.Encoding]::Unicode)
Copy-Item -LiteralPath $Paths.ConfigPath -Destination $BackupCfg -Force

Write-Host "计划任务注册成功: $TaskName (当前工作模式: $($Config.mode))" -ForegroundColor Green
Write-Host "触发模式: $modeNote"
Write-Host "已备份任务定义到: $BackupXml"

if (-not $SkipTestRun) {
    if (-not (Test-Path -LiteralPath $Paths.SecretPath)) {
        Write-Host "提示：尚未配置校园网账号，已跳过试跑。请先右键以管理员身份运行「1-配置向导.bat」，再运行「3-立即手动认证.bat」验证。" -ForegroundColor Yellow
    } else {
        Write-Host "正在以 SYSTEM 身份试跑一次..." -ForegroundColor Yellow
        Start-ScheduledTask -TaskName $TaskName
        for ($i = 0; $i -lt 15; $i++) {
            Start-Sleep -Seconds 1
            $t = Get-ScheduledTask -TaskName $TaskName
            if ($t.State -ne 'Running') { break }
        }
        $info = Get-ScheduledTaskInfo -TaskName $TaskName
        $task = Get-ScheduledTask -TaskName $TaskName
        Write-Host "试跑结果: State=$($task.State), LastRunTime=$($info.LastRunTime), LastTaskResult=$($info.LastTaskResult), NextRunTime=$($info.NextRunTime)"
    }
}
