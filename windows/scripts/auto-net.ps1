param(
    [switch]$Force,
    [switch]$Manual,
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
try { [Console]::OutputEncoding = [System.Text.Encoding]::UTF8 } catch { }

$RootDir = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'common.ps1')
$Paths = Get-AutoNetPaths -RootDir $RootDir

function Get-AutoNetDecision {
    param(
        [object]$Config,
        [hashtable]$Obs,
        [bool]$ForceMode = $false
    )
    $mode = if ($Config.mode) { ([string]$Config.mode).Trim().ToLowerInvariant() } else { 'auto' }
    if ($mode -notin @('auto', 'portal', 'pppoe', 'hybrid')) { $mode = 'auto' }

    $enablePortalEth  = if ($null -ne $Config.portal -and $null -ne $Config.portal.enableEthernet) { [bool]$Config.portal.enableEthernet } else { $true }
    $enablePortalWifi = if ($null -ne $Config.portal -and $null -ne $Config.portal.enableWifi) { [bool]$Config.portal.enableWifi } else { $true }
    $enablePppoe      = if ($null -ne $Config.pppoe -and $null -ne $Config.pppoe.enabled) { [bool]$Config.pppoe.enabled } else { $true }

    if ($mode -in @('auto', 'pppoe', 'hybrid') -and $Obs.PppoeConnected -and -not $ForceMode) {
        return @{ Action = 'SKIP'; Reason = 'ALREADY_CONNECTED_PPPOE'; Detail = "PPPoE '$($Obs.PppoeEntry)' 已连接" }
    }

    if ($mode -eq 'pppoe') {
        if (-not $Obs.EthUp) {
            return @{ Action = 'SKIP'; Reason = 'ETHERNET_DOWN'; Detail = "有线网卡 '$($Obs.EthName)' 未连接，跳过 PPPoE 拨号" }
        }
        return @{ Action = 'DIAL_PPPOE'; Reason = 'PPPOE_MODE'; Detail = "PPPoE 模式：通过 '$($Obs.EthName)' 拨号 '$($Obs.PppoeEntry)'" }
    }

    if ($mode -eq 'hybrid') {
        if ($Obs.EthUp) {
            return @{ Action = 'DIAL_PPPOE'; Reason = 'HYBRID_ETHERNET_PPPOE'; Detail = "Hybrid 模式：有线已连接，优先 PPPoE 拨号 '$($Obs.PppoeEntry)'" }
        }
        if ($Obs.WifiUp) {
            if (-not $Obs.WifiSsidMatched) {
                return @{ Action = 'SKIP'; Reason = 'WIFI_NON_CAMPUS'; Detail = "Wi-Fi '$($Obs.WifiSsid)' 不在校园网白名单内，跳过" }
            }
            if (-not $Obs.WifiCampusIp) {
                return @{ Action = 'SKIP'; Reason = 'WIFI_NO_LAN_IP'; Detail = "Wi-Fi '$($Obs.WifiSsid)' 尚未获取到 10.x IP，跳过" }
            }
            return @{ Action = 'PORTAL_WIFI'; Reason = 'HYBRID_WIFI_PORTAL'; Detail = "Hybrid 模式：Wi-Fi '$($Obs.WifiSsid)' 网页认证" }
        }
        return @{ Action = 'SKIP'; Reason = 'NO_CAMPUS_LINK'; Detail = "有线未接入且无校园网 Wi-Fi 连接" }
    }

    if ($mode -eq 'portal') {
        if ($enablePortalEth -and $Obs.EthUp -and $Obs.EthCampusIp) {
            return @{ Action = 'PORTAL_ETHERNET'; Reason = 'PORTAL_ETHERNET'; Detail = "Portal 模式：有线 '$($Obs.EthName)' ($($Obs.EthCampusIp))" }
        }
        if ($enablePortalWifi -and $Obs.WifiUp -and $Obs.WifiSsidMatched -and $Obs.WifiCampusIp) {
            return @{ Action = 'PORTAL_WIFI'; Reason = 'PORTAL_WIFI'; Detail = "Portal 模式：Wi-Fi '$($Obs.WifiSsid)' ($($Obs.WifiCampusIp))" }
        }
        if ($enablePortalEth -and $Obs.EthUp -and -not $Obs.EthCampusIp) {
            return @{ Action = 'SKIP'; Reason = 'ETHERNET_NO_LAN_IP'; Detail = "有线网卡 '$($Obs.EthName)' 尚未获取到 10.x IP（Portal 模式不拨 PPPoE）" }
        }
        if ($enablePortalWifi -and $Obs.WifiUp -and -not $Obs.WifiSsidMatched) {
            return @{ Action = 'SKIP'; Reason = 'WIFI_NON_CAMPUS'; Detail = "Wi-Fi '$($Obs.WifiSsid)' 不在校园网白名单内，跳过" }
        }
        if ($enablePortalWifi -and $Obs.WifiUp -and -not $Obs.WifiCampusIp) {
            return @{ Action = 'SKIP'; Reason = 'WIFI_NO_LAN_IP'; Detail = "Wi-Fi '$($Obs.WifiSsid)' 尚未获取到 10.x IP，跳过" }
        }
        return @{ Action = 'SKIP'; Reason = 'NO_CAMPUS_LINK'; Detail = "无可用的校园网有线或 Wi-Fi 连接" }
    }

    # auto mode
    if ($Obs.EthUp) {
        if ($enablePortalEth -and $Obs.EthCampusIp) {
            return @{ Action = 'PORTAL_ETHERNET'; Reason = 'AUTO_ETHERNET_PORTAL'; Detail = "有线 '$($Obs.EthName)' 已获取 $($Obs.EthCampusIp)，走网页认证" }
        }
        if ($enablePppoe) {
            return @{ Action = 'WAIT_OR_DIAL_PPPOE'; Reason = 'AUTO_ETHERNET_NO_DHCP'; Detail = "有线 '$($Obs.EthName)' 未获取到 10.x DHCP，准备探测/拨号 PPPoE" }
        }
        return @{ Action = 'SKIP'; Reason = 'ETHERNET_NO_LAN_IP'; Detail = "有线网卡 '$($Obs.EthName)' 尚未获取到 10.x IP" }
    }

    if ($enablePortalWifi -and $Obs.WifiUp) {
        if (-not $Obs.WifiSsidMatched) {
            return @{ Action = 'SKIP'; Reason = 'WIFI_NON_CAMPUS'; Detail = "Wi-Fi '$($Obs.WifiSsid)' 不在校园网白名单内，跳过" }
        }
        if (-not $Obs.WifiCampusIp) {
            return @{ Action = 'SKIP'; Reason = 'WIFI_NO_LAN_IP'; Detail = "Wi-Fi '$($Obs.WifiSsid)' 尚未获取到 10.x IP，跳过" }
        }
        return @{ Action = 'PORTAL_WIFI'; Reason = 'AUTO_WIFI_PORTAL'; Detail = "Wi-Fi '$($Obs.WifiSsid)' 已获取 $($Obs.WifiCampusIp)，走网页认证" }
    }

    return @{ Action = 'SKIP'; Reason = 'NO_CAMPUS_LINK'; Detail = "有线未接入且无校园网 Wi-Fi 连接" }
}

function Get-CurrentObservation {
    param([object]$Config)
    $ethCfgName = if ($Config.portal -and $Config.portal.ethernetInterface -and $Config.portal.ethernetInterface -ne 'auto') {
        [string]$Config.portal.ethernetInterface
    } elseif ($Config.pppoe -and $Config.pppoe.ethernetInterface) {
        [string]$Config.pppoe.ethernetInterface
    } else {
        'auto'
    }
    $eth = Resolve-EthernetAdapter -ConfiguredName $ethCfgName
    $ethName = if ($eth) { [string]$eth.Name } elseif ($ethCfgName -ne 'auto') { $ethCfgName } else { '有线以太网' }
    $ethUp = ($null -ne $eth -and $eth.Status -eq 'Up')
    $ethCampusIp = ''
    if ($ethUp) {
        $ethCampusIp = [string](Get-NetIPAddress -InterfaceIndex $eth.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.AddressState -notin @('Deprecated', 'Invalid') -and $_.IPAddress -match '^10\.' } |
            Select-Object -First 1 -ExpandProperty IPAddress)
    }

    $wifiCfgName = if ($Config.portal -and $Config.portal.wifiInterface) { [string]$Config.portal.wifiInterface } else { 'auto' }
    $wifi = Resolve-WifiConnection -ConfiguredName $wifiCfgName
    $allowedSsids = if ($Config.portal -and $Config.portal.wifiSsids) { @($Config.portal.wifiSsids | ForEach-Object { [string]$_ }) } else { @('stu-xdwlan', 'tea-xdwlan', 'xdwlan', 'stu-wlan') }
    $wifiUp = ($null -ne $wifi -and $wifi.IsUp)
    $wifiSsid = if ($wifi) { [string]$wifi.Ssid } else { '' }
    $wifiSsidMatched = if ($wifiUp) { Test-WifiSsidAllowed -Ssid $wifiSsid -AllowedSsids $allowedSsids } else { $false }
    $wifiCampusIp = if ($wifiUp) { [string]$wifi.CampusIp } else { '' }

    $pppoeEntry = if ($Config.pppoe -and $Config.pppoe.entryName) { [string]$Config.pppoe.entryName } else { 'XDU-PPPoE' }
    $pppoe = Get-ActivePppoeStatus -EntryName $pppoeEntry

    return @{
        EthAdapter      = $eth
        EthName         = $ethName
        EthUp           = $ethUp
        EthCampusIp     = $ethCampusIp
        WifiInfo        = $wifi
        WifiName        = if ($wifi) { $wifi.Name } else { 'WLAN' }
        WifiUp          = $wifiUp
        WifiSsid        = $wifiSsid
        WifiSsidMatched = $wifiSsidMatched
        WifiCampusIp    = $wifiCampusIp
        PppoeEntry      = $pppoeEntry
        PppoeConnected  = [bool]$pppoe.Connected
        PppoeIpv4       = [string]$pppoe.IPv4
        PppoeIpv6       = [string]$pppoe.IPv6
    }
}

$mutex = $null
$hasMutex = $false
$cred = $null
$echo = ($Manual -or $DryRun)

try {
    $Config = Read-AutoNetConfig -Paths $Paths
    foreach ($d in @($Paths.SecretDir, $Paths.StateDir, $Paths.LogsDir)) {
        if (-not (Test-Path -LiteralPath $d)) {
            New-Item -ItemType Directory -Path $d -Force | Out-Null
        }
    }
    $LogFile = Join-Path $Paths.LogsDir ("autonet-{0}.log" -f (Get-Date -Format 'yyyy-MM'))

    $mutex = New-Object System.Threading.Mutex($false, 'Local\XDU_AUTO_NET_LOCK')
    try {
        $hasMutex = $mutex.WaitOne(2000)
    } catch [System.Threading.AbandonedMutexException] {
        $hasMutex = $true
    }
    if (-not $hasMutex) {
        if ($echo) { Write-Host "已有自动认证实例正在运行，本次跳过。" }
        exit 0
    }

    $retDays = if ($Config.logRetentionDays) { [int]$Config.logRetentionDays } else { 60 }
    Cleanup-OldLogs -LogsDir $Paths.LogsDir -RetentionDays $retDays
    $state = Read-AutoNetState -StatePath $Paths.StatePath
    $prevResult = [string]$state['lastResult']
    $nowIso = (Get-Date).ToString('o')

    $obs = Get-CurrentObservation -Config $Config
    $decision = Get-AutoNetDecision -Config $Config -Obs $obs -ForceMode ([bool]$Force)

    if ($decision.Action -eq 'WAIT_OR_DIAL_PPPOE') {
        $dhcpWait = if ($Config.pppoe -and $null -ne $Config.pppoe.dhcpWaitSeconds) { [int]$Config.pppoe.dhcpWaitSeconds } else { 3 }
        if (-not $DryRun -and $dhcpWait -gt 0 -and $null -ne $obs.EthAdapter) {
            Start-Sleep -Seconds $dhcpWait
            $recheckIp = [string](Get-NetIPAddress -InterfaceIndex $obs.EthAdapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
                Where-Object { $_.AddressState -notin @('Deprecated', 'Invalid') -and $_.IPAddress -match '^10\.' } |
                Select-Object -First 1 -ExpandProperty IPAddress)
            if ($recheckIp) {
                $obs.EthCampusIp = $recheckIp
                $decision = @{ Action = 'PORTAL_ETHERNET'; Reason = 'AUTO_ETHERNET_PORTAL'; Detail = "等待 ${dhcpWait}s 后有线获取到 $recheckIp，走网页认证" }
            } else {
                $decision = @{ Action = 'DIAL_PPPOE'; Reason = 'AUTO_PPPOE_FALLBACK'; Detail = "等待 ${dhcpWait}s 后仍无 10.x DHCP，走 PPPoE 拨号 '$($obs.PppoeEntry)'" }
            }
        } else {
            $decision.Action = 'DIAL_PPPOE'
        }
    }

    if ($decision.Action -eq 'SKIP') {
        $state['lastCheckedAt'] = $nowIso
        $state['lastResult']    = $decision.Reason
        Save-AutoNetState -StatePath $Paths.StatePath -Data $state
        if ($echo -or ($prevResult -ne $decision.Reason)) {
            $lvl = if ($decision.Reason -eq 'ALREADY_CONNECTED_PPPOE') { 'INFO' } else { 'SKIP' }
            Write-AutoNetLog -LogFile $LogFile -Level $lvl -Message "$($decision.Reason): $($decision.Detail)" -Echo $echo
        }
        exit 0
    }

    # Execute Srun4K Web Portal path
    if ($decision.Action -in @('PORTAL_ETHERNET', 'PORTAL_WIFI')) {
        $portalUrl = if ($Config.portal -and $Config.portal.url) { ([string]$Config.portal.url).TrimEnd('/') } else { 'https://w.xidian.edu.cn' }
        $ifaceLabel = if ($decision.Action -eq 'PORTAL_WIFI') { "Wi-Fi '$($obs.WifiSsid)'" } else { "有线 '$($obs.EthName)'" }
        $clientIp   = if ($decision.Action -eq 'PORTAL_WIFI') { $obs.WifiCampusIp } else { $obs.EthCampusIp }

        $cb = "jQuery11240_" + [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
        $infoUri = "$portalUrl/cgi-bin/rad_user_info?callback=$cb&_=$([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds())"
        $infoRespRaw = Invoke-DirectHttp -Uri $infoUri -TimeoutSec 6
        $infoObj = Parse-Jsonp -Raw $infoRespRaw.Body
        $isOnline = ($null -ne $infoObj) -and ([string]$infoObj.error -eq 'ok') -and (-not [string]::IsNullOrEmpty([string]$infoObj.online_ip))

        if ($isOnline -and -not $Force) {
            $state['lastCheckedAt'] = $nowIso
            $state['lastResult']    = 'ALREADY_ONLINE'
            $state['onlineIp']      = [string]$infoObj.online_ip
            $state['channel']       = $decision.Action
            Save-AutoNetState -StatePath $Paths.StatePath -Data $state
            if ($echo -or ($prevResult -ne 'ALREADY_ONLINE')) {
                Write-AutoNetLog -LogFile $LogFile -Level 'INFO' -Message "ALREADY_ONLINE: $ifaceLabel 已认证在线 (online_ip=$($infoObj.online_ip))，无需重复登录。" -Echo $echo
            }
            exit 0
        }

        $cred = Get-CampusCredentials -SecretPath $Paths.SecretPath
        $domainSuffix = if ($Config.domain) { [string]$Config.domain } elseif ($cred.Domain) { [string]$cred.Domain } else { '' }
        $fullUser = $cred.User + $domainSuffix

        if ($DryRun) {
            Write-AutoNetLog -LogFile $LogFile -Level 'DRYRUN' -Message "Dry-Run: 目标=$($decision.Action) | $ifaceLabel IP=$clientIp | Online=$isOnline | CredLoaded=True (userLen=$($fullUser.Length))" -Echo $true
            exit 0
        }

        Ensure-XduNative
        $acIds = Get-CandidateAcIds -PortalUrl $portalUrl -PortalConfig $Config.portal
        $maxRetries = if ($Config.maxRetries) { [int]$Config.maxRetries } else { 3 }
        $retryDelay = if ($Config.retryDelaySeconds) { [int]$Config.retryDelaySeconds } else { 5 }
        $postDelay  = if ($Config.postConnectDelaySeconds) { [int]$Config.postConnectDelaySeconds } else { 2 }

        $loginSuccess = $false
        $usedAcId = ''
        $lastErrText = ''
        $abortMsg = ''

        for ($attempt = 1; $attempt -le $maxRetries; $attempt++) {
            $roundErrors = @()
            $roundE2620 = $false
            $roundE2553 = $false

            foreach ($acId in $acIds) {
                try {
                    $ts = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
                    $cbChal = "jQuery11240_$ts"
                    $chalUri = "$portalUrl/cgi-bin/get_challenge?callback=$cbChal&username=$([uri]::EscapeDataString($fullUser))&ip=$([uri]::EscapeDataString($clientIp))&_=$ts"
                    $chalRaw = Invoke-DirectHttp -Uri $chalUri -TimeoutSec 6
                    $chalObj = Parse-Jsonp -Raw $chalRaw.Body
                    $token = [string]$chalObj.challenge
                    if (-not $token) {
                        $roundErrors += "ac_id=$acId get_challenge 未返回 challenge (error=$($chalObj.error))"
                        continue
                    }

                    $authParams = [XduSrunCrypto]::BuildAuthParams($fullUser, $cred.Pass, $clientIp, $acId, $token)
                    $ts2 = [DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds()
                    $cbLogin = "jQuery11240_$ts2"
                    $pwParam = "{MD5}" + $authParams['hmd5']
                    $loginUri = "$portalUrl/cgi-bin/srun_portal?callback=$cbLogin" +
                        "&action=login" +
                        "&username=$([uri]::EscapeDataString($fullUser))" +
                        "&password=$([uri]::EscapeDataString($pwParam))" +
                        "&os=Windows+10&name=Windows&double_stack=0" +
                        "&chksum=$([uri]::EscapeDataString($authParams['chksum']))" +
                        "&info=$([uri]::EscapeDataString($authParams['info']))" +
                        "&ac_id=$([uri]::EscapeDataString($acId))" +
                        "&ip=$([uri]::EscapeDataString($clientIp))" +
                        "&n=200&type=1&_=$ts2"

                    $loginRaw = Invoke-DirectHttp -Uri $loginUri -TimeoutSec 8
                    $loginObj = Parse-Jsonp -Raw $loginRaw.Body

                    if (([string]$loginObj.res -eq 'ok') -or ([string]$loginObj.error -eq 'ok') -or ([string]$loginObj.ecode -eq '0')) {
                        $loginSuccess = $true
                        $usedAcId = $acId
                        break
                    } else {
                        $ec = [string]$loginObj.ecode
                        $em = [string]$loginObj.error_msg
                        if ($ec -eq 'E2620' -or $em -match 'E2620|online_num') { $roundE2620 = $true }
                        if ($ec -eq 'E2553') { $roundE2553 = $true }
                        $roundErrors += "ac_id=$acId 认证拒绝: res=$($loginObj.res) error=$($loginObj.error) ecode=$ec msg=$em"
                    }
                } catch {
                    $roundErrors += "ac_id=$acId 请求异常: $($_.Exception.Message)"
                }
            }
            if ($loginSuccess) { break }
            $lastErrText = ($roundErrors -join ' | ')
            Write-AutoNetLog -LogFile $LogFile -Level 'WARN' -Message "认证第 $attempt/$maxRetries 轮未成功: $lastErrText" -Echo $echo
            if ($roundE2620) {
                $abortMsg = "账号在线设备数已达上限 (E2620)，请前往 https://zfw.xidian.edu.cn 自助下线闲置设备后重试。($lastErrText)"
                break
            }
            if ($roundE2553) {
                $abortMsg = "校园网密码校验失败 (E2553)，请右键管理员运行 1-配置向导.bat 重新输入正确密码。($lastErrText)"
                break
            }
            if ($attempt -lt $maxRetries) {
                Start-Sleep -Seconds $retryDelay
            }
        }

        $cred = $null
        if (-not $loginSuccess) {
            if ($abortMsg) { throw $abortMsg }
            throw "校园网 Srun4K 自动认证连续 $maxRetries 轮失败: $lastErrText"
        }

        Start-Sleep -Seconds $postDelay
        $state['lastCheckedAt'] = $nowIso
        $state['lastAuthedAt']  = $nowIso
        $state['lastResult']    = 'AUTHENTICATED'
        $state['channel']       = $decision.Action
        $state['onlineIp']      = $clientIp
        $state['acId']          = $usedAcId
        Save-AutoNetState -StatePath $Paths.StatePath -Data $state
        Write-AutoNetLog -LogFile $LogFile -Level 'INFO' -Message "AUTHENTICATED: $ifaceLabel 校园网认证成功 (IP=$clientIp, ac_id=$usedAcId)。" -Echo $echo
        exit 0
    }

    # Execute PPPoE dial path
    if ($decision.Action -eq 'DIAL_PPPOE') {
        $cred = Get-CampusCredentials -SecretPath $Paths.SecretPath
        $domainSuffix = if ($Config.domain) { [string]$Config.domain } elseif ($cred.Domain) { [string]$cred.Domain } else { '' }
        $fullUser = $cred.User + $domainSuffix
        $pbkPath = Get-AllUsersPbkPath
        $pbkExists = (Test-Path -LiteralPath $pbkPath) -and ([System.IO.File]::ReadAllText($pbkPath, [System.Text.UTF8Encoding]::new($false)) -match "(?m)^\[$([regex]::Escape($obs.PppoeEntry))\]\s*$")

        if ($DryRun) {
            Write-AutoNetLog -LogFile $LogFile -Level 'DRYRUN' -Message "Dry-Run: 目标=DIAL_PPPOE | 网卡='$($obs.EthName)'(Up) | 条目='$($obs.PppoeEntry)'(存在=$pbkExists) | CredLoaded=True (userLen=$($fullUser.Length))" -Echo $true
            exit 0
        }

        $pbkPath = Ensure-AllUsersPppoeEntry -EntryName $obs.PppoeEntry
        Ensure-XduNative

        if ($obs.PppoeConnected -and $Force) {
            [XduRasNative]::HangUpByName($obs.PppoeEntry)
            Start-Sleep -Seconds 2
        }

        $maxRetries = if ($Config.maxRetries) { [int]$Config.maxRetries } else { 3 }
        $retryDelay = if ($Config.retryDelaySeconds) { [int]$Config.retryDelaySeconds } else { 5 }
        $postDelay  = if ($Config.postConnectDelaySeconds) { [int]$Config.postConnectDelaySeconds } else { 2 }

        $dialRc = [uint32]1
        for ($i = 1; $i -le $maxRetries; $i++) {
            $dialRc = [XduRasNative]::DialWithCreds($pbkPath, $obs.PppoeEntry, $fullUser, $cred.Pass, '')
            if ($dialRc -eq 0) { break }
            Write-AutoNetLog -LogFile $LogFile -Level 'WARN' -Message "PPPoE 拨号 '$($obs.PppoeEntry)' 第 $i/$maxRetries 次失败 (RAS 错误码: $dialRc)。" -Echo $echo
            if ($i -lt $maxRetries) {
                Start-Sleep -Seconds $retryDelay
            }
        }
        $cred = $null
        if ($dialRc -ne 0) {
            throw "PPPoE 拨号 '$($obs.PppoeEntry)' 连续 $maxRetries 次失败，最后 RAS 错误码: $dialRc"
        }

        Start-Sleep -Seconds $postDelay
        $pppoeNow = Get-ActivePppoeStatus -EntryName $obs.PppoeEntry
        $state['lastCheckedAt'] = $nowIso
        $state['lastAuthedAt']  = $nowIso
        $state['lastResult']    = 'DIALED'
        $state['channel']       = 'DIAL_PPPOE'
        $state['onlineIp']      = $pppoeNow.IPv4
        $state['lastIPv6']      = $pppoeNow.IPv6
        Save-AutoNetState -StatePath $Paths.StatePath -Data $state
        Write-AutoNetLog -LogFile $LogFile -Level 'INFO' -Message "DIALED: PPPoE '$($obs.PppoeEntry)' 拨号成功 (IPv4=$($pppoeNow.IPv4), IPv6=$($pppoeNow.IPv6))。" -Echo $echo
        exit 0
    }
} catch {
    $errMsg = $_.Exception.Message
    try {
        $st = Read-AutoNetState -StatePath $Paths.StatePath
        $st['lastCheckedAt'] = (Get-Date).ToString('o')
        $st['lastResult'] = "ERROR: $errMsg"
        Save-AutoNetState -StatePath $Paths.StatePath -Data $st
    } catch { }
    if ($LogFile) {
        Write-AutoNetLog -LogFile $LogFile -Level 'ERROR' -Message "自动认证异常: $errMsg" -Echo $true
    } else {
        Write-Host "[ERROR] $errMsg" -ForegroundColor Red
    }
    exit 1
} finally {
    $cred = $null
    if ($hasMutex -and $null -ne $mutex) {
        try { $mutex.ReleaseMutex() } catch { }
    }
    if ($null -ne $mutex) {
        $mutex.Dispose()
    }
}
