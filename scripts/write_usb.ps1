<#
.SYNOPSIS
  Write TensorOS to a USB drive (Windows, run as Administrator).

.DESCRIPTION
  Uses the files prepared by scripts/06_build_usb.sh in WSL
  (~/tensoros-build/usb/boot and ~/tensoros-build/usb/data).

  Full write (ERASES the whole drive):
    MBR partition table
      1. FAT32 "TENSOROS"       boot partition: UEFI GRUB, kernel, initramfs
      2. exFAT "TENSOR_DATA"  rest of the drive: models/, tensoros.conf
  -UpdateOS: replace only the boot partition files on an existing TensorOS
  drive; models, tensoros.conf and the API key are kept.

  Safety: only USB disks, only under 256 GB, only the disk number you give,
  and you must type the confirmation shown.

.EXAMPLE
  scripts\write_usb.ps1 -List
.EXAMPLE
  scripts\write_usb.ps1 -DiskNumber 2
.EXAMPLE
  scripts\write_usb.ps1 -DiskNumber 2 -UpdateOS
#>
[CmdletBinding()]
param(
  [int]$DiskNumber = -1,
  [switch]$List,
  [switch]$UpdateOS,
  [string]$Distro = "Ubuntu-24.04",
  [string]$UsbDir = ""      # default: ~/tensoros-build/usb inside WSL
)

$ErrorActionPreference = "Stop"
function Log($m)  { Write-Host "[tensoros] $m" -ForegroundColor Cyan }
function Warn($m) { Write-Host "[tensoros] WARN: $m" -ForegroundColor Yellow }
function Die($m)  { Write-Host "[tensoros] ERROR: $m" -ForegroundColor Red; exit 1 }

function Show-UsbDisks {
  $disks = Get-Disk | Where-Object BusType -eq 'USB'
  if (-not $disks) { Log "No USB disks found."; return }
  foreach ($d in $disks) {
    $vols = Get-Partition -DiskNumber $d.Number -ErrorAction SilentlyContinue | Get-Volume -ErrorAction SilentlyContinue |
      ForEach-Object { "{0}: {1} ({2}, {3:N1} GB)" -f $_.DriveLetter, $_.FileSystemLabel, $_.FileSystem, ($_.Size / 1GB) }
    "Disk {0}: {1}, {2:N1} GB, {3}" -f $d.Number, $d.FriendlyName, ($d.Size / 1GB), $d.PartitionStyle | Write-Host
    $vols | ForEach-Object { "    $_" | Write-Host }
  }
}

if ($List -or $DiskNumber -lt 0) {
  Show-UsbDisks
  if (-not $List) { Write-Host ""; Log "Pick the disk number above and run: scripts\write_usb.ps1 -DiskNumber <n>" }
  exit 0
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { Die "Run this from an Administrator PowerShell (right-click PowerShell > Run as administrator)." }

# --- Source files ----------------------------------------------------------------------
if (-not $UsbDir) {
  $wslHome = (wsl -d $Distro -e printenv HOME | Out-String).Trim()
  if (-not $wslHome) { Die "Couldn't reach WSL distro '$Distro'. Pass -UsbDir instead." }
  $UsbDir = "\\wsl.localhost\$Distro" + ($wslHome -replace '/', '\') + "\tensoros-build\usb"
}
$bootSrc = Join-Path $UsbDir "boot"
$dataSrc = Join-Path $UsbDir "data"
foreach ($p in @("$bootSrc\EFI\BOOT\BOOTX64.EFI", "$bootSrc\boot\bzImage", "$bootSrc\boot\initramfs.cpio.gz", "$bootSrc\tensoros.id")) {
  if (-not (Test-Path $p)) { Die "Missing $p. Run scripts/06_build_usb.sh in WSL first." }
}
$bootMB = [int](Get-Content (Join-Path $UsbDir "boot-partition-mb"))
# OS files verified byte-for-byte after copying (rootfs.squashfs from v0.3 on).
$osFiles = @("boot\bzImage", "boot\initramfs.cpio.gz", "EFI\BOOT\BOOTX64.EFI", "tensoros\rootfs.squashfs") |
  Where-Object { Test-Path (Join-Path $bootSrc $_) }
$version = (Get-Content "$bootSrc\tensoros.id" | Select-Object -First 1).Trim()

# --- Target disk checks ------------------------------------------------------------------
$disk = Get-Disk -Number $DiskNumber -ErrorAction SilentlyContinue
if (-not $disk) { Die "Disk $DiskNumber not found. Use -List." }
if ($disk.BusType -ne 'USB') { Die "Disk $DiskNumber is a $($disk.BusType) disk, not USB. Refusing." }
if ($disk.IsBoot -or $disk.IsSystem) { Die "Disk $DiskNumber is a boot/system disk. Refusing." }
if ($disk.Size -gt 256GB) { Die "Disk $DiskNumber is larger than 256 GB; refusing as a safety measure." }
$needGB = ($bootMB / 1024) + 4
if ($disk.Size -lt $needGB * 1GB) { Die ("Disk {0} is too small ({1:N1} GB); need at least {2:N0} GB." -f $DiskNumber, ($disk.Size / 1GB), $needGB) }

function Copy-Tree($src, $dstRoot) {
  Get-ChildItem -Path $src -Force | ForEach-Object {
    Copy-Item -Path $_.FullName -Destination $dstRoot -Recurse -Force
  }
}
function Verify-Same($a, $b) {
  $ha = (Get-FileHash $a -Algorithm SHA256).Hash
  $hb = (Get-FileHash $b -Algorithm SHA256).Hash
  if ($ha -ne $hb) { Die "Verification failed: $b differs from $a" }
}

$volumes = Get-Partition -DiskNumber $DiskNumber -ErrorAction SilentlyContinue | Get-Volume -ErrorAction SilentlyContinue
$bootVol = $volumes | Where-Object FileSystemLabel -eq 'TENSOROS' | Select-Object -First 1
$dataVol = $volumes | Where-Object FileSystemLabel -eq 'TENSOR_DATA' | Select-Object -First 1
# Drives written by an early v0.2 build: the data partition's label was too long
# for exFAT (max 11 characters), so Windows left it blank. -UpdateOS repairs it.
$unlabeledData = $null
if (-not $dataVol -and $bootVol) {
  $unlabeledData = Get-Partition -DiskNumber $DiskNumber -PartitionNumber 2 -ErrorAction SilentlyContinue |
    Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.FileSystem -eq 'exFAT' -and -not $_.FileSystemLabel }
}

Write-Host ""
"Target: disk {0}: {1}, {2:N1} GB" -f $disk.Number, $disk.FriendlyName, ($disk.Size / 1GB) | Write-Host
$volumes | ForEach-Object { "    current: {0}: {1} ({2}, {3:N1} GB)" -f $_.DriveLetter, $_.FileSystemLabel, $_.FileSystem, ($_.Size / 1GB) } | Write-Host
Write-Host ""

if ($UpdateOS) {
  # --- Update OS files only -------------------------------------------------------------
  if ($bootVol -and $unlabeledData) {
    Log "Data partition ($($unlabeledData.DriveLetter):) has no label; naming it TENSOR_DATA"
    Set-Volume -InputObject $unlabeledData -NewFileSystemLabel "TENSOR_DATA" -ErrorAction Stop
    $dataVol = Get-Partition -DiskNumber $DiskNumber -PartitionNumber 2 | Get-Volume
    if ($dataVol.FileSystemLabel -ne 'TENSOR_DATA') { Die "Could not set the data partition label." }
  }
  if (-not $bootVol -or -not $dataVol) { Die "Disk $DiskNumber is not a TensorOS drive (no TENSOROS + TENSOR_DATA volumes). Do a full write instead." }
  if (-not $bootVol.DriveLetter) { Die "The TENSOROS boot volume has no drive letter. Assign one in Disk Management." }
  $srcMB = [math]::Ceiling(((Get-ChildItem $bootSrc -Recurse -File | Measure-Object Length -Sum).Sum) / 1MB)
  if ($srcMB -gt ($bootVol.Size / 1MB) - 16) { Die "New OS files ($srcMB MB) don't fit the boot partition. Do a full write (this erases models)." }
  $answer = Read-Host "Replace the OS on disk $DiskNumber with $version (models and config are kept)? Type UPDATE $DiskNumber"
  if ($answer -ne "UPDATE $DiskNumber") { Die "Cancelled." }
  $b = "$($bootVol.DriveLetter):\"
  Log "Replacing OS files on $b"
  Remove-Item "$b\boot", "$b\EFI", "$b\tensoros", "$b\tensoros.id" -Recurse -Force -ErrorAction SilentlyContinue
  Copy-Tree $bootSrc $b
  foreach ($f in $osFiles) { Verify-Same (Join-Path $bootSrc $f) (Join-Path $b $f) }
  Log "Done: disk $DiskNumber now has $version. Models and tensoros.conf were not touched."
  exit 0
}

# --- Full write ------------------------------------------------------------------------
Warn "This ERASES EVERYTHING on disk $DiskNumber ($($disk.FriendlyName))."
$answer = Read-Host "Type ERASE $DiskNumber to continue"
if ($answer -ne "ERASE $DiskNumber") { Die "Cancelled. Nothing was changed." }

# Disk numbers can change if devices are plugged in or out: make sure disk
# $DiskNumber is still the exact drive the user confirmed (same serial + size).
$now = Get-Disk -Number $DiskNumber -ErrorAction Stop
if ($now.SerialNumber -ne $disk.SerialNumber -or $now.Size -ne $disk.Size -or $now.BusType -ne 'USB') {
  Die "Disk $DiskNumber changed since you confirmed it. Nothing was changed; run again."
}

# Clear-Disk can report success on USB sticks without removing partitions, so
# wipe with diskpart, which is reliable on removable drives, then verify.
Log "Wiping disk $DiskNumber (diskpart clean)"
$dpScript = Join-Path $env:TEMP "tensoros-diskpart.txt"
"select disk $DiskNumber`r`nclean`r`nconvert mbr`r`nrescan`r`n" | Out-File $dpScript -Encoding ascii
$dpOut = & diskpart.exe /s $dpScript 2>&1 | Out-String
Remove-Item $dpScript -ErrorAction SilentlyContinue
if ($LASTEXITCODE -ne 0 -or $dpOut -notmatch 'succeeded in cleaning') {
  Write-Host $dpOut
  Die "diskpart could not wipe disk $DiskNumber (see output above). Close any Explorer windows showing the USB drive and try again."
}
Update-HostStorageCache
Start-Sleep -Seconds 2
$disk = Get-Disk -Number $DiskNumber -ErrorAction Stop
if ($disk.PartitionStyle -ne 'MBR') { Die "Disk $DiskNumber is $($disk.PartitionStyle) after wiping, expected MBR." }
if (Get-Partition -DiskNumber $DiskNumber -ErrorAction SilentlyContinue) { Die "Disk $DiskNumber still has partitions after wiping." }

Log "Creating boot partition (FAT32, $bootMB MB)"
$bp = New-Partition -DiskNumber $DiskNumber -Size ([int64]$bootMB * 1MB) -MbrType FAT32 -IsActive -AssignDriveLetter -ErrorAction Stop
Format-Volume -Partition $bp -FileSystem FAT32 -NewFileSystemLabel "TENSOROS" -Confirm:$false -ErrorAction Stop | Out-Null

Log "Creating data partition (exFAT, rest of the drive)"
$dp = New-Partition -DiskNumber $DiskNumber -UseMaximumSize -MbrType IFS -AssignDriveLetter -ErrorAction Stop
Format-Volume -Partition $dp -FileSystem exFAT -NewFileSystemLabel "TENSOR_DATA" -Confirm:$false -ErrorAction Stop | Out-Null

$bp = Get-Partition -DiskNumber $DiskNumber -PartitionNumber $bp.PartitionNumber
$dp = Get-Partition -DiskNumber $DiskNumber -PartitionNumber $dp.PartitionNumber
# TensorOS finds its partitions by label, so check Windows really set them
# (it silently drops labels that are too long for the filesystem).
foreach ($pair in @(@($bp, 'TENSOROS'), @($dp, 'TENSOR_DATA'))) {
  $lbl = ($pair[0] | Get-Volume).FileSystemLabel
  if ($lbl -ne $pair[1]) { Die "Partition $($pair[0].PartitionNumber) is labelled '$lbl', expected '$($pair[1])'." }
}
$b = "$($bp.DriveLetter):\"
$d = "$($dp.DriveLetter):\"

Log "Copying OS files to $b"
Copy-Tree $bootSrc $b
Log "Copying data files to $d (includes the model; this can take a few minutes)"
Copy-Tree $dataSrc $d

Log "Verifying"
foreach ($f in $osFiles) { Verify-Same (Join-Path $bootSrc $f) (Join-Path $b $f) }
Get-ChildItem (Join-Path $dataSrc "models") -File -ErrorAction SilentlyContinue | ForEach-Object {
  $dst = Join-Path $d "models\$($_.Name)"
  if ((Get-Item $dst).Length -ne $_.Length) { Die "Verification failed: $dst has the wrong size" }
}

Log "Done: disk $DiskNumber has $version."
Log "  Boot partition: $b   Data partition: $d (edit tensoros.conf here)"
Log "Next: eject the drive, boot the laptop from it (Secure Boot off), choose the USB in the boot menu."
