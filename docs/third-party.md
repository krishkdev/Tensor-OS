# Third-party software in TensorOS

TensorOS is built from other people's software. This file lists what a TensorOS
USB stick contains, under which license, and what that license asks of anyone
who passes the stick on. The full license texts are in this folder (`LICENSES`
on the stick) and, for every Ubuntu package, inside the OS image under
`/usr/share/doc/<package>/copyright`.

This is an inventory, not legal advice. It's the starting point for the
license review planned before any public release (CLAUDE.md, Phase 4).

## What's on the stick

| Component | Where | License | Conditions for passing it on |
|---|---|---|---|
| Linux kernel 6.6 (+ our config) | `boot/bzImage`, modules in the OS image | GPL-2.0 | Offer the corresponding source code |
| BusyBox (stage-1 boot) | `boot/initramfs.cpio.gz` | GPL-2.0 | Offer the source |
| GRUB 2.12 (Ubuntu build) | `EFI/BOOT/grubx64.efi`, BIOS boot code | GPL-3.0+ | Offer the source |
| shim 15.8 (Ubuntu, signed by Microsoft) | `EFI/BOOT/BOOTX64.EFI`, `mmx64.efi` | BSD-2-Clause | Keep the notice |
| Ubuntu 24.04 packages (glibc, Mesa, LLVM, runit, dropbear, curl, ...) | OS image | Various: GPL, LGPL, MIT, BSD, Apache-2.0, ... | Per package; GPL/LGPL ones: offer the source |
| Linux firmware files (network, Wi-Fi, AMD/Intel graphics) | OS image, `/lib/firmware` | Various redistributable firmware licenses | Keep each license (`/usr/share/doc/tensoros-firmware/`) |
| NVIDIA open GPU kernel modules 620.70.06 | OS image | MIT / GPL-2.0 (dual) | Keep the notice |
| NVIDIA driver userspace (`libcuda`, `nvidia-smi`, GSP firmware) | OS image | NVIDIA proprietary (`NVIDIA-driver-LICENSE.txt`) | Unmodified files only; give the license to every recipient; NVIDIA GPUs only |
| NVIDIA CUDA runtime (`libcudart`, `libcublas`, `libcublasLt`) | OS image | NVIDIA CUDA EULA (`NVIDIA-CUDA-EULA.txt`), redistributable per its Attachment A | Unmodified files only; with an application for NVIDIA GPUs |
| llama.cpp / ggml | OS image | MIT (`llama.cpp-LICENSE.txt`) | Keep the notice |
| Qwen3 models (on "Ready" sticks) | `TENSOR_DATA/models/` | Apache-2.0 (`<model>.LICENSE.txt` next to each model) | Keep the license and notices |

## What TensorOS does about it today

* NVIDIA and CUDA binaries are copied unmodified; the build checks the CUDA
  libraries byte-for-byte against the toolkit, and the NVIDIA license and CUDA
  EULA are on every stick (this folder).
* Every Ubuntu package's copyright file is kept in the image.
* Each model's license file is copied next to the model.

## Open items for the license review (before distributing beyond testers)

1. **GPL source offer.** The kernel, BusyBox, GRUB and the GPL/LGPL Ubuntu
   packages need their corresponding source available to recipients.
   `scripts/08_collect_sources.sh` now collects it for a release (~800 MB: the
   kernel at the exact commit with its config, BusyBox, NVIDIA's open kernel
   modules, and the Ubuntu source package of everything in the image plus GRUB
   and shim). Still to do: publish it next to every image download (same place,
   same time), and have the review confirm that's sufficient.
2. **NVIDIA driver license, clause 2.7:** it excludes "commercial hosting
   services" with the software. Check how this affects paid offerings (it
   shouldn't affect an appliance people run themselves, but get it confirmed).
3. **NVIDIA driver license, clause 1.1(d):** redistribution is allowed with
   operating systems under an OSI-approved license. Confirm TensorOS qualifies,
   including if parts of it stay closed (open-core).
4. **CUDA EULA:** confirm the end-user terms TensorOS must pass on for the
   redistributed CUDA libraries.
5. **Ubuntu trademarks and the Microsoft-signed shim:** TensorOS uses Ubuntu's
   signed shim and Ubuntu packages; check Canonical's IP policy for a
   derivative distribution, and plan for TensorOS's own shim review for the
   release signing key.
6. **Firmware:** confirm every firmware file shipped is redistributable (the
   Ubuntu packages say so; spot-check the AMD/Intel graphics and Wi-Fi ones).
7. **Models:** Qwen3 is Apache-2.0. Any other default model needs its own check.
8. **TensorOS's own code:** pick its license (open-core decision).
