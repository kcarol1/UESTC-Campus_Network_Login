@echo off
chcp 65001 >nul 2>nul
setlocal
title UESTC Campus Network
cd /d "%~dp0"

if not exist "%~dp0uestc-srun.ps1" (
  echo ERROR: uestc-srun.ps1 was not found in this folder.
  echo.
  pause
  exit /b 2
)

where powershell.exe >nul 2>nul
if errorlevel 1 (
  echo ERROR: Windows PowerShell was not found.
  echo.
  pause
  exit /b 2
)

echo Connecting to the UESTC campus network...
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0uestc-srun.ps1" connect
if errorlevel 1 goto connect_failed

echo.
echo Done.
ping.exe 127.0.0.1 -n 4 >nul
exit /b 0

:connect_failed
echo.
echo Connection failed. Check the message above and the credentials in .env.
echo.
pause
exit /b 1
