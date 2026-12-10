#requires -version 5
<#
  AudioFollowHeadset - settings GUI
  Lets the user pick which playback device is "normal" (headset powered off)
  and which one is used when the headset powers on.
#>
param([switch]$SmokeTest, [string]$Screenshot = '')

$ErrorActionPreference = 'Stop'

$Root       = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
$Bin        = Join-Path $Root 'bin'
$Agent      = Join-Path $Bin 'AudioFollowHeadset.ps1'
$Launch     = Join-Path $Bin 'launch.vbs'
$ConfigPath = Join-Path $Root 'config.json'
$StatePath  = Join-Path $Root 'state.json'
$LogPath    = Join-Path $Root 'logs\agent.log'
$PidPath    = Join-Path $Root 'logs\agent.pid'
$NativeLib  = Join-Path $Root 'lib\AfhNative.cs'

Add-Type -TypeDefinition ([System.IO.File]::ReadAllText($NativeLib, [System.Text.Encoding]::UTF8))

$RenderKey = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Render'

# ---------------------------------------------------------------- helpers
function Get-DeviceList {
    $list = @()
    foreach ($k in (Get-ChildItem $RenderKey -ErrorAction SilentlyContinue)) {
        $p = Get-ItemProperty (Join-Path $k.PSPath 'Properties') -ErrorAction SilentlyContinue
        $name = $p.'{b3f8fa53-0004-438e-9003-51a46e139bfc},6'
        if (-not $name) { continue }
        $state = (Get-ItemProperty $k.PSPath -ErrorAction SilentlyContinue).DeviceState
        $base = ($state -band 0xF)
        $stateText = switch ($base) {
            1 { '已连接' }
            2 { '已禁用' }
            4 { '未插入' }
            8 { '已拔出' }
            default { '未知' }
        }
        $list += [pscustomobject]@{
            Id    = '{0.0.0.00000000}.' + $k.PSChildName
            Name  = $name
            State = $state
            Active = (($state -band 1) -ne 0)
            Text  = ($name + '   [' + $stateText + ']')
        }
    }
    return ($list | Sort-Object @{ Expression = { if ($_.Active) { 0 } else { 1 } } }, Name)
}

function Get-Config {
    $c = [pscustomobject]@{
        headset = [pscustomobject]@{ id = ''; name = '' }
        speaker = [pscustomobject]@{ id = ''; name = '' }
        roles   = @(0, 1)
    }
    if (Test-Path $ConfigPath) {
        try {
            $raw = Get-Content -Raw -Encoding UTF8 -LiteralPath $ConfigPath | ConvertFrom-Json
            if ($raw.headset) { $c.headset = $raw.headset }
            if ($raw.speaker) { $c.speaker = $raw.speaker }
            if ($null -ne $raw.roles) { $c.roles = @($raw.roles | ForEach-Object { [int]$_ }) }
        } catch { }
    }
    return $c
}

function Save-Config($c) {
    $o = [ordered]@{
        headset = [ordered]@{ id = [string]$c.headset.id; name = [string]$c.headset.name }
        speaker = [ordered]@{ id = [string]$c.speaker.id; name = [string]$c.speaker.name }
        roles   = @($c.roles)
    }
    if (Test-Path -LiteralPath $ConfigPath) {
        $previous = Get-Content -Raw -Encoding UTF8 -LiteralPath $ConfigPath | ConvertFrom-Json
        foreach ($property in $previous.PSObject.Properties) {
            if (-not $o.Contains($property.Name)) { $o[$property.Name] = $property.Value }
        }
    }
    $temporary = $ConfigPath + '.' + [guid]::NewGuid() + '.tmp'
    try {
        $o | ConvertTo-Json -Depth 16 | Set-Content -LiteralPath $temporary -Encoding UTF8
        if (Test-Path -LiteralPath $ConfigPath) {
            [IO.File]::Replace($temporary, $ConfigPath, [NullString]::Value)
        } else {
            [IO.File]::Move($temporary, $ConfigPath)
        }
    } finally {
        if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary }
    }
}

function Get-AgentPid {
    if (-not (Test-Path $PidPath)) { return 0 }
    try {
        $v = (Get-Content -LiteralPath $PidPath -Raw).Trim()
        if (-not $v) { return 0 }
        return [int]$v
    } catch { return 0 }
}

function Test-AgentRunning {
    $ap = Get-AgentPid
    if ($ap -le 0) { return $false }
    return [bool](Get-Process -Id $ap -ErrorAction SilentlyContinue)
}

function Stop-Agent {
    $agentPid = Get-AgentPid
    if ($agentPid -gt 0 -and (Get-Process -Id $agentPid -ErrorAction SilentlyContinue)) {
        Stop-Process -Id $agentPid -Force
    }
    if (Test-Path -LiteralPath $PidPath) { Remove-Item -LiteralPath $PidPath -Force }
}
function Get-NameOfId([string]$id) {
    if (-not $id) { return '' }
    $hit = $script:nameById[$id]
    if ($hit) { return $hit }
    foreach ($k in (Get-ChildItem $RenderKey -ErrorAction SilentlyContinue)) {
        if (('{0.0.0.00000000}.' + $k.PSChildName) -eq $id) {
            $p = Get-ItemProperty (Join-Path $k.PSPath 'Properties') -ErrorAction SilentlyContinue
            $nm = [string]$p.'{b3f8fa53-0004-438e-9003-51a46e139bfc},6'
            if ($nm) { $script:nameById[$id] = $nm }
            return $nm
        }
    }
    return ''
}

function Get-EffectiveRoles {
    if ($chkComms.IsChecked) { return @(0, 1, 2) }
    return @(0, 1)
}

function Set-DefaultDevice([string]$Id, [int[]]$Roles = @(0, 1)) {
    $errs = @()
    foreach ($r in $Roles) {
        $hr = [AFH]::SetDefault($Id, $r)
        if ($hr -ne 0) { $errs += ('role ' + $r + ' hr=0x' + ('{0:X8}' -f $hr)) }
    }
    return $errs
}

function Get-AutostartEntry {
    $startup = [Environment]::GetFolderPath('Startup')
    $vbs = Join-Path $startup 'AudioFollowHeadset.vbs'
    if (Test-Path $vbs) { return 'startup' }
    try {
        $v = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'AudioFollowHeadset' -ErrorAction SilentlyContinue
        if ($v) { return 'runkey' }
    } catch { }
    return ''
}

function Enable-Autostart {
    $startup = [Environment]::GetFolderPath('Startup')
    $vbs = Join-Path $startup 'AudioFollowHeadset.vbs'
    $body = @('CreateObject("WScript.Shell").Run """' + $Launch + '""", 0, False')
    try {
        Set-Content -LiteralPath $vbs -Value $body -Encoding Default -ErrorAction Stop
        return $true
    } catch { }
    try {
        New-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'AudioFollowHeadset' `
            -Value ('wscript.exe "' + $Launch + '"') -PropertyType String -Force -ErrorAction Stop | Out-Null
        return $true
    } catch { return $false }
}

function Disable-Autostart {
    $startup = [Environment]::GetFolderPath('Startup')
    $vbs = Join-Path $startup 'AudioFollowHeadset.vbs'
    if (Test-Path $vbs) { Remove-Item -LiteralPath $vbs -Force -ErrorAction SilentlyContinue }
    try {
        Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'AudioFollowHeadset' -Force -ErrorAction SilentlyContinue
    } catch { }
}

function Get-LastEventLine {
    if (-not (Test-Path $LogPath)) { return '' }
    try { $len = (Get-Item -LiteralPath $LogPath -ErrorAction Stop).Length } catch { return $script:lastEventLine }
    if ($len -eq $script:lastLogLen) { return $script:lastEventLine }
    $script:lastLogLen = $len
    $lines = Get-Content -LiteralPath $LogPath -Encoding UTF8 -Tail 40 -ErrorAction SilentlyContinue
    $hit = $lines | Where-Object { $_ -match 'EVENT|SET ' } | Select-Object -Last 1
    $script:lastEventLine = if ($hit) { $hit.Trim() } else { '' }
    return $script:lastEventLine
}


. (Join-Path $Bin 'WindowSupport.ps1')
$form = Open-WindowMarkup (Join-Path $Bin 'SettingsWindow.xaml')
foreach ($name in @('cmbSpeaker','cmbHeadset','chkOnlyActive','chkAuto','chkComms','btnRefresh','btnAdapt',
                    'btnApply','btnTestH','btnTestS','btnToggle','btnLog','lblAgent','lblDefault',
                    'lblLink','lblEvent','stateDot','status')) {
    Set-Variable -Name $name -Value $form.FindName($name)
}

$script:devices = @()
$script:nameById = @{}
$script:lastEventLine = ''
$script:lastLogLen = -1
$script:requestedStart = $null
$script:refreshing = $false
$script:selections = @{}

function Update-Buttons {
    $speaker = $cmbSpeaker.SelectedIndex
    $headset = $cmbHeadset.SelectedIndex
    $pending = $null -ne $script:requestedStart
    $btnApply.IsEnabled = !$pending -and $speaker -ge 0 -and $headset -ge 0 -and $speaker -ne $headset
    $btnTestS.IsEnabled = $speaker -ge 0 -and $script:devices[$speaker].Active
    $btnTestH.IsEnabled = $headset -ge 0 -and $script:devices[$headset].Active
    $btnToggle.IsEnabled = !$pending
    $btnAdapt.IsEnabled = !$pending
}

function Refresh-Combos {
    $script:refreshing = $true
    try {
        $config = Get-Config
        $all = @(Get-DeviceList)
        $script:nameById = @{}
        foreach ($device in $all) { $script:nameById[$device.Id] = $device.Name }
        foreach ($role in @('speaker', 'headset')) {
            if (!$script:selections.ContainsKey($role)) {
                $script:selections[$role] = $config.$role
            }
        }
        $picked = @($script:selections.speaker.id, $script:selections.headset.id)
        $script:devices = @($all | Where-Object { !$chkOnlyActive.IsChecked -or $_.Active -or $_.Id -in $picked })
        $labels = @($script:devices | ForEach-Object {
            if ($_.Active) { $_.Name } else { $_.Text }
        })
        foreach ($role in @('speaker', 'headset')) {
            $combo = if ($role -eq 'speaker') { $cmbSpeaker } else { $cmbHeadset }
            $saved = $script:selections[$role]
            $combo.ItemsSource = $labels
            $match = @($script:devices | Where-Object Id -eq $saved.id)
            if (!$match -and $saved.name) { $match = @($script:devices | Where-Object Name -eq $saved.name) }
            if ($match.Count -eq 1) { $combo.SelectedIndex = [array]::IndexOf($script:devices, $match[0]) }
        }
    } finally {
        $script:refreshing = $false
        Update-Buttons
    }
}

function Update-Status {
    $running = Test-AgentRunning
    if ($null -ne $script:requestedStart) {
        if ($running) {
            $status.Text = $script:requestedStart.Success
            $script:requestedStart = $null
        } elseif ([DateTime]::UtcNow -ge $script:requestedStart.Deadline) {
            $status.Text = '后台未能启动。请查看日志。'
            $script:requestedStart = $null
        }
    }
    $pending = $null -ne $script:requestedStart
    $lblAgent.Text = if ($running) { '后台运行中' } elseif ($pending) { '正在启动' } else { '后台已停止' }
    $stateDot.Fill = if ($running) { $form.FindResource('Accent') } else { $form.FindResource('Muted') }
    $btnToggle.Content = if ($running) { '停止后台' } elseif ($pending) { '正在启动…' } else { '启动后台' }
    $id = [AFH]::GetDefaultRenderId(0)
    $name = Get-NameOfId $id
    $lblDefault.Text = if ($name) { $name } else { '暂无默认输出' }
    $lblDefault.ToolTip = $name
    $lblLink.Text = if ($running) { '等待耳机状态' } else { '' }
    if ($running -and (Test-Path -LiteralPath $StatePath)) {
        try {
            $state = Get-Content -Raw -LiteralPath $StatePath | ConvertFrom-Json
            if ($state.receiverMissing) { $lblLink.Text = '接收器已断开' }
            elseif ($state.updated) {
                $lblLink.Text = if ($state.connected) { '最近记录：耳机已开启' } else { '最近记录：耳机已关闭' }
            }
        } catch { }
    }
    $eventLine = Get-LastEventLine
    $lblEvent.Text = if ($eventLine) { $eventLine } else { '暂无切换记录' }
    Update-Buttons
}

function Start-FromWindow([string]$Success) {
    Start-Process -FilePath 'wscript.exe' -ArgumentList ('"' + $Launch + '"') -WindowStyle Hidden
    $script:requestedStart = @{ Deadline = [DateTime]::UtcNow.AddSeconds(9); Success = $Success }
    $status.Text = '正在启动自动切换…'
    Update-Status
}

function Invoke-Preview($Combo) {
    try {
        $device = $script:devices[$Combo.SelectedIndex]
        if (!$device.Active) { return }
        $errors = @(Set-DefaultDevice -Id $device.Id -Roles (Get-EffectiveRoles))
        if ($errors.Count) { $status.Text = '部分输出切换失败：' + ($errors -join '，'); return }
        Update-Status
        $status.Text = '已试切到 ' + $device.Name
    } catch { $status.Text = '试切失败：' + $_.Exception.Message }
}

$cmbSpeaker.Add_SelectionChanged({
    if (!$script:refreshing -and $cmbSpeaker.SelectedIndex -ge 0) {
        $script:selections.speaker = $script:devices[$cmbSpeaker.SelectedIndex]
        $status.Text = '有未保存的更改'
        Update-Buttons
    }
})
$cmbHeadset.Add_SelectionChanged({
    if (!$script:refreshing -and $cmbHeadset.SelectedIndex -ge 0) {
        $script:selections.headset = $script:devices[$cmbHeadset.SelectedIndex]
        $status.Text = '有未保存的更改'
        Update-Buttons
    }
})
$chkAuto.Add_Click({ $status.Text = '有未保存的更改' })
$chkComms.Add_Click({ $status.Text = '有未保存的更改' })
$chkOnlyActive.Add_Click({ try { Refresh-Combos } catch { $status.Text = $_.Exception.Message } })
$btnRefresh.Add_Click({
    try { Refresh-Combos; $status.Text = '已刷新设备列表' }
    catch { $status.Text = '无法刷新：' + $_.Exception.Message }
})
$btnTestS.Add_Click({ Invoke-Preview $cmbSpeaker })
$btnTestH.Add_Click({ Invoke-Preview $cmbHeadset })
$btnToggle.Add_Click({
    try {
        if (Test-AgentRunning) {
            Stop-Agent
            $status.Text = '自动切换已暂停'
            Update-Status
        } else { Start-FromWindow '自动切换已启动' }
    } catch { $status.Text = '操作失败：' + $_.Exception.Message }
})
$btnApply.Add_Click({
    try {
        $speaker = $script:devices[$cmbSpeaker.SelectedIndex]
        $headset = $script:devices[$cmbHeadset.SelectedIndex]
        if (!$speaker -or !$headset -or $speaker.Id -eq $headset.Id) { return }
        Save-Config ([pscustomobject]@{
            speaker = @{ id = $speaker.Id; name = $speaker.Name }
            headset = @{ id = $headset.Id; name = $headset.Name }
            roles = @(Get-EffectiveRoles)
        })
        $warning = ''
        if ($chkAuto.IsChecked) {
            if (!(Enable-Autostart)) { $warning = '，登录自启设置失败' }
        } else {
            Disable-Autostart
            if (Get-AutostartEntry) { $warning = '，登录自启关闭失败' }
        }
        Stop-Agent
        Start-FromWindow ('规则已保存，后台已启动' + $warning)
    } catch { $status.Text = '无法应用：' + $_.Exception.Message }
})
$btnAdapt.Add_Click({
    # The modal window runs a nested dispatcher on the same PowerShell thread.
    $timer.Stop()
    try { & (Join-Path $Bin 'AudioFollowHeadset.Adapter.ps1') -Owner $form }
    catch { $status.Text = '无法打开适配窗口：' + $_.Exception.Message }
    finally { $timer.Start() }
    try { Update-Status } catch { $status.Text = '无法读取后台状态' }
})
$btnLog.Add_Click({
    if (Test-Path -LiteralPath $LogPath) {
        Start-Process notepad.exe -ArgumentList ('"' + $LogPath + '"')
    } else { $status.Text = '暂无运行日志' }
})

$form.Add_Loaded({
    try {
        $chkAuto.IsChecked = [bool](Get-AutostartEntry)
        $chkComms.IsChecked = 2 -in (Get-Config).roles
        Refresh-Combos
        $status.Text = if ($btnApply.IsEnabled) { '' } else { '选择不同的输出设备，然后保存规则。' }
        Update-Status
    } catch { $status.Text = '初始化失败：' + $_.Exception.Message; if ($SmokeTest) { throw } }
})
$timer = [Windows.Threading.DispatcherTimer]::new()
$timer.Interval = [TimeSpan]::FromMilliseconds(650)
$timer.Add_Tick({ try { Update-Status } catch { $status.Text = '无法读取后台状态' } })
$form.Add_Closed({ $timer.Stop() })
$timer.Start()
if ($SmokeTest) { Enable-WindowSmokeTest $form $Screenshot }
[void]$form.ShowDialog()
