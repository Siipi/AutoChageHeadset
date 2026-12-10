#requires -version 5
<#
  uninstall.ps1 - stop AudioFollowHeadset and remove its autostart entry.
#>
$ErrorActionPreference = 'Stop'

$Root    = Split-Path -Parent $MyInvocation.MyCommand.Path
$Startup = [Environment]::GetFolderPath('Startup')
$VbsPath = Join-Path $Startup 'AudioFollowHeadset.vbs'
$PidFile = Join-Path $Root 'logs\agent.pid'

# --- stop running instance ----------------------------------------------
if (Test-Path $PidFile) {
    try {
        $agentPid = [int]((Get-Content -LiteralPath $PidFile -Raw).Trim())
        if (Get-Process -Id $agentPid -ErrorAction SilentlyContinue) {
            Stop-Process -Id $agentPid -Force
            Write-Host ('[ok] stopped agent (pid ' + $agentPid + ')')
        } else {
            Write-Host '[..] agent was not running'
        }
    } catch { Write-Host '[..] could not read pid file' }
    Remove-Item -LiteralPath $PidFile -Force -ErrorAction SilentlyContinue
}

# --- remove Startup folder entry ----------------------------------------
if (Test-Path $VbsPath) {
    Remove-Item -LiteralPath $VbsPath -Force
    Write-Host ('[ok] removed: ' + $VbsPath)
} else {
    Write-Host '[..] no Startup folder entry'
}

# --- remove HKCU Run entry ----------------------------------------------
try {
    $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
    $val = Get-ItemProperty -Path $runKey -Name 'AudioFollowHeadset' -ErrorAction SilentlyContinue
    if ($val) {
        Remove-ItemProperty -Path $runKey -Name 'AudioFollowHeadset' -Force -ErrorAction Stop
        Write-Host '[ok] removed HKCU Run entry'
    } else {
        Write-Host '[..] no HKCU Run entry'
    }
} catch { Write-Host '[..] could not touch HKCU Run entry' }

Write-Host ''
Write-Host 'Uninstalled. Project files were left untouched.'
