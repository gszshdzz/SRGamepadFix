#requires -Version 5.1
param([ValidateSet('Check','Install','Uninstall')] [string]$Mode = 'Check', [string]$InstallDir)
$ErrorActionPreference = 'Stop'
$name = 'SRGamepadFix'
$folder = if ($InstallDir) { [IO.Path]::GetFullPath($InstallDir) } else { Join-Path ([Environment]::GetFolderPath('ProgramFiles')) $name }
$exe = Join-Path $folder "$name.exe"
$source = Join-Path $PSScriptRoot "$name.exe"
$user = [Security.Principal.WindowsIdentity]::GetCurrent()
if (![Environment]::Is64BitProcess) { throw 'Use 64-bit PowerShell.' }
$admin = [Security.Principal.WindowsBuiltInRole]::Administrator
if ($Mode -ne 'Check' -and !([Security.Principal.WindowsPrincipal]$user).IsInRole($admin)) {
    throw 'Run PowerShell as administrator under the account that plays the game.'
}

$service = New-Object -ComObject Schedule.Service
$service.Connect()
$root = $service.GetFolder('\')
if ($Mode -eq 'Uninstall') {
    $task = $root.GetTask($name).Definition
    if ($task.RegistrationInfo.Source -ne $name -or $task.Actions.Count -ne 1 -or $task.Actions.Item(1).Path -ne $exe) {
        throw 'Unrecognized task. Nothing changed.'
    }
    $root.DeleteTask($name, 0)
    "Task removed. You can now remove $folder."
    return
}

if (!(Test-Path -LiteralPath $source -PathType Leaf)) { throw "Missing $source" }
$config = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'Profile.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$checks = $config.CheckAtMs
if ($checks.Count -ne 3) { throw 'CheckAtMs must contain three times.' }
$previous = 0
foreach ($ms in $checks) {
    if ($ms -notmatch '\A[1-9][0-9]{0,3}\z' -or [int]$ms -le $previous -or [int]$ms -gt 2000) {
        throw 'CheckAtMs must be increasing integers in 1-2000.'
    }
    $previous = [int]$ms
}
if ($config.SendDelayMs -notmatch '\A([1-9][0-9]{0,2}|1000)\z') { throw 'SendDelayMs must be 1-1000.' }
foreach ($value in $config.Process,$config.Window) {
    if ($value -isnot [string] -or $value -notmatch '\A[\w .-]{1,128}\z') { throw 'Invalid process or window class.' }
}
$log = 'Microsoft-Windows-Kernel-PnP/Device Management'
if (!(Get-WinEvent -ListLog $log).IsEnabled) { throw "Log is disabled: $log" }

function Get-DeviceValue($device, $key) {
    (Get-PnpDeviceProperty -InstanceId $device -KeyName "DEVPKEY_Device_$key" -ErrorAction SilentlyContinue).Data
}

function Get-WirelessPad {
    $pattern = '^USB\\(VID_[0-9A-F]{4}&PID_[0-9A-F]{4})\\([0-9A-F&]{3,80})$'
    $history = Get-PnpDevice | Where-Object { !$_.Present -and $_.InstanceId -match $pattern }
    $pads = Get-PnpDevice -PresentOnly -Class HIDClass | Where-Object { $_.Status -eq 'OK' -and $_.HardwareID -contains 'HID_DEVICE_SYSTEM_GAME' }
    foreach ($pad in $pads) {
        $usb = $pad.InstanceId
        for ($i = 0; $i -lt 4 -and $usb -and $usb -notmatch $pattern; $i++) { $usb = Get-DeviceValue $usb Parent }
        if (!$usb -or $usb -notmatch $pattern) { continue }
        $model, $suffix = $Matches[1], $Matches[2]
        $arrival = Get-DeviceValue $usb LastArrivalDate
        $location = @(Get-DeviceValue $usb LocationPaths)[0]
        if (!$location -or !$arrival) { continue }
        $pairs = @(foreach ($old in $history.InstanceId) {
            if ($old -notlike "*\$suffix" -or $old -eq $usb) { continue }
            if ((Get-DeviceValue $old LocationPaths) -notcontains $location) { continue }
            $removed = Get-DeviceValue $old LastRemovalDate
            if ($removed -and $removed -le $arrival -and ($arrival - $removed).TotalMilliseconds -le 2000) { $old }
        })
        if ($pairs.Count -eq 1) {
            [pscustomobject]@{ Name=(Get-PnpDevice -InstanceId $usb).FriendlyName; Location=$location; Standby=$pairs[0]; Active=$usb; Model=$model }
        }
    }
}

$choices = @(Get-WirelessPad)
if (!$choices.Count) { throw 'No compatible wireless transition found. Leave the receiver plugged in, turn the controller off, then on and retry.' }
for ($i = 0; $i -lt $choices.Count; $i++) { Write-Host "[$($i+1)] $($choices[$i].Name)  $($choices[$i].Location)" }
$number = if ($choices.Count -eq 1) { 1 } else { [int](Read-Host 'Select controller number') }
if ($number -lt 1 -or $number -gt $choices.Count) { throw 'Invalid selection.' }
$selected = $choices[$number-1]
$id = $selected.Standby
$query = "*[System[EventID=1010] and EventData[Data[@Name='DeviceInstanceId']='$id']]"
$xml = [Security.SecurityElement]::Escape($query)
$task = $service.NewTask(0)
$task.RegistrationInfo.Source = $name
$task.Principal.UserId = $user.User.Value
$task.Principal.LogonType = 3 # InteractiveToken
$task.Principal.RunLevel = 1 # HighestAvailable
$task.Settings.MultipleInstances = 2 # IgnoreNew
$task.Settings.AllowDemandStart = $false
$task.Settings.DisallowStartIfOnBatteries = $false
$task.Settings.StopIfGoingOnBatteries = $false
$task.Settings.ExecutionTimeLimit = 'PT10S'
$trigger = $task.Triggers.Create(0) # Event
$trigger.Subscription = "<QueryList><Query Id='0' Path='$log'><Select Path='$log'>$xml</Select></Query></QueryList>"
$action = $task.Actions.Create(0) # Exec
$action.Path = $exe
$action.Arguments = '"{0}" "{1}" {2} {3} {4} {5} {6}' -f $config.Process,$config.Window,$id.Split('\')[1],$selected.Model,$id.Split('\')[-1],($checks -join ','),$config.SendDelayMs
$null = $root.RegisterTaskDefinition($name, $task, 1, $user.User.Value, $null, 3) # Validate only
if ($Mode -eq 'Check') {
    $hit = Get-WinEvent -FilterXml ([xml]$trigger.Subscription) -MaxEvents 1 -ErrorAction SilentlyContinue
    "Task validated. Matching prior event: $([bool]$hit). No changes made."
    return
}

if ($root.GetTasks(1) | Where-Object Name -eq $name) { throw "Task already exists: $name" }
if (Test-Path -LiteralPath $folder) {
    if (((Get-Item -LiteralPath $folder -Force).Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        (Get-ChildItem -LiteralPath $folder -Force)) { throw 'Use an empty, dedicated local directory.' }
} else { $null = New-Item -ItemType Directory -Path $folder }
[IO.File]::Copy($source, $exe, $false)
$null = $root.RegisterTaskDefinition($name, $task, 2, $user.User.Value, $null, 3) # Create only
"Installed $name. Keep the receiver on this USB port."
