# Project Context: TensorOS (Minimal Inference Appliance OS)

## Overview
We are building **TensorOS**, a minimal, immutable Linux micro-distribution that boots bare-metal hardware straight into an OpenAI-compatible inference API powered by `llama.cpp`.

**Product goal:** turn existing hardware into private AI infrastructure in minutes instead of hours. Plug in a USB drive, boot, and get a working, authenticated AI API with no manual setup. This is being built as a potential startup, not only a portfolio project. Architecture decisions should leave room for a real product (updates, security, fleet management) without building those parts before they're needed.

The value of TensorOS is **appliance simplicity**, not raw speed:
* **Boot-to-API:** No package manager, no login, no services to manage. Power on and the API comes up.
* **Immutable & reproducible:** The OS is read-only and every boot is identical. User data (models, config) lives on a separate partition.
* **Small attack surface:** No `systemd`, desktop environment, unused drivers or background daemons. It does one job.
* **Predictable:** It loads exactly the configured model and fails with a clear error. It never silently does something else.

Performance claims must be backed by measurements (see **Benchmarking** below). We don't assume a stripped OS makes inference faster. Inference is bound by GPU memory bandwidth, and a headless stock server already uses almost no VRAM.

### Product Vision (decided 2026-11-15)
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
  * Firmware: UEFI. Secure Boot must be turned off for testing (unsigned kernel).
  * Boot media: 29 GB USB stick.
* **Build Location:** The repo lives under `OneDrive\Desktop` on NTFS. **Never build there.** The kernel source has filenames that differ only by case, `/mnt/c` is slow from WSL2, and OneDrive would try to sync the build output. All build artifacts go on the WSL ext4 filesystem at `$BUILD_DIR` (default `~/tensoros-build`). Scripts can stay in the repo.
* **Testing & Virtualization:** `qemu-system-x86_64` (and VirtualBox via `scripts/run_vbox.ps1`) for boot validation without rebooting the host. VMs can't test the GPU path, so GPU work is validated on the real laptop via USB boot. Everything that doesn't need the GPU (config parsing, partition discovery, supervision, API auth) must still be tested in QEMU first.
* **Image Size:** Phase 1 ISO budget: under 100MB. Phase 2 grows a lot because CUDA libraries (`libcublas`/`libcublasLt`) are hundreds of MB; set its size budget once we measure it. Model weights are always excluded.

## Core Architecture Stack
1. **Kernel Layer:** Custom-compiled Linux LTS kernel (`6.6.y`) with a stripped `.config` (no sound, no DRM desktop layers, no legacy peripherals, preemptible scheduling, PCIe and loadable module support for NVIDIA). Phase 2 adds: EFI framebuffer console (UEFI laptops have no VGA text mode), USB storage, exFAT, `r8169`.
2. **Userspace / RootFS:** **glibc-based** rootfs, because NVIDIA's userspace driver (`libcuda.so`) is glibc-only and dynamically linked. **No musl.**
   * POSIX utilities come from **BusyBox** (static binary; it doesn't depend on the rootfs libc).
   * The glibc runtime (`ld-linux-x86-64.so.2`, `libc`, `libm`, `libstdc++`, `libgcc_s`, etc.) is copied from the build host (Ubuntu 24.04, glibc 2.39). Anything we compile on the host, like `llama-server`, is then guaranteed to match the libraries it runs against. `scripts/02_build_rootfs.sh` verifies this at build time and `/init` checks it at boot with a small C++ test binary.
   * No `systemd`. A custom `/init` shell script runs as `PID 1`.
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
| 1. `TENSOROS` | FAT32, active | Standalone UEFI GRUB (`EFI/BOOT/BOOTX64.EFI`), kernel, initramfs (the OS), `tensoros.id` marker. Replaceable for OS updates (`write_usb.ps1 -UpdateOS`). |
| 2. `TENSOR_DATA` | **exFAT** | `models/*.gguf`, `tensoros.conf` (user-editable in Notepad), `.tensoros/` (generated state: API key, events log). |

MBR partition table (the layout most bootable USB tools use; UEFI firmware boots it reliably). The USB boots via UEFI only; the Phase 1 ISO remains the BIOS path.

exFAT is used because Windows, macOS and Linux can all read and write it and it holds files over 4 GB (an 8B model is ~5 GB). FAT32 can't; ext4 isn't writable from Windows (ext4 is also accepted, for Linux users and the QEMU/VirtualBox test image). `/init` finds the data partition **by label**, not by device name, and detects its filesystem with `blkid` before mounting. **Labels must be 11 characters or fewer:** exFAT and FAT32 can't hold longer ones, and Windows drops them silently (this is why it's `TENSOR_DATA`, not `TENSOROS_DATA`).

Planned later (not in v0.2): a third, encrypted state partition for secrets (Phase 6). Paths must be designed so it can be added without changing anything else. Note that exFAT has no Unix permissions and anyone holding the USB stick can read it; real protection needs encryption.

### Configuration (`tensoros.conf`)
```
MODEL=models/Qwen3-1.7B-Q8_0.gguf
PORT=8080
CONTEXT=8192
GPU_LAYERS=all
ALLOW_LAN=true
API_KEY=
```
`GPU_LAYERS` is `all` or 0–999; `0` runs on the CPU (VMs). With no NVIDIA GPU and `GPU_LAYERS` not 0, the inference service refuses to start with a clear error instead of silently falling back to the CPU.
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

### Phase 3 — Developer-Ready (v0.3)
Make TensorOS pleasant for a developer to operate:
* `curl` (built with HTTPS support).
* SSH access (small server such as `dropbear`), using a public key the user puts on the data partition. Never password login.
* A `tensor` command: `tensor status` (GPU, model, API, memory, uptime), `tensor logs`, `tensor pull <model>` (download from Hugging Face with checksum verification), `tensor chat` (chat on the console), `tensor config` (edit + validate).
* `nano` alongside `vi`.
* SquashFS root + zstd: RAM back down and kernel → `/init` back toward 1 s.
* Quickstart docs: boot, then OpenAI SDK (Python/JS) and curl examples.
* Qwen3 8B as the realistic default test model.

### Phase 4 — Public Developer Release (v0.4)
Others can download and use it:
* Lite and Ready USB images from one build (see **Distribution**).
* Support NVIDIA RTX 20–50 series (`CUDA_ARCHS`, Turing firmware), and a hardware compatibility list.
* README with requirements (initially: NVIDIA RTX 20-series or newer, Ethernet, UEFI with Secure Boot off).
* License review before distributing anything: model licenses (Qwen/Mistral Apache 2.0 preferred for Ready), NVIDIA driver and CUDA redistribution terms, and the open-core decision.
* **Before starting:** re-evaluate the build system (custom scripts vs. Buildroot vs. Debian-based userspace).
* Wi-Fi (many developers use laptops): driver + firmware + credentials on the data partition.

### Phase 5 — Benchmarks
See **Benchmarking**: TensorOS vs. Windows vs. Ubuntu Server on the same hardware. Results in `docs/benchmarks/`. Only these numbers may be used in public claims.

### Phase 6 — Enterprise
Fleet management, secure networking (TLS, firewall), stronger auth (tokens/SSO), encrypted state/secrets partition (TPM-backed), Secure Boot signing, signed A/B OS updates, reliable boot recovery, monitoring/metrics, broader hardware (more NICs, more GPUs, dedicated servers).
