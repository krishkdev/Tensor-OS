# Plan: moving TensorOS onto a Debian 13 base

Status: **decided 2026-11-17. D1–D5 built and passing in QEMU (2026-11-17).** Next: the Nitro real-hardware test on this base, then the AI layer.

### D5 result (2026-11-17)
* `BASE=debian bash scripts/07_build_images.sh` builds `tensoros-v0.4-dev-{lite,ready}.img.xz`
  from `scripts/debian/20_usb.sh`'s boot files: **Lite 1.3 GB, Ready 6.0 GB** to download
  (v0.3: 0.72 / 5.4 GB). Same layout as before (MBR, FAT32 `TENSOROS`, exFAT
  `TENSOR_DATA`, filled by the helper VM), boot partition sized for A/B updates
  (4.4 GB), so Lite needs an 8 GB stick.
* First boot grows the data partition: `tensor-expand.service` (before `data.mount`),
  the same steps as stage 1's `/init` (files to RAM, `sfdisk -N 2`, `partx -u`,
  `mkfs.exfat`, copy back, `diff -r`). `fdisk` added to the packages.
* `BASE=debian bash scripts/test_images.sh`: 12 GB virtual stick, Secure Boot on with
  Microsoft's keys only: grows to the end of the stick and the full self-test passes;
  second boot doesn't grow again; with 2 GB RAM it doesn't grow and says why (and,
  unlike v0.3, the model still runs: the OS isn't held in RAM). All pass.
* UEFI only: no legacy BIOS boot code yet (open decision 3 below). Not yet: flashing
  with Rufus/Etcher on a real stick, a real PC's first boot.

### D4 result (2026-11-17)
* The system was already read-only (D1: live-boot SquashFS + RAM overlay). D4 adds
  **A/B updates with automatic rollback**: the boot partition holds `live-a/` and
  `live-b/` (each: vmlinuz, initrd.img, filesystem.squashfs, version.cfg), and
  GRUB's settings block (`boot/grub/grubenv`) says which boots: `slot` (working
  copy), `next` + `state` = pending → trying → confirmed, or rolledback.
  `debian/boot/grub.cfg` implements it; the menu shows each copy's version and
  offers "the other installed version". The boot partition is sized for two
  copies plus one being installed (3× the OS + 512 MB).
* Update bundles (`scripts/debian/30_update.sh`): a tar with the three OS files, a
  version line, a SHA-256 manifest and its signature (TensorOS key; dev key until
  the release key exists). `tensor update apply <bundle | https://...>` checks the
  signature against the certificate built into the running OS and every file's
  checksum, writes the other copy (never the running one), and only then sets
  next/pending. `tensor-boot` confirms the new copy once TensorOS has started;
  a copy that never gets that far is abandoned on the next boot (`panic=10` makes
  kernel panics reboot too). grubenv is written directly (no grub-common).
* `scripts/debian/test_update.sh` (QEMU, Secure Boot on, four boots): tampered
  bundle refused and nothing changed; update installed into B, B boots and is
  confirmed; a second update left unconfirmed; the next boot is back on B and the
  event log says so. Passes.
* Not yet: an update server and update checks (bundles are applied from a file or
  URL by hand); a hardware watchdog (a hang without a crash needs a power-cycle to
  roll back); the release signing key; updates of the data partition's layout.

### D3 result (2026-11-17)
* Desktop (decided: minimal Wayland, auto-login): **greetd** auto-logs in the
  user `tensor` (no password) into **labwc**; **waybar** panel with Apps
  (fuzzel), Chat (Firefox ESR on the local web chat), a live **TensorOS item**
  ("AI ready · RTX 5050", amber on CPU, tooltip with model/compute/network/API;
  `tensor-waybar`), network, battery, NetworkManager's tray applet. Right-click
  menu: status, chat, terminal (foot), Wi-Fi (nmtui), reboot, power off. Keys:
  Super+Space apps, Super+Enter terminal, Super+T status, Super+C chat.
* The text status screen moved to tty2 (Ctrl+Alt+F2); the boot menu's "text
  mode" entry (`x`) skips the desktop and shows it on tty1. `DESKTOP=0` builds
  the headless system.
* Firefox ESR policy: no telemetry, no studies, no first-run pages; home page =
  the local chat. `tensor-desktop` falls back to software rendering when the
  GPU can't drive the display (e.g. a monitor on an NVIDIA card: our NVIDIA
  driver is compute-only for now).
* The desktop user runs TensorOS's admin tools through passwordless sudo
  (development stage; anyone at the machine has a root shell on the status
  screen anyway). A real permission model comes with the AI layer.
* QEMU: the full self-test passes with the desktop running; the self-test checks
  labwc + waybar run as `tensor` and saves a screenshot (`grim`). RAM with the
  model loaded and the desktop: 1503 MB used (headless: 1424 MB). SquashFS
  1.3 GB (headless: 1.0 GB; Firefox is most of the difference).
* Not yet: a real PC's display (AMD/Intel iGPU, a monitor on an NVIDIA card),
  checked in VirtualBox's window, input methods/keyboard layouts other than US.

### D2 result (2026-11-17)
* `scripts/debian/05_nvidia.sh`: NVIDIA 620.70.06 open modules compiled in a
  throwaway Debian 13 build environment (mmdebstrap, Debian's GCC 14 and headers
  for the exact kernel), stripped and signed with the TensorOS key outside it.
  It also fixes the kernel version: `10_rootfs.sh` installs exactly that kernel
  (`linux-image-<krel>`, not the meta package) and checks it.
* Debian's kernel trusts any key enrolled in shim's list for modules
  (`INTEGRITY_MACHINE_KEYRING=y`, no CA requirement); signatures are enforced
  only with Secure Boot on (lockdown). Debian splits headers into `-common`
  (NVIDIA's `SYSSRC`) and `-amd64` (`SYSOUT`); pointing both at `-amd64` makes
  NVIDIA's feature checks fail silently (`stdarg.h` not found).
* Runtime: nouveau blacklisted; `tensor-boot` loads `nvidia` + `nvidia-uvm`,
  makes `/dev/nvidia*`, and explains failures. Secure Boot on without the key:
  "press n on the status screen (or: tensor nvidia enroll)", which runs
  `mokutil --import` (one-time confirmation password in MokManager); the stick
  also carries `TensorOS-key.cer` and `SECURE-BOOT.txt` for "Enroll key from
  disk". Without a usable NVIDIA GPU, `modprobe nvidia` is made a no-op (libcuda
  would otherwise retry it in a loop).
* QEMU proof of both sides: with the key enrolled the kernel loads it and accepts
  the driver's signature (then "No such device": no GPU in a VM); with nothing
  enrolled it refuses it, and TensorOS runs on the CPU. The enrolled case needs
  UEFI runtime services (the kernel loads enrolled keys through them), which the
  normal VM self-test turns off for the WSL2/KVM SMM bug, so it runs as its own
  short check without KVM: `NO_KVM=1 GRUB_KEY=n SECURE_BOOT=1 scripts/run_qemu.sh --usb --smoke`.
* Not yet: a real NVIDIA GPU (the Nitro), the MokManager confirmation on a real PC.

### D1 result (2026-11-17)
* Build: `bash scripts/debian/build_all.sh` (`scripts/debian/10_rootfs.sh` →
  `$BUILD_DIR/debian/filesystem.squashfs` + Debian's kernel and live-boot
  initramfs; `20_usb.sh` → boot files + `tensoros-debian-test.img`). Rootfs build ~2 min.
* Debian's packages are verified end to end: the host's Ubuntu apt → Ubuntu's
  `debian-archive-keyring` (Debian 12 keys) → Debian 12's updated keyring with the
  Debian 13 keys (`scripts/debian/common.sh`). mmdebstrap runs apt as a mapped
  user that can't read `~`, so it gets a world-readable copy of the (public) keys.
* QEMU, **Secure Boot on with only Microsoft's keys (`SECURE_BOOT=ms`): boots
  with no enrollment**, lockdown integrity. Self-test passes: live-boot read-only
  image + RAM overlay, no failed systemd units, NetworkManager DHCP, data
  partition, API key checks, chat, crash recovery by systemd, `tensor status /
  chat / logs / pull / bench`, SSH key login. Secure Boot off passes too.
* Kernel 6.12.117 (Debian 13), systemd 257. SquashFS 1009 MB (stage 1: 719 MB;
  the difference is mostly whole firmware packages, to trim later). RAM after boot
  with the model loaded: 1424 MB used (stage 1: ~1170 MB). API ready ~24 s after
  kernel start in QEMU.
* The `tensor` tools are shared with stage 1 through `tensor-svc` (runit or
  systemd) and an nmcli path in `tensor wifi`.
* Not yet: Wi-Fi tested through NetworkManager (the simulated-radio test isn't
  ported), the status screen checked on a VM screen, exFAT on a real stick, real
  hardware, legacy BIOS (open decision), the NVIDIA kernel modules (D2). Context: CLAUDE.md "Long-term vision"
(an AI-first OS with a GUI) and the base decision recorded there.

## 1. The decision and why

TensorOS moves from a custom base (our own kernel build, `/init`, hardware
probe, signed GRUB/shim chain, no systemd) to a **minimal Debian 13 ("trixie")
base** with Debian's own kernel, boot chain and standard plumbing. We stop
building the parts every Linux system already has, and spend the effort on what
only TensorOS has: the AI engine, the AI layer and, later, the AI shell.

* **Why a standard base:** a GUI needs systemd, udev, D-Bus, NetworkManager,
  PipeWire, power management, hotplug, screen locking. Our custom base has none,
  and rebuilding them is years of work for nothing.
* **Why Debian, not Ubuntu:** lighter and minimal by design (no snaps, no forced
  extras), community-run and predictable (a release about every 2 years, about
  5 years of support), we're a direct derivative under no company's trademark
  rules. AI speed is the same on both: it depends on the GPU, the NVIDIA driver
  and llama.cpp, which we ship ourselves either way.
* **The one trade-off:** only Ubuntu ships NVIDIA modules pre-signed for Secure
  Boot. On Debian, **we build and sign the NVIDIA modules ourselves**; on NVIDIA
  PCs with Secure Boot on, the user enrolls the TensorOS key **once** (the flow
  stage 1 already has). Debian's kernel and boot chain are themselves already
  trusted by every PC, so nothing else needs our key.
* **Newest hardware:** Debian 13's kernel is 6.12 LTS (vs. our 6.6). When a new
  GPU or Wi-Fi chip needs more, we ship Debian's backports kernel.

## 2. What we keep, what we retire

| Keep (moves over) | Retire (Debian does it) |
|---|---|
| llama.cpp build: CUDA for RTX 20–50, Vulkan for AMD/Intel, all CPU variants | our kernel build and `configs/kernel.fragment` |
| NVIDIA open modules + userspace + firmware (built and signed by us) | our signed GRUB, shim chain, BIOS boot code (Debian's signed packages) |
| `tensor-modeld`, `tensor-compute`, `tensor-inferenced` (as systemd services) | `/init`, the stage-1 initramfs, runit |
| `tensor` CLI: `status`, `models`, `pull`, `use`, `chat`, `bench`, `key`, `logs` | hardware probe and module locking (udev + Debian's kernel) |
| model fetch with pinned checksums, Lite/Ready, licenses, source collection | `tensor wifi`, the text status screen (NetworkManager + the desktop) |
| benchmarks (`tensor bench`, Windows script), compatibility reports | most of `06_build_usb.sh` / `write_usb.ps1` (replaced by a Debian live-style image) |
| mmdebstrap (same tool, Debian suite), QEMU/VirtualBox test harness | |
| the AI layer design (`docs/design/ai-layer.md`): plain Linux programs | |

The stage-1 appliance stays usable as it is. Before the first change it gets a
git tag (`v0.3-appliance`) so it can always be rebuilt.

## 3. Milestones

Each one ends bootable and tested in QEMU (plus the Nitro where a GPU is needed).

| # | Milestone | Done when |
|---|---|---|
| **D1** | **Headless Debian base.** mmdebstrap trixie: Debian's signed kernel, shim and GRUB; live-style boot (read-only SquashFS + RAM overlay, Debian's `live-boot`); systemd; NetworkManager (Ethernet + Wi-Fi, `nmtui` on the console); SSH; the exFAT data partition mounted as today; the engine as systemd services; `tensor` CLI | QEMU with **Secure Boot on boots with no key enrollment** (Debian's chain is trusted); the existing API self-test passes on CPU |
| **D2** | **NVIDIA on Debian.** Open modules built against Debian's kernel (its headers, in a trixie build environment), signed with the TensorOS key; userspace + firmware as today; first boot imports the key (`mokutil`) and guides the one reboot | the Nitro: Secure Boot on, one enrollment, RTX 5050 runs the model on the GPU |
| **D3** | **Light desktop.** A minimal Wayland desktop (candidates below), auto-login, NetworkManager applet, terminal, a browser for the web chat, a TensorOS status panel | QEMU/VirtualBox show the desktop; the web chat works locally; RAM measured idle (`docs/benchmarks/`) |
| **D4** | **Read-only system + updates.** The OS stays an image (SquashFS) the user can't break; user data on the data partition; an update replaces the image, keeps the previous one to fall back to | an update and a rollback in QEMU |
| **D5** | **Flashable images** (Lite / Ready) and the first-boot data-partition growing, rebuilt on the Debian base | `test_images.sh` passes on the Debian images |
| → | AI layer M1–M2 (router, memory, files) on this base, then the AI shell | |

Estimated image size: about 1.5–2.5 GB for the OS with a light desktop (CUDA
alone is ~0.6 GB). To be measured in D3, not promised.

## 4. Decisions still open

1. **Desktop for D3** (until our own AI shell replaces it). Proposal: a minimal
   Wayland compositor with a simple panel (e.g. **labwc** + a panel, LXQt-style
   components), light and a good base for our shell later. Alternatives: Xfce
   (very stable, X11), GNOME/KDE (complete but heavy).
2. **Default user model:** an auto-login single user (appliance-like) vs. a
   normal login.
3. **Keep supporting legacy BIOS?** Debian's GRUB can do it; it adds testing work.
4. **Where builds run:** a trixie build environment (mmdebstrap chroot, rootless)
   for everything compiled against Debian (NVIDIA modules, later our services).
   llama.cpp built on Ubuntu 24.04 runs on Debian 13 (newer glibc), but building
   it in trixie is cleaner.

## 5. Risks

* **NVIDIA + Debian's kernel updates:** every Debian kernel update needs our
  NVIDIA modules rebuilt and re-signed. Fine for an image-based OS (we rebuild
  the image anyway), but it must be automated and tested per kernel.
* **Secure Boot enrollment UX:** same one-time step as stage 1, but now only on
  NVIDIA machines. Must stay clear and well documented.
* **Size and RAM:** a desktop is heavier than the appliance. Measure in D3;
  choose components by measurement.
* **Licensing:** Debian is simpler than Ubuntu (no trademark policy), but the
  NVIDIA/CUDA and GPL items in `docs/third-party.md` stay.
