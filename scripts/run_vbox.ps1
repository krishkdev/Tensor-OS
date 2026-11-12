<#
.SYNOPSIS
  Create (or update) a VirtualBox VM for TensorOS and boot the ISO in it.

.DESCRIPTION
  Runs on Windows (not inside WSL). Copies the ISO out of the WSL build
  directory to %USERPROFILE%\TensorOS-vm, since VirtualBox often can't open
  files on \\wsl$ paths. Then it creates the VM if needed, attaches the ISO and
  starts it.

  Safe to re-run: an existing VM is reused with the latest ISO and settings.

  VM layout: legacy BIOS (the ISO has no UEFI support yet), no hard disk,
  NAT network on an Intel PRO/1000 card (e1000 driver), PS/2 keyboard,
  host port forwarded to guest port 8080 (for llama-server later), and serial
  port COM1 logged to %USERPROFILE%\TensorOS-vm\serial.log.

.PARAMETER SelfTest
  Boot headless, pick the GRUB self-test entry by sending the 't' key, wait
  for the result on the serial log, and exit 0 on TENSOROS_SMOKE_PASS.

.PARAMETER Headless
  Start without a window (output only in serial.log).

.PARAMETER Recreate
  Delete the existing VM and create it from scratch.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\run_vbox.ps1
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\run_vbox.ps1 -SelfTest
#>
[CmdletBinding()]
param(
  [string]$Name      = "TensorOS",
  [string]$Version   = "v0.1",
  [string]$Distro    = "Ubuntu-24.04",
  [string]$IsoPath   = "",          # default: ~/tensoros-build/tensoros-<Version>.iso in WSL
  [int]$MemoryMB     = 1024,
  [int]$Cpus         = 2,
  [int]$HostPort     = 8080,
  [int]$TimeoutSec   = 180,
  [switch]$SelfTest,
  [switch]$Headless,
  [switch]$Recreate
)

$ErrorActionPreference = "Stop"

function Log($msg)  { Write-Host "[tensoros] $msg" -ForegroundColor Cyan }
function Warn($msg) { Write-Host "[tensoros] WARN: $msg" -ForegroundColor Yellow }
function Die($msg)  { Write-Host "[tensoros] ERROR: $msg" -ForegroundColor Red; exit 1 }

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

# --- Locate and copy the ISO ------------------------------------------------------
if (-not $IsoPath) {
  $wslHome = (wsl -d $Distro -e printenv HOME | Out-String).Trim()
  if ($LASTEXITCODE -ne 0 -or -not $wslHome) { Die "Couldn't reach WSL distro '$Distro'. Pass -IsoPath instead." }
  $IsoPath = "\\wsl.localhost\$Distro" + ($wslHome -replace '/', '\') + "\tensoros-build\tensoros-$Version.iso"
}
if (-not (Test-Path $IsoPath)) { Die "ISO not found: $IsoPath. Build it first with scripts/03_build_iso.sh in WSL." }

# Not %LOCALAPPDATA%: packaged apps can get a private, redirected AppData that
# VirtualBox's VBoxSVC service can't see.
$workDir = Join-Path $env:USERPROFILE "TensorOS-vm"
New-Item -ItemType Directory -Force -Path $workDir | Out-Null
$localIso  = Join-Path $workDir "tensoros-$Version.iso"
$serialLog = Join-Path $workDir "serial.log"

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

$src = Get-Item $IsoPath
$dst = Get-Item $localIso -ErrorAction SilentlyContinue
if (-not $dst -or $dst.Length -ne $src.Length -or $dst.LastWriteTimeUtc -lt $src.LastWriteTimeUtc) {
  Log "Copying ISO to $localIso"
  Copy-Item $IsoPath $localIso -Force
} else {
  Log "ISO is up to date at $localIso"
}

# --- Create or reuse the VM --------------------------------------------------------
if ($state -and $Recreate) {
  Log "Deleting existing VM '$Name'"
  VBox unregistervm $Name --delete | Out-Null
  $state = $null
}

if (-not $state) {
  Log "Creating VM '$Name'"
  VBox createvm --name $Name --ostype Linux_64 --register | Out-Null
  VBox storagectl $Name --name IDE --add ide | Out-Null
}

Log "Configuring VM: ${MemoryMB}MB RAM, $Cpus CPUs, BIOS boot, NAT with host port $HostPort -> guest 8080"
VBox modifyvm $Name `
  --memory $MemoryMB --cpus $Cpus `
  --firmware bios `
  --boot1 dvd --boot2 none --boot3 none --boot4 none `
  --nic1 nat --nictype1 82540EM `
  --keyboard ps2 --mouse ps2 `
  --uart1 0x3F8 4 --uartmode1 file $serialLog | Out-Null
VBoxTry modifyvm $Name --audio-enabled off | Out-Null   # VirtualBox 7.x; harmless if unsupported
VBoxTry modifyvm $Name --natpf1 delete tensoros-api | Out-Null
VBox modifyvm $Name --natpf1 "tensoros-api,tcp,127.0.0.1,$HostPort,,8080" | Out-Null

VBox storageattach $Name --storagectl IDE --port 1 --device 0 --type dvddrive --medium $localIso | Out-Null

# --- Boot ------------------------------------------------------------------------------
Remove-Item $serialLog -ErrorAction SilentlyContinue

if (-not $SelfTest) {
  $type = if ($Headless) { "headless" } else { "gui" }
  Log "Starting '$Name' ($type). At the GRUB menu: 1 = screen console (default), t = self-test, n = no network."
  VBox startvm $Name --type $type | Out-Null
  Log "Serial output is logged to $serialLog"
  exit 0
}

Log "Self-test: booting headless and selecting the GRUB self-test entry"
VBox startvm $Name --type headless | Out-Null

# Press 't' (scancode 0x14 down, 0x94 up) a few times so GRUB catches it
# before its 5-second timeout. Extra presses are ignored by the self-test.
for ($i = 0; $i -lt 12; $i++) {
  Start-Sleep -Milliseconds 500
  VBoxTry controlvm $Name keyboardputscancode 14 94 | Out-Null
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
  if ($start) { $lines[($start - 1)..($lines.Count - 1)] | Write-Host } else { $lines | Select-Object -Last 20 | Write-Host }
}

switch ($result) {
  "PASS"    { Log "Self-test PASSED"; exit 0 }
  "PANIC"   { Die "Kernel panic during boot (see $serialLog)" }
  "TIMEOUT" { Die "Timed out after ${TimeoutSec}s (see $serialLog). GRUB may have missed the 't' key." }
  default   { Die "Self-test FAILED ($result, see $serialLog)" }
}
