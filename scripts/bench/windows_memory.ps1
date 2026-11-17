<#
.SYNOPSIS
  The Windows half of the memory comparison: how much GPU memory (VRAM) and RAM
  Windows and your normal apps hold, with no AI model loaded.

.DESCRIPTION
  Same method as `tensor bench` on TensorOS: 5 samples, 2 seconds apart, mean.
    VRAM: nvidia-smi --query-gpu=memory.used (NVIDIA GPU)
    RAM : Win32_OperatingSystem, total minus free (standby cache counts as free)
  Also lists which processes hold the most dedicated GPU memory and RAM (from
  Windows' "GPU Process Memory" performance counters), because the result
  depends on which apps are open.

  Run it with your usual apps open (that's the honest comparison), and WSL and
  VirtualBox closed (their VM memory would count against Windows). No admin needed.
  Writes docs\benchmarks\raw\<date>-windows-memory.md and prints it.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\bench\windows_memory.ps1
#>
[CmdletBinding()]
param([int]$Samples = 5, [int]$IntervalSec = 2)

$ErrorActionPreference = "Stop"
$repo = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$outDir = Join-Path $repo "docs\benchmarks\raw"
New-Item -ItemType Directory -Force $outDir | Out-Null

$smi = (Get-Command nvidia-smi -ErrorAction SilentlyContinue).Source
if (-not $smi) { Write-Host "nvidia-smi not found: is the NVIDIA driver installed?" -ForegroundColor Red; exit 1 }

$vms = Get-Process -Name vmmem, vmmemWSL, VirtualBoxVM, VBoxHeadless -ErrorAction SilentlyContinue
if ($vms) { Write-Host "WARNING: WSL or VirtualBox is running ($($vms.Name -join ', ')). Their memory counts against Windows. Close them (wsl --shutdown) for a fair number." -ForegroundColor Yellow }

$gpuName = (& $smi --query-gpu=name --format=csv,noheader | Select-Object -First 1).Trim()
$driver  = (& $smi --query-gpu=driver_version --format=csv,noheader | Select-Object -First 1).Trim()
$vramTotal = [int](& $smi --query-gpu=memory.total --format=csv,noheader,nounits | Select-Object -First 1)
$os = Get-CimInstance Win32_OperatingSystem
$ramTotalGB = [math]::Round($os.TotalVisibleMemorySize / 1MB, 2)

$rows = @()
for ($i = 1; $i -le $Samples; $i++) {
  $vram = [int](& $smi --query-gpu=memory.used --format=csv,noheader,nounits | Select-Object -First 1)
  $os = Get-CimInstance Win32_OperatingSystem
  $ramUsedGB = [math]::Round(($os.TotalVisibleMemorySize - $os.FreePhysicalMemory) / 1MB, 2)
  $rows += [pscustomobject]@{ Sample = $i; VramMiB = $vram; RamGB = $ramUsedGB }
  Write-Host ("sample {0}: VRAM {1} MiB, RAM {2} GB" -f $i, $vram, $ramUsedGB)
  if ($i -lt $Samples) { Start-Sleep -Seconds $IntervalSec }
}
function Stat($vals) {
  $m = ($vals | Measure-Object -Average).Average
  $sd = if ($vals.Count -gt 1) { [math]::Sqrt((($vals | ForEach-Object { ($_ - $m) * ($_ - $m) }) | Measure-Object -Sum).Sum / ($vals.Count - 1)) } else { 0 }
  [pscustomobject]@{ Mean = $m; Sd = $sd }
}
$v = Stat ($rows.VramMiB); $r = Stat ($rows.RamGB)

# Who holds the GPU memory (dedicated) and the RAM.
# Windows' counters cover every GPU (here also the integrated one that drives the
# screen), per adapter ("luid_..."). They only count memory apps allocate; the
# NVIDIA driver's own reservations (most of nvidia-smi's number when idle) are not in them.
$gpuLines = @()
try {
  # SilentlyContinue: a process exiting mid-read makes Get-Counter report an error
  # for that one instance; the others are still valid.
  $gpuCounters = (Get-Counter '\GPU Process Memory(*)\Dedicated Usage' -ErrorAction SilentlyContinue).CounterSamples |
    Where-Object { $_.CookedValue -gt 0 } |
    ForEach-Object {
      $procId = if ($_.InstanceName -match 'pid_(\d+)') { [int]$Matches[1] } else { 0 }
      $luid = if ($_.InstanceName -match '(luid_0x[0-9a-f]+_0x[0-9a-f]+)') { $Matches[1] } else { "?" }
      $p = Get-Process -Id $procId -ErrorAction SilentlyContinue
      [pscustomobject]@{ Adapter = $luid; Name = if ($p) { $p.ProcessName } else { "pid $procId" }; MiB = $_.CookedValue / 1MB }
    }
  $adapters = $gpuCounters | Group-Object Adapter | ForEach-Object {
    [pscustomobject]@{ Adapter = $_.Name; Total = ($_.Group | Measure-Object MiB -Sum).Sum; Procs = $_.Group } }
  $n = 0
  foreach ($a in ($adapters | Sort-Object Total -Descending)) {
    $n++; $label = "GPU adapter $n ($($a.Adapter))"
    $gpuLines += "* **$label**, $([math]::Round($a.Total)) MiB in total:"
    $gpuLines += $a.Procs | Group-Object Name |
      ForEach-Object { [pscustomobject]@{ Name = $_.Name; MiB = ($_.Group | Measure-Object MiB -Sum).Sum } } |
      Sort-Object MiB -Descending | Select-Object -First 8 |
      ForEach-Object { "  * $($_.Name): $([math]::Round($_.MiB)) MiB" }
  }
} catch { Write-Host "GPU process counters failed: $_" -ForegroundColor Yellow }
$ramProcs = Get-Process | Group-Object ProcessName |
  ForEach-Object { [pscustomobject]@{ Name = $_.Name; MB = [math]::Round((($_.Group | Measure-Object WorkingSet64 -Sum).Sum) / 1MB) } } |
  Sort-Object MB -Descending | Select-Object -First 10

$date = Get-Date -Format "yyyy-MM-dd HH:mm"
$machine = (Get-CimInstance Win32_ComputerSystem)
$lines = @(
  "# Windows memory baseline: $($machine.Manufacturer) $($machine.Model)",
  "",
  "| | |", "|---|---|",
  "| Date | $date |",
  "| Windows | $((Get-CimInstance Win32_OperatingSystem).Caption) $((Get-CimInstance Win32_OperatingSystem).Version) |",
  "| GPU | $gpuName, $vramTotal MiB, driver $driver |",
  "| RAM | $ramTotalGB GB usable |",
  "| WSL / VirtualBox running | $(if ($vms) { 'YES (numbers include them)' } else { 'no' }) |",
  "",
  "Method: $Samples samples, $IntervalSec s apart (same as tensor bench). No AI model loaded.",
  "",
  "| Sample | VRAM used (MiB) | RAM used (GB) |", "|---|---|---|"
)
$lines += $rows | ForEach-Object { "| $($_.Sample) | $($_.VramMiB) | $($_.RamGB) |" }
$lines += ("| **Mean +/- sd** | **{0:N0} +/- {1:N0} ({2:N1}% of {3})** | **{4:N2} +/- {5:N2} ({6:N1}% of {7})** |" -f $v.Mean, $v.Sd, (100 * $v.Mean / $vramTotal), $vramTotal, $r.Mean, $r.Sd, (100 * $r.Mean / $ramTotalGB), $ramTotalGB)
$lines += @("", "Dedicated GPU memory allocated by apps, per GPU adapter (Windows counters, a snapshot). With an integrated GPU driving the screen, most apps use that one. The NVIDIA driver's own reservations aren't attributed to apps, so the VRAM row above (nvidia-smi) is the number to compare.", "")
$lines += if ($gpuLines) { $gpuLines } else { "* (Windows' GPU memory counters not available)" }
$lines += @("", "Largest RAM users (working set):", "")
$lines += $ramProcs | ForEach-Object { "* $($_.Name): $($_.MB) MB" }
$lines += @("", "Open apps matter: say which ones were open when quoting this number.")

$out = Join-Path $outDir ("{0}-windows-memory.md" -f (Get-Date -Format "yyyy-MM-dd-HHmm"))
$lines | Out-File -FilePath $out -Encoding utf8
Write-Host ""
$lines | ForEach-Object { Write-Host $_ }
Write-Host ""
Write-Host "Saved: $out"
