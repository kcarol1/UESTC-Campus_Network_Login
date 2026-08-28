@echo off
chcp 65001 >nul 2>nul
setlocal
title UESTC Campus Network Login
cd /d "%~dp0"

if not exist "%~dp0uestc_srun_cli.py" (
  echo ERROR: uestc_srun_cli.py was not found in this folder.
  echo Keep this batch file, uestc_srun_cli.py and .env together.
  echo.
  pause
  exit /b 2
)

if not exist "%~dp0.env" (
  echo ERROR: .env was not found in this folder.
  echo.
  pause
  exit /b 2
)

where python.exe >nul 2>nul
if errorlevel 1 (
  echo ERROR: Python was not found in PATH.
  echo.
  pause
  exit /b 2
)

echo Checking campus-network status...
python.exe "%~dp0uestc_srun_cli.py" status >nul 2>nul
if not errorlevel 1 goto already_online

echo Logging in...
python.exe "%~dp0uestc_srun_cli.py" login
if errorlevel 1 goto login_failed

echo.
echo Campus-network login succeeded.
timeout /t 3 /nobreak >nul
exit /b 0

:already_online
echo Already online. No login is needed.
timeout /t 2 /nobreak >nul
exit /b 0

:login_failed
echo.
echo Login failed. Check the error above.
echo Verify the username and password in .env and your network connection.
echo.
pause
exit /b 1
