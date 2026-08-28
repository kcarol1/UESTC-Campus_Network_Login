@echo off
setlocal
where python.exe >nul 2>nul
if errorlevel 1 (
  echo Error: Python was not found in PATH. 1>&2
  exit /b 2
)
python.exe "%~dp0uestc_srun_cli.py" %*
exit /b %errorlevel%
