#requires -version 5
<#
  install.ps1 - register AudioFollowHeadset to start at every logon, then start it.
  No administrator rights required.

  1st choice: a .vbs in the per-user Startup folder
  2nd choice: HKCU\Software\Microsoft\Windows\CurrentVersion\Run
#>
$ErrorActionPreference = 'Stop'

$Root   = Split-Path -Parent $MyInvocation.MyCommand.Path
$Agent  = Join-Path $Root 'bin\AudioFollowHeadset.ps1'
$Launch = Join-Path $Root 'bin\launch.vbs'

if (-not (Test-Path $Agent))  { throw "agent script not found: $Agent" }
if (-not (Test-Path $Launch)) { throw "launcher not found: $Launch" }

# --- stop a previous instance -------------------------------------------
$PidFile = Join-Path $Root 'logs\agent.pid'
if (Test-Path $PidFile) {
    try {
        $oldPid = [int]((Get-Content -LiteralPath $PidFile -Raw).Trim())
        if (Get-Process -Id $oldPid -ErrorAction SilentlyContinue) {
            Write-Host ('[..] stopping previous instance (pid ' + $oldPid + ')')
            Stop-Process -Id $oldPid -Force -ErrorAction SilentlyContinue
            Start-Sleep -Milliseconds 800
        }
    } catch { }
}

# --- register autostart --------------------------------------------------
$Startup = [Environment]::GetFolderPath('Startup')
$VbsPath = Join-Path $Startup 'AudioFollowHeadset.vbs'
$Registered = $false

$VbsBody = @(
    'CreateObject("WScript.Shell").Run """' + $Launch + '""", 0, False'
)
try {
    Set-Content -LiteralPath $VbsPath -Value $VbsBody -Encoding Default -ErrorAction Stop
    Write-Host ('[ok] autostart (Startup folder): ' + $VbsPath)
    $Registered = $true
} catch {
    Write-Host '[..] Startup folder not writable, trying HKCU Run key'
}

if (-not $Registered) {
    try {
        $runKey = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
        New-ItemProperty -Path $runKey -Name 'AudioFollowHeadset' `
            -Value ('wscript.exe "' + $Launch + '"') -PropertyType String -Force -ErrorAction Stop | Out-Null
        Write-Host '[ok] autostart (HKCU Run key): AudioFollowHeadset'
        $Registered = $true
    } catch {
        Write-Host ('[!] could not register autostart: ' + $_.Exception.Message)
        Write-Host '    the agent can still be started manually with START.cmd'
    }
}

# --- start now -----------------------------------------------------------
Start-Process -FilePath 'wscript.exe' -ArgumentList ('"' + $Launch + '"') -WindowStyle Hidden
Start-Sleep -Milliseconds 1500

if (Test-Path $PidFile) {
    $newPid = (Get-Content -LiteralPath $PidFile -Raw).Trim()
    $alive = Get-Process -Id ([int]$newPid) -ErrorAction SilentlyContinue
    if ($alive) { Write-Host ('[ok] agent running (pid ' + $newPid + ')') }
    else        { Write-Host ('[..] agent wrote pid ' + $newPid + ' but is not running yet') }
} else {
    Write-Host '[..] no pid yet - check logs\agent.log'
}

Write-Host ''
Write-Host ('Log  : ' + (Join-Path $Root 'logs\agent.log'))
Write-Host ('State: ' + (Join-Path $Root 'state.json'))
Write-Host ''
Write-Host 'Done. Test it: power the headset off and on - playback should follow.'
