# Shared utilities for xdu-auto-net Windows scripts (PowerShell 5.1 compatible)

function Test-IsAdmin {
    return ([Security.Principal.WindowsPrincipal]::new(
        [Security.Principal.WindowsIdentity]::GetCurrent()
    )).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-AutoNetPaths {
    param([string]$RootDir)
    return @{
        RootDir           = $RootDir
        ConfigPath        = Join-Path $RootDir 'config.json'
        ExampleConfigPath = Join-Path $RootDir 'config.example.json'
        SecretDir         = Join-Path $RootDir 'secrets'
        SecretPath        = Join-Path $RootDir 'secrets\campus-cred.dpapi'
        StateDir          = Join-Path $RootDir 'state'
        StatePath         = Join-Path $RootDir 'state\last-state.json'
        LogsDir           = Join-Path $RootDir 'logs'
        BackupDir         = Join-Path $RootDir 'backup'
    }
}

function Initialize-ConfigIfMissing {
    param([hashtable]$Paths)
    if (-not (Test-Path -LiteralPath $Paths.ConfigPath)) {
        if (Test-Path -LiteralPath $Paths.ExampleConfigPath) {
            Copy-Item -LiteralPath $Paths.ExampleConfigPath -Destination $Paths.ConfigPath -Force
        } else {
            throw "找不到配置文件: $($Paths.ConfigPath)（也未找到 $($Paths.ExampleConfigPath)）"
        }
    }
}

function Read-AutoNetConfig {
    param([hashtable]$Paths)
    Initialize-ConfigIfMissing -Paths $Paths
    $raw = [System.IO.File]::ReadAllText($Paths.ConfigPath, [System.Text.UTF8Encoding]::new($false))
    return ($raw | ConvertFrom-Json)
}

function Save-AutoNetConfig {
    param(
        [hashtable]$Paths,
        [object]$Config
    )
    $json = $Config | ConvertTo-Json -Depth 10
    [System.IO.File]::WriteAllText($Paths.ConfigPath, $json + "`r`n", [System.Text.UTF8Encoding]::new($false))
}

function Read-AutoNetState {
    param([string]$StatePath)
    if (Test-Path -LiteralPath $StatePath) {
        try {
            $raw = [System.IO.File]::ReadAllText($StatePath, [System.Text.UTF8Encoding]::new($false))
            if ($raw.Trim()) {
                $obj = $raw | ConvertFrom-Json
                $h = @{}
                foreach ($p in $obj.PSObject.Properties) {
                    $h[$p.Name] = $p.Value
                }
                return $h
            }
        } catch { }
    }
    return @{}
}

function Save-AutoNetState {
    param(
        [string]$StatePath,
        [hashtable]$Data
    )
    $dir = Split-Path -Parent $StatePath
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $json = $Data | ConvertTo-Json -Depth 5
    [System.IO.File]::WriteAllText($StatePath, $json + "`r`n", [System.Text.UTF8Encoding]::new($false))
}

function Write-AutoNetLog {
    param(
        [string]$LogFile,
        [string]$Level,
        [string]$Message,
        [bool]$Echo = $false
    )
    $dir = Split-Path -Parent $LogFile
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    $line = "[{0}] [{1}] {2}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    [System.IO.File]::AppendAllText($LogFile, $line + "`r`n", [System.Text.UTF8Encoding]::new($false))
    if ($Echo) {
        Write-Host $line
    }
}

function Cleanup-OldLogs {
    param(
        [string]$LogsDir,
        [int]$RetentionDays = 60
    )
    $days = if ($RetentionDays -gt 0) { $RetentionDays } else { 60 }
    $cutoff = (Get-Date).AddDays(-$days)
    Get-ChildItem -LiteralPath $LogsDir -Filter 'autonet-*.log' -File -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -lt $cutoff } |
        ForEach-Object { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction SilentlyContinue }
}

function Ensure-XduNative {
    if (-not ('XduSrunCrypto' -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;

public class XduSrunCrypto {
    private const string StdAlpha  = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    private const string SrunAlpha = "LVoJPiCN2R8G90yg+hmFHuacZ1OWMnrsSTXkYpUq/3dlbfKwv6xztjI7DeBE45QA";

    private static uint[] StrToUIntArray(string s, bool includeLen) {
        int len = s.Length;
        int nWords = (len + 3) >> 2;
        uint[] v = new uint[includeLen ? nWords + 1 : Math.Max(nWords, 4)];
        for (int i = 0; i < len; i++) {
            v[i >> 2] |= ((uint)s[i] & 0xffu) << ((i & 3) << 3);
        }
        if (includeLen) {
            v[nWords] = (uint)len;
        }
        return v;
    }

    private static byte[] UIntArrayToBytes(uint[] v) {
        byte[] b = new byte[v.Length * 4];
        for (int i = 0; i < v.Length; i++) {
            b[i * 4 + 0] = (byte)(v[i] & 0xffu);
            b[i * 4 + 1] = (byte)((v[i] >> 8) & 0xffu);
            b[i * 4 + 2] = (byte)((v[i] >> 16) & 0xffu);
            b[i * 4 + 3] = (byte)((v[i] >> 24) & 0xffu);
        }
        return b;
    }

    public static byte[] XEncode(string msg, string key) {
        if (string.IsNullOrEmpty(msg)) return new byte[0];
        uint[] v = StrToUIntArray(msg, true);
        uint[] k = StrToUIntArray(key, false);
        int n = v.Length - 1;
        uint z = v[n];
        uint y = v[0];
        uint c = 0x9E3779B9u;
        uint d = 0u;
        int q = (int)Math.Floor(6.0 + 52.0 / (n + 1));
        while (0 < q--) {
            d = unchecked(d + c);
            uint e = (d >> 2) & 3u;
            for (int p = 0; p < n; p++) {
                y = v[p + 1];
                uint m = (z >> 5) ^ (y << 2);
                m = unchecked(m + (((y >> 3) ^ (z << 4)) ^ (d ^ y)));
                m = unchecked(m + (k[(p & 3) ^ (int)e] ^ z));
                z = v[p] = unchecked(v[p] + m);
            }
            y = v[0];
            uint m2 = (z >> 5) ^ (y << 2);
            m2 = unchecked(m2 + (((y >> 3) ^ (z << 4)) ^ (d ^ y)));
            m2 = unchecked(m2 + (k[(n & 3) ^ (int)e] ^ z));
            z = v[n] = unchecked(v[n] + m2);
        }
        return UIntArrayToBytes(v);
    }

    public static string CustomBase64(byte[] data) {
        string std = Convert.ToBase64String(data);
        var sb = new StringBuilder(std.Length);
        foreach (char ch in std) {
            if (ch == '=') {
                sb.Append('=');
            } else {
                int idx = StdAlpha.IndexOf(ch);
                sb.Append(idx >= 0 ? SrunAlpha[idx] : ch);
            }
        }
        return sb.ToString();
    }

    public static string HmacMd5Hex(string password, string token) {
        using (var hmac = new HMACMD5(Encoding.UTF8.GetBytes(token))) {
            byte[] hash = hmac.ComputeHash(Encoding.UTF8.GetBytes(password));
            var sb = new StringBuilder(hash.Length * 2);
            foreach (byte b in hash) sb.Append(b.ToString("x2"));
            return sb.ToString();
        }
    }

    public static string Sha1Hex(string text) {
        using (var sha = SHA1.Create()) {
            byte[] hash = sha.ComputeHash(Encoding.UTF8.GetBytes(text));
            var sb = new StringBuilder(hash.Length * 2);
            foreach (byte b in hash) sb.Append(b.ToString("x2"));
            return sb.ToString();
        }
    }

    private static string EscapeJson(string s) {
        var sb = new StringBuilder();
        foreach (char ch in s) {
            switch (ch) {
                case '\\': sb.Append("\\\\"); break;
                case '"':  sb.Append("\\\""); break;
                case '\b': sb.Append("\\b"); break;
                case '\f': sb.Append("\\f"); break;
                case '\n': sb.Append("\\n"); break;
                case '\r': sb.Append("\\r"); break;
                case '\t': sb.Append("\\t"); break;
                default:
                    if (ch < 32) sb.AppendFormat("\\u{0:x4}", (int)ch);
                    else sb.Append(ch);
                    break;
            }
        }
        return sb.ToString();
    }

    public static Dictionary<string, string> BuildAuthParams(string user, string pass, string ip, string acId, string token) {
        string json = "{\"username\":\"" + EscapeJson(user) + "\",\"password\":\"" + EscapeJson(pass) + "\",\"ip\":\"" + EscapeJson(ip) + "\",\"acid\":\"" + EscapeJson(acId) + "\",\"enc_ver\":\"srun_bx1\"}";
        string info = "{SRBX1}" + CustomBase64(XEncode(json, token));
        string hmd5 = HmacMd5Hex(pass, token);
        string chkStr = token + user + token + hmd5 + token + acId + token + ip + token + "200" + token + "1" + token + info;
        string chksum = Sha1Hex(chkStr);
        var dict = new Dictionary<string, string>();
        dict["info"]   = info;
        dict["hmd5"]   = hmd5;
        dict["chksum"] = chksum;
        return dict;
    }
}

public class XduWlanInfo {
    public Guid InterfaceGuid;
    public string Description;
    public bool IsConnected;
    public string Ssid;
}

public class XduWlanNative {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct WLAN_INTERFACE_INFO {
        public Guid InterfaceGuid;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)]
        public string strInterfaceDescription;
        public uint isState;
    }

    [DllImport("wlanapi.dll")]
    private static extern uint WlanOpenHandle(uint dwClientVersion, IntPtr pReserved, out uint pdwNegotiatedVersion, out IntPtr phClientHandle);

    [DllImport("wlanapi.dll")]
    private static extern uint WlanCloseHandle(IntPtr hClientHandle, IntPtr pReserved);

    [DllImport("wlanapi.dll")]
    private static extern uint WlanEnumInterfaces(IntPtr hClientHandle, IntPtr pReserved, out IntPtr ppInterfaceList);

    [DllImport("wlanapi.dll")]
    private static extern uint WlanQueryInterface(IntPtr hClientHandle, ref Guid pInterfaceGuid, uint OpCode, IntPtr pReserved, out uint pdwDataSize, out IntPtr ppData, out uint pWlanOpcodeValueType);

    [DllImport("wlanapi.dll")]
    private static extern void WlanFreeMemory(IntPtr pMemory);

    public static List<XduWlanInfo> GetInterfaces() {
        var result = new List<XduWlanInfo>();
        IntPtr clientHandle = IntPtr.Zero;
        IntPtr ifListPtr = IntPtr.Zero;
        try {
            uint negVer;
            if (WlanOpenHandle(2, IntPtr.Zero, out negVer, out clientHandle) != 0 || clientHandle == IntPtr.Zero) {
                return result;
            }
            if (WlanEnumInterfaces(clientHandle, IntPtr.Zero, out ifListPtr) != 0 || ifListPtr == IntPtr.Zero) {
                return result;
            }
            int count = Marshal.ReadInt32(ifListPtr, 0);
            int itemSize = Marshal.SizeOf(typeof(WLAN_INTERFACE_INFO));
            IntPtr itemPtr = new IntPtr(ifListPtr.ToInt64() + 8);
            for (int i = 0; i < count; i++) {
                var rawInfo = (WLAN_INTERFACE_INFO)Marshal.PtrToStructure(itemPtr, typeof(WLAN_INTERFACE_INFO));
                var entry = new XduWlanInfo {
                    InterfaceGuid = rawInfo.InterfaceGuid,
                    Description   = rawInfo.strInterfaceDescription ?? "",
                    IsConnected   = (rawInfo.isState == 1),
                    Ssid          = ""
                };
                if (entry.IsConnected) {
                    IntPtr dataPtr = IntPtr.Zero;
                    uint dataSize = 0;
                    uint opcodeType = 0;
                    try {
                        Guid g = entry.InterfaceGuid;
                        if (WlanQueryInterface(clientHandle, ref g, 7, IntPtr.Zero, out dataSize, out dataPtr, out opcodeType) == 0 && dataPtr != IntPtr.Zero && dataSize >= 556) {
                            int ssidLen = Marshal.ReadInt32(dataPtr, 520);
                            if (ssidLen > 0 && ssidLen <= 32) {
                                byte[] buf = new byte[ssidLen];
                                Marshal.Copy(new IntPtr(dataPtr.ToInt64() + 524), buf, 0, ssidLen);
                                entry.Ssid = Encoding.UTF8.GetString(buf).TrimEnd('\0');
                            }
                        }
                    } finally {
                        if (dataPtr != IntPtr.Zero) WlanFreeMemory(dataPtr);
                    }
                }
                result.Add(entry);
                itemPtr = new IntPtr(itemPtr.ToInt64() + itemSize);
            }
        } catch {
            // WLAN AutoConfig service may be stopped or unavailable
        } finally {
            if (ifListPtr != IntPtr.Zero) { try { WlanFreeMemory(ifListPtr); } catch { } }
            if (clientHandle != IntPtr.Zero) { try { WlanCloseHandle(clientHandle, IntPtr.Zero); } catch { } }
        }
        return result;
    }
}

public class XduRasNative {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct RASDEVINFOW {
        public uint dwSize;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 17)]
        public string szDeviceType;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 129)]
        public string szDeviceName;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct RASDIALPARAMSW {
        public uint dwSize;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 257)]
        public string szEntryName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 129)]
        public string szPhoneNumber;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 129)]
        public string szCallbackNumber;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 257)]
        public string szUserName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 257)]
        public string szPassword;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 16)]
        public string szDomain;
        public uint dwSubEntry;
        public IntPtr dwCallbackId;
        public uint dwIfIndex;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    public struct RASCONNW {
        public uint dwSize;
        public IntPtr hrasconn;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 257)]
        public string szEntryName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 17)]
        public string szDeviceType;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 129)]
        public string szDeviceName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 260)]
        public string szPhonebook;
        public uint dwSubEntry;
        public Guid guidEntry;
        public uint dwFlags;
        public long luid;
        public Guid guidCorrelationId;
    }

    [DllImport("rasapi32.dll", CharSet = CharSet.Unicode)]
    private static extern uint RasEnumDevicesW(IntPtr lpRasDevInfo, ref uint lpcb, out uint lpcDevices);

    [DllImport("rasapi32.dll", CharSet = CharSet.Unicode)]
    private static extern uint RasEnumConnectionsW(IntPtr lprasconn, ref uint lpcb, out uint lpcConnections);

    [DllImport("rasapi32.dll", CharSet = CharSet.Unicode)]
    public static extern uint RasDialW(IntPtr lpRasDialExtensions, string lpszPhonebook, ref RASDIALPARAMSW lpRasDialParams, uint dwNotifierType, IntPtr lpvNotifier, out IntPtr lphRasConn);

    [DllImport("rasapi32.dll", CharSet = CharSet.Unicode)]
    public static extern uint RasHangUpW(IntPtr hRasConn);

    [DllImport("rasapi32.dll", CharSet = CharSet.Unicode)]
    public static extern uint RasDeleteEntryW(string lpszPhonebook, string lpszEntry);

    public static string GetPppoeDeviceName() {
        uint itemSize = (uint)Marshal.SizeOf(typeof(RASDEVINFOW));
        uint count = 16;
        uint cb = itemSize * count;
        uint devs = 0;
        IntPtr buf = Marshal.AllocHGlobal((int)cb);
        try {
            Marshal.WriteInt32(buf, (int)itemSize);
            uint rc = RasEnumDevicesW(buf, ref cb, out devs);
            if (rc == 603 && cb > 0) {
                Marshal.FreeHGlobal(buf);
                buf = Marshal.AllocHGlobal((int)cb);
                Marshal.WriteInt32(buf, (int)itemSize);
                rc = RasEnumDevicesW(buf, ref cb, out devs);
            }
            if (rc == 0) {
                for (int i = 0; i < (int)devs; i++) {
                    IntPtr p = new IntPtr(buf.ToInt64() + i * itemSize);
                    var info = (RASDEVINFOW)Marshal.PtrToStructure(p, typeof(RASDEVINFOW));
                    if (string.Equals(info.szDeviceType, "pppoe", StringComparison.OrdinalIgnoreCase) && !string.IsNullOrEmpty(info.szDeviceName)) {
                        return info.szDeviceName;
                    }
                }
            }
        } catch {
        } finally {
            if (buf != IntPtr.Zero) Marshal.FreeHGlobal(buf);
        }
        return "WAN Miniport (PPPOE)";
    }

    public static List<string> GetActiveConnections() {
        var list = new List<string>();
        uint itemSize = (uint)Marshal.SizeOf(typeof(RASCONNW));
        uint cb = itemSize * 8;
        uint conns = 0;
        IntPtr buf = Marshal.AllocHGlobal((int)cb);
        try {
            Marshal.WriteInt32(buf, (int)itemSize);
            uint rc = RasEnumConnectionsW(buf, ref cb, out conns);
            if (rc == 603 && cb > 0) {
                Marshal.FreeHGlobal(buf);
                buf = Marshal.AllocHGlobal((int)cb);
                Marshal.WriteInt32(buf, (int)itemSize);
                rc = RasEnumConnectionsW(buf, ref cb, out conns);
            }
            if (rc == 0) {
                for (int i = 0; i < (int)conns; i++) {
                    IntPtr p = new IntPtr(buf.ToInt64() + i * itemSize);
                    var c = (RASCONNW)Marshal.PtrToStructure(p, typeof(RASCONNW));
                    if (!string.IsNullOrEmpty(c.szEntryName)) {
                        list.Add(c.szEntryName);
                    }
                }
            }
        } catch {
        } finally {
            if (buf != IntPtr.Zero) Marshal.FreeHGlobal(buf);
        }
        return list;
    }

    public static void HangUpByName(string entryName) {
        uint itemSize = (uint)Marshal.SizeOf(typeof(RASCONNW));
        uint cb = itemSize * 8;
        uint conns = 0;
        IntPtr buf = Marshal.AllocHGlobal((int)cb);
        try {
            Marshal.WriteInt32(buf, (int)itemSize);
            uint rc = RasEnumConnectionsW(buf, ref cb, out conns);
            if (rc == 603 && cb > 0) {
                Marshal.FreeHGlobal(buf);
                buf = Marshal.AllocHGlobal((int)cb);
                Marshal.WriteInt32(buf, (int)itemSize);
                rc = RasEnumConnectionsW(buf, ref cb, out conns);
            }
            if (rc == 0) {
                for (int i = 0; i < (int)conns; i++) {
                    IntPtr p = new IntPtr(buf.ToInt64() + i * itemSize);
                    var c = (RASCONNW)Marshal.PtrToStructure(p, typeof(RASCONNW));
                    if (string.Equals(c.szEntryName, entryName, StringComparison.OrdinalIgnoreCase) && c.hrasconn != IntPtr.Zero) {
                        RasHangUpW(c.hrasconn);
                    }
                }
            }
        } catch {
        } finally {
            if (buf != IntPtr.Zero) Marshal.FreeHGlobal(buf);
        }
    }

    public static uint DialWithCreds(string pbk, string entry, string user, string pass, string domain) {
        var dp = new RASDIALPARAMSW();
        dp.dwSize = (uint)Marshal.SizeOf(typeof(RASDIALPARAMSW));
        dp.szEntryName = entry;
        dp.szPhoneNumber = "";
        dp.szCallbackNumber = "";
        dp.szUserName = user;
        dp.szPassword = pass;
        dp.szDomain = domain ?? "";
        IntPtr hConn = IntPtr.Zero;
        uint rcDial = RasDialW(IntPtr.Zero, pbk, ref dp, 0, IntPtr.Zero, out hConn);
        if (rcDial != 0 && hConn != IntPtr.Zero) {
            RasHangUpW(hConn);
        }
        return rcDial;
    }
}
"@
    }
}

function Invoke-DirectHttp {
    param(
        [string]$Uri,
        [int]$TimeoutSec = 8,
        [bool]$AllowRedirect = $true
    )
    [Net.ServicePointManager]::SecurityProtocol = [System.Net.SecurityProtocolType]::Tls12
    $req = [System.Net.HttpWebRequest]::Create($Uri)
    $req.Method = 'GET'
    $req.Timeout = $TimeoutSec * 1000
    $req.ReadWriteTimeout = $TimeoutSec * 1000
    $req.Proxy = New-Object System.Net.WebProxy
    $req.AllowAutoRedirect = $AllowRedirect
    $req.UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36'

    $resp = $null
    try {
        $resp = [System.Net.HttpWebResponse]$req.GetResponse()
        $loc = $resp.Headers['Location']
        $stream = $resp.GetResponseStream()
        $sr = New-Object System.IO.StreamReader($stream, [System.Text.Encoding]::UTF8)
        $body = $sr.ReadToEnd()
        $sr.Close()
        return @{
            StatusCode = [int]$resp.StatusCode
            Location   = [string]$loc
            Body       = $body
        }
    } catch [System.Net.WebException] {
        if ($_.Exception.Response) {
            $errResp = [System.Net.HttpWebResponse]$_.Exception.Response
            $loc = $errResp.Headers['Location']
            $code = [int]$errResp.StatusCode
            $errResp.Close()
            return @{
                StatusCode = $code
                Location   = [string]$loc
                Body       = ''
            }
        }
        throw
    } finally {
        if ($null -ne $resp) { $resp.Close() }
    }
}

function Parse-Jsonp {
    param([string]$Raw)
    if (-not $Raw) { return $null }
    $trim = $Raw.Trim()
    $start = $trim.IndexOf('(')
    $end   = $trim.LastIndexOf(')')
    if ($start -ge 0 -and $end -gt $start) {
        $json = $trim.Substring($start + 1, $end - $start - 1)
        return ($json | ConvertFrom-Json)
    }
    return ($trim | ConvertFrom-Json)
}

function Get-CampusCredentials {
    param([string]$SecretPath)
    if (-not (Test-Path -LiteralPath $SecretPath)) {
        throw "未找到凭据文件: $SecretPath ，请右键以管理员身份运行 1-配置向导.bat。"
    }
    $raw = [System.IO.File]::ReadAllText($SecretPath, [System.Text.UTF8Encoding]::new($false)).Trim()
    if (-not $raw.StartsWith('DPAPI_LM:')) {
        throw "凭据格式不支持，请右键以管理员身份运行 1-配置向导.bat 重新保存。"
    }
    Add-Type -AssemblyName System.Security
    $cipher = [Convert]::FromBase64String($raw.Substring(9))
    $entropy = [System.Text.Encoding]::UTF8.GetBytes('XDU-AUTONET-V1')
    $plainBytes = [System.Security.Cryptography.ProtectedData]::Unprotect(
        $cipher,
        $entropy,
        [System.Security.Cryptography.DataProtectionScope]::LocalMachine
    )
    $json = [System.Text.Encoding]::UTF8.GetString($plainBytes)
    [Array]::Clear($plainBytes, 0, $plainBytes.Length)
    $obj = $json | ConvertFrom-Json
    $json = $null
    if (-not $obj.user -or -not $obj.pass) {
        throw "凭据文件内容为空或不完整。"
    }
    if ([string]$obj.pass -eq ('*' * 16)) {
        throw "凭据中保存的是星号占位符（****************），并非真实密码，请右键以管理员身份运行 1-配置向导.bat 重新输入真实密码。"
    }
    return @{
        User   = [string]$obj.user
        Pass   = [string]$obj.pass
        Domain = [string]$obj.domain
    }
}

function Save-CampusCredentials {
    param(
        [string]$SecretPath,
        [string]$User,
        [string]$Pass,
        [string]$Domain = ''
    )
    if (-not $User) { throw "账号不能为空。" }
    if (-not $Pass) { throw "密码不能为空。" }
    if ($Pass -eq ('*' * 16)) {
        throw "检测到 16 个星号占位符（****************），请输入真实的校园网密码。"
    }
    $dir = Split-Path -Parent $SecretPath
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    Add-Type -AssemblyName System.Security
    $json = (@{ user = $User; pass = $Pass; domain = $Domain } | ConvertTo-Json -Compress)
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($json)
    $json = $null
    $entropy = [System.Text.Encoding]::UTF8.GetBytes('XDU-AUTONET-V1')
    $cipher = [System.Security.Cryptography.ProtectedData]::Protect(
        $bytes,
        $entropy,
        [System.Security.Cryptography.DataProtectionScope]::LocalMachine
    )
    [Array]::Clear($bytes, 0, $bytes.Length)
    [System.IO.File]::WriteAllText($SecretPath, 'DPAPI_LM:' + [Convert]::ToBase64String($cipher) + "`r`n", [System.Text.UTF8Encoding]::new($false))
    $curUserAcl = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name + ':(R)'
    & icacls.exe $SecretPath /inheritance:r /grant:r '*S-1-5-18:(F)' '*S-1-5-32-544:(F)' $curUserAcl | Out-Null
}

function Resolve-EthernetAdapter {
    param([string]$ConfiguredName)
    if ($ConfiguredName -and ($ConfiguredName.Trim() -ne '') -and ($ConfiguredName.Trim().ToLowerInvariant() -ne 'auto')) {
        $exact = Get-NetAdapter -Name $ConfiguredName.Trim() -ErrorAction SilentlyContinue
        if ($exact) { return $exact }
    }

    $excludePattern = '(?i)WLAN|Wi-Fi|Wireless|802\.11|VMware|VMnet|Hyper-V|vEthernet|WSL|VirtualBox|Virtual|Loopback|Tailscale|ZeroTier|Clash|Mihomo|Meta|Wintun|WireGuard|OpenVPN|TAP|TUN|Bluetooth|WAN Miniport|PPP|RAS'
    $wired = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {
        ($_.Status -ne 'Disabled') -and
        ($_.Name -notmatch $excludePattern) -and
        ($_.InterfaceDescription -notmatch $excludePattern)
    })
    if ($wired.Count -eq 0) { return $null }

    $upWired = @($wired | Where-Object { $_.Status -eq 'Up' })
    foreach ($cand in $upWired) {
        $hasCampusIp = Get-NetIPAddress -InterfaceIndex $cand.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.AddressState -notin @('Deprecated', 'Invalid') -and $_.IPAddress -match '^10\.' } |
            Select-Object -First 1
        if ($hasCampusIp) { return $cand }
    }
    if ($upWired.Count -gt 0) { return $upWired[0] }
    return $wired[0]
}

function Test-WifiSsidAllowed {
    param(
        [string]$Ssid,
        [string[]]$AllowedSsids
    )
    if (-not $Ssid) { return $false }
    if (-not $AllowedSsids -or $AllowedSsids.Count -eq 0) { return $false }
    foreach ($pat in $AllowedSsids) {
        $p = [string]$pat
        if (-not $p) { continue }
        if ($p -eq '*') { return $true }
        if ($p.Equals($Ssid, [System.StringComparison]::OrdinalIgnoreCase)) { return $true }
    }
    return $false
}

function Resolve-WifiConnection {
    param([string]$ConfiguredName)
    Ensure-XduNative

    $wifiAdapters = @()
    $cfg = if ($ConfiguredName) { $ConfiguredName.Trim() } else { '' }
    if ($cfg -and ($cfg.ToLowerInvariant() -ne 'auto')) {
        $exact = Get-NetAdapter -Name $cfg -ErrorAction SilentlyContinue
        if ($exact) { $wifiAdapters = @($exact) }
    }
    if ($wifiAdapters.Count -eq 0) {
        $wifiAdapters = @(Get-NetAdapter -ErrorAction SilentlyContinue | Where-Object {
            ($_.Status -ne 'Disabled') -and (
                ($_.Name -match '(?i)WLAN|Wi-Fi') -or
                ($_.InterfaceDescription -match '(?i)Wi-Fi|Wireless|802\.11|WLAN')
            )
        })
    }
    if ($wifiAdapters.Count -eq 0) { return $null }

    $wlanIfs = [XduWlanNative]::GetInterfaces()
    $best = $null
    foreach ($adp in $wifiAdapters) {
        $adpGuid = [string]$adp.InterfaceGuid
        $matchedWlan = $wlanIfs | Where-Object { ([string]$_.InterfaceGuid).Equals($adpGuid, [System.StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1
        $ssid = if ($matchedWlan -and $matchedWlan.IsConnected) { [string]$matchedWlan.Ssid } else { '' }
        $isUp = ($adp.Status -eq 'Up')
        if (-not $ssid -and $isUp) {
            try {
                $netshOut = & netsh.exe wlan show interfaces 2>$null
                $inBlock = $false
                foreach ($line in $netshOut) {
                    if ($line -match '^\s*(?:Name|名称)\s*:\s*(.+)$') {
                        $inBlock = ($Matches[1].Trim() -eq $adp.Name)
                    } elseif ($inBlock -and $line -match '^\s*SSID\s*:\s*(.+)$') {
                        $ssid = $Matches[1].Trim()
                        break
                    }
                }
            } catch { }
        }
        $campusIp = (Get-NetIPAddress -InterfaceIndex $adp.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.AddressState -notin @('Deprecated', 'Invalid') -and $_.IPAddress -match '^10\.' } |
            Select-Object -First 1 -ExpandProperty IPAddress)
        $anyIp = (Get-NetIPAddress -InterfaceIndex $adp.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.AddressState -notin @('Deprecated', 'Invalid') -and $_.IPAddress -notmatch '^169\.254\.' } |
            Select-Object -First 1 -ExpandProperty IPAddress)

        $item = @{
            Name     = [string]$adp.Name
            Status   = [string]$adp.Status
            IsUp     = $isUp
            Ssid     = $ssid
            CampusIp = [string]$campusIp
            AnyIp    = [string]$anyIp
            Speed    = [string]$adp.LinkSpeed
        }
        if ($isUp -and $ssid) { return $item }
        if ($null -eq $best -or ($isUp -and -not $best.IsUp)) { $best = $item }
    }
    return $best
}

function Get-AllUsersPbkPath {
    return (Join-Path $env:ALLUSERSPROFILE 'Microsoft\Network\Connections\Pbk\rasphone.pbk')
}

function Ensure-AllUsersPppoeEntry {
    param([string]$EntryName = 'XDU-PPPoE')
    Ensure-XduNative
    $pbkPath = Get-AllUsersPbkPath
    $pbkDir = Split-Path -Parent $pbkPath
    if (-not (Test-Path -LiteralPath $pbkDir)) {
        New-Item -ItemType Directory -Path $pbkDir -Force | Out-Null
    }
    $existing = ''
    if (Test-Path -LiteralPath $pbkPath) {
        $existing = [System.IO.File]::ReadAllText($pbkPath, [System.Text.UTF8Encoding]::new($false))
        $escaped = [regex]::Escape($EntryName)
        if ($existing -match "(?m)^\[$escaped\]\s*$") {
            return $pbkPath
        }
    }
    $pppoeDev = [XduRasNative]::GetPppoeDeviceName()
    $block = @"
[$EntryName]
Encoding=1
Type=5
AutoLogon=0
UseRasCredentials=0
DialParamsUID=1001
BaseProtocol=1
VpnStrategy=0
ExcludedProtocols=0
LcpExtensions=1
DataEncryption=8
SwCompression=0
NegotiateMultilinkAlways=0
SkipNwcWarning=0
SkipDownDevDialog=0
SkipDoubleDialDialog=0
DialMode=0
OverridePref=15
RedialAttempts=3
RedialSeconds=60
IdleDisconnectSeconds=0
RedialOnLinkFailure=1
CallbackMode=0
AuthenticateServer=0
ShareMsFilePrint=1
BindMsNetClient=1
SharedPhoneNumbers=0
GlobalDeviceSettings=0
PreviewUserPw=1
PreviewDomain=1
PreviewPhoneNumber=0
ShowDialingProgress=0
ShowMonitorIconInTaskBar=0
CustomAuthKey=0
AuthRestrictions=632
IpPrioritizeRemote=1
IpInterfaceMetric=0
IpHeaderCompression=0
IpAddress=0.0.0.0
IpDnsAddress=0.0.0.0
IpDns2Address=0.0.0.0
IpWinsAddress=0.0.0.0
IpWins2Address=0.0.0.0
IpAssign=1
IpNameAssign=1
IpDnsFlags=0
IpNBTFlags=1
TcpWindowSize=0
UseFlags=2
IpSecFlags=0
IpDnsSuffix=
Ipv6Assign=1
Ipv6Address=::
Ipv6PrefixLength=0
Ipv6PrioritizeRemote=1
Ipv6InterfaceMetric=0
Ipv6NameAssign=1
Ipv6DnsAddress=::
Ipv6Dns2Address=::
Ipv6Prefix=0000000000000000
Ipv6InterfaceId=0000000000000000
DisableClassBasedDefaultRoute=0
MEDIA=rastapi
Port=PPPoE5-0
Device=$pppoeDev
DEVICE=PPPoE
PhoneNumber=
"@
    $blockCrlf = ($block -replace "`r?`n", "`r`n").TrimEnd() + "`r`n`r`n"
    if ($existing) {
        $sep = if ($existing.EndsWith("`n")) { "" } else { "`r`n" }
        [System.IO.File]::AppendAllText($pbkPath, $sep + $blockCrlf, [System.Text.UTF8Encoding]::new($false))
    } else {
        [System.IO.File]::WriteAllText($pbkPath, $blockCrlf, [System.Text.UTF8Encoding]::new($false))
    }
    return $pbkPath
}

function Get-ActivePppoeStatus {
    param([string]$EntryName = 'XDU-PPPoE')
    Ensure-XduNative
    $active = @([XduRasNative]::GetActiveConnections())
    $matchedEntry = $active | Where-Object { $_.Equals($EntryName, [System.StringComparison]::OrdinalIgnoreCase) } | Select-Object -First 1
    if (-not $matchedEntry) {
        return @{ Connected = $false; EntryName = $EntryName; ActiveEntries = $active; IPv4 = ''; IPv6 = '' }
    }
    $v4 = (Get-NetIPAddress -InterfaceAlias $matchedEntry -AddressFamily IPv4 -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty IPAddress)
    $v6 = (Get-NetIPAddress -InterfaceAlias $matchedEntry -AddressFamily IPv6 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -match '^[23][0-9a-fA-F]{3}:' } | Select-Object -First 1 -ExpandProperty IPAddress)
    return @{
        Connected     = $true
        EntryName     = [string]$matchedEntry
        ActiveEntries = $active
        IPv4          = [string]$v4
        IPv6          = [string]$v6
    }
}

function Get-CandidateAcIds {
    param(
        [string]$PortalUrl,
        [object]$PortalConfig
    )
    $list = @()
    try {
        $r1 = Invoke-DirectHttp -Uri "$PortalUrl/" -TimeoutSec 5 -AllowRedirect $false
        $loc = [string]$r1.Location
        if ($loc -match 'ac_id=(\d+)') {
            $list += $Matches[1]
        } elseif ($loc -match 'index_(\d+)\.html') {
            $idxAcId = $Matches[1]
            $idxUrl = if ($loc.StartsWith('http')) { $loc } else { "$PortalUrl/$($loc.TrimStart('/'))" }
            $r2 = Invoke-DirectHttp -Uri $idxUrl -TimeoutSec 5 -AllowRedirect $false
            if ($r2.Body -match 'ac_id=(\d+)') {
                $list += $Matches[1]
            } else {
                $list += $idxAcId
            }
        }
    } catch { }

    if ($PortalConfig.defaultAcId) { $list += [string]$PortalConfig.defaultAcId }
    if ($PortalConfig.fallbackAcIds) {
        foreach ($x in $PortalConfig.fallbackAcIds) { $list += [string]$x }
    }
    if ($list.Count -eq 0) { $list += '1' }

    $uniq = @()
    foreach ($x in $list) {
        if ($x -and ($uniq -notcontains $x)) { $uniq += $x }
    }
    return $uniq
}
