# TensorOS

A bootable Linux appliance for self-hosted LLM inference. TensorOS turns an existing x86-64 PC into an authenticated, OpenAI-compatible inference server without installing an OS on its internal disk.

TensorOS is a small, read-only Linux appliance that boots straight into
[llama.cpp](https://github.com/ggml-org/llama.cpp)'s `llama-server`, with an API key
always required.

> **Status: developer preview (v0.3-dev).** Everything below is built and passes
> automated tests in virtual machines. It has **not yet been verified on real
> hardware**: GPU acceleration, real network/Wi-Fi chips and Secure Boot key
> enrollment on a real PC are the next tests. Use it on a network you trust.
>
> **Evidence labels.** Every TensorOS measurement in this repository was taken in
> a **VM** (QEMU/KVM under WSL2). The only physical-hardware numbers are the
> *Windows* memory baseline on the developer laptop, not TensorOS. Capabilities
> below describe what is built and VM-tested; on physical hardware they are
> **unverified** until a report exists in `docs/benchmarks/` or
> `docs/hardware-reports/`. Release status: [docs/RELEASE-CHECKLIST.md](docs/RELEASE-CHECKLIST.md).

## Engineering highlights

- Scripted, idempotent kernel, root filesystem and flashable-image builds. Bit-for-bit
  reproducibility is **not** established for the full images (moving kernel branch,
  changing package mirrors); see [docs/release-validation.md](docs/release-validation.md).
- Hardware-aware inference selection, persistent model configuration and supervised services.
- Read-only OS with a writable RAM overlay; model data lives on a separate partition.
- A newer Debian 13-based v0.4 developer branch of the build system adds systemd, a minimal Wayland desktop and signed A/B updates with rollback. See the [design and test results](docs/design/debian-base.md). This path is UEFI-only and real-hardware validation remains pending.

## Architecture

```mermaid
flowchart TD
    A[USB boot / GRUB] --> B[Linux kernel and early init]
    B --> C[Read-only SquashFS + RAM overlay]
    B --> D[Persistent model and configuration partition]
    C --> E[Compute selection and service supervision]
    D --> E
    E --> F[llama-server]
    F --> G[Authenticated OpenAI-compatible API]
```

## Measured performance

| Metric | v0.2 initramfs | v0.3 SquashFS | Change |
| --- | ---: | ---: | ---: |
| Kernel to `/init` (mean) | 4.87 s | 1.90 s | 61% faster |
| Available RAM after boot (mean) | 3,817 MB | 4,770 MB | +953 MB |

**Environment: VM.** These are CPU-only QEMU/KVM measurements using 6 GB RAM, 4 vCPUs and Qwen3 1.7B Q8_0; four v0.2 runs and three v0.3 runs. Kernel-to-init is not total boot-to-API time. See the [benchmark methodology and caveats](docs/benchmarks/2026-11-15-v0.3-squashfs-vs-v0.2-initramfs.md).

## What it does (v0.3 build path)

Built and tested in VMs; GPU, network-chip, firmware and Secure Boot enrollment
behaviour on physical PCs is unverified. Hardware lists below name the drivers that
are included, not hardware that has been tested.

* **Uses the best hardware it finds**, and says what it uses: NVIDIA RTX 20-series or
  newer (CUDA), otherwise AMD Radeon or Intel Arc graphics cards (Vulkan), otherwise
  the CPU (any x86-64 CPU; it picks the fastest code the processor supports). GPUs
  built into the processor are optional (`GPU_INTEGRATED=true`).
* **OpenAI-compatible API** on your network, with an API key generated on first boot.
  Works with the OpenAI SDKs, LangChain, curl, and the built-in web chat.
* **Predictable:** loads exactly the model you configured; refuses invalid settings
  with a clear message; every boot is identical (the OS is read-only).
* **Recovers by itself:** restarts the inference server if it crashes; comes back
  with the same model and key after a reboot (verified in VMs).
* **Designed to boot most PCs** (VM-tested only): UEFI with Secure Boot on (enroll the TensorOS key once per PC),
  UEFI with Secure Boot off, and older legacy-BIOS PCs.
* **Network drivers included:** Ethernet (Intel, Realtek, Broadcom, Aquantia), USB Ethernet
  adapters, phone USB tethering, and Wi-Fi (Intel, MediaTek, Realtek, Qualcomm
  ath10k, Broadcom), WPA2/WPA3.
* **Tools on board:** SSH (key login only), and the `tensor` command: `status`,
  `logs`, `chat`, `pull` (checksum-verified downloads from Hugging Face), `use`,
  `config`, `restart`, `key`.

## Requirements (v0.3)

* A 64-bit PC (x86-64). RAM: 8 GB for the small model; for the default 8B model on
  the CPU (no GPU), 16 GB (it needs roughly 7–8 GB with the OS; not yet measured).
* For GPU speed: an NVIDIA RTX 20-series or newer, or an AMD/Intel graphics card
  supported by Linux 6.6 (not yet: AMD RX 9000, Intel Battlemage). Without one,
  models run on the CPU.
* A USB stick of 16 GB or more (8 GB for the OS without the default models).
* Ethernet, or a supported Wi-Fi chip.

## Build and write a stick (v0.3)

TensorOS builds on Linux (developed on WSL2 Ubuntu 24.04). Build artifacts go to
`~/tensoros-build`, never into the repository.

```
bash scripts/build_all.sh          # build everything, then run the VM self-test
```

Flashable images (`tensoros-<version>-lite.img.xz` and `-ready.img.xz`, for Rufus,
balenaEtcher or dd; see [docs/flashing.md](docs/flashing.md)):

```
bash scripts/07_build_images.sh    # -> ~/tensoros-build/images/
bash scripts/test_images.sh        # optional: boot-test an image in VMs
```

Or write a USB stick directly from Windows (Administrator PowerShell; it shows the
disks and asks you to type a confirmation before erasing anything):

```
scripts\write_usb.ps1 -List
scripts\write_usb.ps1 -DiskNumber <n>
```

Then follow [docs/quickstart.md](docs/quickstart.md): boot, find the API URL and key
on screen, and connect.

## Validation and open work

The [v0.4 design report](docs/design/debian-base.md) documents QEMU checks for partition expansion, Secure Boot, tampered update rejection and rollback. Physical GPU acceleration, Wi-Fi, real USB boot and LAN access remain open validation items. See the [v0.4 hardware test plan](docs/hardware-test-nitro-v0.4.md).

## Documentation

* [docs/flashing.md](docs/flashing.md): writing an image to a USB stick
* [docs/quickstart.md](docs/quickstart.md): booting, the API, settings, models, SSH
* [docs/hardware-test-nitro.md](docs/hardware-test-nitro.md): the real-hardware test checklist
* [docs/third-party.md](docs/third-party.md): the third-party software TensorOS ships, and its licenses
* [docs/hardware-reports/](docs/hardware-reports/): hardware reports → compatibility list
* [docs/benchmarks/](docs/benchmarks/): measurements (the only numbers we make claims from)
* [CLAUDE.md](CLAUDE.md): architecture, decisions and roadmap

## License

TensorOS's own license isn't chosen yet. The software it ships is listed with its
licenses in [docs/third-party.md](docs/third-party.md).
