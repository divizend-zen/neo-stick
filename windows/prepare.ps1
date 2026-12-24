# Writes the setup stick for a new MacBook Neo. Started by "Prepare the stick.cmd".
# Works with the PowerShell 5.1 every Windows 10 and 11 has. Tests: tests/windows.
param([switch]$OnlyFunctions)
$ErrorActionPreference = 'Stop'

# Windows keyboard (the last four digits of its layout) -> macOS and Linux.
$Keyboards = @{
    '0407' = @('com.apple.keylayout.German', 3, 'German', 'de')
    '0807' = @('com.apple.keylayout.SwissGerman', 19, 'Swiss German', 'ch')
    '100c' = @('com.apple.keylayout.SwissFrench', 18, 'Swiss French', 'ch')
    '040c' = @('com.apple.keylayout.French', 1, 'French', 'fr')
    '0809' = @('com.apple.keylayout.British', 2, 'British', 'gb')
    '0409' = @('com.apple.keylayout.US', 0, 'U.S.', 'us')
}
$Zones = @{
    'W. Europe Standard Time' = 'Europe/Berlin'; 'Romance Standard Time' = 'Europe/Paris'
    'Central Europe Standard Time' = 'Europe/Budapest'; 'GMT Standard Time' = 'Europe/London'
    'Singapore Standard Time' = 'Asia/Singapore'; 'Eastern Standard Time' = 'America/New_York'
    'Pacific Standard Time' = 'America/Los_Angeles'
}
$Languages = @('de_DE', 'de_AT', 'de_CH', 'fr_FR', 'fr_LU', 'fr_CH', 'en_GB', 'en_US', 'en_SG')

function Get-AccountName([string]$FullName) {
    # Umlauts are written out ("Juergen" -> "juergen"): both systems accept only a-z and 0-9 here.
    $first = ($FullName.Trim() -split '\s+')[0].ToLowerInvariant()
    foreach ($pair in @(@([char]0xE4, 'ae'), @([char]0xF6, 'oe'), @([char]0xFC, 'ue'), @([char]0xDF, 'ss'))) {
        $first = $first.Replace([string]$pair[0], $pair[1])
    }
    $plain = $first.Normalize([Text.NormalizationForm]::FormD) -replace '[^a-z0-9]', ''
    $plain = $plain -replace '^[0-9]+', ''
    if ($plain.Length -gt 20) { $plain = $plain.Substring(0, 20) }
    # Names that one of the two systems already uses for itself.
    if ($plain -in @('', 'root', 'admin', 'daemon', 'nobody', 'guest', 'shared', 'wheel', 'users', 'bin', 'sys', 'mail', 'games', 'sync')) { $plain = 'owner' + $plain }
    $plain
}

function Get-RegionSettings([string]$Culture, [string]$InputTip, [string]$Zone) {
    $locale = $Culture -replace '-', '_'
    if ($Languages -notcontains $locale) {
        $locale = switch -Wildcard ($locale) { 'de*' { 'de_DE' } 'fr*' { 'fr_FR' } default { 'en_US' } }
    }
    $layout = if ($InputTip.Length -ge 4) { $InputTip.Substring($InputTip.Length - 4).ToLowerInvariant() } else { '' }
    $keyboard = $Keyboards[$layout]
    if (-not $keyboard) { $keyboard = $Keyboards['0409'] }
    $time = $Zones[$Zone]
    if (-not $time) { $time = 'Europe/Berlin' }
    [ordered]@{
        LINUX_LANGUAGE = "$locale.UTF-8"; LINUX_KEYBOARD = $keyboard[3]; MAC_KEYBOARD = $keyboard[0]
        MAC_KEYBOARD_ID = $keyboard[1]; MAC_KEYBOARD_NAME = $keyboard[2]; TIME_ZONE = $time
    }
}

function Read-WifiProfile([xml]$Profile) {
    # The XML of "netsh wlan export profile": the same in every Windows language.
    $security = $Profile.WLANProfile.MSM.security
    $kind = [string]$security.authEncryption.authentication
    $result = @{ Name = [string]$Profile.WLANProfile.SSIDConfig.SSID.name; Password = ''; Usable = $true }
    if ($kind -eq 'open') { return $result }
    if ($kind -in @('WPAPSK', 'WPA2PSK', 'WPA3SAE') -and [string]$security.sharedKey.protected -eq 'false') {
        $result.Password = [string]$security.sharedKey.keyMaterial
    } else { $result.Usable = $false }  # Company Wi-Fi with a personal sign-in.
    $result
}

function Get-CurrentWifi {
    $folder = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid())
    New-Item -ItemType Directory $folder | Out-Null
    try {
        $connected = Get-NetConnectionProfile | Where-Object { (Get-NetAdapter -InterfaceIndex $_.InterfaceIndex -ErrorAction SilentlyContinue).PhysicalMediaType -match '802.11' } | Select-Object -First 1
        if (-not $connected) { return $null }
        netsh wlan export profile "interface=$($connected.InterfaceAlias)" key=clear "folder=$folder" | Out-Null
        $found = Get-ChildItem $folder -Filter *.xml | ForEach-Object { Read-WifiProfile ([xml](Get-Content -LiteralPath $_.FullName -Raw)) } |
            Where-Object { $_.Usable -and ($connected.Name -eq $_.Name -or $connected.Name -match ('^' + [regex]::Escape($_.Name) + ' \d+$')) } | Select-Object -First 1
        $found
    } catch { $null } finally { Remove-Item -Recurse -Force $folder }
}

function Test-Line([string]$Text) { $Text.Length -gt 0 -and $Text -notmatch '[\x00-\x1f\x7f]' }

function Find-Sticks {
    @(Get-Disk | Where-Object { $_.BusType -eq 'USB' -and -not $_.IsBoot -and -not $_.IsSystem -and $_.Size -ge 1GB -and $_.Size -le 2TB })
}

function Select-Stick {
    while ($true) {
        $sticks = Find-Sticks
        if ($sticks.Count -eq 1) { return $sticks[0] }
        if ($sticks.Count -eq 0) { Read-Host '  Please plug in the USB stick, then press Enter' | Out-Null; continue }
        Read-Host '  More than one USB drive is plugged in. Please unplug all except the stick, then press Enter' | Out-Null
    }
}

function Write-Stick($Disk, [string]$Source, $Settings) {
    if ($Disk.PartitionStyle -ne 'RAW') { Clear-Disk -Number $Disk.Number -RemoveData -RemoveOEM -Confirm:$false }
    if ((Get-Disk -Number $Disk.Number).PartitionStyle -eq 'RAW') { Initialize-Disk -Number $Disk.Number -PartitionStyle MBR }
    # Windows formats FAT32 only up to 32 GB, and the stick needs far less.
    $size = [Math]::Min($Disk.Size - 16MB, 8GB)
    $partition = New-Partition -DiskNumber $Disk.Number -Size $size -MbrType FAT32 -AssignDriveLetter
    Format-Volume -Partition $partition -FileSystem FAT32 -NewFileSystemLabel 'NEO-STICK' -Confirm:$false | Out-Null
    $target = "$((Get-Partition -DiskNumber $Disk.Number -PartitionNumber $partition.PartitionNumber).DriveLetter):\"
    Copy-Stick $Source $target $Settings
    Write-VolumeCache -DriveLetter $target[0]
    $target
}

function Copy-Stick([string]$Source, [string]$Target, $Settings) {
    Get-ChildItem -LiteralPath $Source -Force | Copy-Item -Destination $Target -Recurse -Force
    $lines = foreach ($key in $Settings.Keys) { "$key=$($Settings[$key])" }
    $file = Join-Path $Target 'neo-stick/settings.txt'
    [IO.File]::WriteAllText($file, (($lines -join "`n") + "`n"), (New-Object Text.UTF8Encoding $false))
    # Cheap sticks lose data silently: read everything back.
    $root = (Resolve-Path -LiteralPath $Source).ProviderPath
    foreach ($item in Get-ChildItem -LiteralPath $root -Recurse -File -Force) {
        $copy = Join-Path $Target $item.FullName.Substring($root.Length).TrimStart('\', '/')
        if ((Get-FileHash -LiteralPath $item.FullName).Hash -ne (Get-FileHash -LiteralPath $copy).Hash) {
            throw "The stick did not store $($item.Name) correctly. Please use another stick."
        }
    }
}

function Dismount-Stick([string]$Target) {
    try { (New-Object -ComObject Shell.Application).Namespace(17).ParseName($Target.Substring(0, 2)).InvokeVerb('Eject') } catch { Write-Verbose "$_" }
}

function Invoke-Main {
    $source = Join-Path $PSScriptRoot 'stick'
    if (-not (Test-Path (Join-Path $source 'neo-stick/aurora.tar'))) {
        throw 'Files are missing. Please unpack the whole ZIP file first: right-click it and choose "Extract all".'
    }
    Write-Host "`n  This makes the USB stick that sets up a new MacBook Neo with macOS and Linux.`n"
    do { $full = (Read-Host '  First and last name of the person who gets the Mac').Trim() } until ((Test-Line $full) -and $full -notmatch '[:,="]')
    $wifi = Get-CurrentWifi
    if ($wifi) {
        $answer = Read-Host "  Should the Mac use the Wi-Fi `"$($wifi.Name)`"? Press Enter for yes, or type n"
        if ($answer -match '^\s*n') { $wifi = $null }
    }
    if (-not $wifi) {
        do { $name = Read-Host '  Name of the Wi-Fi' } until (Test-Line $name)
        $wifi = @{ Name = $name; Password = (Read-Host '  Password of the Wi-Fi') }
    }
    $disk = Select-Stick
    Write-Host "`n  Stick: $($disk.FriendlyName), $([Math]::Round($disk.Size / 1GB)) GB. Everything on it will be erased."
    if ((Read-Host '  Type YES to go on') -cne 'YES') { Write-Host '  Nothing was changed.'; return }

    $tips = @(Get-WinUserLanguageList)[0].InputMethodTips
    $settings = [ordered]@{ USER_NAME = (Get-AccountName $full); FULL_NAME = $full; WIFI_NAME = $wifi.Name; WIFI_PASSWORD = $wifi.Password }
    $region = Get-RegionSettings (Get-Culture).Name ([string]$tips[0]) (Get-TimeZone).Id
    foreach ($key in $region.Keys) { $settings[$key] = $region[$key] }
    Write-Host '  Writing the stick. This takes a few minutes...'
    $target = Write-Stick $disk $source $settings
    Dismount-Stick $target
    Write-Host "`n  Done. You can pull out the stick and use it with the new Mac."
    Write-Host '  It contains the Wi-Fi password, so keep it safe or erase it afterwards.'
}

if ($OnlyFunctions) { return }
$me = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process powershell -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`""
    return
}
try { Invoke-Main } catch { Write-Host "`n  It did not work: $($_.Exception.Message)" -ForegroundColor Red }
Read-Host "`n  Press Enter to close this window" | Out-Null
