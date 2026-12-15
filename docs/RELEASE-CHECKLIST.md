# Release checklist and draft notes

Status (2026-12-15): **no release is ready.** This file lists what a release
needs and what evidence exists today. Keep it honest: a box is ticked only with a
log, report or file in this repository that shows it.

Evidence labels used below:

* **VM**: measured or tested in QEMU/KVM (or VirtualBox) on the developer
  laptop under WSL2. Says nothing about GPUs, real Wi-Fi/Ethernet chips, real
  firmware or real USB sticks.
* **Unit**: shell tests with fixtures and stubs (`tests/`). No OS boot.
* **Physical**: a run on real hardware, with a `tensor bench` report declared
  `physical` and detected `physical`, or a hardware report from
  `.tensoros/hardware/`. **None exist yet.**

## 1. Automated checks (run on every release candidate)

| Check | Command | Evidence today |
|---|---|---|
| Config parsing, API key, Wi-Fi config, GPU/CPU choice | `bash tests/test_modeld.sh` (needs `$BUILD_DIR/busybox-static`) | Unit: 76 passed per tool set (BusyBox, dash+GNU) |
| `tensor bench` arguments, environment labels, JSON, service recovery | `bash tests/test_bench.sh` (end-to-end part needs `jq`) | Unit |
| A/B update: signatures, tampering, unlisted files, slot choice, grubenv | `bash tests/test_update.sh` | Unit |
| Syntax of every shell script | `bash -n` / `dash -n` / `busybox sh -n` | Unit |
| Stage-1 initramfs builds bit-for-bit identically twice | `bash scripts/repro_check.sh` | See docs/release-validation.md |
| v0.3 boot, API, crash recovery, `tensor bench --quick` | `bash scripts/build_all.sh` (QEMU self-test) | VM (2026-11, per CLAUDE.md; rerun for the candidate) |
| v0.4 boot with Secure Boot (Microsoft keys only) | `bash scripts/debian/build_all.sh` | VM (2026-11-17, per docs/design/debian-base.md) |
| v0.4 update install, confirm, tamper refusal, rollback | `bash scripts/debian/test_update.sh` | VM (2026-11-17) |
| Flashable images: first boot grows, BIOS second boot, low RAM | `bash scripts/test_images.sh`, `BASE=debian bash scripts/test_images.sh` | VM (2026-11-17) |

## 2. Inputs to record for the candidate

- [ ] Git commit of this repository.
- [ ] `$BUILD_DIR/kernel.commit` (v0.3) or `debian/kernel.release` (v0.4). Build the release with `KERNEL_COMMIT=<id>`.
- [ ] `rootfs.packages.lock` (v0.3) / `debian/packages.lock` (v0.4): exact package versions in the image.
- [ ] llama.cpp tag/commit, CUDA version, NVIDIA driver version (`04_build_nvidia.sh`, `05_build_llama.sh`).
- [ ] Model file SHA-256 (`fetch_model.sh` pins them).
- [ ] `SOURCE_DATE_EPOCH` used.
- [ ] Signing key: release key fingerprint (not the dev key). The key never enters `$BUILD_DIR` copies, the repo or an image.

## 3. Physical hardware (blocking for any public release)

Follow docs/hardware-test-nitro-v0.4.md (v0.4) or docs/hardware-test-nitro.md (v0.3). Minimum:

- [ ] Boots from a real USB stick with Secure Boot on (v0.4: no enrollment; v0.3: MOK enrollment once).
- [ ] NVIDIA GPU initialized; layers offloaded (`tensor status`); with the key not enrolled, falls back to CPU and says why.
- [ ] CPU fallback on a machine without a supported GPU.
- [ ] `kill -9` of llama-server: API back without intervention. Reboot: same key, same model.
- [ ] `tensor update apply` → reboot → confirmed; an unconfirmed update rolls back; power cut during apply leaves the running copy bootable.
- [ ] `TENSOR_BENCH_ENV=physical tensor bench` three times on different boots; keep the `.md` and `.json` reports in `docs/benchmarks/raw/`.
- [ ] Hardware report added to `docs/hardware-reports/`.

## 4. Artifacts

- [ ] `tensoros-<v>-lite.img.xz`, `-ready.img.xz` and `SHA256SUMS` (`scripts/07_build_images.sh`), built from a clean `BUILD_DIR`.
- [ ] Source archive for GPL components (`scripts/08_collect_sources.sh`).
- [ ] License review open items in docs/third-party.md resolved (NVIDIA clause 2.7, CUDA terms). **Needs a lawyer; blocking.**

## 5. Draft release notes (fill in only with evidence)

```
TensorOS <version> (developer preview)

Tested in virtual machines only (QEMU/KVM): <list the passing self-tests>.
Not tested on physical hardware: <list>. / Tested on: <machines, with report links>.

Changes since <previous>:
- A/B updates: bundles with files outside the signed manifest are refused;
  updating from the non-default copy is refused (it would overwrite the
  rollback target).
- tensor bench: JSON results; declared and detected environment (VM/physical).
- Build: stage-1 initramfs is reproducible with SOURCE_DATE_EPOCH; package
  versions and kernel commit are recorded.

Known limitations: <from docs/release-validation.md>
Checksums: SHA256SUMS
```
