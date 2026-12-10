#requires -version 5
<#
  AudioFollowHeadset
  ------------------------------------------------------------------
  Watches the HyperX dongle for headset power on/off events and
  follows them with the Windows default playback device.

  Detection channel: HID collection Col05 (UsagePage 0x01C0) of the
  dongle. The dongle emits an input report on link state change:

      0D 02 03 00 0C 01 ...   -> headset powered on  (connected)
      0D 02 03 00 0C 00 ...   -> headset powered off (disconnected)

  Switching: undocumented IPolicyConfig::SetDefaultEndpoint (no
  third-party binary needed).
#>
param(
    [string]$HeadsetNamePattern = '',
    [string]$SpeakerNamePattern = '',
    [int[]]$Roles = @(0, 1),
    [int]$DurationSeconds = 0,
    [string]$StatePath = '',
    [string]$LogPath = ''
)

$ErrorActionPreference = 'Stop'


$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$Root = Split-Path -Parent $ScriptDir
if (-not $StatePath) { $StatePath = Join-Path $Root 'state.json' }
if (-not $LogPath) { $LogPath = Join-Path $Root 'logs\agent.log' }
$LogDir = Split-Path -Parent $LogPath
if (-not (Test-Path $LogDir)) { New-Item -ItemType Directory -Force -Path $LogDir | Out-Null }

$PidFilePath = Join-Path $LogDir 'agent.pid'
$existingPid = 0
if (Test-Path $PidFilePath) {
    try { $existingPid = [int]((Get-Content -LiteralPath $PidFilePath -Raw).Trim()) } catch { $existingPid = 0 }
}
if ($existingPid -gt 0 -and $existingPid -ne $PID) {
    if (Get-Process -Id $existingPid -ErrorAction SilentlyContinue) {
        try {
            $msg = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff') + '  [' + $PID + '] ALREADY running pid=' + $existingPid + ', this instance exits' + [Environment]::NewLine
            [System.IO.File]::AppendAllText($LogPath, $msg)
        } catch { }
        exit 0
    }
}
try { Set-Content -LiteralPath $PidFilePath -Value $PID -Encoding ASCII } catch { }

function Write-Log([string]$Message) {
    $line = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff') + '  [' + $PID + '] ' + $Message
    try {
        if ((Test-Path $LogPath) -and ((Get-Item $LogPath).Length -gt 2MB)) {
            Move-Item $LogPath ($LogPath + '.1') -Force
        }
        [System.IO.File]::AppendAllText($LogPath, $line + [Environment]::NewLine)
    } catch { }
}

$NativeLib = Join-Path $Root 'lib\AfhNative.cs'
if (-not (Test-Path $NativeLib)) { throw ('native library missing: ' + $NativeLib) }
Add-Type -TypeDefinition ([System.IO.File]::ReadAllText($NativeLib, [System.Text.Encoding]::UTF8))

# ---- detector defaults (override via config.json "detector") ----
$HidGuid       = '{4d1e55b2-f16f-11cf-88cb-001111000030}'
$CollectionKey = 'VID_03F0&PID_02CC&MI_03&Col05'
$ReportState   = 0x0D
$MatchIndex    = 4
$MatchValue    = 0x0C
$ValueIndex    = 5
$OnValue       = 1
$OffValue      = 0

function Get-HidPath {
    $key = 'HKLM:\SYSTEM\CurrentControlSet\Enum\HID\' + $CollectionKey
    $k = Get-Item $key -ErrorAction SilentlyContinue
    if (-not $k) { return }
    foreach ($instance in (Get-ChildItem $k.PSPath -ErrorAction SilentlyContinue)) {
        '\\?\hid#' + $CollectionKey.ToLower() + '#' + $instance.PSChildName + '#' + $HidGuid
    }
}

# ---- configuration (config.json overrides parameters) ----
$ConfigPath = Join-Path $Root 'config.json'
$HeadsetId = $null
$SpeakerId = $null
if (Test-Path $ConfigPath) {
    try {
        $cfg = Get-Content -Raw -Encoding UTF8 -LiteralPath $ConfigPath | ConvertFrom-Json
        if ($cfg.headset) {
            if ($cfg.headset.id)   { $HeadsetId = [string]$cfg.headset.id }
            if ($cfg.headset.name) { $HeadsetNamePattern = [string]$cfg.headset.name }
        }
        if ($cfg.speaker) {
            if ($cfg.speaker.id)   { $SpeakerId = [string]$cfg.speaker.id }
            if ($cfg.speaker.name) { $SpeakerNamePattern = [string]$cfg.speaker.name }
        }
        if ($null -ne $cfg.roles) { $Roles = @($cfg.roles | ForEach-Object { [int]$_ }) }
        if ($cfg.detector) {
            $det = $cfg.detector
            $OffValue = if ($null -ne $det.offValue) { [int]$det.offValue } else { $null }
            if ($det.collectionKey)        { $CollectionKey = [string]$det.collectionKey }
            if ($null -ne $det.reportId)   { $ReportState = [int]$det.reportId }
            if ($null -ne $det.matchIndex) { $MatchIndex  = [int]$det.matchIndex }
            if ($null -ne $det.matchValue) { $MatchValue  = [int]$det.matchValue }
            if ($null -ne $det.valueIndex) { $ValueIndex  = [int]$det.valueIndex }
            if ($null -ne $det.onValue)    { $OnValue     = [int]$det.onValue }
        }
    } catch {
        Write-Output ('config.json parse error: ' + $_.Exception.Message)
    }
}

if (-not $HeadsetId -and -not $HeadsetNamePattern) {
    Write-Log 'CONFIG unset - open SETTINGS.cmd and choose both devices'
}



function Get-RenderEndpoint([string]$Pattern, [string]$Id) {
    $render = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Render'
    $items = @()
    foreach ($k in (Get-ChildItem $render -ErrorAction SilentlyContinue)) {
        $state = (Get-ItemProperty $k.PSPath -ErrorAction SilentlyContinue).DeviceState
        if (($state -band 1) -eq 0) { continue }
        $p = Get-ItemProperty (Join-Path $k.PSPath 'Properties') -ErrorAction SilentlyContinue
        $items += [pscustomobject]@{
            Id   = '{0.0.0.00000000}.' + $k.PSChildName
            Name = $p.'{b3f8fa53-0004-438e-9003-51a46e139bfc},6'
        }
    }
    if ($Id) {
        $hit = $items | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
        if ($hit) { return $hit }
    }
    if ($Pattern) {
        if ($Id) {
            $matchesByName = @($items | Where-Object { $_.Name -eq $Pattern })
            if ($matchesByName.Count -eq 1) { return $matchesByName[0] }
        } else {
            return ($items | Where-Object { $_.Name -and ($_.Name -match $Pattern) } | Select-Object -First 1)
        }
    }
    return $null
}

function Switch-Default([bool]$ToHeadset) {
    $pattern = if ($ToHeadset) { $HeadsetNamePattern } else { $SpeakerNamePattern }
    $wantId = if ($ToHeadset) { $HeadsetId } else { $SpeakerId }
    if (-not $wantId -and -not $pattern) { Write-Log 'SKIP  device not configured'; return $false }
    $target = Get-RenderEndpoint -Pattern $pattern -Id $wantId
    if (-not $target) {
        Write-Log ('WARN  endpoint matching "' + $pattern + '" not found, skip')
        return $false
    }
    Write-Log ('TARGET ' + $target.Name)
    $failed = $false
    $changed = $false
    foreach ($role in $Roles) {
        $cur = [AFH]::GetDefaultRenderId($role)
        if ($cur -eq $target.Id) { continue }
        $hr = [AFH]::SetDefault($target.Id, $role)
        if ($hr -eq 0) {
            Write-Log ('SET   role ' + $role + ' -> ' + $target.Name)
            $changed = $true
        } else {
            $failed = $true
            Write-Log ('ERROR role ' + $role + ' hr=0x' + ('{0:X8}' -f $hr))
        }
    }
    if (-not $changed -and -not $failed) { Write-Log 'NOOP   already on target' }
    return (-not $failed)
}

function Read-State {
    $s = $null
    if (Test-Path $StatePath) {
        try { $s = Get-Content -Raw -LiteralPath $StatePath | ConvertFrom-Json } catch { $s = $null }
    }
    if ($null -eq $s -or $null -eq $s.connected) {
        return [pscustomobject]@{ connected = $false; updated = '' }
    }
    return $s
}

function Save-State([bool]$Connected, [switch]$ReceiverMissing, [switch]$Unobserved) {
    $o = [pscustomobject]@{
        connected = $Connected
        receiverMissing = [bool]$ReceiverMissing
        updated   = if ($Unobserved) { '' } else { (Get-Date).ToString('yyyy-MM-dd HH:mm:ss') }
    }
    try { $o | ConvertTo-Json | Set-Content -LiteralPath $StatePath -Encoding UTF8 } catch { }
}

# ---------------- main ----------------
$state = Read-State
$connected = [bool]$state.connected
Write-Log ('START patterns headset="' + $HeadsetNamePattern + '" speaker="' + $SpeakerNamePattern + '" roles=' + ($Roles -join ',') + ' restored=' + $connected)
Write-Log ('      detector ' + $CollectionKey + ' rid=0x' + ('{0:X2}' -f $ReportState) + ' match=' + $MatchIndex + '/0x' + ('{0:X2}' -f $MatchValue) + ' value=' + $ValueIndex + ' on=' + $OnValue)

if ($DurationSeconds -gt 0) { Write-Log ('      test mode: ' + $DurationSeconds + 's') }

$clock = [Diagnostics.Stopwatch]::StartNew()
$retryAt = -1
$retries = 0
$hasObservation = [bool]$state.updated
$durationMs = if ($DurationSeconds -gt 0) { $DurationSeconds * 1000 } else { -1 }

$hHid = [IntPtr]::Zero
$hEv = [IntPtr]::Zero
$readLen = 64
$lastOpenTick = -30000
$backoffMs = 2000

try {
    while ($true) {
      if ($durationMs -ge 0 -and ($clock.ElapsedMilliseconds -ge $durationMs)) { break }
      try {

        if ($hHid -eq [IntPtr]::Zero) {
            if (($clock.ElapsedMilliseconds - $lastOpenTick) -lt $backoffMs) {
                Start-Sleep -Milliseconds 500
                continue
            }
            $lastOpenTick = $clock.ElapsedMilliseconds
            $paths = @(Get-HidPath)
            if ($paths.Count -eq 0) {
                Write-Log 'WAIT  dongle HID not present'
                $backoffMs = [Math]::Min(30000, $backoffMs * 2)
                continue
            }
            $h = [IntPtr](-1)
            foreach ($path in $paths) {
                $h = [AFH]::HidOpenRead($path)
                if ($h -ne [IntPtr](-1)) { break }
            }
            if ($h -eq ([IntPtr](-1))) {
                Write-Log ('WAIT  HID open failed (err ' + [Runtime.InteropServices.Marshal]::GetLastWin32Error() + ')')
                $backoffMs = [Math]::Min(30000, $backoffMs * 2)
                continue
            }
            $hHid = $h
            $hEv = [AFH]::CreateEventW([IntPtr]::Zero, $false, $false, [IntPtr]::Zero)
            $readLen = [AFH]::HidInputLength($hHid)
            $backoffMs = 2000
            Write-Log ('OPEN  HID armed, report len=' + $readLen)
            if ($state.receiverMissing) {
                Save-State $connected -Unobserved
                $state = Read-State
            }
            $retryAt = $clock.ElapsedMilliseconds
            $retries = 5
        }

        $err = 0
        $r = [AFH]::HidRead($hHid, $hEv, $readLen, 500, [ref]$err)

        if ($r) {
            $hit = $false
            if ($r.Length -gt $ValueIndex -and $r[0] -eq $ReportState) {
                if ($MatchIndex -lt 0) { $hit = $true }
                elseif ($r.Length -gt $MatchIndex -and $r[$MatchIndex] -eq $MatchValue) { $hit = $true }
            }
            if ($hit -and ($null -eq $OffValue -or $r[$ValueIndex] -in @($OnValue, $OffValue))) {
                $now = ($r[$ValueIndex] -eq $OnValue)
                if ($now -ne $connected -or -not $hasObservation) {
                    $hasObservation = $true
                    $connected = $now
                    Save-State $connected
                    Write-Log ('EVENT headset ' + $(if ($now) { 'ON' } else { 'OFF' }))
                    $retryAt = $clock.ElapsedMilliseconds
                    $retries = 5
                }
            }
        } elseif ($err -ne -2) {
            Write-Log ('WARN  HID read err=' + $err + ', reopening')
            try { [AFH]::CloseHandle($hEv) | Out-Null } catch { }
            try { [AFH]::CloseHandle($hHid) | Out-Null } catch { }
            $hHid = [IntPtr]::Zero
            $hEv = [IntPtr]::Zero
            $connected = $false
            $hasObservation = $false
            Save-State $false -ReceiverMissing
            $state = Read-State
            $retryAt = -1
            Switch-Default $false | Out-Null
            Start-Sleep -Milliseconds 500
        }
        if ($retryAt -ge 0 -and $clock.ElapsedMilliseconds -ge $retryAt) {
            $retries--
            $retryAt = -1
            if (-not (Switch-Default $connected) -and $retries -gt 0) {
                $retryAt = $clock.ElapsedMilliseconds + 1500
            }
        }
      } catch {
        Write-Log ('ERROR ' + $_.Exception.Message)
        Start-Sleep -Milliseconds 1000
      }
    }
} finally {
    if ($hHid -ne [IntPtr]::Zero) {
        try { [AFH]::CloseHandle($hEv) | Out-Null } catch { }
        try { [AFH]::CloseHandle($hHid) | Out-Null } catch { }
    }
    try {
        $ownPid = Join-Path $LogDir 'agent.pid'
        if ((Test-Path $ownPid) -and ((Get-Content -LiteralPath $ownPid -Raw).Trim() -eq [string]$PID)) {
            Remove-Item -LiteralPath $ownPid -Force -ErrorAction SilentlyContinue
        }
    } catch { }
    Write-Log 'STOP'
}

