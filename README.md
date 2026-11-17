# TensorOS

Turn a PC you already have into a private, OpenAI-compatible AI server. Boot it from
a USB stick and the API comes up on its own: no installing, no drivers, no setup.
Unplug the stick and it's your normal PC again.

TensorOS is a small, read-only Linux appliance that boots straight into
[llama.cpp](https://github.com/ggml-org/llama.cpp)'s `llama-server`, with an API key
always required.

> **Status: developer preview (v0.3-dev).** Everything below is built and passes
> automated tests in virtual machines. It has **not yet been verified on real
> hardware**: GPU acceleration, real network/Wi-Fi chips and Secure Boot key
> enrollment on a real PC are the next tests. Use it on a network you trust.

## What it does

* **Uses the best hardware it finds**, and says what it uses: NVIDIA RTX 20-series or
  newer (CUDA), otherwise AMD Radeon or Intel Arc graphics cards (Vulkan), otherwise
  the CPU (any x86-64 CPU; it picks the fastest code the processor supports). GPUs
  built into the processor are optional (`GPU_INTEGRATED=true`).
* **OpenAI-compatible API** on your network, with an API key generated on first boot.
  Works with the OpenAI SDKs, LangChain, curl, and the built-in web chat.
* **Predictable:** loads exactly the model you configured; refuses invalid settings
  with a clear message; every boot is identical (the OS is read-only).
* **Recovers by itself:** restarts the inference server if it crashes; comes back
  with the same model and key after a reboot.
* **Boots most PCs:** UEFI with Secure Boot on (enroll the TensorOS key once per PC),
  UEFI with Secure Boot off, and older legacy-BIOS PCs.
* **Networks:** Ethernet (Intel, Realtek, Broadcom, Aquantia), USB Ethernet
  adapters, phone USB tethering, and Wi-Fi (Intel, MediaTek, Realtek, Qualcomm
  ath10k, Broadcom), WPA2/WPA3.
* **Tools on board:** SSH (key login only), and the `tensor` command: `status`,
  `logs`, `chat`, `pull` (checksum-verified downloads from Hugging Face), `use`,
  `config`, `restart`, `key`.

## Requirements

* A 64-bit PC (x86-64). RAM: 8 GB for the small model; for the default 8B model on
  the CPU (no GPU), 16 GB (it needs roughly 7–8 GB with the OS; not yet measured).
* For GPU speed: an NVIDIA RTX 20-series or newer, or an AMD/Intel graphics card
  supported by Linux 6.6 (not yet: AMD RX 9000, Intel Battlemage). Without one,
  models run on the CPU.
* A USB stick of 16 GB or more (8 GB for the OS without the default models).
* Ethernet, or a supported Wi-Fi chip.

## Build and write a stick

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
