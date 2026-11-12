# Project Context: TensorOS (Minimal Inference Appliance OS)

## Overview
We are building **TensorOS**, a minimal, immutable Linux micro-distribution that boots bare-metal hardware straight into an OpenAI-compatible inference API powered by `llama.cpp`.

The value of TensorOS is **appliance simplicity**, not raw speed:
* **Boot-to-API:** No package manager, no login, no services to manage. Power on and the API comes up.
* **Immutable & reproducible:** The whole OS runs from RAM (`initramfs`), so every boot is identical and nothing drifts.
* **Small attack surface:** No `systemd`, desktop environment, unused drivers or background daemons. It does one job.

Performance claims must be backed by measurements (see **Benchmarking** below). We don't assume a stripped OS makes inference faster. Inference is bound by GPU memory bandwidth, and a headless stock server already uses almost no VRAM.

### Boot-Time Goal
* **Kernel to `/init` in under 1 second** (measured from kernel start, excluding firmware/POST).
* **API ready as soon as the model weights finish loading.** Weight loading (GBs from disk) and NVIDIA driver init will dominate total boot time, and that's expected.

## Host Environment & Constraints
* **Primary Build Machine:** Windows Gaming PC running WSL2 (Ubuntu) with an NVIDIA GPU (CUDA capable) and high multi-core CPU count.
* **Build Location:** The repo lives under `OneDrive\Desktop` on NTFS. **Never build there.** The kernel source has filenames that differ only by case, `/mnt/c` is slow from WSL2, and OneDrive would try to sync the build output. All build artifacts go on the WSL ext4 filesystem at `$BUILD_DIR` (default `~/tensoros-build`). Scripts can stay in the repo.
* **Testing & Virtualization:** `qemu-system-x86_64` for fast, iterative boot and kernel validation without rebooting the host (Phase 1 only). QEMU can't test the GPU path, so Phase 2+ is validated on real hardware (USB boot).
* **Target Output:** A bootable `.iso` image that loads entirely into RAM (`initramfs`). Phase 1 target: under 100MB. Phase 2 grows a lot because CUDA libraries (`libcublas`/`libcublasLt`) are hundreds of MB; set its size budget once we measure it. Model weights are always excluded.

## Core Architecture Stack
1. **Kernel Layer:** Custom-compiled Linux LTS kernel (`6.1.y` or `6.6.y`) with a stripped `.config` (no sound, no graphics/DRM desktop layers, no legacy peripherals, low-latency/preemptible scheduling enabled, PCIe and loadable module support enabled for NVIDIA drivers).
2. **Userspace / RootFS:** **glibc-based** rootfs, because NVIDIA's userspace driver (`libcuda.so`) is glibc-only and dynamically linked. **No musl.**
   * POSIX utilities come from **BusyBox** (a static BusyBox binary is fine; it doesn't depend on the rootfs libc).
   * The glibc runtime (`ld-linux-x86-64.so.2`, `libc`, `libm`, `libstdc++`, `libgcc_s`, etc.) is copied from the build host (Ubuntu 24.04, glibc 2.39). Anything we compile on the host, like `llama-server`, is then guaranteed to match the libraries it runs against. `scripts/02_build_rootfs.sh` verifies this at build time and `/init` checks it at boot with a small C++ test binary.
   * No `systemd`. A custom `/init` shell script runs as `PID 1`.
3. **Accelerator Layer (Phase 2):** Headless NVIDIA kernel modules (`nvidia.ko`, `nvidia-uvm.ko`), built against our exact kernel and loaded at boot without X11/Wayland. Prefer NVIDIA's open kernel modules (Turing or newer GPUs). Ship the matching userspace driver library (`libcuda.so`) and the CUDA runtime libraries.
4. **Runtime Layer:** `llama-server` (from `llama.cpp`) **only**. No vLLM: it needs Python/PyTorch, which is several GB and can't fit an appliance image. `llama-server` is **linked dynamically** against glibc and CUDA, launched by `/init` once the network is up, and exposes port `8080`.

## Benchmarking (Required Before Making Performance Claims)
Compare TensorOS against **stock Ubuntu Server** (headless, same kernel series where possible) on the **same hardware, same model file, same `llama-server` build and flags**. Measure:
* Prompt processing and generation throughput (tokens/sec), e.g. `llama-bench` and API-level requests.
* Time-to-first-token and latency percentiles (p50/p99) under a fixed request load.
* Free VRAM and free system RAM after the model loads.
* Boot timeline: firmware → kernel → `/init` → driver loaded → weights loaded → API ready.

Run each benchmark several times and report the mean and variance. Keep scripts in `scripts/bench/` and results in `docs/benchmarks/`.

## Coding & Execution Guidelines for Claude
* **Automation First:** Write clean, idempotent bash build scripts (`scripts/01_build_kernel.sh`, `scripts/02_build_rootfs.sh`, `scripts/03_build_iso.sh`, `scripts/run_qemu.sh`) rather than running one-off ad-hoc commands.
* **Directory Structure:** All build artifacts go in `$BUILD_DIR` (default `~/tensoros-build`, on WSL ext4). Never put them in the repo tree under OneDrive. A repo-local `build/` symlink to it is fine and must be `.gitignore`d.
* **Non-Interactive Configs:** When configuring the Linux kernel or BusyBox, use `scripts/config` (from the Linux source tree) or `sed` fragments rather than requiring manual `make menuconfig` interaction.
* **Verification:** Always verify each build phase by booting the resulting kernel + initramfs in QEMU (`-nographic -append "console=ttyS0"`) and confirming it drops cleanly into a working shell or runs the `PID 1` init script without a kernel panic.

---

## Immediate Execution Plan (Phase 1 MVP)
Please initialize the repository structure and build the **Phase 1 Proof-of-Concept** (Custom Kernel + BusyBox/glibc `initramfs` + Bootable ISO) by performing the following steps:

1. **Environment Check:** Verify host dependencies (`build-essential`, `bc`, `bison`, `flex`, `libssl-dev`, `libelf-dev`, `cpio`, `xorriso`, `isolinux`/`grub-pc-bin`, `qemu-system-x86`, `debootstrap`). Install any missing packages if permitted, or output the exact `apt` command needed.
2. **Directory Setup:** Create `scripts/`, `configs/`, `rootfs_overlay/` in the repo, and `$BUILD_DIR` (default `~/tensoros-build`) on the WSL filesystem.
3. **Kernel Build Script (`scripts/01_build_kernel.sh`):**
   * Clone shallow Linux LTS kernel source into `$BUILD_DIR/linux`.
   * Generate a minimal `defconfig` and programmatically strip unnecessary subsystems (sound, USB HID/printers, DRM/GPU framebuffers, wireless) while enabling `CONFIG_DEVTMPFS`, `CONFIG_DEVTMPFS_MOUNT`, `CONFIG_BLK_DEV_INITRD`, `CONFIG_SERIAL_8250_CONSOLE`, and `CONFIG_MODULES` (needed for the Phase 2 NVIDIA modules).
   * Compile `bzImage` using `-j$(nproc)`.
4. **RootFS & Init Script (`scripts/02_build_rootfs.sh`):**
   * Download and compile **BusyBox** statically (`CONFIG_STATIC=y`).
   * Construct the `initramfs` directory tree (`/bin`, `/sbin`, `/etc`, `/proc`, `/sys`, `/dev`, `/tmp`, `/lib`, `/lib64`).
   * Add a minimal glibc runtime (dynamic loader + core libs) so dynamically linked binaries run. Verify it by running a small dynamically linked test binary inside the initramfs.
   * Write a clean `PID 1` `/init` script that mounts `/proc`, `/sys`, and `/dev`, brings up the `lo` and `eth0` network interfaces via DHCP (`udhcpc`), prints a custom TensorOS boot banner with the kernel-to-`/init` time (from `/proc/uptime`), and launches an interactive shell (placeholder for `llama-server`).
   * Package the rootfs into `$BUILD_DIR/initramfs.cpio.gz`.
5. **QEMU Test Runner (`scripts/run_qemu.sh`):**
   * Create a script to boot `$BUILD_DIR/bzImage` with `$BUILD_DIR/initramfs.cpio.gz` in QEMU headless mode to verify zero kernel panics and confirm working network/shell access. Use `-enable-kvm` when `/dev/kvm` is available.
6. **ISO Packager (`scripts/03_build_iso.sh`):**
   * Package `bzImage` and `initramfs.cpio.gz` with GRUB or Syslinux into a bootable `$BUILD_DIR/tensoros-v0.1.iso`.

Start by checking the environment, creating the directory structure, and writing `scripts/01_build_kernel.sh`.

## Later Phases (Not Started)
* **Phase 2:** NVIDIA kernel modules + userspace driver + CUDA runtime libs, a dynamically linked CUDA `llama-server` started from `/init`, and validation on real hardware via USB boot.
* **Phase 3:** Benchmark suite vs. stock Ubuntu Server (see **Benchmarking**), with results published in `docs/benchmarks/`.
