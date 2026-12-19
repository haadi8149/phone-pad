# Removes everything Phone Pad installed: virtual Xbox driver, virtual audio
# cable, certificates, and app settings. Restores a real playback device first.
$ErrorActionPreference = 'Continue'
$log = Join-Path $env:TEMP 'PhonePad-uninstall.log'
function Write-Log([string]$line) {
  $stamp = Get-Date -Format 'HH:mm:ss'
  Add-Content -Path $log -Value "$stamp $line" -ErrorAction SilentlyContinue
}
Set-Content -Path $log -Value "Phone Pad uninstall $(Get-Date -Format o)" -ErrorAction SilentlyContinue

function Invoke-PnP([string[]]$PnPArgs) {
  $out = & pnputil.exe @PnPArgs 2>&1 | Out-String
  Write-Log ("pnputil " + ($PnPArgs -join ' ') + " -> " + ($out -replace '\s+', ' ').Trim())
  return $out
}

Get-Process | Where-Object { $_.ProcessName -match '^(phone_pad|VBCABLE_Setup|VBCABLE_Setup_x64)$' } |
  Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 1

$pad = Join-Path $env:LOCALAPPDATA 'PhonePad'
$svv = Join-Path $pad 'SoundVolumeView.exe'

function Test-VirtualAudio([string]$text) {
  return $text -match 'CABLE|VB-Audio|vb-audio'
}

function Restore-PhysicalAudio {
  if (-not (Test-Path $svv)) { Write-Log 'no sound tool, skip restore'; return }
  $csv = Join-Path $env:TEMP 'phonepad-uninstall-audio.csv'
  & $svv /scomma $csv 2>$null | Out-Null
  if (-not (Test-Path $csv)) { return }
  $rows = @(Import-Csv $csv | Where-Object { $_.Type -eq 'Device' })
  $cableDefault = $false
  $speaker = $null
  $headphone = $null
  $other = $null
  foreach ($row in $rows) {
    $name = [string]$row.Name
    $device = [string]$row.'Device Name'
    $dir = [string]$row.Direction
    $roles = "$( $row.Default ) $( $row.'Default Multimedia' ) $( $row.'Default Communications' )"
    $id = [string]$row.'Command-Line Friendly ID'
    if ($dir -ne 'Render') { continue }
    if ((Test-VirtualAudio $name) -or (Test-VirtualAudio $device)) {
      if ($roles -match 'Render') { $cableDefault = $true }
      continue
    }
    if ($name -match 'NVIDIA|HDMI|Display|Monitor|PHL' -or $device -match 'NVIDIA|HDMI|Display') { continue }
    $blob = "$name $device"
    if ($blob -match 'headphone|headset|earphone|buds') { if (-not $headphone) { $headphone = $id } }
    elseif ($blob -match 'speaker') { if (-not $speaker) { $speaker = $id } }
    elseif (-not $other) { $other = $id }
  }
  $target = $headphone
  if (-not $target) { $target = $speaker }
  if (-not $target) { $target = $other }
  if ($cableDefault -and $target) {
    Write-Log "restore playback $target"
    & $svv /SetDefault $target all 2>$null | Out-Null
  }
}

Restore-PhysicalAudio

function Get-PhonePadDevices {
  @(Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object {
    $name = [string]$_.FriendlyName
    $id = [string]$_.InstanceId
    ($name -match 'VB-Audio|CABLE Input|CABLE Output|CABLE In 16|Nefarius Virtual Gamepad') -or
      ($id -match 'VBAudioVAC|ViGEm|Nefarius') -or
      ($id -match '^USB\\VID_045E&PID_028E\\\d+$')
  })
}

function Remove-PhonePadDevices {
  $devices = @(Get-PhonePadDevices)
  Write-Log ("devices " + $devices.Count)
  foreach ($device in $devices) {
    Invoke-PnP @('/remove-device', $device.InstanceId) | Out-Null
  }
}

Remove-PhonePadDevices

foreach ($svc in @('ViGEmBus', 'VBAudioVACMME')) {
  & sc.exe stop $svc 2>&1 | Out-Null
  $deleted = & sc.exe delete $svc 2>&1 | Out-String
  Write-Log ("service $svc " + ($deleted -replace '\s+', ' ').Trim())
}

$uninstallRoots = @(
  'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
  'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
)
foreach ($root in $uninstallRoots) {
  if (-not (Test-Path $root)) { continue }
  Get-ChildItem $root -ErrorAction SilentlyContinue | ForEach-Object {
    $props = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
    if ($props.DisplayName -notmatch 'ViGEm') { return }
    $code = $_.PSChildName
    if ($code -notmatch '^\{[0-9A-Fa-f-]+\}$') { return }
    Write-Log "msiexec /x $code"
    $proc = Start-Process -FilePath msiexec.exe -ArgumentList "/x $code /qn /norestart" -Wait -PassThru
    Write-Log "msiexec exit $($proc.ExitCode)"
  }
}

Remove-PhonePadDevices

function Remove-MatchingDrivers([string[]]$Needles) {
  $text = Invoke-PnP @('/enum-drivers')
  $blocks = $text -split '(?=Published Name:\s+)'
  foreach ($block in $blocks) {
    $hit = $false
    foreach ($needle in $Needles) {
      if ($block -match [regex]::Escape($needle)) { $hit = $true; break }
    }
    if (-not $hit) { continue }
    if ($block -match 'Published Name:\s+(oem\d+\.inf)') {
      Invoke-PnP @('/delete-driver', $Matches[1], '/uninstall', '/force') | Out-Null
    }
  }
}

$needles = @('vigembus', 'Nefarius', 'vbMmeCable', 'vbmmecable', 'VBAudio', 'VB-Audio')
foreach ($pass in 1..3) {
  Write-Log "driver pass $pass"
  Remove-MatchingDrivers $needles
  Remove-PhonePadDevices
}

$categoryRoot = 'HKLM:\SYSTEM\CurrentControlSet\Control\MediaCategories'
foreach ($guid in @(
  '{B961F7FC-8C2D-4378-9DA3-5A3A89511B74}',
  '{B961F7FD-8C2D-4378-9DA3-5A3A89511B74}',
  '{B961F7FD-8C2D-4378-9DA3-5A3A89511B75}'
)) {
  $key = Join-Path $categoryRoot $guid
  if (Test-Path $key) {
    Remove-Item $key -Recurse -Force -ErrorAction SilentlyContinue
    Write-Log "removed category $guid"
  }
}

foreach ($store in @('Cert:\CurrentUser\My', 'Cert:\LocalMachine\My')) {
  Get-ChildItem $store -ErrorAction SilentlyContinue |
    Where-Object { $_.FriendlyName -eq 'PhonePad' -or $_.Subject -match 'CN=PhonePad' } |
    ForEach-Object {
      Write-Log "remove cert $($_.Thumbprint)"
      Remove-Item $_.PSPath -Force -ErrorAction SilentlyContinue
    }
}

foreach ($dir in @(
  $pad,
  (Join-Path $env:APPDATA 'Phone Pad'),
  (Join-Path $env:APPDATA 'com.phonepad')
)) {
  if (Test-Path $dir) {
    Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
    Write-Log "removed $dir"
  }
}

& net.exe stop Audiosrv /y 2>&1 | Out-Null
& net.exe start AudioEndpointBuilder 2>&1 | Out-Null
& net.exe start Audiosrv 2>&1 | Out-Null
Write-Log 'done'
exit 0
