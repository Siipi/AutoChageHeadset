@echo off
setlocal
if exist "%~dp0logs\agent.pid" (
  for /f "usebackq delims=" %%p in ("%~dp0logs\agent.pid") do (
    taskkill /PID %%p /F >nul 2>&1
  )
  del /q "%~dp0logs\agent.pid" >nul 2>&1
  echo Agent stopped.
) else (
  echo No agent pid file found.
)
timeout /t 2 >nul
