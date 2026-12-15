# Release validation record

Status is source-only. No new VM boot, inference benchmark or physical hardware run was completed. Historical benchmark reports are separate evidence.

| Target | Build inputs and risks | Required validation |
| --- | --- | --- |
| v0.3 | scripts/build_all.sh uses a shallow linux-6.6.y branch by default. BusyBox 1.36.1 has a SHA-256 check. A moving kernel branch prevents reliable reconstruction. | Record kernel commit, engine commit, toolchain, driver and model hashes. Run scripts/test_images.sh. |
| v0.4 | scripts/debian/build_all.sh reuses staged binaries and fetches Debian 13 updates from changing mirrors. Signed repository metadata verifies origin but packages can change. | Use clean stages, retain package versions and mirror snapshot. Run BASE=debian bash scripts/test_images.sh and bash scripts/debian/test_update.sh. |

For both targets use two fresh BUILD_DIR trees and the same captured inputs. Compare image SHA-256 values and unpack differing partitions before claiming reproducibility. Keep signing keys outside these trees. Publish checksums only for tested artifacts.

## Audit follow-up (2026-12-15)

Work on separate branches from `audit/reliability`; each item says how it was checked.

| Area | Finding | Branch | Checked by |
|---|---|---|---|
| A/B updates | A bundle with an extra file not listed in the signed manifest (e.g. `zz.squashfs`, which live-boot mounts) was installed. Applying an update while running the non-default copy overwrote the confirmed copy, i.e. the rollback target. `tensor update confirm` exited 1 after success when `/data` was absent. Fixed. | `audit/boot-update-safety` | `tests/test_update.sh` (Unit; 3 cases fail on the old code, 13/13 pass after) |
| Benchmarks | Results were Markdown only and the environment was declared, never detected. `tensor bench` now writes JSON and records declared and detected (VM/physical/unknown) environment; refuses `physical` on a detected VM. | `audit/benchmark-automation` | `tests/test_bench.sh` end-to-end with stubbed tools (Unit) |
| Reproducibility | Stage-1 initramfs and static BusyBox differed between two builds of the same inputs. Fixed with `SOURCE_DATE_EPOCH`; `scripts/repro_check.sh` compares two builds. Kernel commit pin, image package lists and checksums added. | `audit/build-reproducibility` | Two builds identical on WSL2 (initramfs + BusyBox). Kernel, rootfs and images not rebuilt (see blockers) |

Still open: confirmation of an update happens when `tensor-boot` finishes, even if the
configuration or compute check failed and before inference has been proven; full-image
reproducibility (needs snapshot mirrors and two complete builds); everything on
physical hardware.

## Checks on this branch

- Run bash scripts/00_check_env.sh first. This cloud host lacked KVM, QEMU, OVMF, ISO, filesystem and kernel build tools. The stage-1 script built static BusyBox, then stopped at missing kernel source. No flashable release was produced.
- bash tests/test_modeld.sh passed 76 cases per tool set (BusyBox and GNU). The compute policy checks initialized NVIDIA devices, then discrete Vulkan, with integrated Vulkan opt-in. Auto can select CPU. Explicit GPU requests fail without a suitable device. Forced CPU overrides configuration. Fixtures cannot establish driver functionality or acceleration.
- Run bash tests/test_bench.sh. On an isolated appliance use TENSOR_BENCH_ENV=vm tensor bench or TENSOR_BENCH_ENV=physical tensor bench. Unspecified runs are unverified. Keep quick runs out of comparisons. Record model digest, hardware, engine and boot count. A benchmark stops inference and now attempts recovery on interruption. Verify readiness after an injected service failure under both runit and systemd.
- Verify v0.3 development key enrollment separately from Debian's signed boot chain. For Debian verify module trust on target hardware. Update manifests use a development key by default. Test tamper rejection, inactive slot installation, confirmation and unconfirmed rollback in QEMU before release. Boot confirmation in tensor-boot alone cannot demonstrate inference health. Also test power interruption and firmware behavior on disposable hardware.
