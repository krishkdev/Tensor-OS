# Project Context: TensorOS (Minimal Inference Appliance OS)

## Overview
We are building **TensorOS**, a minimal, immutable Linux micro-distribution that boots bare-metal hardware straight into an OpenAI-compatible inference API powered by `llama.cpp`.

**Product goal:** turn existing hardware into private AI infrastructure in minutes instead of hours. Plug in a USB drive, boot, and get a working, authenticated AI API with no manual setup. This is being built as a potential startup, not only a portfolio project. Architecture decisions should leave room for a real product (updates, security, fleet management) without building those parts before they're needed.

The value of TensorOS is **appliance simplicity**, not raw speed:
* **Boot-to-API:** No package manager, no login, no services to manage. Power on and the API comes up.
* **Immutable & reproducible:** The OS is read-only and every boot is identical. User data (models, config) lives on a separate partition.
* **Small attack surface:** No `systemd`, desktop environment, unused drivers or background daemons. It does one job.
* **Predictable:** It loads exactly the configured model and fails with a clear error. It never *silently* does something else: when it adapts to the hardware (e.g. CPU fallback with `GPU_LAYERS=auto`), it says so on screen, in `tensor status` and in the logs.
* **Works on the PC you have (decided 2026-11-15):** TensorOS boots on any modern 64-bit PC, uses the best AI hardware it finds, and clearly reports what it found and what it's using. It never just fails on unsupported hardware.

Performance claims must be backed by measurements (see **Benchmarking** below). We don't assume a stripped OS makes inference faster. Inference is bound by GPU memory bandwidth, and a headless stock server already uses almost no VRAM.

### Long-term vision (decided 2026-11-17)
TensorOS becomes an **AI-first OS**: an assistant that runs in the background and helps the user with day-to-day work and decisions, with a **GUI**. The AI is built into the OS, not bolted on as an app. The appliance below is **stage 1**, the engine this is built on; nothing in it is thrown away.
* **"OS level", not kernel level.** The AI runs as a privileged, always-available **system service** in userspace (crash-isolated, GPU through CUDA/Vulkan, which are userspace). It is never put inside the kernel: no GPU access there, a model bug would crash the machine, and an AI reading untrusted text (prompt injection) must never hold kernel privileges.
* **Layers:** (1) **AI engine**: local models on the best hardware found (today's TensorOS). (2) **Context**: the user's files, calendar, mail, browser, notifications, screen, with the user's permission, kept in a private local memory. (3) **Actions**: the AI can do things only through a permission system the user controls; consequential actions need confirmation. (4) **GUI shell**: the assistant is part of the desktop, one keystroke away, proactive. Build the GUI on an existing Linux desktop stack (Wayland); write the AI shell, not a browser or office apps.
* **Local-first, not local-only.** The user's memory and context **never leave their device**; that is the privacy promise. Compute comes in tiers: (1) a small model on the device (CPU/iGPU, any laptop) for the always-on work; (2) a TensorOS box at home or in the office for bigger models (the appliance as a "home AI server"); (3) an **opt-in** cloud model for the hardest questions, per task, showing what would be sent. Never a silent cloud default.
* **It suggests, the user decides:** small models are confidently wrong at times, so decisions show their reasons and stay the user's.
* **Audience order:** **A. developers first** (now: they accept Linux and USB boot). **B. small offices that need privacy** (clinics, law firms, accountants): only once the GUI is production-ready, because Linux isn't friendly enough for non-developers before that. Normal consumers don't install operating systems; if they are ever targeted, it's through preinstalled hardware or an assistant app on the OS they already have.
* **Order of work:** prove the engine on real hardware → AI layer services (context, memory, permissions, actions) usable through an API → GUI shell → then B.
* **AI layer design draft:** `docs/design/ai-layer.md` (2026-11-17; not built yet). Key rules: the model proposes, a non-AI broker enforces permissions; outside content is untrusted data; actions with outside effects need confirmation; personal memory requires the encrypted state partition first.

### Stage 1: the appliance (decided 2026-11-15; still the current product)
* **What it is:** a **usable AI appliance**, not a general-purpose OS. No package manager, no desktop, no installing apps. Like a router or NAS: it does one job, and ships with the tools needed to operate, inspect and fix it.
* **Who it's for:** **developers first**, then **enterprises** over time. Developers adopt tools and bring them into companies; enterprise features come later (see Phase 6).
* **How it's used:** over the **network first**. Other devices and code talk to the OpenAI-compatible API (OpenAI SDKs, LangChain, curl, the built-in web chat). Chatting on the machine's own screen (`tensor chat`) is a small extra for demos. An **AI agent sandbox** (the model running commands inside the OS, reset on every reboot) is a possible later product line, not current scope.
* **Target hardware:** PCs people already have, mainly **gaming PCs and office/developer workstations** with an NVIDIA GPU, booted from USB. Dedicated servers come later with the enterprise work.
* **Pitch:** *"Turn the PC you already have into a private, OpenAI-compatible AI server, with all of its GPU memory, in 5 minutes. Unplug the USB and it's your normal PC again."*

#### Positioning rules (honest claims only)
* **The main value is time and reliability:** minutes instead of hours of driver/CUDA/runtime setup, the same every boot, self-recovering after crashes and reboots.
* **Memory claim: compare against the OS the machine would otherwise run (Windows, desktop Linux), not against Ubuntu Server.** Measured on the dev laptop: Windows desktop apps hold ~1 GB of the RTX 5050's 8 GB VRAM. A headless Ubuntu Server uses almost no VRAM and only slightly more RAM than TensorOS could, so "lighter than Ubuntu Server" is **not** a selling point. Don't make it.
* **Current caveat:** TensorOS v0.2 uses ~1.1 GB RAM because the whole rootfs (including CUDA libraries) sits in RAM. Fix it (SquashFS, Phase 3) before making any RAM claim.
* Every number in marketing or docs must come from `docs/benchmarks/`.

#### Business direction (for later, but don't block it)
Likely **open core**: the OS free (possibly open source) for developers; paid enterprise features such as fleet management, signed updates, security features and support. Keep this in mind for licensing (Phase 4 license review) and for architecture: immutable versioned images, one validated config file that can be pushed centrally, room for stronger auth than a single API key, and health/metrics endpoints.

### Distribution: Lite and Ready
One codebase and one OS image, shipped two ways (Phase 4):
* **TensorOS Lite:** the OS plus an empty data partition. The user adds a model.
* **TensorOS Ready:** the same OS, with a default model preloaded on the data partition.

The model is **never** baked into the OS image. OS and model update independently.

### Boot-Time Goal
* **Kernel to `/init` in under 1 second** (measured from kernel start, excluding firmware/POST).
* **API ready as soon as the model weights finish loading.** Weight loading (GBs from disk) and NVIDIA driver init will dominate total boot time, and that's expected.

## Host Environment & Constraints
* **Primary Build Machine:** Windows laptop (Acer Nitro ANV16) running WSL2 (Ubuntu 24.04). AMD Ryzen 5 240, 15 GB RAM.
* **Phase 2 Target Hardware (same laptop, booted from USB):**
  * GPU: **NVIDIA GeForce RTX 5050 Laptop** (Blackwell, compute capability 12.0 / `sm_120`, 8 GB VRAM). The AMD Radeon 760M iGPU drives the display; TensorOS uses the NVIDIA GPU for compute only.
  * Network: **Killer E2600 Gigabit Ethernet** (Realtek, `r8169` driver), connected by cable. Wi-Fi (MediaTek MT7922) is out of scope for Phase 2.
  * Firmware: UEFI. v0.2 needed Secure Boot off (unsigned kernel); from v0.3 the stick is signed (dev key, enrolled once per PC), so Secure Boot can stay on.
  * Boot media: 29 GB USB stick.
* **Build Location:** The repo lives under `OneDrive\Desktop` on NTFS. **Never build there.** The kernel source has filenames that differ only by case, `/mnt/c` is slow from WSL2, and OneDrive would try to sync the build output. All build artifacts go on the WSL ext4 filesystem at `$BUILD_DIR` (default `~/tensoros-build`). Scripts can stay in the repo.
* **Testing & Virtualization:** `qemu-system-x86_64` (and VirtualBox via `scripts/run_vbox.ps1`) for boot validation without rebooting the host. VMs can't test the GPU path, so GPU work is validated on the real laptop via USB boot. Everything that doesn't need the GPU (config parsing, partition discovery, supervision, API auth) must still be tested in QEMU first.
* **Image Size:** Phase 1 ISO budget: under 100MB. Phase 2 grows a lot because CUDA libraries (`libcublas`/`libcublasLt`) are hundreds of MB; set its size budget once we measure it. Model weights are always excluded.

## Core Architecture Stack

> **Base decision (2026-11-17): TensorOS moves to a minimal Debian 13 ("trixie") base**, with Debian's own signed kernel, shim and GRUB, systemd, udev and NetworkManager, so the GUI direction gets the standard Linux plumbing instead of us rebuilding it. Debian over Ubuntu: lighter, no snaps, no company or trademark dependency; AI speed is identical (GPU, NVIDIA driver and llama.cpp are ours either way). We build and sign the NVIDIA open modules for Debian's kernel ourselves; NVIDIA PCs with Secure Boot on enroll the TensorOS key once. Plan and milestones D1–D5: `docs/design/debian-base.md`. **D1 (headless Debian base) built and passing in QEMU 2026-11-17:** `bash scripts/debian/build_all.sh`; Secure Boot on with only Microsoft's keys boots with no enrollment; the full self-test passes (`tensor-selftest` under systemd). **D2 (NVIDIA modules for Debian's kernel, signed with the TensorOS key) built and passing in QEMU 2026-11-17:** signature accepted with the key enrolled, refused without it (CPU fallback). **D3 (light desktop) built and passing in QEMU 2026-11-17:** greetd auto-login → labwc + waybar (live TensorOS item) + Firefox ESR for the web chat; status screen on tty2; +80 MB RAM over headless. **D4 (A/B OS updates, signed, automatic rollback) built and passing in QEMU 2026-11-17:** `tensor update apply <bundle|url>`; `scripts/debian/30_update.sh` builds bundles; `scripts/debian/test_update.sh` proves install, confirm, tamper refusal and rollback over four boots. **D5 (flashable Lite/Ready images on the Debian base) built and passing in QEMU 2026-11-17:** `BASE=debian bash scripts/07_build_images.sh` (Lite 1.3 GB, Ready 6.0 GB), first-boot growing via `tensor-expand.service`, `BASE=debian bash scripts/test_images.sh` passes; UEFI only. Next: the Nitro real-GPU test on the Debian base, then the AI layer. Everything below describes the current stage-1 appliance (custom kernel, `/init`, runit), which stays buildable (tag `v0.3-appliance` before the first change) until the Debian base replaces it.

1. **Kernel Layer:** Custom-compiled Linux LTS kernel (`6.6.y`) with a stripped `.config` (no sound, no DRM desktop layers, no legacy peripherals, preemptible scheduling, PCIe and loadable module support for NVIDIA). Phase 2 adds: EFI framebuffer console (UEFI laptops have no VGA text mode), USB storage, exFAT, `r8169`.
2. **Userspace / RootFS:** **glibc-based** rootfs, because NVIDIA's userspace driver (`libcuda.so`) is glibc-only and dynamically linked. **No musl.**
   * **v0.3+ (decided 2026-11-15): built from Ubuntu 24.04 (noble) packages** with `mmdebstrap` (rootless, user namespaces; no `sudo` at build time). Ubuntu matches the build host exactly (glibc 2.39, the toolchain `llama-server` is compiled with, NVIDIA's CUDA repo). Packages bring firmware, curl, SSH, nano, Wi-Fi tools and later Mesa/Vulkan ready-made and security-maintained instead of hand-copied libraries.
   * **No `systemd`**, no package manager use at runtime. Our `/init` stays `PID 1` and runit supervises services.
   * Packed as a read-only, zstd-compressed **SquashFS** (`rootfs.squashfs` on the `TENSOROS` partition), mounted on demand from the USB, with a RAM (tmpfs) overlay on top for runtime writes, discarded on reboot. This replaces the v0.2 "whole OS in the initramfs" design and fixes its RAM and boot-unpacking cost.
   * A tiny **stage-1 initramfs** (static BusyBox only) finds the boot partition by label, mounts the SquashFS and overlay, and `switch_root`s into the real `/init`.
   * v0.2 (superseded): BusyBox + glibc libraries copied from the build host, all in the initramfs.
3. **Accelerator Layer:** Headless NVIDIA **open** kernel modules (`nvidia.ko`, `nvidia-uvm.ko`), built against our exact kernel and loaded at boot without X11/Wayland. Blackwell GPUs **require** the open modules (driver 575+). Ship the matching userspace driver library (`libcuda.so`, same version as the modules) and the CUDA runtime libraries. `/init` creates the `/dev/nvidia*` device nodes itself (no udev).
4. **Runtime Layer:** `llama-server` (from `llama.cpp`) **only**. No vLLM: it needs Python/PyTorch, which is several GB and can't fit an appliance image. `llama-server` is **linked dynamically** against glibc and CUDA, built with the CUDA toolkit (12.8+ for `sm_120`) in WSL.

### Boot and Service Structure
Keep `/init` minimal. Separate responsibilities into small scripts (shell scripts for v0.2; they can be replaced by real programs later):

| Component | Responsibility |
|---|---|
| `/init` (PID 1) | Mount pseudo-filesystems, load kernel modules, bring up the network, find and mount the data partition, start the supervisor. Falls back to a shell on fatal errors. |
| `tensor-modeld` | Read and validate `tensoros.conf`, check the configured model file exists, generate/load the API key, write the resolved runtime settings for the inference service. |
| `tensor-inferenced` | Check the GPU is initialized, then `exec` `llama-server` with the resolved settings. |
| Supervisor | BusyBox runit applets (`runsvdir`, `runsv`, `sv`, `svlogd`; verified present in our BusyBox build). Restarts `tensor-inferenced` if it crashes; logs go through `svlogd` to the data partition. |

### USB Layout (v0.2)
| Partition | Filesystem | Contents |
|---|---|---|
| 1. `TENSOROS` | FAT32, active | Standalone UEFI GRUB (`EFI/BOOT/BOOTX64.EFI`), kernel, initramfs, `tensoros.id` marker; from v0.3 also `tensoros/rootfs.squashfs` (the OS itself; the initramfs becomes a small stage 1). Replaceable for OS updates (`write_usb.ps1 -UpdateOS`). |
| 2. `TENSOR_DATA` | **exFAT** | `models/*.gguf`, `tensoros.conf` (user-editable in Notepad), `.tensoros/` (generated state: API key, events log). |

MBR partition table (the layout most bootable USB tools use; UEFI firmware boots it reliably). The USB boots via UEFI only; the Phase 1 ISO remains the BIOS path.

exFAT is used because Windows, macOS and Linux can all read and write it and it holds files over 4 GB (an 8B model is ~5 GB). FAT32 can't; ext4 isn't writable from Windows (ext4 is also accepted, for Linux users and the QEMU/VirtualBox test image). `/init` finds the data partition **by label**, not by device name, and detects its filesystem with `blkid` before mounting. **Labels must be 11 characters or fewer:** exFAT and FAT32 can't hold longer ones, and Windows drops them silently (this is why it's `TENSOR_DATA`, not `TENSOROS_DATA`).

Planned later (not in v0.2): a third, encrypted state partition for secrets (Phase 6). Paths must be designed so it can be added without changing anything else. Note that exFAT has no Unix permissions and anyone holding the USB stick can read it; real protection needs encryption.

### Configuration (`tensoros.conf`)
```
MODEL=models/Qwen3-8B-Q4_K_M.gguf
PORT=8080
CONTEXT=8192
GPU_LAYERS=auto
GPU_INTEGRATED=false
ALLOW_LAN=true
API_KEY=
```
`GPU_LAYERS`:
* **`auto` (default from v0.3, decided 2026-11-15, implemented 2026-11-16):** use the GPU if a supported one is initialized (as many layers as fit in VRAM, via llama.cpp's `-ngl auto`), otherwise run on the CPU, and say so loudly (banner, e.g. *"Running on CPU: GeForce MX350 not supported"*, plus status and logs).
* `all`: require the GPU; if none is usable, refuse to start with a clear error (for people who want failure over fallback).
* `0`–`999`: number of layers on the GPU; `0` = CPU only.
The "CPU only" boot menu entry (`tensoros.nogpu=1`) always forces the CPU.
* **Never `source` the file** (that would execute it as shell code). Parse `KEY=VALUE` lines against a whitelist of known keys, strip CRLF (it will be edited on Windows), and validate every value: `PORT` numeric 1–65535, `CONTEXT` numeric within bounds, `MODEL` a relative path inside `models/` with no `..`, `ALLOW_LAN` `true|false`, `API_KEY` a safe character set. Unknown keys or invalid values produce a clear error on screen.
* **Model loading:** load exactly the configured `MODEL`. If it's missing or the runtime fails to initialize (e.g. out of VRAM), report a meaningful error. **Never** silently switch to another model. Hardware-aware model selection waits until we have performance data.

### Security (v0.2)
* The API is reachable on the LAN (`ALLOW_LAN=true`) and **always requires an API key**. `llama-server` runs with `--api-key`. There is no unauthenticated mode.
* If `API_KEY` is empty, generate a cryptographically secure key on first boot (from `/dev/urandom`), persist it to `.tensoros/api_key` on the data partition, and show it on the console **only during that first boot**. Later boots say where it's stored. The user can also read it by plugging the USB into another computer.
* `ALLOW_LAN=false` binds to `127.0.0.1` only.
* **Plain HTTP is not secure on untrusted networks:** the key can be intercepted. Phase 2 is for a trusted development LAN only, with no internet-facing port forwarding. Document this clearly. TLS (or an encrypted tunnel) and firewall rules (Phase 6) come before any broader deployment.

### RAM Usage Watch
The current design unpacks the whole rootfs into RAM (initramfs). **Measured (v0.2):** initramfs 598 MB compressed (gzip), rootfs 965 MB, ~1.1 GB RAM used after boot; kernel → `/init` rose from 0.63 s to ~2.4–2.5 s in QEMU/KVM (unpacking). Almost all of it is CUDA (`libcublasLt` alone is 493 MB). **Decision:** move to a small boot initramfs plus a compressed read-only **SquashFS** root mounted from the boot partition (read on demand, not copied into RAM) in Phase 3. Quick partial win: install `zstd` in WSL; `02_build_rootfs.sh` then uses zstd automatically (faster unpacking).

Also: `/init` is the only thing allowed to load kernel modules. It sets `/proc/sys/kernel/modprobe` to `/bin/false` after loading them, because NVIDIA's libcuda otherwise runs `modprobe nvidia` on its own when the driver isn't loaded.

## Benchmarking (Required Before Making Performance Claims)
Compare TensorOS against **stock Ubuntu Server/Minimal** (headless) on the **same hardware, same model file and quantization, same `llama-server` build and flags**. Measure:
* Prompt processing and generation throughput (tokens/sec), e.g. `llama-bench` and API-level requests.
* Time-to-first-token and latency percentiles (p50/p99) under a fixed request load.
* Idle RAM, free VRAM and free system RAM after the model loads.
* Boot timeline: firmware → kernel → `/init` → driver loaded → weights loaded → API ready.
* Power consumption and operational reliability (crash recovery, reboot recovery).

Run each benchmark several times and report the mean and variance. Keep scripts in `scripts/bench/` and results in `docs/benchmarks/`.

## Coding & Execution Guidelines for Claude
* **Automation First:** Write clean, idempotent bash build scripts rather than running one-off ad-hoc commands.
* **Directory Structure:** All build artifacts go in `$BUILD_DIR` (default `~/tensoros-build`, on WSL ext4). Never put them in the repo tree under OneDrive. A repo-local `build/` symlink to it is fine and must be `.gitignore`d.
* **Non-Interactive Configs:** When configuring the Linux kernel or BusyBox, use `scripts/config` (from the Linux source tree) or `sed` fragments rather than requiring manual `make menuconfig` interaction. Kernel options live in `configs/kernel.fragment` and are verified after `olddefconfig`.
* **Verification:** Verify each build phase by booting in QEMU (`scripts/run_qemu.sh --smoke` / `--iso --smoke`) with no kernel panic. GPU features are verified on the real laptop.
* **Never write to the USB stick or any disk without asking the user first**, naming the exact target disk. Writing erases it.

---

## Roadmap

### Phase 1 — Minimal OS ✅ Complete (v0.1)
Custom 6.6 kernel, static BusyBox + glibc initramfs, PID 1 `/init` with DHCP and boot timing, bootable GRUB ISO (BIOS only), QEMU and VirtualBox runners with automated self-tests. Measured kernel → `/init`: 0.63–0.74 s in QEMU/KVM.

Build: `scripts/00_check_env.sh`, `01_build_kernel.sh`, `02_build_rootfs.sh`, `03_build_iso.sh`; test: `scripts/run_qemu.sh [--iso] [--smoke]`, `scripts/run_vbox.ps1 [-SelfTest]`.

### Phase 2 — AI Inference Appliance (v0.2) ⏳ In progress: built and VM-tested, laptop test pending
Built: kernel Phase 2 options (EFI framebuffer, USB/UAS, exFAT, `r8169`, USB HID); NVIDIA 620.70.06 open modules + firmware + `libcuda` (`04_build_nvidia.sh`); `llama-server` from llama.cpp `b12332` with CUDA 13.3 for `sm_120` (`05_build_llama.sh`); test model **Qwen3 1.7B Q8_0** from Qwen's official repo, checksum pinned (`fetch_model.sh`; Qwen publishes no Q4_K_M for 1.7B); `tensor-modeld` (37 unit tests in `tests/test_modeld.sh`), `tensor-inferenced` under runit; USB builder (`06_build_usb.sh`) and Windows writer (`write_usb.ps1`); `run_qemu.sh --usb` (OVMF) and `run_vbox.ps1 -Usb` (VirtualBox UEFI).

Measured so far: on the RTX 5050 through WSL, ~9,900 tok/s prompt and ~157 tok/s generation (Qwen3 1.7B Q8_0), 3.1 GB VRAM. In VMs (CPU only): API ready ~20–60 s after power-on.

**Phase 2 acceptance criteria.** v0.2 is complete only when all of these pass:
1. Cold boots on the RTX 5050 laptop from USB. ⏳ laptop
2. Detects and initializes the NVIDIA GPU. ⏳ laptop
3. Mounts the USB data partition. ✅ QEMU/VirtualBox (ext4); exFAT on the real stick ⏳ laptop
4. Reads and validates `tensoros.conf` (and rejects invalid values with a clear error). ✅
5. Loads Qwen3 1.7B with GPU acceleration (layers offloaded to the GPU). ⏳ laptop (works in WSL)
6. Exposes an API-key-authenticated inference endpoint on the trusted LAN (unauthenticated requests are rejected). ✅
7. Completes a real inference request from another machine on the network. ✅ from Windows into VirtualBox; ⏳ over real LAN
8. Automatically restarts the inference server after an unexpected crash (e.g. `kill -9`). ✅
9. Recovers after a reboot with no manual intervention (same API key, same model, API back up). ✅ (cold reboot; VirtualBox's EFI firmware crashes on *warm* reset, QEMU/OVMF doesn't, so it's a VirtualBox bug)

**Also part of finishing Phase 2:** one measurement for the pitch: free VRAM and RAM on the laptop under Windows (normal apps open) vs. TensorOS with the model loaded. Record it in `docs/benchmarks/`.

Laptop test prerequisites: BitLocker is on for C:, so suspend it before turning off Secure Boot (`manage-bde -protectors -disable C: -RebootCount 3`) and have the recovery key; Acer BIOS needs a supervisor password set before Secure Boot can be changed; Ethernet cable plugged in.

### Phase 3 — Works on Most PCs + Developer-Ready (v0.3) ⏳ Started 2026-11-15
Goal: boots on any modern 64-bit PC, uses the best AI hardware it finds, reports clearly what it found. Laptop testing of v0.2 is paused; the remaining Phase 2 hardware checks get folded into testing v0.3. Order:
1. **Ubuntu 24.04 userspace (mmdebstrap) + read-only SquashFS root + stage-1 initramfs.** Foundation: RAM, boot speed, easy access to drivers and tools. ✅ Built and passing the QEMU UEFI/USB self-test (2026-11-15): kernel → `/init` 4.87 s → 1.90 s, +953 MB RAM available (`docs/benchmarks/2026-11-15-v0.3-squashfs-vs-v0.2-initramfs.md`). Not yet tested on real hardware. Build everything with `scripts/build_all.sh`.
2. **Hardware probe:** build drivers as modules plus firmware; at boot list PCI/USB devices, load only matching drivers, then lock module loading. Show the result on the banner and save a hardware report to the data partition (becomes the compatibility list). ✅ Built and passing the QEMU self-test (2026-11-16): Ethernet drivers (Intel e1000/e1000e/igb/igc, Realtek r8169/r8152, Broadcom tg3, Aquantia, USB Ethernet and phone tethering, virtio) are modules staged by `01b_stage_modules.sh` with only the firmware they request (from Ubuntu's `linux-firmware-*` packages, `configs/firmware-packages.txt`). `/init` loads drivers by device modalias on every bus (NVIDIA excluded via `modprobe.d`, loaded explicitly), adds ~0.2 s, prints "not used" lines (Wi-Fi, AMD/Intel GPUs, NICs without a driver) and writes `.tensoros/hardware/<vendor_model>.txt` (no serials or MAC addresses). Boot-critical drivers (USB storage, filesystems) stay built in. Devices plugged in after boot get no driver (module loading is locked). Not yet tested on real hardware.
3. **All NVIDIA RTX 20/30/40/50** (`CUDA_ARCHS`, Turing firmware) + **`GPU_LAYERS=auto` CPU fallback** + **runtime CPU feature detection** in llama.cpp (no crash on CPUs without AVX2). ✅ Built and passing QEMU (2026-11-16):
   * llama.cpp is built with loadable backends (`GGML_BACKEND_DL`): `libggml-cuda.so` with code for `sm_75/86/89/120` (verified with `cuobjdump`), and all 15 x86 CPU variants (`GGML_CPU_ALL_VARIANTS`, x64 → SSE4.2 → AVX → AVX2 → AVX-512/zen4/AMX) in `/usr/lib/tensoros/ggml`. llama.cpp loads the best CPU variant at runtime. QEMU: host Ryzen picked `zen4`, `-cpu Westmere` (no AVX) picked `sse42` and answered. The llama build takes ~27 min; the stage shrank to 687 MB, because server and bench share the libraries.
   * Turing GSP firmware (`gsp_tu10x.bin`, `ucodes_tu10x.bin`, +29 MB) is shipped.
   * `tensor-compute` makes the GPU/CPU decision once, and both `/init` (banner) and `tensor-inferenced` use it. With `auto`, llama.cpp's own `--n-gpu-layers auto` fits as many layers as VRAM holds. The CPU fallback shows `>>> RUNNING ON CPU <<<` and the reason on the banner. The API-ready message shows the layers on the GPU and the CPU variant. `all`/`N>0` without a GPU refuse to start with a fix hint (verified in QEMU). State files: `/run/tensoros/compute`, `compute.actual`.
   * Not yet tested on a real GPU: the 4-arch CUDA backend, `-ngl auto` fitting, and Turing.
4. **Network:** common Ethernet chips (Intel, Realtek 1G/2.5G, Broadcom), USB Ethernet adapters, phone USB tethering, then **Wi-Fi**. ✅ Built and passing QEMU (2026-11-16):
   * `/init` tries DHCP on every wired port with a link (Ethernet, USB adapters, `usb0` tethering). It waits up to 6 s for a cable. Only then does it use Wi-Fi.
   * `udhcpc` now stays running and renews the lease (v0.2's one-shot `-q` never renewed). A renewal with the same address no longer flushes it.
   * The data partition and config are read before the network.
   * Wi-Fi: `WIFI_SSID` / `WIFI_PASSWORD` / `WIFI_COUNTRY` in `tensoros.conf` are validated by modeld. The SSID is written as hex and the password quoted, so no value can break `wifi.conf`. It is checked before the model, so a drive without a model still gets online. WPA2 and WPA3 (SAE), or an open network. Wi-Fi rfkill soft-blocks are lifted; a hardware switch is reported.
   * Drivers (modules): iwlwifi, MT7921/MT7922, rtw88, rtw89, ath10k, brcmfmac. Firmware +65 MB uncompressed; SquashFS is 625 MB. Ubuntu `wpasupplicant`, `wireless-regdb`, `iw`, plus `hostapd` for the test.
   * Failures are explained on the banner ("NO NETWORK: no cable connected (eth0); Wi-Fi … not joined (wrong password…)").
   * Verified in QEMU with `mac80211_hwsim`: GRUB hotkey `w` (`GRUB_KEY=w scripts/run_qemu.sh --usb --smoke`) runs a test WPA2 access point plus a DHCP server on one simulated radio. TensorOS joins it from the other and passes the full API self-test.
   * Not yet: ath11k/ath12k (Qualcomm Wi-Fi 6/7), wpa_supplicant/udhcpc under runit supervision (they're plain daemons), hotplugged USB network adapters after boot (modules are locked), and real Wi-Fi hardware.
5. **Boot:** legacy BIOS on the USB, and **Secure Boot on** via Microsoft-signed shim + TensorOS key (MOK enrollment once). The Mi Notebook test showed Secure Boot is the #1 first-boot obstacle. ⏳ Built 2026-11-16 (`01a_secureboot.sh`); Secure Boot self-test passes in QEMU:
   * Chain: firmware → Ubuntu's Microsoft-signed shim (`BOOTX64.EFI`) → our GRUB (`grubx64.efi`, built with every module inside, menu in a memdisk, SBAT copied from Ubuntu's signed GRUB of the same version, includes `peimage` so shim checks the kernel) → kernel (`sbsign`) → modules. On a PC without the key, shim can't verify GRUB and opens MokManager: "Enroll key from disk" → `TensorOS-key.cer` (instructions in `SECURE-BOOT.txt` on the stick). No `fbx64.efi` (it would write boot entries into the PC's firmware).
   * The kernel embeds the key and accepts only signed modules (`MODULE_SIG_FORCE`; NVIDIA's are signed in `04_build_nvidia.sh`), runs in lockdown integrity mode always, and has no kexec/hibernation. `/init` reports the state on the banner, `tensor status` and the hardware report.
   * **Dev key only:** `$BUILD_DIR/keys/tensoros-dev.*`, never in the repo or on a stick. A release key (Phase 4) needs offline custody; PCs then re-enroll. The certificate must NOT carry the module-signing-only OID 1.3.6.1.4.1.2312.16.1.2 (shim refuses boot loaders signed with it).
   * Not verified by signatures: the stage-1 initramfs and `rootfs.squashfs` (same as Ubuntu). dm-verity with the root hash in the signed kernel is the fix (Phase 6).
   * QEMU: `SECURE_BOOT=1` (default; key pre-enrolled with virt-fw-vars), `0`, `nokey`, `tamper`; `FIRMWARE=bios`. Under WSL2, KVM crashes on SMM calls from a running kernel (nested-virt bug), so the Secure Boot self-test uses GRUB entry `y` (`efi=noruntime`).
   * Legacy BIOS: GRUB `boot.img` in the MBR + `core.img` before partition 1; `write_usb.ps1` writes them.
   * Not yet tested on real hardware, including MokManager on a real PC and the signed NVIDIA driver under lockdown.
6. **AMD and Intel GPUs via llama.cpp's Vulkan backend** (kernel graphics drivers + Mesa). ⏳ Built 2026-11-16:
   * `libggml-vulkan.so` (loadable backend, 32 MB). Build tools (glslc, Vulkan/SPIR-V headers) are unpacked from Ubuntu packages into `$BUILD_DIR/vulkan-sdk`, no sudo.
   * Kernel: `amdgpu` (with display core) and `i915` as modules plus their firmware (`linux-firmware-amd-graphics`, `-intel-graphics`). The probe loads them only when such a GPU is present; they take the console over from efifb. "CPU only" in the boot menu skips them too (`/run/modprobe.d`).
   * Rootfs: `libvulkan1`, `mesa-vulkan-drivers` (RADV, ANV), `vulkan-tools`. `scripts/rootfs-hooks/prune-mesa.sh` removes Mesa's other drivers and hides lavapipe (software Vulkan) from the loader; only the self-test uses it. SquashFS 626 → 719 MB.
   * `/init` lists devices with `vulkaninfo --summary` (`/run/tensoros/vulkan_devices`: index, type, vendor, name). `tensor-compute` picks one kind only, never a mix: NVIDIA (CUDA), then graphics cards (Vulkan), then integrated GPUs only with **`GPU_INTEGRATED=true`** (new key, default false: they share system RAM and aren't measured to beat the CPU). It passes `GGML_VK_VISIBLE_DEVICES` and `--device` (`none` = CPU only, which also stops llama.cpp using a GPU for prompt processing).
   * llama-server runs with `--log-verbosity 4`: this llama.cpp logs "offloaded N/M layers" only at trace level. The log is in RAM (~8 MB cap).
   * Kernel 6.6 limits: AMD RX 9000 (RDNA 4) and Intel Battlemage / Lunar Lake need newer kernels; they show as "GPU without a driver". Intel Gen 7/8 (Haswell/Broadwell) Vulkan is dropped.
   * QEMU: GRUB entry `k` (`GRUB_KEY=k SECURE_BOOT=0 scripts/run_qemu.sh --usb --smoke`) runs the model through the Vulkan backend on lavapipe.
   * Not yet tested on a real AMD or Intel GPU, including the console takeover and whether an integrated GPU beats the CPU (Nitro checklist has a `llama-bench` comparison for the 760M).
Later, only if users ask: older NVIDIA (GTX 10, MX) via NVIDIA's closed driver.

Developer usability (alongside the above, mostly from Ubuntu packages). ✅ Built and passing QEMU (2026-11-16):
* SSH: `dropbear` under runit (`/etc/sv/tensor-sshd`). It is on only when `ssh/authorized_keys` on the data partition has a key. Key login only (`-s -g`); the host key is kept in `.tensoros/ssh/`; port forwarding works as an encrypted API tunnel.
* The `tensor` command: `status`, `logs`, `models`, `pull` (checks the SHA-256 Hugging Face publishes and deletes the file on a mismatch), `use`, `config [check]`, `restart`, `chat`, `key`.
* `nano`, `curl`, `jq`.
* `docs/quickstart.md`.
* The self-test logs in over SSH with a throwaway test key (only on the test image), runs `tensor status` and `tensor chat`, checks that a wrong SSH key is refused, and pulls a small GGUF, refusing a wrong checksum.
* Qwen3 8B Q4_K_M (official Qwen repo, Apache 2.0, 5.0 GB, checksum pinned in `fetch_model.sh`) is the default model on real drives; Qwen3 1.7B Q8_0 is also on them for quick tests and is the only model on the QEMU test image (a VM runs it on the CPU). ✅ 2026-11-16; not yet run on the Nitro.

Original list:
* `curl` (built with HTTPS support).
* SSH access (small server such as `dropbear`), using a public key the user puts on the data partition. Never password login.
* A `tensor` command: `tensor status` (GPU, model, API, memory, uptime), `tensor logs`, `tensor pull <model>` (download from Hugging Face with checksum verification), `tensor chat` (chat on the console), `tensor config` (edit + validate).
* `nano` alongside `vi`.
* SquashFS root + zstd: RAM back down and kernel → `/init` back toward 1 s.
* Quickstart docs: boot, then OpenAI SDK (Python/JS) and curl examples.
* Qwen3 8B as the realistic default test model.

### Phase 4 — Public Developer Release (v0.4) ⏳ Started 2026-11-16
Others can download and use it:
* Lite and Ready USB images from one build (see **Distribution**). ✅ Built 2026-11-17 (decided: **flashable `.img.xz`** for Rufus / balenaEtcher / dd; `docs/flashing.md`):
  * `scripts/07_build_images.sh` → `$BUILD_DIR/images/tensoros-<v>-{lite,ready}.img.xz` + `SHA256SUMS`. Same layout as `write_usb.ps1` drives (MBR, BIOS boot code, FAT32 `TENSOROS`, exFAT `TENSOR_DATA`). Ready = the default model (Qwen3 8B) only.
  * The exFAT partition is filled without root by a **helper VM**: our kernel + static BusyBox in QEMU copies the files from an ext4 image (mke2fs -d) and compares SHA-256s. (exfat-fuse doesn't work rootless here: it insists on `allow_other`, and WSL's kernel refuses FUSE mounts in a user namespace.)
  * **First boot grows the data partition** to the end of the stick (marker `.tensoros-expand`, only in images): files to RAM (tmpfs), `sfdisk -N 2` + `partx -u` (partition 1 stays mounted; BIOS boot code kept), `mkfs.exfat`, copy back, `diff -r`. Needs free RAM ≥ data + 1 GiB, otherwise it waits for a later boot and says so. A power cut during the copy-back loses the data partition (the OS is untouched; re-flash).
  * `scripts/test_images.sh`: 12 GB virtual stick, UEFI + Secure Boot first boot (grows, self-test passes), BIOS second boot (boot code survived, no regrow), 2 GB RAM (doesn't grow, explains). All pass.
  * Not yet: flashing with Rufus/Etcher on a real stick, and a real PC's first boot.
* A published hardware compatibility list, built from users' hardware reports. ✅ Tooling: reports go in `docs/hardware-reports/`, `scripts/hwcompat.sh` writes `docs/hardware-compatibility.md` (skips VMs, drops IPs). Reports no longer contain the LAN IP either. No real reports yet.
* README with requirements. ✅ `README.md` (says plainly: not yet verified on real hardware).
* License review before distributing anything: model licenses (Qwen/Mistral Apache 2.0 preferred for Ready), NVIDIA driver and CUDA redistribution terms, and the open-core decision. ⏳ Inventory and open questions in `docs/third-party.md` (also `LICENSES/README.txt` on the stick). Done: NVIDIA driver LICENSE and CUDA EULA ship on every stick (`LICENSES/`) and in the image; CUDA libraries are checked byte-for-byte unmodified; each model's LICENSE sits next to it. GPL sources: `scripts/08_collect_sources.sh` → `$BUILD_DIR/sources/tensoros-<v>-sources/` (797 MB, 118 Ubuntu source packages, 0 missing; private deb-src apt config, no root); to be published next to every image. Open: NVIDIA clause 2.7 ("commercial hosting"), CUDA end-user terms, Canonical IP policy, firmware spot-check, TensorOS's own license. Needs a lawyer before public distribution.
* (Build system decided early, in Phase 3 step 1: Ubuntu 24.04 packages via mmdebstrap.)

### Phase 5 — Benchmarks
See **Benchmarking**: TensorOS vs. Windows vs. Ubuntu Server on the same hardware. Results in `docs/benchmarks/`. Only these numbers may be used in public claims.
* Tools ✅ 2026-11-17 (`docs/benchmarks/README.md`): `tensor bench` on TensorOS (memory with and without the model, 5 samples; API latency p50/p99, time to first token and generation speed from llama-server's timings, 20 sequential requests, no prompt cache; llama-bench pp512/tg128 × 5 with the server's GPU and layers; model reload; boot timeline from `/run/tensoros/boot_times`, plus UEFI firmware timing from ACPI FPDT where the PC has it). Report saved in `TENSOR_DATA/.tensoros/bench/`. `scripts/bench/windows_memory.ps1` for the Windows half (same sampling; per-adapter GPU memory from Windows counters, which don't attribute NVIDIA driver reservations to apps). The self-test runs `tensor bench --quick`.
* Not yet: real runs (Nitro), Ubuntu Server comparison, concurrent load, power.

### Phase 6 — Enterprise
Fleet management, secure networking (TLS, firewall), stronger auth (tokens/SSO), encrypted state/secrets partition (TPM-backed), Secure Boot signing, signed A/B OS updates, reliable boot recovery, monitoring/metrics, broader hardware (more NICs, more GPUs, dedicated servers).
