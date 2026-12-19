# Detects, starts, repairs, or installs Phone Pad drivers.
# Writes a one-line result: ok | missing | broken | reboot | fail <reason>
param(
  [ValidateSet('detect-xbox', 'detect-audio', 'start', 'xbox', 'audio')]
  [string]$Action = 'start',
  [string]$SetupExe = '',
  [string]$ResultFile = ''
)

$ErrorActionPreference = 'Continue'
$log = Join-Path $env:TEMP 'PhonePad-drivers.log'

function Write-Log([string]$line) {
  $stamp = Get-Date -Format 'HH:mm:ss'
  Add-Content -Path $log -Value "$stamp $line" -ErrorAction SilentlyContinue
}

function Set-Result([string]$value) {
  Write-Log "result $Action $value"
  if ($ResultFile) {
    Set-Content -Path $ResultFile -Value $value -Encoding ascii
  }
  Write-Output $value
}

function Get-ViGEmState {
  $svc = & sc.exe query ViGEmBus 2>&1 | Out-String
  $present = $svc -match 'SERVICE_NAME:\s+ViGEmBus'
  $running = $svc -match 'RUNNING'
  $device = @(Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object {
    $_.FriendlyName -match 'Nefarius Virtual Gamepad' -or $_.InstanceId -match 'ViGEmBus|Nefarius'
  })
  $okDevice = @($device | Where-Object { $_.Status -eq 'OK' })
  $msi = $null
  foreach ($root in @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
  )) {
    if (-not (Test-Path $root)) { continue }
    Get-ChildItem $root -ErrorAction SilentlyContinue | ForEach-Object {
      $props = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
      if ($props.DisplayName -match 'ViGEm') { $msi = $_.PSChildName }
    }
  }
  [pscustomobject]@{
    Present = $present
    Running = $running
    DeviceOk = $okDevice.Count -gt 0
    DeviceCount = $device.Count
    Msi = $msi
  }
}

function Get-CableState {
  $svc = & sc.exe query VBAudioVACMME 2>&1 | Out-String
  $present = $svc -match 'SERVICE_NAME:\s+VBAudioVACMME'
  $running = $svc -match 'RUNNING'
  $device = @(Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object {
    $_.Status -eq 'OK' -and $_.FriendlyName -match 'VB-Audio Virtual Cable|CABLE Input|CABLE Output'
  })
  [pscustomobject]@{
    Present = $present
    Running = $running
    DeviceOk = $device.Count -gt 0
  }
}

function Start-PhonePadServices {
  $xbox = Get-ViGEmState
  if ($xbox.Present -and -not $xbox.Running) {
    & sc.exe start ViGEmBus | Out-Null
    Start-Sleep -Milliseconds 400
  }
  $cable = Get-CableState
  if ($cable.Present -and -not $cable.Running) {
    & sc.exe start VBAudioVACMME | Out-Null
    Start-Sleep -Milliseconds 400
  }
  Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object {
    ($_.FriendlyName -match 'Nefarius Virtual Gamepad|VB-Audio Virtual Cable|CABLE Input|CABLE Output') -and
    $_.Status -ne 'OK'
  } | ForEach-Object {
    Enable-PnpDevice -InstanceId $_.InstanceId -Confirm:$false -ErrorAction SilentlyContinue
  }
}

function Test-XboxReady {
  Start-PhonePadServices
  $state = Get-ViGEmState
  return $state.Present -and $state.Running
}

function Test-AudioReady {
  Start-PhonePadServices
  $state = Get-CableState
  return $state.DeviceOk
}

function Invoke-ViGEmSetup([string]$exe) {
  if (-not (Test-Path $exe)) { return 2 }
  Write-Log "ViGEm quiet $exe"
  $proc = Start-Process -FilePath $exe -ArgumentList @('/quiet', '/norestart') -Wait -PassThru
  Write-Log "ViGEm quiet exit $($proc.ExitCode)"
  return $proc.ExitCode
}

function Repair-Xbox([string]$exe) {
  $state = Get-ViGEmState
  if ($state.Msi) {
    Write-Log "remove leftover msi $($state.Msi)"
    $removed = Start-Process -FilePath msiexec.exe -ArgumentList "/x $($state.Msi) /qn /norestart" -Wait -PassThru
    Write-Log "msiexec remove exit $($removed.ExitCode)"
  }
  Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object {
    $_.FriendlyName -match 'Nefarius Virtual Gamepad' -or $_.InstanceId -match 'ViGEmBus'
  } | ForEach-Object {
    Write-Log "remove device $($_.InstanceId)"
    & pnputil.exe /remove-device $_.InstanceId | Out-Null
  }
  if ($exe -and (Test-Path $exe)) {
    [void](Invoke-ViGEmSetup $exe)
  }
  Start-PhonePadServices
}

switch ($Action) {
  'detect-xbox' {
    if (Test-XboxReady) { Set-Result 'ok'; exit 0 }
    $state = Get-ViGEmState
    if ($state.Present -or $state.Msi -or $state.DeviceCount -gt 0) { Set-Result 'broken'; exit 1 }
    Set-Result 'missing'; exit 1
  }
  'detect-audio' {
    if (Test-AudioReady) { Set-Result 'ok'; exit 0 }
    $state = Get-CableState
    if ($state.Present) { Set-Result 'broken'; exit 1 }
    Set-Result 'missing'; exit 1
  }
  'start' {
    Start-PhonePadServices
    $xbox = Test-XboxReady
    $audio = Test-AudioReady
    if ($xbox -and $audio) { Set-Result 'ok'; exit 0 }
    if ($xbox) { Set-Result 'xbox'; exit 0 }
    if ($audio) { Set-Result 'audio'; exit 0 }
    Set-Result 'missing'; exit 1
  }
  'xbox' {
    if (Test-XboxReady) { Set-Result 'ok'; exit 0 }
    Repair-Xbox $SetupExe
    if (Test-XboxReady) { Set-Result 'ok'; exit 0 }
    $state = Get-ViGEmState
    if ($state.Present -and -not $state.Running) { Set-Result 'fail The Xbox driver is installed but Windows did not start it.'; exit 1 }
    Set-Result 'fail The Xbox driver did not finish installing.'; exit 1
  }
  'audio' {
    if (Test-AudioReady) { Set-Result 'ok'; exit 0 }
    Start-PhonePadServices
    if (Test-AudioReady) { Set-Result 'ok'; exit 0 }
    Set-Result 'broken'; exit 1
  }
}
