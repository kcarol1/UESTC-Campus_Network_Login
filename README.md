# 电子科技大学校园网登录工具

## 准备工作

只使用 Windows 原生版时无需安装任何软件，Windows 10/11 自带的 Windows PowerShell 5.1 即可运行。

如果要使用后面的 Python 版，请确保电脑已经安装 Python，并且在 PowerShell 中运行下面的命令能显示版本号：

```powershell
python --version
```

首次使用前，打开同目录的 `.env`，填写账号和密码：

```dotenv
SRUN_USERNAME=你的学号@dx
SRUN_PASSWORD=你的校园网密码
```

## 使用 Python

在当前文件夹打开 PowerShell。

检查联网状态：

```powershell
python .\uestc_srun_cli.py status
```

登录校园网：

```powershell
python .\uestc_srun_cli.py login
```

注销校园网：

```powershell
python .\uestc_srun_cli.py logout
```

如果不想在 `.env` 中保存用户名，也可以临时指定：

```powershell
python .\uestc_srun_cli.py login -u "你的学号@dx"
```

## 一键启动

### 后台自动重连（Windows）

双击 `enable-auto.cmd` 安装并立即启动后台守护。此后每次登录 Windows 都会自动运行，无需保留命令行窗口。账号和密码沿用同目录 `.env`。

- 默认每 30 秒检查一次校园网认证状态，掉线时调用现有登录流程；每次重新识别本地出口和校园网地址，兼容路由器模式。
- 连接失败会逐步延长重试间隔，最长 5 分钟；恢复后回到 30 秒。单次检查最长 60 秒，不会无限等待密码输入。
- 双击 `auto-status.cmd` 查看任务状态和近期日志；日志存放在 `.runtime/reconnect.log`，自动轮换，只记录状态和退出码，不保存密码或原始门户响应。
- 双击 `disable-auto.cmd` 停止后台守护并移除登录启动任务。原有手动登录功能仍可使用。

需要临时停止或调整频率，可在 PowerShell 使用：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\campus-auto.ps1 stop
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\campus-auto.ps1 start
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\campus-auto.ps1 install -IntervalSeconds 60
```

任务计划程序中的名称为 `UESTC-Campus-AutoReconnect`，以当前用户运行，无需保存 Windows 密码。安装后请保留整个项目文件夹的位置；需要移动时先关闭自动重连，在新位置重新启用。电脑关机、睡眠或用户注销期间不会检查，恢复运行后继续；该功能检测校园网认证掉线，无法修复路由器断电、校园网故障或“认证在线但外网不可达”的问题。手动注销前应先停止守护，否则会自动重新登录。

### Windows 原生版（无需 Python）

直接双击：

```text
connect.cmd
```

它只使用 Windows 自带的 PowerShell，不需要安装 Python 或第三方模块。脚本自动选择本地出口（优先系统路由，过滤常见隧道地址）、绕过系统 HTTP 代理并读取同目录的 `.env`，从门户识别校园网认证地址：已在线时直接结束，未在线时自动登录，失败时保留窗口显示原因。

也可以在 PowerShell 中作为纯命令行工具使用：

```powershell
.\uestc-srun.ps1 connect
.\uestc-srun.ps1 status
.\uestc-srun.ps1 login
.\uestc-srun.ps1 logout
```

支持电脑直连校园网，也支持“校园网 → 路由器 WAN 口 → 电脑”的连接方式。经过路由器 NAT 时，电脑的 LAN 地址仅用于网络连接，认证使用门户看到的路由器 WAN 地址；脚本不会再把两者混用。路由器需能访问校园网门户。

默认无需填写 IP。如果门户未返回认证地址，可在路由器管理页面查看 WAN 口的校园网 IPv4，然后显式指定：

```powershell
.\uestc-srun.ps1 connect -Ip 10.x.x.x
python .\uestc_srun_cli.py login --ip 10.x.x.x
```

`-Ip` / `--ip` 现在只指定认证地址，不再用于绑定本地网卡。路由器模式下不要填写电脑的 LAN 地址或路由器的 LAN 网关地址。也可以在 `.env` 中配置 `SRUN_IP=路由器WAN地址`，供双击入口读取；WAN 地址变更后需更新，通常建议保留自动检测。

多网卡或 VPN 导致请求走错出口时，可另用 `-BindIp 192.168.1.100`（Python 为 `--bind-ip 192.168.1.100`）指定**电脑实际拥有的本地 IPv4**，或在 `.env` 中设置 `SRUN_BIND_IP`。这里的地址仅为示例，不能填写路由器 WAN 地址。绕过系统 HTTP 代理不代表绕过 VPN/TUN 路由。

门户未返回有效地址时，脚本会报错并提示手动指定，不会猜测电脑 LAN 地址。路由器 NAT 下注销通常影响共享该 WAN 地址的设备。

PowerShell 执行策略阻止直接运行 `.ps1` 时，可使用 `connect.cmd`；它只为本次进程临时放行本地脚本。

### Python 版

直接双击：

```text
login.cmd
```

脚本会先检查当前状态：

- 已在线：提示无需重复登录，然后自动关闭。
- 未在线：读取 `.env` 中的账号和密码并自动登录。
- 登录失败：窗口会保留，按照提示检查账号、密码和网络连接。

请保持以下三个文件位于同一文件夹：

```text
login.cmd
uestc_srun_cli.py
.env
```

原生 Windows 版则需保持 `connect.cmd`、`uestc-srun.ps1` 和 `.env` 位于同一文件夹。
