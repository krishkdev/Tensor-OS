# Memory: Windows vs TensorOS (Phase 2 pitch check)

**Question:** how much GPU memory (VRAM) and RAM does the OS a developer would
otherwise run (Windows, with their normal apps) take away from local AI, compared
with TensorOS on the same machine?

This is the Phase 2 measurement for the pitch in CLAUDE.md ("with all of its GPU
memory"). It compares against **Windows**, not Ubuntu Server (see Positioning rules).

## Machine

| | |
|---|---|
| Laptop | Acer Nitro ANV16-42 |
| CPU | AMD Ryzen 5 240 (Radeon 760M iGPU drives the display) |
| GPU | NVIDIA GeForce RTX 5050 Laptop, 8151 MiB VRAM |
| RAM | 15.31 GB usable |

## Windows baseline (2026-11-15)

Conditions: Windows 11, NVIDIA driver 621.01, the user's normal apps open
(Claude desktop app, Discord, Steam, Spotify, NVIDIA App/Overlay, NitroSense,
Overwolf, Riot Vanguard, Edge WebView). VirtualBox and WSL closed (no `vmmem` /
VirtualBox processes). No AI model loaded.

Method: 5 samples, 2 s apart. VRAM from `nvidia-smi --query-gpu=memory.used`,
RAM from `Win32_OperatingSystem` (total minus free; excludes standby cache).

| Sample | VRAM used (MiB) | RAM used (GB) |
|---|---|---|
| 1 | 1514 | 10.09 |
| 2 | 1510 | 10.09 |
| 3 | 1510 | 10.08 |
| 4 | 1510 | 10.09 |
| 5 | 1510 | 10.09 |
| **Mean** | **1511 (18.5% of 8151)** | **10.09 (65.9% of 15.31)** |

28 processes held the NVIDIA GPU open. Largest RAM users (working set):
Claude 2809 MB, svchost 1578 MB, Discord 1041 MB, Steam web helper 940 MB,
Spotify 668 MB, Edge WebView 384 MB, NVIDIA Overlay 372 MB, NitroSense 353 MB.

Earlier spot reading (2026-11-12, different apps open): 1046 MiB VRAM.
VRAM use on Windows depends heavily on which apps are open.

## TensorOS (pending: laptop boot test)

Conditions: TensorOS v0.3 booted from USB, model loaded with all layers on the
GPU, idle. Measured with `tensor bench` (same method: 5 samples, 2 s apart); the
Windows side can be re-measured with `scripts\bench\windows_memory.ps1`.

| | Before model load | After model load |
|---|---|---|
| VRAM used (MiB), `nvidia-smi` | _TBD_ | _TBD_ |
| RAM used (MB), `free -m` | _TBD_ | _TBD_ |

## Caveats

* One machine, one session. Not yet repeated, so no variance figures.
* The Windows number reflects this user's app mix. A different mix will differ;
  a claim must say "with typical apps open" and give the measured range.
* TensorOS v0.2 kept its whole OS in RAM (~1.1 GB, measured in VMs). v0.3 reads
  it from a SquashFS on the stick instead (+953 MB available in QEMU, see
  `2026-11-15-v0.3-squashfs-vs-v0.2-initramfs.md`), so measure v0.3.
