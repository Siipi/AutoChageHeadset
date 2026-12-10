@echo off
setlocal
if not exist "%~dp0logs" mkdir "%~dp0logs"
wscript "%~dp0bin\launch.vbs"
echo Agent started (hidden). Check STATUS.cmd for state.
timeout /t 2 >nul
