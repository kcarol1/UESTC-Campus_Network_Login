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

### Windows 原生版（无需 Python）

直接双击：

```text
connect.cmd
```

它只使用 Windows 自带的 PowerShell，不需要安装 Python 或第三方模块。脚本会自动选择校园网网卡、绕过系统代理并读取同目录的 `.env`：已在线时直接结束，未在线时自动登录，失败时保留窗口显示原因。

也可以在 PowerShell 中作为纯命令行工具使用：

```powershell
.\uestc-srun.ps1 connect
.\uestc-srun.ps1 status
.\uestc-srun.ps1 login
.\uestc-srun.ps1 logout
```

如果自动选择了错误的地址，可显式指定校园网 IPv4：

```powershell
.\uestc-srun.ps1 connect -Ip 10.x.x.x
```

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
