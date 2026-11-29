@echo off
rem Double-click to install or update claude-cage on Windows 10/11.
rem Arguments are passed to claude-cage.ps1, for example: install.cmd uninstall
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0claude-cage.ps1" %*
set CLAUDE_CAGE_EXIT=%ERRORLEVEL%
if "%~1"=="" pause
exit /b %CLAUDE_CAGE_EXIT%
