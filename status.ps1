#requires -version 5
<#
  status.ps1 - show agent state, current default devices and recent log lines.
#>
$ErrorActionPreference = 'SilentlyContinue'

$Root    = Split-Path -Parent $MyInvocation.MyCommand.Path
$PidFile = Join-Path $Root 'logs\agent.pid'
$LogFile = Join-Path $Root 'logs\agent.log'
$State   = Join-Path $Root 'state.json'

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ST
{
    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    public class MMDeviceEnumeratorComObject { }
    [Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IMMDeviceEnumerator
    {
        int EnumAudioEndpoints(int dataFlow, int stateMask, out IntPtr devices);
        int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice endpoint);
    }
    [Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    public interface IMMDevice
    {
        int Activate(ref Guid iid, int clsCtx, IntPtr activationParams, [MarshalAs(UnmanagedType.IUnknown)] out object iface);
        int OpenPropertyStore(int access, out IntPtr properties);
        int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
        int GetState(out int state);
    }
    public static string GetDefaultRenderId(int role)
    {
        try
        {
            IMMDeviceEnumerator en = (IMMDeviceEnumerator)(new MMDeviceEnumeratorComObject());
            IMMDevice dev;
            if (en.GetDefaultAudioEndpoint(0, role, out dev) != 0) return null;
            string id;
            if (dev.GetId(out id) != 0) return null;
            return id;
        }
        catch { return null; }
    }
}
'@

Write-Output '=== agent ==='
if (Test-Path $PidFile) {
    $agentPid = (Get-Content -LiteralPath $PidFile -Raw).Trim()
    $p = Get-Process -Id ([int]$agentPid) -ErrorAction SilentlyContinue
    if ($p) { Write-Output ('running, pid ' + $agentPid) }
    else { Write-Output ('not running (stale pid ' + $agentPid + ')') }
} else {
    Write-Output 'no pid file - agent not started'
}

Write-Output ''
Write-Output '=== state.json ==='
if (Test-Path $State) { Get-Content -LiteralPath $State } else { Write-Output '(none)' }

Write-Output ''
Write-Output '=== default playback devices ==='
$render = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Render'
$names = @{}
foreach ($k in (Get-ChildItem $render -ErrorAction SilentlyContinue)) {
    $p = Get-ItemProperty (Join-Path $k.PSPath 'Properties') -ErrorAction SilentlyContinue
    $n = $p.'{b3f8fa53-0004-438e-9003-51a46e139bfc},6'
    if ($n) { $names['{0.0.0.00000000}.' + $k.PSChildName] = $n }
}
$roleName = @{ 0 = 'console  '; 1 = 'multimedia'; 2 = 'comms    ' }
foreach ($r in 0, 1, 2) {
    $id = [ST]::GetDefaultRenderId($r)
    $label = '?'
    if ($id -and $names.ContainsKey($id)) { $label = $names[$id] }
    Write-Output ('  ' + $roleName[$r] + ' : ' + $label)
}

Write-Output ''
Write-Output '=== last 12 log lines ==='
if (Test-Path $LogFile) { Get-Content -LiteralPath $LogFile -Tail 12 } else { Write-Output '(no log yet)' }
