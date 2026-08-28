# 电子科技大学校园网登录工具

## 准备工作

确保电脑已经安装 Python，并且在 PowerShell 中运行下面的命令能显示版本号：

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
