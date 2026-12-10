<#
  AudioFollowHeadset - adapter for other 2.4G dongles (guided wizard)

  No HID knowledge required:
    1. tool listens to every HID collection for 3s and drops the noisy ones (mouse/keyboard)
    2. you power the headset OFF  -> first report on a quiet channel = "off" sample
    3. you power the headset ON   -> next report on the same channel = "on" sample
    4. the differing byte becomes the rule; save and the agent follows it
#>
param([switch]$SmokeTest, [string]$Screenshot = '', $Owner)

$ErrorActionPreference = 'Stop'

$Root       = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$Bin        = Join-Path $Root 'bin'
$ConfigPath = Join-Path $Root 'config.json'
$PidPath    = Join-Path $Root 'logs\agent.pid'
$NativeLib  = Join-Path $Root 'lib\AfhNative.cs'
$Launch     = Join-Path $Bin 'launch.vbs'
$HidRoot    = 'HKLM:\SYSTEM\CurrentControlSet\Enum\HID'
$HidGuid    = '{4d1e55b2-f16f-11cf-88cb-001111000030}'

if (-not ('AFH' -as [type])) {
    Add-Type -TypeDefinition ([System.IO.File]::ReadAllText($NativeLib, [System.Text.Encoding]::UTF8))
}

$script:cols   = @()
$script:phase  = 'idle'
$script:rOff   = $null
$script:rOn    = $null
$script:colKey = ''
$script:phaseTick = 0
$script:busy = $false

function Arm-All {
    Disarm
    $list = @()
    foreach ($k in (Get-ChildItem $HidRoot -ErrorAction SilentlyContinue)) {
        $inst = (Get-ChildItem $k.PSPath -ErrorAction SilentlyContinue | Select-Object -First 1).PSChildName
        if (-not $inst) { continue }
        $path = '\\?\hid#' + $k.PSChildName.ToLower() + '#' + $inst + '#' + $HidGuid
        $h = [AFH]::HidOpenRead($path)
        if ($h -eq ([IntPtr](-1))) { continue }
        $len = [AFH]::HidInputLength($h)
        if ($len -le 1) { [void][AFH]::CloseHandle($h); continue }
        $ev = [AFH]::CreateEventW([IntPtr]::Zero, $false, $false, [IntPtr]::Zero)
        $list += [pscustomobject]@{
            Key = $k.PSChildName; H = $h; Ev = $ev; Len = $len; Noisy = $false; Seen = 0
        }
    }
    $script:cols = $list
    return $list.Count
}

function Disarm {
    foreach ($c in $script:cols) {
        try { [void][AFH]::CloseHandle($c.Ev) } catch { }
        try { [void][AFH]::CloseHandle($c.H) } catch { }
    }
    $script:cols = @()
}

function Write-Hex([byte[]]$b, [int]$max) {
    $n = [Math]::Min($max, $b.Length - 1)
    return ((($b[0..$n]) | ForEach-Object { '{0:X2}' -f $_ }) -join ' ')
}

. (Join-Path $Bin 'WindowSupport.ps1')
$form = Open-WindowMarkup (Join-Path $Bin 'AdapterWindow.xaml')
if ($Owner) {
    $form.Owner = $Owner
    $form.WindowStartupLocation = 'CenterOwner'
}
foreach ($name in @('stage','lblStep','status','progress','lblResult','lstLog','btnRun','btnSave','btnCancel','btnClose')) {
    Set-Variable -Name $name -Value $form.FindName($name)
}
$TextCol = $form.FindResource('Ink')
$Muted = $form.FindResource('Muted')
$Green = $form.FindResource('Accent')
$Red = [Windows.Media.BrushConverter]::new().ConvertFromString('#AD2727')
$script:timer = [Windows.Threading.DispatcherTimer]::new()
$script:timer.Interval = [TimeSpan]::FromMilliseconds(45)
$script:cursor = 0

function Update-Stage {
    $active = $script:phase -in @('baseline', 'wait_off', 'wait_on')
    $ready = $script:phase -eq 'done'
    $btnRun.Visibility = if ($ready) { 'Collapsed' } else { 'Visible' }
    $btnRun.IsEnabled = !$active
    $btnCancel.Visibility = if ($active) { 'Visible' } else { 'Collapsed' }
    $btnSave.Visibility = if ($ready) { 'Visible' } else { 'Collapsed' }
    $stage.Text = switch ($script:phase) {
        baseline { '正在检测' }
        wait_off { '等待关机' }
        wait_on { '等待开机' }
        done { '识别完成' }
        default { '准备' }
    }
    $progress.IsIndeterminate = $script:phase -eq 'baseline'
    $progress.Value = switch ($script:phase) {
        wait_off { 1 }
        wait_on { 2 }
        done { 3 }
        default { 0 }
    }
}

function Add-Log([string]$s) {
    $lstLog.Items.Add($s) | Out-Null
    while ($lstLog.Items.Count -gt 120) { $lstLog.Items.RemoveAt(0) }
    $lstLog.ScrollIntoView($s)
}

function Set-Step([string]$text, [Windows.Media.Brush]$color) {
    $lblStep.Text = $text
    $lblStep.Foreground = $color
}

function Stop-Run([string]$msg) {
    $script:timer.Stop()
    Disarm
    $script:phase = 'idle'
    $btnRun.Content = '重新检测'
    $btnRun.IsEnabled = $true
    if ($msg) { $status.Text = $msg }
    Update-Stage
}

function Compute-Rule {
    if (-not $script:rOff -or -not $script:rOn) { return }
    if ($script:rOff.Length -ne $script:rOn.Length) {
        Set-Step '两条报文长度不一致，无法推导规则。请重试。' $Red
        return
    }
    $idx = -1
    $diffs = 0
    for ($j = 1; $j -lt $script:rOn.Length; $j++) {
        if ($script:rOff[$j] -ne $script:rOn[$j]) {
            $diffs++
            if ($idx -lt 0) { $idx = $j }
        }
    }
    if ($idx -lt 0) {
        Set-Step '两种状态下报文完全相同，认识不到这个耳机。' $Red
        return
    }
    if ($diffs -gt 1) {
        Set-Step ('两条报文有 ' + $diffs + ' 个字节不同，很可能是抓到了鼠标之类的噪声。请重试。') $Red
        Stop-Run $null
        return
    }
    # 额外校验字节：找第一个“两边相同且非 0”的字节，降低误触发
    $mi = -1; $mv = 0
    for ($j = 1; $j -lt $script:rOn.Length; $j++) {
        if ($j -eq $idx) { continue }
        if ($script:rOff[$j] -eq $script:rOn[$j] -and $script:rOff[$j] -ne 0) { $mi = $j; $mv = $script:rOff[$j]; break }
    }
    $script:rule = [pscustomobject]@{
        collectionKey = $script:colKey
        reportId      = [int]$script:rOn[0]
        matchIndex    = $mi
        matchValue    = $mv
        valueIndex    = $idx
        onValue       = [int]$script:rOn[$idx]
        offValue      = [int]$script:rOff[$idx]
    }
    $lblResult.Text = ('已识别：报文 0x{0:X2}，第 {1} 字节判断开关' -f $script:rOn[0], $idx) + [Environment]::NewLine +
                      ('关机报文：' + (Write-Hex $script:rOff 9)) + [Environment]::NewLine +
                      ('开机报文：' + (Write-Hex $script:rOn 9))
    $lblResult.Foreground = $TextCol
    $btnSave.IsEnabled = $true
    Set-Step '可以保存这台接收器的规则' $Green
    $script:phase = 'done'
    $status.Text = '已经捕获开机和关机信号。'
    Update-Stage
    $script:timer.Stop()
    Disarm
    $btnRun.IsEnabled = $true
    $btnRun.Content = '重新检测'
}

$script:timer.Add_Tick({
    if ($script:busy -or $script:cols.Count -eq 0) { return }
    $script:busy = $true
    try {
        $slice = [Diagnostics.Stopwatch]::StartNew()
        for ($polled = 0; $polled -lt $script:cols.Count -and $slice.ElapsedMilliseconds -lt 12; $polled++) {
            $c = $script:cols[$script:cursor % $script:cols.Count]
            $script:cursor++
            if ($script:phase -eq 'idle' -or $script:phase -eq 'done') { break }
            if ($c.H -eq [IntPtr]::Zero) { continue }
            $err = 0
            $r = [AFH]::HidRead($c.H, $c.Ev, $c.Len, 0, [ref]$err)
            if (-not $r) { continue }
            $c.Seen++
            $now = [Environment]::TickCount
            if ($script:phase -eq 'baseline') { continue }
            if ($script:phase -eq 'wait_off') {
                $script:rOff = $r
                $script:colKey = $c.Key
                Add-Log ('关机  ' + (Write-Hex $r 11))
                Set-Step '现在打开耳机' $TextCol
                $script:phase = 'wait_on'
                Update-Stage
                $script:phaseTick = $now
            } elseif ($script:phase -eq 'wait_on') {
                if ($c.Key -ne $script:colKey) { continue }
                if (($now - $script:phaseTick) -lt 400) { continue }
                $script:rOn = $r
                Add-Log ('开机  ' + (Write-Hex $r 11))
                Compute-Rule
            }
        }
        if ($script:phase -eq 'baseline' -and (([Environment]::TickCount) - $script:phaseTick) -ge 3000) {
            $quiet = @($script:cols | Where-Object { $_.Seen -eq 0 })
            $slice = [Diagnostics.Stopwatch]::StartNew()
        for ($polled = 0; $polled -lt $script:cols.Count -and $slice.ElapsedMilliseconds -lt 12; $polled++) {
            $c = $script:cols[$script:cursor % $script:cols.Count]
            $script:cursor++
                if ($c.Seen -gt 0) {
                    try { [void][AFH]::CloseHandle($c.Ev) } catch { }
                    try { [void][AFH]::CloseHandle($c.H) } catch { }
                    $c.H = [IntPtr]::Zero; $c.Ev = [IntPtr]::Zero
                }
            }
            if ($quiet.Count -eq 0) {
                Set-Step '所有通道都在持续发数据，无法判断。请拔掉其它 USB 设备后重试。' $Red
                Stop-Run $null
            } else {
                $script:phase = 'wait_off'
                Update-Stage
                Set-Step '现在关闭耳机' $TextCol
                $status.Text = '检测时请尽量不要操作鼠标和键盘。'
            }
        }
    } catch {
        Stop-Run ('检测中断：' + $_.Exception.Message)
    } finally { $script:busy = $false }
})

$btnRun.Add_Click({
    try {
        $script:rOff = $null; $script:rOn = $null; $script:rule = $null
        $lstLog.Items.Clear()
        $lblResult.Text = '暂无结果'
        $status.Text = '短暂观察接收器，请先保持耳机开启。'
        $lblResult.Foreground = $Muted
        $btnSave.IsEnabled = $false
        $n = Arm-All
        if ($n -eq 0) {
            Stop-Run '请重新插拔接收器后重试。'
            Set-Step '没有找到可用的接收器通道' $Red
            return
        }
        $btnRun.IsEnabled = $false
        $script:cursor = 0
        $script:phase = 'baseline'
        Update-Stage
        $script:phaseTick = [Environment]::TickCount
        Set-Step '请稍候，保持耳机开启' $Muted
        $script:timer.Start()
    } catch { Set-Step ('启动失败：' + $_.Exception.Message) $Red }
})

$btnCancel.Add_Click({
    Stop-Run '检测已取消。需要时可以重新开始。'
    Set-Step '插好接收器，并打开耳机' $TextCol
})
$btnClose.Add_Click({ $form.Close() })

$btnSave.Add_Click({
    try {
        if (-not $script:rule) { return }
        $cfg = $null
        if (Test-Path $ConfigPath) {
            try { $cfg = Get-Content -Raw -Encoding UTF8 -LiteralPath $ConfigPath | ConvertFrom-Json } catch { $cfg = $null }
        }
        $h = [ordered]@{}; $s = [ordered]@{}; $r = @(0, 1)
        if ($cfg) {
            if ($cfg.headset) { $h = [ordered]@{ id = [string]$cfg.headset.id; name = [string]$cfg.headset.name } }
            if ($cfg.speaker) { $s = [ordered]@{ id = [string]$cfg.speaker.id; name = [string]$cfg.speaker.name } }
            if ($null -ne $cfg.roles) { $r = @($cfg.roles) }
        }
        $out = [ordered]@{ headset = $h; speaker = $s; roles = $r; detector = $script:rule }
        $out | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $ConfigPath -Encoding UTF8

        $ap = 0
        if (Test-Path $PidPath) { try { $ap = [int]((Get-Content -LiteralPath $PidPath -Raw).Trim()) } catch { $ap = 0 } }
        if ($ap -gt 0 -and (Get-Process -Id $ap -ErrorAction SilentlyContinue)) {
            Stop-Process -Id $ap -Force -ErrorAction SilentlyContinue
            
        }
        Remove-Item -LiteralPath $PidPath -Force -ErrorAction SilentlyContinue
        Start-Process -FilePath 'wscript.exe' -ArgumentList ('"' + $Launch + '"') -WindowStyle Hidden
        $btnSave.IsEnabled = $false
        $status.Text = '规则已保存，后台正在启动。返回后可检查运行状态。'
        Set-Step '接收器规则已保存' $Green
    } catch { $status.Text = '保存失败：' + $_.Exception.Message }
})

$form.Add_Closed({ $script:timer.Stop(); Disarm })
if ($SmokeTest) { Enable-WindowSmokeTest $form $Screenshot }
[void]$form.ShowDialog()