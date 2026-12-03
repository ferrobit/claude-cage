@echo off
rem Double-click to install or update codespace-flower on Windows 10/11.
rem Arguments are passed to codespace-flower.ps1, for example: install.cmd uninstall
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0codespace-flower.ps1" %*
set CODESPACE_FLOWER_EXIT=%ERRORLEVEL%
if "%~1"=="" pause
exit /b %CODESPACE_FLOWER_EXIT%
