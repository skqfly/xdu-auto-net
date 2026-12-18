$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$RootDir = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'common.ps1')

if (-not (Test-IsAdmin)) {
    Write-Host "需要管理员权限才能写入加密凭据与配置公共 PPPoE 条目！请右键「1-配置向导.bat」选择「以管理员身份运行」。" -ForegroundColor Red
    exit 1
}

$Paths = Get-AutoNetPaths -RootDir $RootDir
$Config = Read-AutoNetConfig -Paths $Paths

Write-Host ""
Write-Host "================ 西电校园网自动认证配置向导 ================" -ForegroundColor Cyan
Write-Host "当前工作模式: $($Config.mode)"
Write-Host "  [1] auto   - 智能自动（默认推荐：有线拿到 10.x 走网页认证，无 10.x 走 PPPoE；无有线走校园 Wi-Fi）"
Write-Host "  [2] portal - 仅网页认证（实验室/教研室推荐：支持有线 + Wi-Fi，绝不拨 PPPoE）"
Write-Host "  [3] pppoe  - 仅宿舍有线 PPPoE 拨号"
Write-Host "  [4] hybrid - 有线固定走 PPPoE + 无线走校园 Wi-Fi 网页认证"
$modeChoice = (Read-Host "请选择工作模式 [1-4，直接回车保持 '$($Config.mode)']").Trim()
switch ($modeChoice) {
    '1' { $Config.mode = 'auto' }
    '2' { $Config.mode = 'portal' }
    '3' { $Config.mode = 'pppoe' }
    '4' { $Config.mode = 'hybrid' }
    ''  { }
    default { throw "无效选择: $modeChoice" }
}

if ($Config.mode -eq 'portal') {
    Write-Host ""
    Write-Host "Portal 模式接入开关（当前：有线=$($Config.portal.enableEthernet), Wi-Fi=$($Config.portal.enableWifi)）："
    Write-Host "  [1] 有线 + Wi-Fi 都启用（推荐）"
    Write-Host "  [2] 仅启用有线网页认证"
    Write-Host "  [3] 仅启用 Wi-Fi 网页认证"
    $sub = (Read-Host "请选择 [1-3，直接回车保持当前设置]").Trim()
    switch ($sub) {
        '1' { $Config.portal.enableEthernet = $true;  $Config.portal.enableWifi = $true }
        '2' { $Config.portal.enableEthernet = $true;  $Config.portal.enableWifi = $false }
        '3' { $Config.portal.enableEthernet = $false; $Config.portal.enableWifi = $true }
        ''  { }
        default { throw "无效选择: $sub" }
    }
}

if ($Config.mode -in @('auto', 'pppoe', 'hybrid')) {
    $Config.pppoe.enabled = $true
} else {
    $Config.pppoe.enabled = $false
}

Write-Host ""
Write-Host "=== 录入西电校园网账号与密码 (LocalMachine DPAPI 加密) ===" -ForegroundColor Cyan
$user = (Read-Host "请输入校园网学号/账号（如 24001234567）").Trim()
if (-not $user) { throw "账号不能为空。" }

$secPass = Read-Host "请输入校园网密码（输入内容隐藏，回车确认）" -AsSecureString
$bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secPass)
try {
    $pass = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
    $domain = (Read-Host "运营商域后缀（普通校园网直接回车留空；电信输入 @dx / 联通 @lt / 移动 @yd）").Trim()
    if ($domain -and (-not $domain.StartsWith('@'))) {
        $domain = '@' + $domain
    }
    $Config.domain = $domain
    Save-CampusCredentials -SecretPath $Paths.SecretPath -User $user -Pass $pass -Domain $domain
    $pass = $null
} finally {
    if ($bstr -ne [IntPtr]::Zero) {
        [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
}

Save-AutoNetConfig -Paths $Paths -Config $Config
Write-Host "已保存配置到: $($Paths.ConfigPath) (mode=$($Config.mode))" -ForegroundColor Green
Write-Host "已加密保存凭据到: $($Paths.SecretPath)" -ForegroundColor Green

if ($Config.mode -in @('auto', 'pppoe', 'hybrid')) {
    $entryName = if ($Config.pppoe -and $Config.pppoe.entryName) { [string]$Config.pppoe.entryName } else { 'XDU-PPPoE' }
    $pbk = Ensure-AllUsersPppoeEntry -EntryName $entryName
    Write-Host "已就绪公共 PPPoE 拨号条目 [$entryName] ($pbk)" -ForegroundColor Green
}

Write-Host ""
Write-Host "下一步：请右键以管理员身份运行「2-一键安装恢复.bat」注册开机自动认证计划任务。" -ForegroundColor Cyan
