# xdu-auto-net

西安电子科技大学（西电）校园网全场景无人值守自动认证工具，同时支持 **有线网页认证（Srun4K）**、**Wi-Fi 网页认证（Srun4K）** 与 **宿舍有线 PPPoE 拨号**，原生兼容 **Windows** 与 **Linux**。

- **零第三方依赖**：Windows 仅使用系统自带 PowerShell 5.1 + `.bat`（不触发杀软误报）；Linux 仅使用系统自带 Python 3.6+ 标准库 + Bash（无需 `pip install`）。
- **开机锁屏前上线**：Windows 注册 `NT AUTHORITY\SYSTEM` 计划任务；Linux 注册 `systemd` 服务与定时器（并支持 `NetworkManager` / `networkd-dispatcher` 接网即时触发，无 `systemd` 自动降级 `cron`）。
- **零常驻进程**：瞬时执行完即退出，平时不占内存；内置并发锁防止短时间重复触发。
- **绕过代理直连**：显式忽略系统代理与 `HTTP_PROXY` / `HTTPS_PROXY` 环境变量，开着代理工具也能正常认证。
- **统一凭据、磁盘安全隔离**：只需输入一次学号密码（支持 `@dx` / `@lt` / `@yd` 运营商后缀），有线 / Wi-Fi / PPPoE 共用；Windows 使用 `LocalMachine` DPAPI 加密 + `icacls` 隔离 + 进程内 `RasDialW` 内存拨号；Linux 使用 `root:root` `0700`/`0600` 隔离。

---

## 一键让 AI Agent 自动部署

如果你正在使用 Claude Code、Codex、Cursor、Antigravity 等具备终端能力的 AI Agent，可直接把下面这段提示词发给它，让它自动完成下载、环境探测、开机自启安装与验收：

```text
请帮我部署西电校园网自动认证工具 xdu-auto-net（仓库地址：https://github.com/skqfly/xdu-auto-net）。请严格按以下要求执行：

1. 自动识别本机操作系统（Windows 或 Linux）及当前网络接入方式（有线是否已拿到 10.x DHCP、是否连接校园 Wi-Fi，还是需要宿舍 PPPoE 拨号），并结合我的设备类型向我推荐合适的工作模式（auto / portal / pppoe / hybrid）。
2. 优先从该仓库的最新 GitHub Release 下载对应平台压缩包（Windows 下载 xdu-auto-net-windows-*.zip 解压到固定目录如 D:\Tools\xdu-auto-net；Linux 下载 xdu-auto-net-linux-*.tar.gz 解压部署到 /opt/xdu-auto-net）；若无法访问 Release，再克隆仓库使用对应子目录。
3. 安全红线：绝不要让我在聊天框发送明文校园网密码！录入或修改学号与密码时，请引导我本人运行自带向导（Windows 右键以管理员身份运行 1-配置向导.bat；Linux 运行 sudo bash ./install.sh 或 sudo bash /opt/xdu-auto-net/setup-wizard.sh）在本地终端隐藏输入；不要修改或删除我现有的代理配置与其他无关网络配置。
4. 完成安装后，协助注册开机无人值守自启任务（Windows 运行 2-一键安装恢复.bat；Linux 由 install.sh 自动注册 systemd + NetworkManager/networkd 钩子或 cron），并执行状态检查（4-查看状态与日志.bat / sudo bash /opt/xdu-auto-net/status.sh）验证网卡、Wi-Fi、PPPoE 与 Dry-Run 均正常。
5. 完成后向我汇报：安装路径、工作模式、自启任务状态、识别到的网卡信息以及验证日志结论。
```

---

## 支持场景与工作模式

| 模式 (`mode`) | 适用场景 | 行为说明 |
|---|---|---|
| `auto`（默认，推荐笔记本） | 宿舍 + 教学楼/图书馆 + 实验室来回切换 | 1. PPPoE 已在线则跳过；<br>2. 有线已插网线：拿到 `10.x` DHCP 则走**有线网页认证**；持续无 `10.x`（默认等 3s）则自动走 **PPPoE 拨号**；<br>3. 未插网线且连上校园网白名单 Wi-Fi 并拿到 `10.x` 则走 **Wi-Fi 网页认证**。 |
| `portal` | 实验室 / 教研室固定台式机（或纯网页认证环境） | 仅启用网页认证（有线优先，可选开启 Wi-Fi），**绝不触发 PPPoE 拨号**。 |
| `pppoe` | 宿舍固定插网线拨号 | 仅启用有线 **PPPoE 拨号**，不走网页认证。 |
| `hybrid` | 宿舍插网线拨号 + 教学楼用 Wi-Fi | 插网线固定走 **PPPoE 拨号**（零等待直拨）；未插网线且连上校园 Wi-Fi 走 **Wi-Fi 网页认证**。 |

---

## 快速上手（Windows）

从 [Releases](../../releases) 下载 `xdu-auto-net-windows-<tag>.zip`（或使用本仓库 `windows/` 目录，并将 `config.example.json` 复制为 `config.json`），**完整解压到一个固定目录**（如 `D:\Tools\xdu-auto-net`）：

1. **运行配置向导**：右键 `1-配置向导.bat` → **以管理员身份运行**，选择工作模式，按提示输入学号、密码与可选运营商域后缀（普通校园网直接回车留空）。
2. **安装开机自启任务**：右键 `2-一键安装恢复.bat` → **以管理员身份运行**，自动注册 `SYSTEM` 计划任务 `XDU-AutoNet`（开机延迟 12 秒 + `EventID=10000` 接网触发 + 每 5 分钟巡检兜底）并试跑一次。
3. **日常运维**：
   - `3-立即手动认证.bat`：立即检测网络并认证 / 拨号。
   - `4-查看状态与日志.bat`：查看计划任务、有线网卡、Wi-Fi SSID、PPPoE 状态、Dry-Run 探测与最近 25 行日志（查看 `SYSTEM` 任务需右键以管理员身份运行）。
   - `5-一键卸载删除.bat`：交互式三档卸载（仅停任务 / 清凭据与 `XDU-PPPoE` 条目 / 输入 `DELETE` 彻底删除目录）。

---

## 快速上手（Linux）

从 [Releases](../../releases) 下载 `xdu-auto-net-linux-<tag>.tar.gz`（或克隆仓库进入 `linux/` 目录，先执行 `cp config.example.json config.json`）：

```bash
tar -xzf xdu-auto-net-linux-*.tar.gz
cd xdu-auto-net-linux
sudo bash ./install.sh
```

安装脚本会自动将程序部署到 `/opt/xdu-auto-net`，引导完成模式与账号配置，并自动注册 `systemd`（`xdu-auto-net.service` + `xdu-auto-net.timer`）及 `NetworkManager` / `networkd-dispatcher` 接网触发钩子（无 `systemd` 时自动写入 `/etc/cron.d/xdu-auto-net`）。安装完成后下载目录里的解压文件夹可直接删除。

日常管理命令：

```bash
sudo bash /opt/xdu-auto-net/status.sh         # 查看服务、网卡、Wi-Fi、PPPoE、Dry-Run 与日志
sudo bash /opt/xdu-auto-net/auth-now.sh       # 立即手动认证 / 拨号
sudo bash /opt/xdu-auto-net/setup-wizard.sh   # 重新选择模式或修改账号密码
sudo bash /opt/xdu-auto-net/uninstall.sh      # 交互卸载或彻底删除
```

> **Linux PPPoE 依赖说明**：若需使用 PPPoE 拨号，请确保系统已安装 `NetworkManager`（`nmcli` + `NetworkManager-ppp` / `ppp`）或 `pppd`（含 `rp-pppoe.so` 插件）。纯网页认证（有线 / Wi-Fi）仅需系统自带 `python3`。

---

## 配置文件说明 (`config.example.json`)

向导会自动生成 `config.json`，常用参数均可直接微调：

```json
{
  "mode": "auto",
  "portal": {
    "url": "https://w.xidian.edu.cn",
    "defaultAcId": "1",
    "fallbackAcIds": ["1", "8"],
    "enableEthernet": true,
    "enableWifi": true,
    "ethernetInterface": "auto",
    "wifiInterface": "auto",
    "wifiSsids": ["stu-xdwlan", "tea-xdwlan", "xdwlan", "stu-wlan"],
    "insecureTls": false
  },
  "pppoe": {
    "enabled": true,
    "entryName": "XDU-PPPoE",
    "ethernetInterface": "auto",
    "dhcpWaitSeconds": 3
  },
  "domain": "",
  "maxRetries": 3,
  "retryDelaySeconds": 5,
  "postConnectDelaySeconds": 2,
  "repeatIntervalMinutes": 5,
  "bootDelaySeconds": 12,
  "logRetentionDays": 60
}
```

- **`portal.wifiSsids`**：默认白名单包含西电常见无线信号（`stu-xdwlan`、`tea-xdwlan`、`xdwlan`、`stu-wlan`）；连接家庭 Wi-Fi 或手机热点时直接毫秒级静默跳过，不干扰系统自身切网。支持填 `"*"` 放行全部 SSID。
- **`portal.ethernetInterface` / `pppoe.ethernetInterface`**：默认 `"auto"` 自动过滤 Wi-Fi 与 VMware / Hyper-V / WSL / Docker / Clash / Tailscale / TUN 等虚拟接口，识别物理有线口；多有线网卡时可改为具体接口名（如 `"以太网"`、`"enp1s0"`）。
- **`pppoe.entryName`**：Windows 公共电话簿中自动创建的纯英文拨号条目名（默认 `"XDU-PPPoE"`），彻底规避中文 `"宽带连接"` 名称导致代理软件写入注册表乱码的问题。
- **`portal.insecureTls`**：仅在极老 Linux 发行版因缺少根证书且无法升级 `ca-certificates` 时才建议设为 `true`。

---

## 常见问题

1. **提示 `E2620`（在线设备数达到上限）怎么办？**
   出于安全策略（防止误踢实验室服务器或寝室路由器），工具不会自动踢出其他设备。请按日志提示登录 [智慧西电自助服务 `https://zfw.xidian.edu.cn`](https://zfw.xidian.edu.cn) 下线闲置设备后再重试（或切换后由定时巡检自动上线）。
2. **提示 `E2553: Password is error.` 或星号占位符警告怎么办？**
   请重新运行 Windows `1-配置向导.bat` 或 Linux `sudo bash /opt/xdu-auto-net/setup-wizard.sh` 输入真实校园网密码。工具禁止把 `****************` 占位符写入凭据。
3. **如何调整自动重连巡检间隔？**
   修改 `config.json` 中的 `repeatIntervalMinutes`（例如改为 `2`），然后重新运行一次安装脚本（Windows `2-一键安装恢复.bat`，Linux `sudo bash /opt/xdu-auto-net/install.sh`）更新定时器即可，已有账号密码会被保留。

---

## 安全与隐私说明

- **Windows**：凭据使用 `LocalMachine` 范围 DPAPI + 独立熵加密保存在 `secrets\campus-cred.dpapi`，文件 ACL 限制为仅 `SYSTEM`、`Administrators` 与当前管理员只读；PPPoE 通过 Win32 `RasDialW` 内存结构体发起拨号，命令行参数全程不暴露密码。
- **Linux**：凭据以 `0600` 权限保存在 `/opt/xdu-auto-net/secrets/credentials.json`（目录 `0700`、`root:root`）；使用 `pppd` 回退方案时通过 `# BEGIN XDU-AUTO-NET` / `# END XDU-AUTO-NET` 标记块幂等维护 `/etc/ppp/chap-secrets` 与 `pap-secrets`（`0600`），卸载时可一键清理。

---

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
