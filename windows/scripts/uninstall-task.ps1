param(
    [ValidateSet('Interactive', 'TaskOnly', 'ClearCreds', 'PurgeAll')]
    [string]$Mode = 'Interactive',
    [switch]$NoPrompt
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$RootDir = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'common.ps1')

if (-not (Test-IsAdmin)) {
    Write-Host "需要管理员权限才能卸载 SYSTEM 计划任务！请右键「5-一键卸载删除.bat」选择「以管理员身份运行」。" -ForegroundColor Red
    exit 1
}

$Paths = Get-AutoNetPaths -RootDir $RootDir
$TaskName = 'XDU-AutoNet'
$EntryName = 'XDU-PPPoE'
if (Test-Path -LiteralPath $Paths.ConfigPath) {
    try {
        $cfg = [System.IO.File]::ReadAllText($Paths.ConfigPath, [System.Text.UTF8Encoding]::new($false)) | ConvertFrom-Json
        if ($cfg.taskName) { $TaskName = [string]$cfg.taskName }
        if ($cfg.pppoe -and $cfg.pppoe.entryName) { $EntryName = [string]$cfg.pppoe.entryName }
    } catch { }
}

function Remove-AutoNetTask {
    $task = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if (-not $task) {
        Write-Host "计划任务 $TaskName 当前不存在，无需卸载。" -ForegroundColor DarkGray
        return
    }
    if (-not (Test-Path -LiteralPath $Paths.BackupDir)) { New-Item -ItemType Directory -Path $Paths.BackupDir -Force | Out-Null }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $snapXml = Join-Path $Paths.BackupDir "task-before-uninstall-$stamp.xml"
    $latestXml = Join-Path $Paths.BackupDir 'task-latest.xml'
    $xml = Export-ScheduledTask -TaskName $TaskName
    [System.IO.File]::WriteAllText($snapXml, $xml, [System.Text.Encoding]::Unicode)
    [System.IO.File]::WriteAllText($latestXml, $xml, [System.Text.Encoding]::Unicode)
    Write-Host "已备份计划任务至: $snapXml"

    if ($task.State -eq 'Running') { Stop-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue }
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-Host "已卸载计划任务: $TaskName" -ForegroundColor Green
}

function Remove-PppoeEntryAndCreds {
    Ensure-XduNative
    try {
        [XduRasNative]::HangUpByName($EntryName)
        $pbk = Get-AllUsersPbkPath
        if (Test-Path -LiteralPath $pbk) {
            [void][XduRasNative]::RasDeleteEntryW($pbk, $EntryName)
            Write-Host "已清理公共 PPPoE 条目: $EntryName" -ForegroundColor Yellow
        }
    } catch { }

    foreach ($p in @($Paths.SecretPath, $Paths.StatePath)) {
        if (Test-Path -LiteralPath $p) {
            Remove-Item -LiteralPath $p -Force
            Write-Host "已删除: $p" -ForegroundColor Yellow
        }
    }
    if (Test-Path -LiteralPath $Paths.LogsDir) {
        Get-ChildItem -LiteralPath $Paths.LogsDir -Filter 'autonet-*.log' -File -ErrorAction SilentlyContinue | ForEach-Object {
            Remove-Item -LiteralPath $_.FullName -Force
            Write-Host "已删除: $($_.FullName)" -ForegroundColor Yellow
        }
    }
}

$selected = $Mode
if ($selected -eq 'Interactive') {
    Write-Host ""
    Write-Host "=== 卸载 / 清理 $RootDir ===" -ForegroundColor Cyan
    Write-Host "  [1] 仅卸载计划任务（保留脚本、配置、加密凭据与日志，可随时运行 2-一键安装恢复.bat 恢复）"
    Write-Host "  [2] 卸载计划任务 + 清除加密凭据、日志、状态与 $EntryName 拨号条目（保留脚本与备份）"
    Write-Host "  [3] 彻底删除整个 $RootDir 目录、计划任务与 $EntryName 拨号条目（不可恢复）"
    Write-Host "  [0] 取消退出"
    Write-Host ""
    $choice = (Read-Host "请选择操作 [0-3]").Trim()
    switch ($choice) {
        '1' { $selected = 'TaskOnly' }
        '2' { $selected = 'ClearCreds' }
        '3' { $selected = 'PurgeAll' }
        default { Write-Host "已取消。"; exit 0 }
    }
}

switch ($selected) {
    'TaskOnly' {
        Remove-AutoNetTask
        Write-Host "后续如需恢复，请右键管理员运行: 2-一键安装恢复.bat" -ForegroundColor Cyan
    }
    'ClearCreds' {
        Remove-AutoNetTask
        Remove-PppoeEntryAndCreds
        Write-Host "后续如需恢复，请先运行 1-配置向导.bat，再右键管理员运行 2-一键安装恢复.bat。" -ForegroundColor Cyan
    }
    'PurgeAll' {
        if ($NoPrompt) { throw "为防止误删，PurgeAll 模式禁止使用 -NoPrompt，请交互输入 DELETE 确认。" }
        Write-Host ""
        Write-Host "警告：即将卸载计划任务、清理 $EntryName 条目并永久删除整个目录：$RootDir" -ForegroundColor Red
        $confirm = (Read-Host "如确认彻底删除，请输入大写 DELETE 后回车").Trim()
        if ($confirm -cne 'DELETE') { Write-Host "确认口令不匹配，已取消。"; exit 0 }
        Remove-AutoNetTask
        Remove-PppoeEntryAndCreds
        Write-Host "正在启动延迟清理进程删除 $RootDir ..." -ForegroundColor Yellow
        $cmdLine = "/c ping -n 3 127.0.0.1 >nul & rmdir /s /q `"$RootDir`""
        Start-Process -FilePath 'cmd.exe' -ArgumentList $cmdLine -WorkingDirectory (Split-Path -Parent $RootDir) -WindowStyle Hidden
        Write-Host "卸载指令已发出，目录将在约 2 秒后被移除。" -ForegroundColor Green
    }
}
