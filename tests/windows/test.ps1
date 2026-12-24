# prepare.ps1 with stand-ins for the Windows commands that touch disks and Wi-Fi.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/../../windows/prepare.ps1" -OnlyFunctions
$script:failed = 0
function Check([string]$What, $Got, $Want) {
    if ("$Got" -ceq "$Want") { "ok     $What" } else { $script:failed++; "WRONG  ${What}: '$Got' instead of '$Want'" }
}
function Temp { $p = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid()); New-Item -ItemType Directory $p | Out-Null; $p }

$umlauts = "J$([char]0xFC)rgen Gro$([char]0xDF)"
foreach ($pair in @(@('Anna Maria Test', 'anna'), @($umlauts, 'juergen'), @("Ren$([char]0xE9)e", 'renee'), @('  Bo ', 'bo'),
        @('Root', 'ownerroot'), @("$([char]0x674E) $([char]0x96F7)", 'owner'), @('Jean-Luc P', 'jeanluc'), @('2Pac', 'pac'))) {
    Check "account name of '$($pair[0])'" (Get-AccountName $pair[0]) $pair[1]
}

$german = Get-RegionSettings 'de-DE' '0407:00000407' 'W. Europe Standard Time'
Check 'German Windows' ($german.Values -join '|') 'de_DE.UTF-8|de|com.apple.keylayout.German|3|German|Europe/Berlin'
$mixed = Get-RegionSettings 'en-DE' '0409:00000407' 'W. Europe Standard Time'
Check 'English Windows, German keyboard' ($mixed.Values -join '|') 'en_US.UTF-8|de|com.apple.keylayout.German|3|German|Europe/Berlin'
$swiss = Get-RegionSettings 'de-CH' '0807:00000807' 'W. Europe Standard Time'
Check 'Swiss Windows' ($swiss.Values -join '|') 'de_CH.UTF-8|ch|com.apple.keylayout.SwissGerman|19|Swiss German|Europe/Berlin'
$other = Get-RegionSettings 'pl-PL' '0415:00000415' 'Unknown Time'
Check 'a Windows this program does not know' ($other.Values -join '|') 'en_US.UTF-8|us|com.apple.keylayout.US|0|U.S.|Europe/Berlin'

$xml = '<WLANProfile xmlns="http://www.microsoft.com/networking/WLAN/profile/v1"><name>x</name><SSIDConfig><SSID><name>B&amp;B Netz</name></SSID></SSIDConfig><MSM><security><authEncryption><authentication>{0}</authentication></authEncryption>{1}</security></MSM></WLANProfile>'
$key = '<sharedKey><keyType>passPhrase</keyType><protected>{0}</protected><keyMaterial>ge=he&lt;im 1</keyMaterial></sharedKey>'
$home1 = Read-WifiProfile ([xml]($xml -f 'WPA2PSK', ($key -f 'false')))
Check 'home Wi-Fi' "$($home1.Name)|$($home1.Password)|$($home1.Usable)" 'B&B Netz|ge=he<im 1|True'
Check 'open Wi-Fi' (Read-WifiProfile ([xml]($xml -f 'open', ''))).Usable 'True'
Check 'company Wi-Fi is not taken over' (Read-WifiProfile ([xml]($xml -f 'WPA2', ''))).Usable 'False'
Check 'an encrypted password is not taken over' (Read-WifiProfile ([xml]($xml -f 'WPA2PSK', ($key -f 'true')))).Usable 'False'

# The stick: which disk is taken, how it is formatted, what is on it.
$GB = 1GB
$script:disks = @(
    [pscustomobject]@{ Number = 0; BusType = 'NVMe'; IsBoot = $true; IsSystem = $true; Size = 512GB; PartitionStyle = 'GPT'; FriendlyName = 'inside' }
    [pscustomobject]@{ Number = 1; BusType = 'USB'; IsBoot = $true; IsSystem = $false; Size = 64GB; PartitionStyle = 'GPT'; FriendlyName = 'Windows on USB' }
    [pscustomobject]@{ Number = 2; BusType = 'USB'; IsBoot = $false; IsSystem = $false; Size = 0; PartitionStyle = 'RAW'; FriendlyName = 'empty card reader' }
    [pscustomobject]@{ Number = 3; BusType = 'USB'; IsBoot = $false; IsSystem = $false; Size = 32GB; PartitionStyle = 'GPT'; FriendlyName = 'the stick' })
$script:calls = @()
function Get-Disk($Number) { if ($PSBoundParameters.ContainsKey('Number')) { $script:disks | Where-Object Number -EQ $Number } else { $script:disks } }
function Clear-Disk($Number, [switch]$RemoveData, [switch]$RemoveOEM, $Confirm) { $script:calls += "clear $Number"; $script:disks[$Number].PartitionStyle = 'RAW' }
function Initialize-Disk($Number, $PartitionStyle) { $script:calls += "initialize $Number $PartitionStyle" }
function New-Partition($DiskNumber, $Size, $MbrType, [switch]$AssignDriveLetter) { $script:calls += "partition $DiskNumber $($Size / 1GB) $MbrType"; [pscustomobject]@{ PartitionNumber = 1 } }
function Format-Volume($Partition, $FileSystem, $NewFileSystemLabel, $Confirm) { $script:calls += "format $FileSystem $NewFileSystemLabel" }
function Get-Partition($DiskNumber, $PartitionNumber) { [pscustomobject]@{ DriveLetter = 'E' } }
function Write-VolumeCache($DriveLetter) { $script:calls += "flush $DriveLetter" }

Check 'only a USB stick is ever taken' (Select-Stick).Number 3
$source = Join-Path (Temp) 'stick'
Copy-Item -Recurse "$PSScriptRoot/../../stick" $source
$realCopy = ${function:Copy-Stick}
function Copy-Stick($Source, $Target, $Settings) { $script:calls += "copy to $Target" }
Write-Stick (Select-Stick) $source $german | Out-Null
Check 'the stick is written in this order' ($script:calls -join ', ') 'clear 3, initialize 3 MBR, partition 3 8 FAT32, format FAT32 NEO-STICK, copy to E:\, flush E'

$target = Temp
$settings = [ordered]@{ USER_NAME = 'juergen'; FULL_NAME = $umlauts; WIFI_NAME = 'B&B Netz'; WIFI_PASSWORD = 'ge=he<im 1' }
& $realCopy $source $target $settings
$written = [IO.File]::ReadAllBytes((Join-Path $target 'neo-stick/settings.txt'))
Check 'settings.txt' ([Text.Encoding]::UTF8.GetString($written)) "USER_NAME=juergen`nFULL_NAME=$umlauts`nWIFI_NAME=B&B Netz`nWIFI_PASSWORD=ge=he<im 1`n"
Check 'no byte order mark' $written[0] ([byte][char]'U')
Check 'the hidden start file is there' (Test-Path (Join-Path $target '.IAPhysicalMedia')) 'True'
$names = { param($folder) (Get-ChildItem -LiteralPath $folder -Recurse -File -Force | ForEach-Object { $_.FullName.Substring($folder.Length) } | Sort-Object) -join "`n" }
Check 'every file arrived' ((& $names $target).Replace("/neo-stick/settings.txt`n", '')) (& $names $source)
function Get-FileHash($LiteralPath) { [pscustomobject]@{ Hash = $LiteralPath } }
$message = try { & $realCopy $source (Temp) $settings; 'nothing' } catch { "$_" }
Check 'a stick that loses data is noticed' ($message -like '*did not store*') 'True'

if ($script:failed) { "$($script:failed) wrong"; exit 1 }
'all good'
