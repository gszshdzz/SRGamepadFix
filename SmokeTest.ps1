# Run from Windows PowerShell. No game or installed task required.
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Setup.ps1') Check
if ((Start-Process $source -PassThru -Wait).ExitCode -ne 2) { throw 'Unexpected no-argument result' }

# Simulate readiness at each slot and a device that stays offline.
$program = [Reflection.Assembly]::LoadFile($source).GetType('SRGamepadFix')
foreach ($readyOn in 1,2,3,4) {
    $samples = [Collections.Generic.List[long]]::new()
    $probe = [Func[bool]]{
        $samples.Add([DateTime]::UtcNow.ToFileTimeUtc())
        return $samples.Count -eq $readyOn
    }
    $start = [DateTime]::UtcNow.ToFileTimeUtc()
    $parameters = @($start, [int[]]$config.CheckAtMs, [int]$config.SendDelayMs, $probe)
    $detected = $program.InvokeMember('WaitForReady', 'Static,NonPublic,InvokeMethod', $null, $null, $parameters)
    $end = [DateTime]::UtcNow.ToFileTimeUtc()
    if ($samples.Count -ne [Math]::Min($readyOn,3)) { throw 'Unexpected number of checks' }
    for ($i = 0; $i -lt $samples.Count; $i++) {
        $ms = ($samples[$i] - $start) / 10000
        if ($ms -lt $config.CheckAtMs[$i] - 15 -or $ms -gt $config.CheckAtMs[$i] + 150) { throw "Unexpected check at $ms ms" }
    }
    if ($readyOn -gt 3) {
        if ($detected -ne 0) { throw 'Offline device reported ready' }
    } elseif ($detected -lt $samples[-1] -or ($end - $detected) / 10000 -lt $config.SendDelayMs - 15) {
        throw 'Missing delay after detection'
    }
}
'PASS: readiness at each slot, post-detection delay and offline timeout.'

Add-Type -ReferencedAssemblies System.Windows.Forms -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Windows.Forms;
public class Receiver : NativeWindow {
    public int Count;
    public string Path;
    public Receiver() { CreateHandle(new CreateParams()); }
    protected override void WndProc(ref Message m) {
        if (m.Msg == 0x219 && m.WParam == (IntPtr)0x8000 && m.LParam != IntPtr.Zero) {
            IntPtr p = m.LParam;
            int size = Marshal.ReadInt32(p);
            if (size >= 30 && size <= 4096 && Marshal.ReadInt32(p,4) == 5 && Marshal.ReadInt32(p,8) == 0 &&
                (Guid)Marshal.PtrToStructure(p+12,typeof(Guid)) == new Guid("4d1e55b2-f16f-11cf-88cb-001111000030")) {
                Path = Marshal.ReadByte(p,29) == 0 ? Marshal.PtrToStringUni(p+28,(size-28)/2) : Marshal.PtrToStringAnsi(p+28,size-28);
                Count++;
            }
        }
        base.WndProc(ref m);
    }
}
'@
$window = [Receiver]::new()
try {
    $job = Start-Job -ArgumentList $source,$window.Handle.ToInt64(),$selected -ScriptBlock {
        param($exe,$handle,$pad)
        $ErrorActionPreference = 'Stop'
        $type = [Reflection.Assembly]::LoadFile($exe).GetType('SRGamepadFix')
        function Invoke-PadMethod([string]$name, [object[]]$parameters) {
            $type.InvokeMember($name, 'Static,NonPublic,InvokeMethod', $null, $null, $parameters)
        }
        $node = Invoke-PadMethod Locate @($pad.Active,0)
        $standby = Invoke-PadMethod Locate @($pad.Standby,1)
        if ((Invoke-PadMethod Strings @($standby,37)) -notcontains $pad.Location) { throw 'Port mismatch' }
        $gap = (Invoke-PadMethod Time @($node,102)) - (Invoke-PadMethod Time @($standby,103))
        if ($gap -lt 0 -or $gap -gt 20000000) { throw 'Not a wireless transition' }
        $path = Invoke-PadMethod PadPath @($node,$pad.Model)
        if (!$path) { throw 'No gamepad interface' }
        if ((Invoke-PadMethod Notify @([IntPtr]$handle,$path)) -ne 0) { throw 'Send failed' }
        $path
    }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    while ($job.State -eq 'Running' -and $timer.Elapsed.TotalSeconds -lt 15) {
        [Windows.Forms.Application]::DoEvents()
        Start-Sleep -Milliseconds 10
    }
    if ($job.State -eq 'Running') { Stop-Job $job; throw 'Receiver timed out' }
    $expected = Receive-Job $job -Wait -AutoRemoveJob
    if ($window.Count -ne 1 -or $window.Path.TrimEnd([char]0) -cne $expected) { throw 'Message mismatch' }
    'PASS: one cross-process HID notification with the live controller path.'
} finally { $window.DestroyHandle() }
