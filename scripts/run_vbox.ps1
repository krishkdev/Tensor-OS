<#
.SYNOPSIS
  Create (or update) a VirtualBox VM for TensorOS and boot it.

.DESCRIPTION
  Runs on Windows (not inside WSL). Two modes:

  Default (ISO, Phase 1): boots tensoros-<Version>.iso with legacy BIOS.
  -Usb (Phase 2): boots the USB disk image built by scripts/06_build_usb.sh
    (~/tensoros-build/usb/tensoros-usb-test.img) with UEFI firmware, like the
    laptop does: GRUB EFI -> kernel -> data partition -> llama-server.
    VirtualBox can't pass the NVIDIA GPU through, so the model runs on the CPU
    (GPU_LAYERS=auto falls back to it and says so). Secure Boot is off in the VM's
    firmware (the QEMU test covers Secure Boot on). The test image's data
    partition is ext4; real USB drives use exFAT.

  Files are copied/converted out of WSL into %USERPROFILE%\TensorOS-vm, since
  VirtualBox often can't open \\wsl$ paths. Safe to re-run: an existing VM is
  reused. In -Usb mode the virtual disk is kept between runs (so the generated
  API key survives "reboots"); it's rebuilt only when the image is newer or
  with -FreshDisk.

  VM: NAT on an Intel PRO/1000 (e1000) card, host 127.0.0.1:<HostPort> forwarded
  to guest port 8080 (the API), PS/2 keyboard, COM1 logged to serial.log.

.PARAMETER Usb
  Boot the UEFI USB test image instead of the ISO (separate VM, "TensorOS-USB").

.PARAMETER SelfTest
  Boot headless, pick the GRUB self-test entry by sending its hotkey ('t' for
  the ISO, 'z' for -Usb), wait for the result on the serial log, exit 0 on
  TENSOROS_SMOKE_PASS. With -Usb this is the full API test (auth, chat, crash
  recovery).

.PARAMETER FreshDisk
  -Usb only: rebuild the virtual disk from the image (resets the API key).

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\run_vbox.ps1 -Usb
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\run_vbox.ps1 -Usb -SelfTest
#>
[CmdletBinding()]
param(
  [string]$Name      = "",
  [string]$Version   = "v0.1",
  [string]$Distro    = "Ubuntu-24.04",
  [string]$IsoPath   = "",          # default: ~/tensoros-build/tensoros-<Version>.iso in WSL
  [int]$MemoryMB     = 0,
  [int]$Cpus         = 0,
  [int]$HostPort     = 8080,
  [int]$TimeoutSec   = 0,
  [switch]$Usb,
  [switch]$SelfTest,
  [switch]$Headless,
  [switch]$Recreate,
  [switch]$FreshDisk
)

$ErrorActionPreference = "Stop"

function Log($msg)  { Write-Host "[tensoros] $msg" -ForegroundColor Cyan }
function Warn($msg) { Write-Host "[tensoros] WARN: $msg" -ForegroundColor Yellow }
function Die($msg)  { Write-Host "[tensoros] ERROR: $msg" -ForegroundColor Red; exit 1 }

# Mode-dependent defaults (explicit parameters win).
if ($Usb) {
  if (-not $Name)       { $Name = "TensorOS-USB" }
  if (-not $MemoryMB)   { $MemoryMB = 5120 }     # ~1 GB OS + 1.8 GB model + headroom
  if (-not $Cpus)       { $Cpus = 4 }
  if (-not $TimeoutSec) { $TimeoutSec = 900 }    # CPU inference + crash-recovery check
} else {
  if (-not $Name)       { $Name = "TensorOS" }
  if (-not $MemoryMB)   { $MemoryMB = 1024 }
  if (-not $Cpus)       { $Cpus = 2 }
  if (-not $TimeoutSec) { $TimeoutSec = 180 }
}

# --- Find VBoxManage -------------------------------------------------------------
$vboxDir = if ($env:VBOX_MSI_INSTALL_PATH) { $env:VBOX_MSI_INSTALL_PATH } else { "C:\Program Files\Oracle\VirtualBox\" }
$VBoxManage = Join-Path $vboxDir "VBoxManage.exe"
if (-not (Test-Path $VBoxManage)) {
  Die "VBoxManage.exe not found in $vboxDir. Install VirtualBox 7.x from https://www.virtualbox.org/"
}

# Run VBoxManage and return its output as strings. Plain (non-advanced) functions
# so VBoxManage's own "--flag" arguments pass straight through in $args.
# EAP is relaxed locally: PowerShell 5.1 would otherwise turn VBoxManage's
# progress output on stderr into a terminating error.
function VBoxTry {
  $ErrorActionPreference = "Continue"
  & $VBoxManage @args 2>&1 | ForEach-Object { "$_" }
}
function VBox {
  $out = VBoxTry @args
  if ($LASTEXITCODE -ne 0) { throw "VBoxManage $($args -join ' ') failed:`n$($out -join "`n")" }
  return $out
}

function Get-VMState {
  $info = VBoxTry showvminfo $Name --machinereadable
  $line = $info | Where-Object { $_ -match '^VMState="(.*)"' } | Select-Object -First 1
  if ($line -match '^VMState="(.*)"') { return $Matches[1] }
  return $null   # VM doesn't exist
}

Log "VirtualBox $(VBox --version)"

# Not %LOCALAPPDATA%: packaged apps can get a private, redirected AppData that
# VirtualBox's VBoxSVC service can't see.
$workDir = Join-Path $env:USERPROFILE "TensorOS-vm"
New-Item -ItemType Directory -Force -Path $workDir | Out-Null
$serialLog = Join-Path $workDir "serial-$Name.log"

function Get-WslBuildDir {
  $wslHome = (wsl -d $Distro -e printenv HOME | Out-String).Trim()
  if ($LASTEXITCODE -ne 0 -or -not $wslHome) { Die "Couldn't reach WSL distro '$Distro'." }
  return "\\wsl.localhost\$Distro" + ($wslHome -replace '/', '\') + "\tensoros-build"
}

# --- Make sure the VM is powered off before changing it -----------------------------
$state = Get-VMState
if ($state -and $state -notin @("poweroff", "aborted", "saved")) {
  if ($Recreate -or $SelfTest) {
    Log "Powering off running VM '$Name' ($state)"
    VBox controlvm $Name poweroff | Out-Null
    Start-Sleep -Seconds 2
  } else {
    Die "VM '$Name' is $state. Close it first, or re-run with -Recreate."
  }
}
if ($state -eq "saved") { VBox discardstate $Name | Out-Null }

if ($state -and $Recreate) {
  Log "Deleting existing VM '$Name'"
  VBox unregistervm $Name --delete | Out-Null
  $state = $null
}

if (-not $state) {
  Log "Creating VM '$Name'"
  VBox createvm --name $Name --ostype Linux_64 --register | Out-Null
  if ($Usb) { VBox storagectl $Name --name SATA --add sata --controller IntelAhci --portcount 1 | Out-Null }
  else      { VBox storagectl $Name --name IDE --add ide | Out-Null }
}

# --- Boot media ------------------------------------------------------------------------
if ($Usb) {
  $img = Join-Path (Get-WslBuildDir) "usb\tensoros-usb-test.img"
  if (-not (Test-Path $img)) { Die "USB test image not found: $img. Build it with scripts/06_build_usb.sh in WSL." }
  $vdi = Join-Path $workDir "tensoros-usb.vdi"
  $imgItem = Get-Item $img
  $vdiItem = Get-Item $vdi -ErrorAction SilentlyContinue
  if ($FreshDisk -or -not $vdiItem -or $vdiItem.LastWriteTimeUtc -lt $imgItem.LastWriteTimeUtc) {
    Log "Converting USB image to a VirtualBox disk ($([math]::Round($imgItem.Length / 1GB, 1)) GB)"
    VBoxTry storageattach $Name --storagectl SATA --port 0 --device 0 --medium none | Out-Null
    if ($vdiItem) { VBoxTry closemedium disk $vdi --delete | Out-Null; Remove-Item $vdi -ErrorAction SilentlyContinue }
    VBox convertfromraw $img $vdi --format VDI | Out-Null
  } else {
    Log "Reusing virtual disk $vdi (keeps the generated API key; -FreshDisk to reset)"
  }
  VBox storageattach $Name --storagectl SATA --port 0 --device 0 --type hdd --medium $vdi | Out-Null
  $firmware = "efi"; $boot1 = "disk"
  $hotkeyScancodes = @("2c", "ac")   # 'z' = GRUB "serial self-test" entry
  $menuHelp = "At the GRUB menu: g = TensorOS (default, output in this window), z = self-test."
} else {
  if (-not $IsoPath) { $IsoPath = Join-Path (Get-WslBuildDir) "tensoros-$Version.iso" }
  if (-not (Test-Path $IsoPath)) { Die "ISO not found: $IsoPath. Build it first with scripts/03_build_iso.sh in WSL." }
  $localIso = Join-Path $workDir "tensoros-$Version.iso"
  $src = Get-Item $IsoPath
  $dst = Get-Item $localIso -ErrorAction SilentlyContinue
  if (-not $dst -or $dst.Length -ne $src.Length -or $dst.LastWriteTimeUtc -lt $src.LastWriteTimeUtc) {
    Log "Copying ISO to $localIso"
    Copy-Item $IsoPath $localIso -Force
  } else {
    Log "ISO is up to date at $localIso"
  }
  VBox storageattach $Name --storagectl IDE --port 1 --device 0 --type dvddrive --medium $localIso | Out-Null
  $firmware = "bios"; $boot1 = "dvd"
  $hotkeyScancodes = @("14", "94")   # 't' = GRUB "self-test" entry
  $menuHelp = "At the GRUB menu: 1 = screen console (default), t = self-test, n = no network."
}

Log "Configuring VM: ${MemoryMB}MB RAM, $Cpus CPUs, $firmware boot, NAT with host port $HostPort -> guest 8080"
VBox modifyvm $Name `
  --memory $MemoryMB --cpus $Cpus `
  --firmware $firmware `
  --boot1 $boot1 --boot2 none --boot3 none --boot4 none `
  --nic1 nat --nictype1 82540EM `
  --keyboard ps2 --mouse ps2 `
  --uart1 0x3F8 4 --uartmode1 file $serialLog | Out-Null
VBoxTry modifyvm $Name --audio-enabled off | Out-Null   # VirtualBox 7.x; harmless if unsupported
VBoxTry modifyvm $Name --natpf1 delete tensoros-api | Out-Null
VBox modifyvm $Name --natpf1 "tensoros-api,tcp,127.0.0.1,$HostPort,,8080" | Out-Null

# --- Boot ------------------------------------------------------------------------------
Remove-Item $serialLog -ErrorAction SilentlyContinue

if (-not $SelfTest) {
  $type = if ($Headless) { "headless" } else { "gui" }
  Log "Starting '$Name' ($type). $menuHelp"
  VBox startvm $Name --type $type | Out-Null
  Log "Serial output is logged to $serialLog"
  if ($Usb) { Log "When the VM shows 'API ready', the API is at http://127.0.0.1:$HostPort (web chat UI at the same address)." }
  exit 0
}

Log "Self-test: booting headless and selecting the GRUB self-test entry"
VBox startvm $Name --type headless | Out-Null

# Press the hotkey a few times so GRUB catches it before its timeout (UEFI
# firmware takes a few seconds to reach GRUB). Extra presses are ignored.
for ($i = 0; $i -lt 30; $i++) {
  Start-Sleep -Milliseconds 500
  VBoxTry controlvm $Name keyboardputscancode $hotkeyScancodes[0] $hotkeyScancodes[1] | Out-Null
}

$deadline = (Get-Date).AddSeconds($TimeoutSec)
$result = $null
while ((Get-Date) -lt $deadline) {
  Start-Sleep -Seconds 2
  $text = if (Test-Path $serialLog) { Get-Content $serialLog -Raw -ErrorAction SilentlyContinue } else { "" }
  if ($text -match "Kernel panic")             { $result = "PANIC"; break }
  if ($text -match "TENSOROS_SMOKE_PASS")      { $result = "PASS";  break }
  if ($text -match "TENSOROS_SMOKE_FAIL")      { $result = "FAIL";  break }
  if ((Get-VMState) -eq "poweroff")            { $result = "OFF";   break }
}
if ($result -eq "OFF") {
  # The VM may have powered off between reading the log and checking its state.
  Start-Sleep -Seconds 1
  $text = if (Test-Path $serialLog) { Get-Content $serialLog -Raw -ErrorAction SilentlyContinue } else { "" }
  if ($text -match "TENSOROS_SMOKE_PASS") { $result = "PASS" }
  elseif ($text -match "Kernel panic")   { $result = "PANIC" }
}
if (-not $result) {
  $result = "TIMEOUT"
  VBoxTry controlvm $Name poweroff | Out-Null
}

if (Test-Path $serialLog) {
  $lines = Get-Content $serialLog
  $start = ($lines | Select-String -SimpleMatch "_____" | Select-Object -First 1).LineNumber
  $shown = if ($start) { $lines[($start - 1)..($lines.Count - 1)] } else { $lines | Select-Object -Last 20 }
  $shown | Where-Object { $_ -notmatch '^\[ *[0-9.]+\] ' } | Write-Host
}

switch ($result) {
  "PASS"    { Log "Self-test PASSED"; exit 0 }
  "PANIC"   { Die "Kernel panic during boot (see $serialLog)" }
  "TIMEOUT" { Die "Timed out after ${TimeoutSec}s (see $serialLog). GRUB may have missed the hotkey." }
  default   { Die "Self-test FAILED ($result, see $serialLog)" }
}
