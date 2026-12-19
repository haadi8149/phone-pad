# Removes everything Phone Pad installed: virtual Xbox driver, virtual audio
# cable, certificates, helper processes, and leftover folders.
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

Get-Process | Where-Object {
  $_.ProcessName -match '^(phone_pad|VBCABLE_Setup|VBCABLE_Setup_x64|cloudflared|ViGEmBusSetup)$'
} | Stop-Process -Force -ErrorAction SilentlyContinue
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
    ($name -match 'VB-Audio|CABLE Input|CABLE Output|CABLE In 16|Nefarius Virtual Gamepad|ViGEm') -or
      ($id -match 'VBAudioVAC|ViGEm|Nefarius') -or
      ($id -match '^USB\\VID_045E&PID_028E\\')
  })
}

function Remove-PhonePadDevices {
  $devices = @(Get-PhonePadDevices)
  Write-Log ("devices " + $devices.Count)
  foreach ($device in $devices) {
    Invoke-PnP @('/remove-device', $device.InstanceId) | Out-Null
    Disable-PnpDevice -InstanceId $device.InstanceId -Confirm:$false -ErrorAction SilentlyContinue
    & pnputil.exe /remove-device $device.InstanceId 2>&1 | Out-Null
  }
}

function Get-ViGEmProducts {
  $found = @()
  foreach ($root in @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'
  )) {
    if (-not (Test-Path $root)) { continue }
    Get-ChildItem $root -ErrorAction SilentlyContinue | ForEach-Object {
      $props = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
      $name = [string]$props.DisplayName
      $publisher = [string]$props.Publisher
      if ($name -match 'ViGEm|Nefarius Virtual Gamepad' -or $publisher -match 'Nefarius') {
        $found += [pscustomobject]@{ Code = $_.PSChildName; Name = $name; Uninstall = [string]$props.UninstallString }
      }
    }
  }
  return $found
}

function Uninstall-ViGEmProducts {
  foreach ($product in @(Get-ViGEmProducts)) {
    $code = $product.Code
    Write-Log "remove product $($product.Name) $code"
    if ($code -match '^\{[0-9A-Fa-f-]+\}$') {
      $proc = Start-Process -FilePath msiexec.exe -ArgumentList "/x $code /qn /norestart" -Wait -PassThru
      Write-Log "msiexec exit $($proc.ExitCode)"
    } elseif ($product.Uninstall) {
      Write-Log "uninstall string $($product.Uninstall)"
    }
  }
  $setup = @(
    (Join-Path $pad 'ViGEmBusSetup.exe'),
    (Join-Path ${env:ProgramFiles} 'Phone Pad\setup\ViGEmBusSetup.exe')
  ) | Where-Object { Test-Path $_ } | Select-Object -First 1
  if ($setup) {
    Write-Log "ViGEmBusSetup uninstall $setup"
    $proc = Start-Process -FilePath $setup -ArgumentList @('/uninstall', '/quiet', '/norestart') -Wait -PassThru
    Write-Log "ViGEmBusSetup exit $($proc.ExitCode)"
  }
}

Remove-PhonePadDevices
Uninstall-ViGEmProducts

foreach ($svc in @('ViGEmBus', 'VBAudioVACMME')) {
  & sc.exe stop $svc 2>&1 | Out-Null
  $deleted = & sc.exe delete $svc 2>&1 | Out-String
  Write-Log ("service $svc " + ($deleted -replace '\s+', ' ').Trim())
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
      $oem = $Matches[1]
      Invoke-PnP @('/delete-driver', $oem, '/uninstall', '/force') | Out-Null
      Invoke-PnP @('/delete-driver', $oem, '/force') | Out-Null
    }
  }
}

$needles = @('vigembus', 'ViGEm', 'Nefarius', 'vbMmeCable', 'vbmmecable', 'VBAudio', 'VB-Audio')
foreach ($pass in 1..4) {
  Write-Log "driver pass $pass"
  Remove-MatchingDrivers $needles
  Remove-PhonePadDevices
  Uninstall-ViGEmProducts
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

foreach ($store in @('Cert:\CurrentUser\My', 'Cert:\LocalMachine\My', 'Cert:\CurrentUser\Root', 'Cert:\LocalMachine\Root')) {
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
  (Join-Path $env:APPDATA 'com.phonepad'),
  (Join-Path $env:LOCALAPPDATA 'Phone Pad'),
  (Join-Path ${env:ProgramFiles} 'Nefarius Software Solutions\ViGEm Bus Driver'),
  (Join-Path ${env:ProgramFiles} 'Nefarius Software Solutions'),
  (Join-Path ${env:ProgramFiles} 'Phone Pad')
)) {
  if ($dir -and (Test-Path $dir)) {
    Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue
    if (Test-Path $dir) {
      Write-Log "folder still locked $dir"
    } else {
      Write-Log "removed $dir"
    }
  }
}

$leftoverDrivers = @()
$enum = Invoke-PnP @('/enum-drivers')
foreach ($needle in $needles) {
  if ($enum -match [regex]::Escape($needle)) { $leftoverDrivers += $needle }
}
$leftoverDevices = @(Get-PhonePadDevices)
$leftoverProducts = @(Get-ViGEmProducts)
Write-Log ("leftover drivers " + ($leftoverDrivers -join ','))
Write-Log ("leftover devices " + $leftoverDevices.Count)
Write-Log ("leftover products " + $leftoverProducts.Count)

& net.exe stop Audiosrv /y 2>&1 | Out-Null
& net.exe start AudioEndpointBuilder 2>&1 | Out-Null
& net.exe start Audiosrv 2>&1 | Out-Null
Write-Log 'done'
exit 0
